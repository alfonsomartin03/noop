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
    @Published var storage: PhoneStorage?
    /// Free space on the phone (bytes), for the low-space warning.
    @Published var freeBytes: Int64?
    static let lowSpaceBytes: Int64 = 500_000_000
    /// Set while pairing: the code to compare with the Mac's screen.
    @Published var pairingCode: String?
    private var decision: CheckedContinuation<Bool, Never>?

    let trust = KeychainTrustStore()
    /// Set by PhoneServices: shares the alarms with the Mac and takes over the ones it had.
    var shareAlarms: ((PhoneSyncClient, WhoopStore, TrustedPeer) async throws -> Void)?
    /// Why the alarms on the Mac are out of date; nil when they match.
    @Published var alarmShareError: String?
    /// The paired Mac isn't in companion mode, so it still runs its own alarms.
    @Published var macRunsAlarms = false
    private var store: WhoopStore?
    private var client: PhoneSyncClient?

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
            macHostName = ""   // belongs to the Mac paired before
            message = "Paired with \(mac.name)."
            syncError = nil
        } catch {
            message = "Pairing didn't finish. Turn on “Pair iPhone” on the Mac and try again. (\(ChannelError.describe(error)))"
        }
        pairingCode = nil
    }

    func syncNow() async {
        // One pass at a time. Data saved meanwhile (a download that just finished) goes in the next one.
        guard !busy else { syncAgain = true; return }
        repeat { syncAgain = false; await syncPass() } while syncAgain && syncError == nil
    }

    private func syncPass() async {
        guard let c = makeClient() else { syncError = message; return }
        busy = true; defer { busy = false }
        let saved = host
        do {
            let s = try await openStore()
            try await UndecodedForwarder.forward(into: s)
            let outbox = PhoneOutbox(store: s)
            let r = try await outbox.sync(over: c)
            if r.stoppedAt != nil {
                syncError = "Couldn't send everything; it stays on this iPhone (\(r.stopReason ?? "no reply"))"
            }
            // Scores are worth fetching even when an upload was refused, unless the Mac can't be reached at all.
            ZoneTimeline.companion.refreshFromSystem()
            let zones = ZoneTimeline.companion.snapshot.suffix(200).map { ZoneSighting(since: $0.since, id: $0.id) }
            let changed = try await c.refreshScores(into: s, zones: zones)
            if r.stoppedAt == nil {
                syncError = nil
                lastSync = Date()
                message = r.requeued > 0
                    ? "Your Mac's archive was restored or replaced; \(r.requeued) batch\(r.requeued == 1 ? " was" : "es were") sent again."
                    : "Up to date. \(changed) day\(changed == 1 ? "" : "s") updated."
            } else {
                message = syncError
            }
            // After the data and scores: a Mac from before alarm sharing closes the session on it.
            if let mac = macs.first {
                do { try await shareAlarms?(c, s, mac); alarmShareError = nil }
                catch { alarmShareError = "Your Mac doesn't have your latest alarms. If this stays, update NOOP on the Mac. They still ring from here." }
            }
            // Free space held by data the Mac confirmed more than two days ago (#81). Not a sync failure if it can't.
            do { try await outbox.cleanUp() } catch { message = "Sent, but old data couldn't be deleted yet (\(error.localizedDescription))" }
        } catch let error as ChannelError {
            fail("Couldn't reach your Mac. Is NOOP open with “Receive from iPhone” on? (\(ChannelError.describe(error)))")
        } catch let error as NWError {
            fail("Couldn't reach your Mac. Is NOOP open with “Receive from iPhone” on? (\(error.localizedDescription))")
        } catch {
            fail("Sync stopped: \(error.localizedDescription)")
        }
        // Keep what worked, unless the user typed another address meanwhile.
        if let name = c.macHostName { macHostName = name }
        if let reached = c.reachedHost, host == saved { host = reached }
        c.disconnect()
        await load()
    }

    /// Pairing messages must not hide behind an older sync error.
    var notice: String? { syncError ?? message }

    private func fail(_ text: String) { syncError = text; message = text }

    func forget(_ mac: TrustedPeer) {
        try? trust.revoke(publicKey: mac.publicKey)
        macs = (try? trust.peers()) ?? []
        macHostName = ""
    }

    func answer(_ match: Bool) { pairingCode = nil; decision?.resume(returning: match); decision = nil }

    private func ask(_ code: String) async -> Bool {
        pairingCode = code
        return await withCheckedContinuation { decision = $0 }
    }

    /// Pairing uses only the address the user typed; later syncs also try the paired Mac's name.
    private func makeClient(pairing: Bool = false) -> PhoneSyncClient? {
        let hosts = MacHosts.candidates(saved: host, learned: pairing ? nil : macHostName, pairedNames: pairing ? [] : macs.map(\.name))
        guard !hosts.isEmpty, let p = UInt16(exactly: port) else { message = "Enter your Mac's address first."; return nil }
        do {
            let id = try trust.identity()
            return PhoneSyncClient(identity: id, trust: trust, hosts: hosts) {
                try await NWByteStream.connect(host: $0, port: p, timeout: hosts.count > 1 ? 5 : 10)
            }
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
