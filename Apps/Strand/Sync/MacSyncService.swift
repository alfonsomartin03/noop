import Foundation
import Darwin
import SystemConfiguration
import WhoopStore
import StrandAnalytics
import StrandSync

/// The Mac end of iPhone sync (#79): an explicit "receive from iPhone" switch, a pairing sheet that shows the
/// 6-digit code, and the paired phones. Uploads land in the same store as Bluetooth data and trigger the same
/// re-scoring. Nothing listens unless the user turned the receiver on.
@MainActor
final class MacSyncService: ObservableObject {
    /// Running now. `wantsReceiving` is the user's choice, which a failed start never changes.
    @Published private(set) var receiving = false
    @Published private(set) var wantsReceiving: Bool
    @Published private(set) var status = "Off"
    @Published private(set) var port: UInt16?
    @Published private(set) var phones: [TrustedPeer] = []
    /// The pairing keys can't be read, so `phones` may be incomplete. Nothing was forgotten.
    @Published private(set) var trustProblem: String?
    @Published private(set) var lastUpload: Date?
    /// The newest heart rate this Mac holds.
    @Published private(set) var newestReading: Date?
    /// Set while a phone is pairing: the code to compare with the phone's screen.
    @Published var pairingCode: String?
    @Published private(set) var pairingOpenUntil: Date?
    /// Companion mode (#78): the iPhone collects; this Mac sends nothing to the strap.
    @Published private(set) var companionMode: Bool
    /// A paired phone uses the strap while this Mac would too: offer companion mode. Never switched on by itself, because
    /// the user may have turned it off on purpose.
    @Published private(set) var phoneHoldsStrap = false
    /// Set by AppModel: this Mac is connected to the strap.
    var strapConnected: () -> Bool = { false }
    /// Set by AppModel: switches the strap link off/on.
    var applyCompanionMode: ((Bool) -> Void)?
    /// Set by AppModel: shows the iPhone's alarms here and answers with this Mac's.
    var takeAlarms: ((AlarmShare) -> AlarmShareReply)?
    /// Set by AppModel: adopts the iPhone's profile when it is newer and answers with this Mac's.
    var takeProfile: ((ScoringProfile) -> ScoringProfile?)?
    /// Set by AppModel: the iPhone classified a workout.
    var onLabels: (() -> Void)?
    /// Set by AppModel: the iPhone's alarm history was saved.
    var onAlarmHistory: (() -> Void)?
    /// Set by AppModel: called when a phone is paired (to build the detail it will ask for).
    var onPhonePaired: (() -> Void)?

    static let receivingKey = "noop.sync.receiving"
    /// Set by a backup import; consumed at the next launch to bump the archive generation (#81).
    static let restoredKey = "noop.sync.archiveRestored"
    private let trust: TrustStore
    private let defaults: UserDefaults
    private let listenPort: UInt16
    private let serviceType: String?
    /// Fixture only (`-noop.fixture.syncPair YES`): receiver on, pairing open, codes accepted and printed.
    private var fixtureAutoPair = false
    private let storeProvider: () async -> WhoopStore?
    private let onDataReceived: () -> Void
    private var listener: MacSyncListener?
    private var endpoint: MacSyncEndpoint?
    private var starting = false
    /// Keeps this Mac awake while a phone is connected (it stays connected until it has its scores).
    private var awake: NSObjectProtocol?
    private var phonesConnected = 0
    /// Set by AppModel: a phone waits for the scores of what it sent.
    var onScoresWanted: (() -> Void)?
    private var decision: CheckedContinuation<Bool, Never>?

    init(store: @escaping () async -> WhoopStore?, defaults: UserDefaults = LaunchMode.syncSettings,
         trust: TrustStore = MacSyncService.standardTrust(), port: UInt16 = MacSyncService.standardPort(),
         serviceType: String? = LaunchMode.fixtureStore == nil ? MacDiscovery.serviceType : nil,
         onDataReceived: @escaping () -> Void) {
        storeProvider = store
        self.defaults = defaults; self.trust = trust; listenPort = port; self.serviceType = serviceType
        self.onDataReceived = onDataReceived
        companionMode = CompanionMode.stored(defaults)
        wantsReceiving = defaults.bool(forKey: Self.receivingKey)
        try? readPhones()
    }

    /// Fixture launches and test hosts keep their keys apart from the real app's.
    nonisolated static func standardTrust() -> TrustStore {
        KeychainTrustStore(service: LaunchMode.testHost ? "com.noopapp.noop.sync.testhost"
                           : LaunchMode.fixtureStore != nil ? "com.noopapp.noop.sync.fixture" : "com.noopapp.noop.sync")
    }

    /// Fixture launches can take another port (`-noop.fixture.syncPort 47801`) while the real app runs.
    nonisolated static func standardPort() -> UInt16 {
        let other = LaunchMode.fixtureStore == nil ? 0 : UserDefaults.standard.integer(forKey: "noop.fixture.syncPort")
        return UInt16(exactly: other).flatMap { $0 == 0 ? nil : $0 } ?? MacSyncListener.defaultPort
    }

    /// A failed read keeps the list as it was.
    private func readPhones() throws {
        do { phones = try trust.peers(); trustProblem = nil } catch { trustProblem = error.localizedDescription; throw error }
    }

    /// Restores the user's last choice (never in fixture or test launches).
    func restore() {
        if LaunchMode.fixtureStore != nil {
            #if DEBUG || NOOP_DIAGNOSTICS
            guard LaunchMode.fixtureSyncPair else { return }
            fixtureAutoPair = true
            Task { await setReceiving(true); openPairing(); FileHandle.standardError.write(Data("[sync] receiving on \(port ?? 0), pairing open\n".utf8)) }
            #endif
            return
        }
        guard wantsReceiving else { return }
        Task { await setReceiving(true) }
    }

    func setReceiving(_ on: Bool) async {
        defaults.set(on, forKey: Self.receivingKey)
        wantsReceiving = on
        if !on {
            phonesConnected = 0; defer { keepAwakeIfNeeded() }
            listener?.stop(); listener = nil; endpoint = nil
            receiving = false; port = nil; status = "Off"; pairingOpenUntil = nil
            answerPairing(false)
            return
        }
        guard listener == nil, !starting else { return }
        starting = true; defer { starting = false }
        status = "Starting…"
        do {
            guard let store = await storeProvider() else { status = "Store unavailable. Trying again."; startAgain(after: 30); return }
            // A restored archive must not answer under its old identity, not even once: new generation first (#81).
            if defaults.bool(forKey: Self.restoredKey) {
                try await store.bumpSyncArchiveGeneration()
                defaults.set(false, forKey: Self.restoredKey)
            }
            // Fixture uploads never reach the real undecoded archive.
            let archive = try LaunchMode.fixtureStore.map {
                RawHistoryArchive(directory: URL(fileURLWithPath: $0).deletingLastPathComponent().appendingPathComponent("undecoded-history"))
            } ?? RawHistoryArchive.standard()
            // Without its pairing keys this Mac could only turn paired phones away.
            try readPhones()
            var ingestor = MacArchiveIngestor(store: store) { lines, _ in try archive.appendLines(lines) }
            ingestor.onArchived = { [weak self] batch in
                guard let newest = batch.streams.hr.map(\.ts).max() else { return }
                Task { @MainActor in self?.noteUpload(newest: newest) }
            }
            let ep = MacSyncEndpoint(identity: try trust.identity(), trust: trust, ingestor: ingestor,
                                     macName: Host.current().localizedName ?? "Mac") { [weak self] code in
                await self?.askUser(code) ?? false
            }
            ep.hostName = Self.localHostName
            ep.addresses = { Self.localAddresses().filter(MacHosts.isPrivateIPv4) }
            ep.onUpload = { [weak self] _ in
                Task { @MainActor in self?.lastUpload = Date(); self?.onDataReceived(); await self?.readNewest(store) }
            }
            await readNewest(store)
            ep.onProfile = { [weak self] theirs in
                guard let mine = await self?.takeProfile?(theirs) else { throw ChannelError.closed }
                return mine
            }
            ep.onLabels = { [weak self] in Task { @MainActor in self?.onLabels?() } }
            // The iPhone travels with the wearer: its zone changes date their days even when this Mac stays home.
            // `ZoneTimeline` announces a change, and AppModel re-scores. Fixture launches must not touch the real log.
            if LaunchMode.fixtureStore == nil {
                ep.onZones = { zones, key in
                    ZoneTimeline.shared.merge(zones.map { ($0.since, $0.id) }, origin: Self.zoneOrigin(key))
                }
            }
            // Fixture launches must not touch the real alarms.
            if LaunchMode.fixtureStore == nil {
                ep.onAlarms = { [weak self] share in
                    // History first: the phone sends it again unless this Mac says it has it.
                    if !share.history.isEmpty { _ = try await store.appendAlarmEvents(share.history) }
                    guard let reply = await self?.alarmReply(share) else { throw ChannelError.closed }
                    return reply
                }
            }
            // Next to the store, so a fixture launch writes beside its own copy.
            if let dir = try? LaunchMode.fixtureStore ?? StorePaths.defaultDatabasePath() {
                let file = SyncLogFile(url: URL(fileURLWithPath: dir).deletingLastPathComponent().appendingPathComponent("iphone-sync.log"))
                ep.onLog = { try file.append($0) }
            }
            ep.onScoresWanted = { [weak self] in Task { @MainActor in self?.onScoresWanted?() } }
            ep.onSessions = { [weak self, weak ep] in
                Task { @MainActor in
                    guard let self, let ep, self.endpoint === ep else { return }
                    self.phonesConnected = ep.sessionCount; self.keepAwakeIfNeeded()
                }
            }
            ep.onPaired = { [weak self] _ in
                Task { @MainActor in
                    try? self?.readPhones(); self?.pairingOpenUntil = nil
                    self?.onPhonePaired?()
                }
            }
            let l = MacSyncListener(endpoint: ep, port: listenPort, serviceType: serviceType)
            l.onFailed = { [weak self, weak l] error in
                Task { @MainActor in
                    guard let self, let l, self.listener === l else { return }
                    l.stop()
                    self.listener = nil; self.endpoint = nil; self.receiving = false; self.port = nil
                    self.phonesConnected = 0; self.keepAwakeIfNeeded()
                    self.status = "Restarting: \(error.localizedDescription)"
                    self.startAgain(after: 2)
                }
            }
            self.port = try await l.start()
            guard wantsReceiving else { l.stop(); self.port = nil; return }   // switched off meanwhile
            listener = l; endpoint = ep
            receiving = true; status = "Receiving"
        } catch {
            // Keep the user's choice: a busy port (another copy of NOOP) must not switch receiving off for good.
            status = "Could not start: \(error.localizedDescription)"
            // Reading the Keychain again would raise macOS's question again: leave that to the user ("Try again"). A locked
            // Keychain asked nothing, so that one is tried again.
            if let e = error as? KeychainTrustStore.KeychainError, e.status != errSecInteractionNotAllowed {
                trustProblem = e.localizedDescription
            } else { startAgain(after: 30) }
        }
    }

    private func readNewest(_ store: WhoopStore) async {
        if let ts = try? await store.latestHRSampleTs(deviceId: "my-whoop") { newestReading = Date(timeIntervalSince1970: TimeInterval(ts)) }
    }

    private func startAgain(after seconds: Double) {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            guard let self, self.wantsReceiving, self.listener == nil else { return }
            await self.setReceiving(true)
        }
    }

    // MARK: scoring what a phone sent

    var scoresPending: Bool { endpoint?.scoresPending ?? false }
    var uploadCount: Int { endpoint?.uploadCount ?? 0 }
    func markScored(through count: Int) { endpoint?.markScored(through: count) }

    /// Without this the Mac can fall asleep in the middle of a sync that nobody at the keyboard sees.
    private func keepAwakeIfNeeded() {
        let need = phonesConnected > 0
        if need, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                          reason: "Syncing with your iPhone")
        } else if !need, let a = awake {
            ProcessInfo.processInfo.endActivity(a); awake = nil
        }
    }

    /// Lets one new iPhone pair in the next two minutes.
    func openPairing() {
        guard let endpoint else { return }
        let w = endpoint.openPairingWindow(lifetime: fixtureAutoPair ? 3600 : 120)
        pairingOpenUntil = w.expiresAt
    }

    func answerPairing(_ match: Bool) {
        pairingCode = nil
        decision?.resume(returning: match); decision = nil
    }

    func setCompanionMode(_ on: Bool) {
        CompanionMode.set(on, defaults)
        applyCompanionMode?(on)
        companionMode = CompanionMode.stored(defaults)
        phoneHoldsStrap = false
    }

    /// The phone says whether it collects. An older one doesn't: it runs the alarms it took over only while it does.
    func note(_ share: AlarmShare) {
        if share.collecting == false { phoneHoldsStrap = false }
        else if share.collecting ?? share.adopted, !companionMode, !strapConnected() { phoneHoldsStrap = true }
    }

    /// The phone sent readings of its own from the last half hour, and this Mac isn't on the strap.
    func noteUpload(newest: Int, now: Date = Date()) {
        guard !companionMode, !strapConnected(), now.timeIntervalSince1970 - Double(newest) < 1800 else { return }
        phoneHoldsStrap = true
    }

    /// This Mac reached the strap itself, so the phone doesn't hold it.
    func strapReached() { if phoneHoldsStrap { phoneHoldsStrap = false } }

    /// After the user allowed Keychain access.
    func retry() async {
        guard (try? readPhones()) != nil, wantsReceiving else { return }
        await setReceiving(true)
    }

    private func alarmReply(_ share: AlarmShare) -> AlarmShareReply? {
        if !share.history.isEmpty { onAlarmHistory?() }
        note(share)
        return takeAlarms?(share)
    }

    func forget(_ peer: TrustedPeer) {
        do { try trust.revoke(publicKey: peer.publicKey) } catch { trustProblem = error.localizedDescription; return }
        ZoneTimeline.shared.stopFollowing(origin: Self.zoneOrigin(peer.publicKey))
        try? readPhones()
    }

    nonisolated private static func zoneOrigin(_ key: Data) -> String { "phone:" + DeviceIdentity.fingerprint(key) }

    private func askUser(_ code: String) async -> Bool {
        #if DEBUG || NOOP_DIAGNOSTICS
        if fixtureAutoPair {
            FileHandle.standardError.write(Data("[sync] pairing code \(code), accepted (fixture)\n".utf8))
            return true
        }
        #endif
        answerPairing(false)                       // a previous unanswered request is declined
        pairingCode = code
        return await withCheckedContinuation { decision = $0 }
    }

    /// This Mac's name on the local network (System Settings ▸ General ▸ Sharing). Unlike `gethostname`, a network can't change it.
    nonisolated static func localHostName() -> String? {
        SCDynamicStoreCopyLocalHostName(nil).map { "\($0 as String).local" }
    }

    /// This Mac's IPv4 addresses on the local network, for the user to type on the phone.
    nonisolated static func localAddresses() -> [String] {
        var out: [String] = []
        var ifa: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifa) == 0, let first = ifa else { return [] }
        defer { freeifaddrs(ifa) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = p.pointee
            guard let a = i.ifa_addr, a.pointee.sa_family == UInt8(AF_INET),
                  (i.ifa_flags & UInt32(IFF_UP)) != 0, (i.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                out.append(String(cString: host))
            }
        }
        return out
    }
}
