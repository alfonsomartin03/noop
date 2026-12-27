import SwiftUI
import Network
import WhoopStore
import StrandAnalytics
import StrandSync
import StrandDesign

/// NOOP iPhone app: talks to the strap (#78), scores its data as it arrives and shows the last days, with or without a Mac.
/// When a paired Mac is in reach it hands over the raw data, which the Mac keeps (docs/sprints/PHONE_FIRST_SCORING.md).
@main
struct PhoneApp: App {
    @UIApplicationDelegateAdaptor(PhoneServices.self) private var services
    var body: some Scene {
        WindowGroup {
            PhoneRootView()
                .environmentObject(services.sync).environmentObject(services.sync.board)
                .environmentObject(services.collector).environmentObject(services.alarms)
                .environmentObject(services.scoring).environmentObject(services.profile)
                .environmentObject(services.stress)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                    ZoneTimeline.shared.refreshFromSystem(); ZoneTimeline.companion.refreshFromSystem()
                    Task { await services.sync.load() }
                    services.opened()
                }
        }
    }
}

/// Demo pages (`-noop.demo YES`, Debug only) show made-up scores: no network, no Bluetooth, no pairing keys, no real data,
/// no notifications. Checked where each of these starts, so no trigger can get around it.
enum PhoneOffline {
    #if DEBUG
    static let on = PhoneDemo.on
    #else
    static let on = false
    #endif
    /// A fixture launch works on made-up or copied rows, which must not reach the user's own Mac unless asked for
    /// (`-noop.fixture.sync YES`, docs/BUILD.md).
    static let noSync = on || (LaunchMode.fixtureStore != nil && !UserDefaults.standard.bool(forKey: "noop.fixture.sync"))
}

/// The scores on screen, apart from `PhoneSyncModel`: its sync status changes every few seconds during a download, and
/// pages that only show scores must not redraw for it. Publishes only real changes.
@MainActor
final class PhoneScoreboard: ObservableObject {
    /// The kept days (`PhoneRetention.days`), oldest first.
    @Published private(set) var days: [PhoneDay] = []
    /// The summaries of `days`, for lookups and averages.
    @Published private(set) var index = ScoreIndex()
    /// `index` plus the older baseline nights: what a day is compared with (`usual`). Never listed as days.
    @Published private(set) var baseline = ScoreIndex()
    /// False until the first read, so the app never flashes "No scores yet" at launch.
    @Published private(set) var loaded = false
    private var position: [String: Int] = [:]

    func day(_ day: String) -> PhoneDay? { position[day].map { days[$0] } }

    func show(days new: [PhoneDay], baseline nights: ScoreIndex) {
        if new != days {
            position = Dictionary(new.enumerated().map { ($1.summary.day, $0) }, uniquingKeysWith: { $1 })
            days = new
        }
        let i = ScoreIndex(new.map(\.summary))
        if i != index { index = i }
        if nights != baseline { baseline = nights }
        if !loaded { loaded = true }
    }

    /// Set by PhoneServices: stores a workout's activity type. Not used in the demo, where a change lasts until the app ends.
    var saveActivity: ((ActivityType, WorkoutSummary) async -> Bool)?

    /// Shows the new type at once, then stores it. False when it couldn't be stored.
    func setActivity(_ type: ActivityType, for w: WorkoutSummary, day: String) async -> Bool {
        show(days: days.map { d in
            d.summary.day == day ? d.namingWorkouts { $0.startTs == w.startTs ? type.displayName : $0.sport } : d
        }, baseline: baseline)
        if PhoneOffline.on { return true }
        return await saveActivity?(type, w) ?? false
    }

    /// Nothing could be read: keep what is shown, but stop waiting.
    func readFailed() { if !loaded { loaded = true } }
}

@MainActor
final class PhoneSyncModel: ObservableObject {
    @AppStorage("noop.sync.macHost") var host = ""
    /// The `.local` name the Mac last sent: finds it again when its address changes.
    @AppStorage("noop.sync.macHostName") private var macHostName = ""
    /// The addresses the Mac last sent, comma-separated.
    @AppStorage("noop.sync.macAddresses") private var macAddresses = ""
    @AppStorage("noop.sync.macPort") var port = Int(MacSyncListener.defaultPort)
    @Published var macs: [TrustedPeer] = []
    @Published var busy = false
    @Published var message: String?
    let board = PhoneScoreboard()
    @Published var pending = OutboxPending(batches: 0, rows: 0, oldestTs: nil)
    /// Last pass in which everything was sent; kept across launches.
    @Published var lastSync: Date? { didSet { UserDefaults.standard.set(lastSync, forKey: Self.lastSyncKey) } }
    /// What went wrong in the latest pass; nil after a good one, and while the Mac is only out of reach (`macAway`).
    @Published var syncError: String?
    /// The Mac didn't answer the latest try: asleep, elsewhere or NOOP closed. Normal, for days if need be.
    @Published private(set) var macAway = false
    /// Why it counts as away, for Diagnostics: a Mac that no longer knows this iPhone also ends up here.
    @Published private(set) var awayReason: String?
    static let lastSyncKey = "noop.sync.lastSyncAt"
    private var syncAgain = false
    /// The latest sync left something to do.
    private var unfinished = false
    private var canRetry = true, attempt = 0, stoppedByiOS = false
    private var retry: Task<Void, Never>?
    /// Trying again after a failure, with no sign of the Mac yet.
    @Published private(set) var retrying = false
    @Published private(set) var progress = SyncProgress()
    private var run = 0, strapFraction = 0.0
    /// The bars cover a whole strap download, its last sync included.
    private var downloadRun = false
    private var lastTry: Date?
    /// The strap is handing over its history; each part is sent as it arrives.
    @Published var strapDownloading = false {
        didSet {
            guard strapDownloading != oldValue else { return }
            guard strapDownloading else {
                // Normally the last sync closes the connection. A download that broke off may have none.
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    guard let self, !self.strapDownloading, !self.busy else { return }
                    self.client?.cancel(); self.client = nil; self.downloadRun = false
                }
                return
            }
            strapFraction = 0; downloadRun = true
            startProgress()
            progress.received(0, from: .strap)
        }
    }
    /// Set by PhoneServices: asks the strap for what it recorded since the last download.
    var askStrap: (() -> Void)?
    @Published var storage: PhoneStorage?
    /// Free space on the phone (bytes), for the low-space warning.
    @Published var freeBytes: Int64?
    static let lowSpaceBytes: Int64 = 500_000_000
    /// Set while pairing: the code to compare with the Mac's screen.
    @Published var pairingCode: String?
    private var decision: CheckedContinuation<Bool, Never>?

    /// Set by PhoneServices: reads the scores again.
    var reloadScores: (() async -> Void)?
    /// Set by PhoneServices: trades profile, corrections and days with the Mac.
    var exchangeScoring: ((PhoneSyncClient, WhoopStore) async throws -> Void)?
    /// Set by PhoneServices: raw rows before this second serve no kept day.
    var keepFrom: () -> Int? = { nil }
    /// The Mac was still scoring when it answered: ask again a few times for its results of days this iPhone can't compute.
    private var askAgain: Task<Void, Never>?, asked = 0

    let trust = KeychainTrustStore()
    /// What each sync did or why it stopped; the Mac gets it with the next sync that works.
    let log = SyncLog(url: URL.applicationSupportDirectory.appendingPathComponent("sync-log.json"))
    /// Set by PhoneServices: shares the alarms with the Mac and takes over the ones it had.
    var shareAlarms: ((PhoneSyncClient, WhoopStore, TrustedPeer) async throws -> Void)?
    /// Why the alarms on the Mac are out of date; nil when they match.
    @Published var alarmShareError: String?
    /// The paired Mac isn't in companion mode, so it still runs its own alarms.
    @Published var macRunsAlarms = false
    private var store: WhoopStore?
    private var client: PhoneSyncClient?, clientPlace = ""

    init() {
        // Where the wearer is: `shared` dates the days scored here, `companion` is what the Mac gets. A phone that only
        // reported its zones before now starts scoring with those trips known.
        if ZoneTimeline.shared.snapshot.isEmpty {
            for e in ZoneTimeline.companion.snapshot { if let z = TimeZone(identifier: e.id) { ZoneTimeline.shared.record(z, at: e.since) } }
        }
        ZoneTimeline.shared.startTracking()
        ZoneTimeline.companion.startTracking()
        readPeers()
        lastSync = UserDefaults.standard.object(forKey: Self.lastSyncKey) as? Date
    }

    private func readPeers() { macs = PhoneOffline.on ? [] : (try? trust.peers()) ?? [] }

    private var loadScheduled = false
    /// A download saves many chunks a second: refresh the status at most every two seconds. Scores reload when they change.
    func loadSoon() {
        guard !loadScheduled else { return }
        loadScheduled = true
        Task { try? await Task.sleep(nanoseconds: 2_000_000_000); loadScheduled = false; await loadStatus() }
    }

    func load() async {
        await reloadScores?()
        await loadStatus()
    }

    /// What waits for the Mac and the space it takes.
    private func loadStatus() async {
        do {
            let s = try await openStore()
            pending = try await s.outboxPending()
            storage = try await s.phoneStorage()
            freeBytes = await Task.detached(priority: .utility) {
                (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(
                    forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
            }.value
        } catch { syncError = "Could not open local storage: \(error.localizedDescription)" }
    }

    func pair() async {
        guard let c = makeClient(pairing: true) else { return }
        busy = true; defer { busy = false }
        syncError = nil
        do {
            let mac = try await c.pair(phoneName: UIDevice.current.name) { code in await self.ask(code) }
            readPeers()
            macHostName = ""; macAddresses = ""   // belong to the Mac paired before
            message = "Paired with \(mac.name)."
            syncError = nil
            Task { await syncNow(why: "paired") }   // runs once this returns: the Mac gets everything at once
        } catch {
            message = "Pairing didn't finish. Turn on “Pair iPhone” on the Mac and try again. (\(ChannelError.describe(error)))"
        }
        pairingCode = nil
    }

    /// The user asked: get the strap's newest data too. It follows by itself as it arrives (`autoSync`).
    func refresh() async {
        askStrap?()
        await syncNow()
    }

    func autoSync(_ cause: AutoSync.Cause) {
        guard !macs.isEmpty,
              AutoSync.shouldRun(cause, now: Date(), lastTry: lastTry, failed: unfinished, busy: busy) else { return }
        lastTry = Date()
        // Part of a strap download: only send it. The rest of the pass follows at the end.
        Task { await syncNow(uploadOnly: cause == .dataSaved, why: "\(cause)") }
    }

    func syncNow(uploadOnly: Bool = false, retrying: Bool = false, why: String = "user") async {
        guard !PhoneOffline.noSync else { return }
        // One pass at a time. Data saved meanwhile (a download that just finished) goes in the next one.
        guard !busy else { syncAgain = true; return }
        retry?.cancel(); retry = nil
        askAgain?.cancel(); askAgain = nil
        if !retrying { attempt = 0; asked = 0 }
        self.retrying = retrying
        if !strapDownloading, !downloadRun { startProgress() }
        busy = true
        // In the background iOS may suspend the app seconds after the strap woke it: ask for time to finish. When that runs
        // out, stop cleanly; a connection cut off by suspension would leave this pass hanging until its time limit.
        var task = UIBackgroundTaskIdentifier.invalid
        func end() {
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask(withName: "Sync with Mac") { [weak self] in
            self?.stoppedByiOS = true
            self?.note("iOS ended the background time")
            self?.client?.cancel()
            end()
        }
        defer { end() }
        stoppedByiOS = false
        // The journal leaves out the many short passes of a strap download and the retries.
        note("sync started: \(why), \(UIApplication.shared.applicationState == .background ? "background" : "on screen")\(strapDownloading ? ", strap downloading" : "")",
             journal: !uploadOnly && !retrying)
        var only = uploadOnly
        repeat { syncAgain = false; await syncPass(uploadOnly: only); only = false } while syncAgain && !unfinished
        // One connection serves a whole strap download.
        if !strapDownloading || unfinished { client?.cancel(); client = nil }
        if !strapDownloading { downloadRun = false }
        busy = false; self.retrying = false
        lastTry = Date()
        if unfinished { retryLater() }
    }

    /// While NOOP is on screen, an unfinished sync tries again by itself, soon at first. In the background the strap's
    /// reports do it (`AutoSync.Cause.strapWoke`).
    private func retryLater() {
        guard canRetry, UIApplication.shared.applicationState != .background else { return }
        let delay = AutoSync.retryDelay(attempt: attempt)
        attempt += 1
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
            guard !Task.isCancelled, let self, self.unfinished, !self.macs.isEmpty,
                  UIApplication.shared.applicationState != .background else { return }
            self.retry = nil   // syncNow must not cancel the task it runs in
            await self.syncNow(retrying: true, why: "retry \(self.attempt)")
        }
    }

    private func startProgress() { progress = SyncProgress(); run += 1 }

    /// The strap's history download, 0…1.
    func strapProgress(_ fraction: Double) {
        strapFraction = fraction
        if strapDownloading { progress.received(fraction, from: .strap) }
    }

    /// The sync log goes to the Mac, the journal stays here for Diagnostics.
    private func note(_ text: String, _ level: DiagEvent.Level = .info, journal: Bool = true) {
        log.add(text)
        if journal { PhoneDiagnostics.shared.log(.sync, level, text) }
    }

    /// One pass: inventory and uploads (`PhoneOutbox.sync`), summaries, alarms, scoring exchange, then old raw data goes.
    private func syncPass(uploadOnly: Bool) async {
        guard let c = currentClient() else { syncError = message; unfinished = true; canRetry = false; return }
        let saved = host, run = run
        unfinished = true; canRetry = true
        do {
            let s = try await openStore()
            try await UndecodedForwarder.forward(into: s)
            let outbox = PhoneOutbox(store: s)
            let r = try await outbox.sync(over: c) { f in
                Task { @MainActor [weak self] in
                    guard let self, self.run == run else { return }
                    self.retrying = false
                    self.progress.sent(f, strap: self.strapDownloading ? self.strapFraction : nil)
                }
            }
            // An archive older than the phone's receipts stops the pass even when nothing waits.
            let complete = r.stoppedAt == nil && r.stopReason == nil
            note("sent \(r.confirmed.count) batches" + (complete ? "" : ", stopped: \(r.stopReason ?? "no reply")"),
                 journal: complete ? !r.confirmed.isEmpty && !uploadOnly : c.isConnected)
            if c.isConnected {
                macAway = false; awayReason = nil
                if r.inventory != nil || (!r.inventoryAnswered && !uploadOnly) {
                    PhoneDiagnostics.shared.noteInventory(answered: r.inventoryAnswered, macNewestHR: r.macNewestHR, outcome: r.inventory)
                }
            }
            if !complete, c.isConnected {
                syncError = "Couldn't send everything; it stays on this iPhone (\(r.stopReason ?? "no reply"))"
            }
            if !complete, !c.isConnected {
                // The Mac is out of reach: asking it for more would only repeat the whole search.
                unreachable(r.stopReason ?? "no reply")
                await loadStatus()
                return
            }
            if uploadOnly, complete {
                syncError = nil; unfinished = false
                await loadStatus()
                return
            }
            // The rest is worth doing even when an upload was refused, unless the Mac can't be reached at all.
            ZoneTimeline.shared.refreshFromSystem(); ZoneTimeline.companion.refreshFromSystem()
            let zones = ZoneTimeline.companion.snapshot.suffix(200).map { ZoneSighting(since: $0.since, id: $0.id) }
            let changed = try await fetchScores(c, s, zones: zones, run: run)
            note("Mac results: \(changed) days changed" + (c.scoresPending ? ", still scoring" : ""), journal: changed > 0)
            // After the data and scores: a Mac from before alarm sharing closes the session on it.
            if let mac = macs.first {
                do { try await shareAlarms?(c, s, mac); alarmShareError = nil }
                catch { note("alarms not shared: \(ChannelError.describe(error))", .warning); alarmShareError = "Your Mac doesn't have your latest alarms. If this stays, update NOOP on the Mac. They still ring from here." }
            }
            // Last of all, for the same reason. A Mac too old for it still has the data and the alarms.
            do { try await exchangeScoring?(c, s) }
            catch { note("profile, corrections and days not exchanged with the Mac: \(ChannelError.describe(error))", .warning) }
            if complete {
                syncError = nil; unfinished = false
                lastSync = Date()
                message = r.requeued > 0
                    ? "Some data was missing on your Mac; \(r.requeued) batch\(r.requeued == 1 ? " was" : "es were") sent again."
                    : "Up to date. Your Mac has everything."
                note("sync finished", journal: !retrying)
                // Rows the Mac confirmed and no kept day needs any more. Not a sync failure if it can't.
                if let keep = keepFrom() {
                    do {
                        let rows = try await outbox.cleanUp(keepFrom: keep)
                        if rows > 0 { PhoneDiagnostics.shared.log(.storage, .info, "deleted \(rows) old records the Mac has") }
                    } catch {
                        message = "Sent, but old data couldn't be deleted yet (\(error.localizedDescription))"
                        PhoneDiagnostics.shared.log(.storage, .error, "old data not deleted: \(error.localizedDescription)")
                    }
                }
                if c.scoresPending, !strapDownloading, !syncAgain { askForResultsLater() }
            } else {
                message = syncError
            }
        } catch let error as ChannelError {
            // "Not paired" can come from another Mac on this network while the paired one is asleep: keep trying.
            if case .remote(let why) = error { fail("Your Mac refused the sync: \(why)") } else { unreachable(ChannelError.describe(error)) }
        } catch let error as NWError {
            unreachable(error.localizedDescription)
        } catch {
            fail("Sync stopped: \(error.localizedDescription)")
        }
        // Keep what worked, unless the user typed another address meanwhile.
        if let name = c.macHostName { macHostName = name }
        if let a = c.macAddresses { macAddresses = a.joined(separator: ",") }
        if let reached = c.reachedHost, host == saved { host = reached }
        await load()
    }

    private func fetchScores(_ c: PhoneSyncClient, _ s: WhoopStore, zones: [ZoneSighting], run: Int) async throws -> Int {
        let changed = try await c.refreshScores(into: s, zones: zones) { f in
            Task { @MainActor [weak self] in
                // Full only once the Mac has no more scores to send (below).
                guard let self, self.run == run, !self.strapDownloading else { return }
                self.progress.received(min(0.95, f * 0.95), from: .mac)
            }
        }
        if !strapDownloading, !c.scoresPending { progress.received(1, from: .mac) }
        if changed > 0 { await reloadScores?() }
        return changed
    }

    /// This iPhone shows its own scores already; the Mac's only matter for days whose raw data isn't here.
    private func askForResultsLater() {
        guard asked < 3 else { return }
        asked += 1
        askAgain = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled, let self, !self.busy, !self.macs.isEmpty else { return }
            self.askAgain = nil   // syncNow must not cancel the task it runs in
            await self.syncNow(retrying: true, why: "the Mac's results")
        }
    }

    /// The open connection's client, or a new one when there is none or the user typed another address.
    private func currentClient() -> PhoneSyncClient? {
        if let client, clientPlace == "\(host):\(port)" { return client }
        client?.cancel()
        client = makeClient()
        clientPlace = "\(host):\(port)"
        return client
    }

    /// Pairing messages must not hide behind an older sync error.
    var notice: String? { syncError ?? message }

    /// iOS ending the app's background time is not a failure to report; the next chance continues.
    private func fail(_ text: String) {
        note("failed: \(text)", .error)
        guard !stoppedByiOS else { return }
        macAway = false; awayReason = nil
        syncError = text; message = text
    }

    /// No Mac answered. Nothing is wrong with that: the phone scores by itself and keeps what waits. Only a missing
    /// permission needs the user.
    private func unreachable(_ reason: String) {
        if reason == ChannelError.describe(ChannelError.localNetworkDenied) {
            canRetry = false
            fail("NOOP can't look for your Mac: \(reason).")
            return
        }
        note("no Mac in reach: \(reason)", journal: (!macAway || reason != awayReason) && !stoppedByiOS)
        guard !stoppedByiOS else { return }
        macAway = true; awayReason = reason
        syncError = nil
        // It may be someone else's Mac while the paired one is away, so this stays a hint.
        message = reason == ChannelError.describe(ChannelError.unknownPeer)
            ? "The Mac that answered doesn't know this iPhone. If it is yours, forget it here and pair again. Your data stays on this iPhone."
            : "Your Mac isn't in reach. It may be asleep, or NOOP isn't open there with “Receive from iPhone” on. New data stays on this iPhone until then."
    }

    func forget(_ mac: TrustedPeer) {
        guard !PhoneOffline.on else { return }
        try? trust.revoke(publicKey: mac.publicKey)
        retry?.cancel(); askAgain?.cancel(); client?.cancel(); client = nil
        macAway = false; awayReason = nil
        readPeers()
        macHostName = ""; macAddresses = ""
    }

    func answer(_ match: Bool) { pairingCode = nil; decision?.resume(returning: match); decision = nil }

    private func ask(_ code: String) async -> Bool {
        pairingCode = code
        return await withCheckedContinuation { decision = $0 }
    }

    /// Looks for the Mac on the network, then tries the places it was before. Pairing uses the address the user typed, if any.
    private func makeClient(pairing: Bool = false) -> PhoneSyncClient? {
        guard !PhoneOffline.noSync else { message = "Demo or fixture launch: nothing is sent or paired."; return nil }
        // A fixture launch uses only the address typed in: the network may well offer the user's own Mac.
        let typedOnly = pairing || LaunchMode.fixtureStore != nil
        let hosts = MacHosts.candidates(saved: host, learned: typedOnly ? nil : macHostName, pairedNames: typedOnly ? [] : macs.map(\.name),
                                       addresses: typedOnly ? [] : macAddresses.split(separator: ",").map(String.init))
        guard pairing || !macs.isEmpty else { message = "Pair with your Mac first."; return nil }
        guard let p = UInt16(exactly: port) else { message = "The port must be between 1 and 65535."; return nil }
        do {
            let id = try trust.identity()
            let find = { try await MacDiscovery.find().map { mac in { try await NWByteStream.connect(to: mac) as ByteStream } } }
            let c = PhoneSyncClient(identity: id, trust: trust, hosts: hosts, discover: LaunchMode.fixtureStore == nil ? find : nil) {
                try await NWByteStream.connect(host: $0, port: p, timeout: hosts.count > 1 ? 5 : 10)
            }
            c.log = log
            return c
        } catch { message = "Keychain unavailable: \(error.localizedDescription)"; return nil }
    }

    /// Strap data and scores stay on this iPhone and the Mac: no iCloud or Finder backup. It also keeps a restored iPhone
    /// from resuming an old outbox, whose batch numbers the Mac has already seen with other contents.
    static func excludeFromBackup() {
        guard var dir = try? URL(fileURLWithPath: StorePaths.defaultDatabasePath()).deletingLastPathComponent() else { return }
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        try? dir.setResourceValues(v)
    }

    private var opening: Task<WhoopStore, Error>?

    /// The same file the strap collector writes (StorePaths); it is also the outbox. Sync, scoring and alarms ask for it at
    /// once at launch and must share one handle.
    func openStore() async throws -> WhoopStore {
        if let store { return store }
        let task = opening ?? Task {
            if PhoneOffline.on { return try await WhoopStore.inMemory() }
            Self.excludeFromBackup()
            return try await WhoopStore(path: try StorePaths.defaultDatabasePath())
        }
        opening = task
        do {
            let s = try await task.value
            store = s; opening = nil
            return s
        } catch { opening = nil; throw error }
    }
}
