import SwiftUI
import Network
import WhoopStore
import StrandAnalytics
import StrandSync
import StrandDesign

/// NOOP iPhone app (#76–#79): pairs with the user's Mac, sends whatever the outbox holds, and shows the scores the Mac
/// sends back (cached for offline). Once the user connects the strap here (#78) this iPhone alone talks to it: it collects,
/// runs the alarms and holds the strap's settings.
@main
struct PhoneApp: App {
    @UIApplicationDelegateAdaptor(PhoneServices.self) private var services
    var body: some Scene {
        WindowGroup {
            PhoneRootView()
                .environmentObject(services.sync).environmentObject(services.sync.board)
                .environmentObject(services.collector).environmentObject(services.alarms)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                    ZoneTimeline.companion.refreshFromSystem()
                    Task { await services.sync.load() }
                    services.opened()
                }
        }
    }
}

/// The scores on screen, apart from `PhoneSyncModel`: its sync status changes every few seconds during a download, and
/// pages that only show scores must not redraw for it.
@MainActor
final class PhoneScoreboard: ObservableObject {
    @Published private(set) var index = ScoreIndex()
    /// False until the first read, so the app never flashes "No scores yet" at launch.
    @Published private(set) var loaded = false

    func show(_ new: ScoreIndex) {
        if new != index { index = new }
        if !loaded { loaded = true }
    }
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
    /// Last pass in which everything was sent and scores were fetched; kept across launches.
    @Published var lastSync: Date? { didSet { UserDefaults.standard.set(lastSync, forKey: Self.lastSyncKey) } }
    /// Why the latest pass did not finish; nil after a good one.
    @Published var syncError: String?
    static let lastSyncKey = "noop.sync.lastSyncAt"
    private var syncAgain = false
    /// The latest sync left something to do (data unsent or scores missing).
    private var unfinished = false
    private var canRetry = true, attempt = 0, stoppedByiOS = false
    private var retry: Task<Void, Never>?
    /// Trying again after a failure, with no sign of the Mac yet.
    @Published private(set) var retrying = false
    /// Everything is sent and the Mac is scoring it.
    @Published private(set) var waitingForScores = false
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
        ZoneTimeline.companion.startTracking()   // where the wearer is, for the Mac to date their days
        macs = (try? trust.peers()) ?? []
        lastSync = UserDefaults.standard.object(forKey: Self.lastSyncKey) as? Date
    }

    private var loadScheduled = false
    /// A download saves many chunks a second: refresh the status at most every two seconds. Scores only change in a sync.
    func loadSoon() {
        guard !loadScheduled else { return }
        loadScheduled = true
        Task { try? await Task.sleep(nanoseconds: 2_000_000_000); loadScheduled = false; await loadStatus() }
    }

    func load() async {
        do {
            let s = try await openStore()
            let cached = try await s.cachedSummaries()
            board.show(await Task.detached(priority: .userInitiated) { ScoreIndex(cached) }.value)
        } catch { syncError = "Could not open local storage: \(error.localizedDescription)"; board.show(board.index) }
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
            macs = (try? trust.peers()) ?? []
            macHostName = ""; macAddresses = ""   // belong to the Mac paired before
            message = "Paired with \(mac.name)."
            syncError = nil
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
        // Part of a strap download: only send it. Its scores follow at the end.
        Task { await syncNow(uploadOnly: cause == .dataSaved, why: "\(cause)") }
    }

    func syncNow(uploadOnly: Bool = false, retrying: Bool = false, why: String = "user") async {
        // One pass at a time. Data saved meanwhile (a download that just finished) goes in the next one.
        guard !busy else { syncAgain = true; return }
        retry?.cancel(); retry = nil
        if !retrying { attempt = 0 }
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
            self?.log.add("iOS ended the background time")
            self?.client?.cancel()
            end()
        }
        defer { end() }
        stoppedByiOS = false
        log.add("sync started: \(why), \(UIApplication.shared.applicationState == .background ? "background" : "on screen")\(strapDownloading ? ", strap downloading" : "")")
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

    /// The Mac needs some seconds to score what it just got. Longer than this and a later sync fetches the rest.
    private static let scoreWait: TimeInterval = 180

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
            log.add("sent \(r.confirmed.count) batches" + (r.stoppedAt == nil ? "" : ", stopped: \(r.stopReason ?? "no reply")"))
            if r.stoppedAt != nil {
                syncError = "Couldn't send everything; it stays on this iPhone (\(r.stopReason ?? "no reply"))"
            }
            if r.stoppedAt != nil, !c.isConnected {
                // The Mac is out of reach: asking it for scores would only repeat the whole search.
                fail("Couldn't reach your Mac. It may be asleep, or NOOP isn't open with “Receive from iPhone” on. (\(r.stopReason ?? "no reply"))")
                await loadStatus()
                return
            }
            if uploadOnly, r.stoppedAt == nil {
                syncError = nil; unfinished = false
                await loadStatus()
                return
            }
            // Scores are worth fetching even when an upload was refused, unless the Mac can't be reached at all.
            ZoneTimeline.companion.refreshFromSystem()
            let zones = ZoneTimeline.companion.snapshot.suffix(200).map { ZoneSighting(since: $0.since, id: $0.id) }
            var changed = try await fetchScores(c, s, zones: zones, run: run)
            // After the data and scores: a Mac from before alarm sharing closes the session on it.
            if let mac = macs.first {
                do { try await shareAlarms?(c, s, mac); alarmShareError = nil }
                catch { log.add("alarms not shared: \(error)"); alarmShareError = "Your Mac doesn't have your latest alarms. If this stays, update NOOP on the Mac. They still ring from here." }
            }
            // The first answer often comes before the Mac has scored what was just sent: stay until it has. New data goes first.
            let giveUp = Date().addingTimeInterval(Self.scoreWait)
            while c.scoresPending, r.stoppedAt == nil, !syncAgain, !strapDownloading, Date() < giveUp {
                waitingForScores = true
                try await Task.sleep(nanoseconds: 2_000_000_000)
                changed += try await fetchScores(c, s, zones: [], run: run)
            }
            waitingForScores = false
            log.add("scores: \(changed) days changed" + (c.scoresPending ? ", more to come" : ""))
            if r.stoppedAt == nil {
                syncError = nil
                unfinished = c.scoresPending && !strapDownloading && !syncAgain
                lastSync = Date()
                message = unfinished ? "Everything is sent. Your Mac is still working out the scores."
                    : r.requeued > 0
                    ? "Your Mac's archive was restored or replaced; \(r.requeued) batch\(r.requeued == 1 ? " was" : "es were") sent again."
                    : "Up to date. \(changed) day\(changed == 1 ? "" : "s") updated."
            } else {
                message = syncError
            }
            // Free space held by data the Mac confirmed more than two days ago (#81). Not a sync failure if it can't.
            do { try await outbox.cleanUp() } catch { message = "Sent, but old data couldn't be deleted yet (\(error.localizedDescription))" }
        } catch let error as ChannelError {
            // "Not paired" can come from another Mac on this network while the paired one is asleep: keep trying.
            canRetry = error != .localNetworkDenied
            fail("Couldn't reach your Mac. It may be asleep, or NOOP isn't open with “Receive from iPhone” on. (\(ChannelError.describe(error)))")
        } catch let error as NWError {
            fail("Couldn't reach your Mac. It may be asleep, or NOOP isn't open with “Receive from iPhone” on. (\(error.localizedDescription))")
        } catch {
            fail("Sync stopped: \(error.localizedDescription)")
        }
        waitingForScores = false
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
        if changed > 0 { await load() }   // show each new score as it arrives
        return changed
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
        log.add("failed: \(text)")
        guard !stoppedByiOS else { return }
        syncError = text; message = text
    }

    func forget(_ mac: TrustedPeer) {
        try? trust.revoke(publicKey: mac.publicKey)
        retry?.cancel(); client?.cancel(); client = nil
        macs = (try? trust.peers()) ?? []
        macHostName = ""; macAddresses = ""
    }

    func answer(_ match: Bool) { pairingCode = nil; decision?.resume(returning: match); decision = nil }

    private func ask(_ code: String) async -> Bool {
        pairingCode = code
        return await withCheckedContinuation { decision = $0 }
    }

    /// Looks for the Mac on the network, then tries the places it was before. Pairing uses the address the user typed, if any.
    private func makeClient(pairing: Bool = false) -> PhoneSyncClient? {
        let hosts = MacHosts.candidates(saved: host, learned: pairing ? nil : macHostName, pairedNames: pairing ? [] : macs.map(\.name),
                                       addresses: pairing ? [] : macAddresses.split(separator: ",").map(String.init))
        guard pairing || !macs.isEmpty else { message = "Pair with your Mac first."; return nil }
        guard let p = UInt16(exactly: port) else { message = "The port must be between 1 and 65535."; return nil }
        do {
            let id = try trust.identity()
            let find = { try await MacDiscovery.find().map { mac in { try await NWByteStream.connect(to: mac) as ByteStream } } }
            let c = PhoneSyncClient(identity: id, trust: trust, hosts: hosts, discover: find) {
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

    func openStore() async throws -> WhoopStore {
        if let store { return store }
        Self.excludeFromBackup()
        // The same file the strap collector writes (StorePaths); it is this phone's outbox.
        let s = try await WhoopStore(path: try StorePaths.defaultDatabasePath())
        store = s
        return s
    }
}
