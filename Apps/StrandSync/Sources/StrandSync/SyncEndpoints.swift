import Foundation
import Network
import StrandAnalytics
import WhoopStore

/// "Send me the daily summaries that changed after revision `since`", with the archive the phone's cache came from.
/// Replies are pages of at most `pageSize`. Revisions only mean something within one archive: when the phone's
/// archive is missing or different (restored, replaced, a fresh copy), the Mac answers from 0 with `reset`.
/// `zones` is the phone's own time-zone log (it travels with the wearer; the Mac may not). Optional both ways: an older
/// Mac ignores it and an older phone leaves it out.
struct SummaryRequest: Codable { let since: Int64; let archiveId: String?; let generation: Int?; var zones: [ZoneSighting]? = nil
    /// The phone's sync log since the Mac last confirmed it. Optional like `zones`.
    var log: [SyncLogEntry]? = nil }
/// `hostName` and `addresses` say where the Mac is now, for the next time it can't be discovered. Optional: an older Mac
/// leaves them out.
struct SummaryPage: Codable {
    let archiveId: String; let generation: Int; let reset: Bool; let summaries: [DailySummary]
    var hostName: String? = nil
    var addresses: [String]? = nil
    /// The Mac has data it has not scored yet: ask again soon. An older Mac leaves it out.
    var scoring: Bool? = nil
    /// The phone's log is saved up to this entry.
    var logThrough: Int? = nil
}

/// The phone's clock moved to zone `id` (IANA name) at `since` (Unix seconds).
public struct ZoneSighting: Codable, Equatable, Sendable {
    public let since: Int
    public let id: String
    public init(since: Int, id: String) { self.since = since; self.id = id }
}

// SyncEndpoints.swift — the two ends of a phone ↔ Mac session (#79), over any `ByteStream`.

/// Mac side: serves one connection at a time per call. Pinned phones may upload; an unknown phone gets in only while a
/// pairing window is open, and is pinned only after both users confirm matching codes.
public final class MacSyncEndpoint {
    let identity: DeviceIdentity
    let trust: TrustStore
    let ingestor: MacArchiveIngestor
    let macName: String
    /// NOOP's derived identity whose daily scores are sent back (`<strap>-noop`).
    let summaryDeviceId: String
    /// Shows the code on the Mac and returns the user's answer.
    let confirmPairing: (String) async -> Bool
    private var window: PairingWindow?
    /// Called after each newly archived batch (not replays), e.g. to re-score and redraw.
    public var onUpload: ((SyncReceipt) -> Void)?
    /// Called when a phone is pinned.
    public var onPaired: ((TrustedPeer) -> Void)?
    /// Called with a phone's time-zone log and its public key, before its scores are sent.
    public var onZones: (([ZoneSighting], Data) -> Void)?
    /// Takes the phone's alarms and answers with the Mac's side. Throws when they couldn't be saved.
    public var onAlarms: ((AlarmShare) async throws -> AlarmShareReply)?
    /// Takes the phone's profile (keeping it when it is newer) and answers with this Mac's, as it is then.
    public var onProfile: ((ScoringProfile) async throws -> ScoringProfile)?
    /// A phone's workout labels changed the ones here.
    public var onLabels: (() -> Void)?
    /// This Mac's `.local` name, sent with the scores so the phone still finds it at a new address.
    public var hostName: (() -> String?)?
    /// This Mac's current addresses, sent with its name.
    public var addresses: (() -> [String])?
    /// Saves a phone's sync log. When it throws, the phone keeps the entries and sends them again.
    public var onLog: (([SyncLogEntry]) throws -> Void)?
    /// A phone asked for scores while uploads still wait to be scored. The app scores them, then calls `markScored`.
    /// When nil, scores are always reported as ready.
    public var onScoresWanted: (() -> Void)?
    /// Called after `sessionCount` changed. Calls can overlap, so read the count then.
    public var onSessions: (() -> Void)?
    private var uploads = 0, scored = 0, sessions = 0
    private let lock = NSLock()

    /// Batches archived so far. Read it before scoring and pass it to `markScored` afterwards.
    public var uploadCount: Int { lock.lock(); defer { lock.unlock() }; return uploads }
    public func markScored(through count: Int) { lock.lock(); scored = max(scored, count); lock.unlock() }
    public var scoresPending: Bool { lock.lock(); defer { lock.unlock() }; return scored < uploads }

    private func noteUpload() { lock.lock(); uploads += 1; lock.unlock() }
    private func countSession(_ change: Int) {
        lock.lock(); sessions += change; lock.unlock()
        onSessions?()
    }
    /// Paired phones connected now.
    public var sessionCount: Int { lock.lock(); defer { lock.unlock() }; return sessions }

    public static let pageSize = 400
    /// What a Mac answers, before closing, to a message it doesn't expect. Phones look for this text.
    static let unknownMessage = "unexpected message"
    /// How long a connection may take to finish its handshake (tests shorten it).
    var handshakeTimeout: TimeInterval = 15

    public init(identity: DeviceIdentity, trust: TrustStore, ingestor: MacArchiveIngestor, macName: String,
                summaryDeviceId: String = "my-whoop-noop", confirmPairing: @escaping (String) async -> Bool) {
        self.identity = identity; self.trust = trust; self.ingestor = ingestor; self.macName = macName
        self.summaryDeviceId = summaryDeviceId
        self.confirmPairing = confirmPairing
    }

    /// Lets one new phone pair within `lifetime` seconds.
    @discardableResult
    public func openPairingWindow(lifetime: TimeInterval = 120) -> PairingWindow {
        let w = PairingWindow(lifetime: lifetime)
        lock.lock(); window = w; lock.unlock()
        return w
    }

    private var openWindow: PairingWindow? {
        lock.lock(); defer { lock.unlock() }
        return window?.isOpen() == true ? window : nil
    }

    /// Handles one connection until it closes. Never throws: failures end the connection.
    public func serve(_ stream: ByteStream) async {
        let pairingWindow = openWindow
        // An unreadable list must not tell a paired phone that it is unknown, nor pair it anew: just hang up, it tries again.
        guard let paired = try? trust.peers().map(\.publicKey) else { stream.close(); return }
        guard let session = try? await withDeadline(handshakeTimeout, expire: { stream.close() }, {
            try await Handshake.respond(on: stream, identity: identity, accept: { key in
                paired.contains(key) || pairingWindow != nil
            })
        }) else { stream.close(); return }
        defer { session.close() }
        guard let known = try? trust.trusts(session.peerKey) else { return }
        if !known {
            guard let w = pairingWindow, w.take(), await pair(session) else { return }
        }
        countSession(1)
        defer { countSession(-1) }
        while let (type, body) = try? await session.receive() {
            guard let still = try? trust.trusts(session.peerKey) else { return }
            guard still else {   // revoked mid-session
                try? await session.send(.error, Data("not paired".utf8)); return
            }
            switch type {
            case .upload:
                do {
                    let receipt = try await ingestor.ingest(body)
                    if receipt.newlyArchived { noteUpload() }   // before the reply: the phone may ask for scores at once
                    try await session.send(.upload, try JSONEncoder().encode(receipt))
                    if receipt.newlyArchived { onUpload?(receipt) }
                } catch {
                    try? await session.send(.error, Data("upload refused: \(error)".utf8))
                }
            case .summaries:
                do {
                    let req = try JSONDecoder().decode(SummaryRequest.self, from: body)
                    if let zones = req.zones, !zones.isEmpty { onZones?(zones, session.peerKey) }
                    var logThrough: Int?
                    if let log = req.log, let last = log.last, let onLog, (try? onLog(log)) != nil { logThrough = last.id }
                    // Read before the page: "ready" must mean that this page has them.
                    let scoring = onScoresWanted != nil && scoresPending
                    if scoring { onScoresWanted?() }
                    let id = try await ingestor.store.syncArchiveIdentity()
                    let reset = req.archiveId != id.archiveId || req.generation != id.generation
                    let page = try await ingestor.store.dailySummaries(deviceId: summaryDeviceId,
                                                                       since: reset ? 0 : req.since, limit: Self.pageSize)
                    try await session.send(.summaries, try JSONEncoder().encode(
                        SummaryPage(archiveId: id.archiveId, generation: id.generation, reset: reset, summaries: page,
                                    hostName: hostName?(), addresses: addresses?(), scoring: scoring,
                                    logThrough: logThrough)))
                } catch {
                    try? await session.send(.error, Data("summaries unavailable: \(error)".utf8))
                }
            case .alarms:
                do {
                    guard let onAlarms else { throw ChannelError.remote("not available") }
                    let reply = try await onAlarms(try JSONDecoder().decode(AlarmShare.self, from: body))
                    try await session.send(.alarms, try JSONEncoder().encode(reply))
                } catch {
                    try? await session.send(.error, Data("alarms unavailable: \(ChannelError.describe(error))".utf8))
                }
            case .scoring:
                do {
                    guard let onProfile else { throw ChannelError.remote("not available") }
                    let req = try JSONDecoder().decode(ScoringHandoffRequest.self, from: body)
                    let reply = try await ScoringHandoff.reply(to: req, store: ingestor.store, profile: try await onProfile(req.profile),
                                                               now: Int(Date().timeIntervalSince1970), labelsChanged: onLabels)
                    try await session.send(.scoring, try JSONEncoder().encode(reply))
                } catch {
                    try? await session.send(.error, Data("scoring exchange unavailable: \(ChannelError.describe(error))".utf8))
                }
            case .inventory:
                do {
                    let req = try JSONDecoder().decode(InventoryRequest.self, from: body)
                    let strap = summaryDeviceId.hasSuffix("-noop") ? String(summaryDeviceId.dropLast(5)) : summaryDeviceId
                    let answer = try await ArchiveInventory.make(store: ingestor.store, request: req, strap: strap)
                    try await session.send(.inventory, try JSONEncoder().encode(answer))
                } catch {
                    try? await session.send(.error, Data("inventory unavailable: \(error)".utf8))
                }
            default:
                try? await session.send(.error, Data(Self.unknownMessage.utf8)); return
            }
        }
    }

    private func pair(_ session: SecureSession) async -> Bool {
        guard await confirmPairing(session.pairingCode) else {
            try? await session.send(.error, Data("pairing declined on the Mac".utf8)); return false
        }
        // Not trusted yet: only a short confirmation is expected, soon after this Mac's own.
        guard let (type, body) = try? await withDeadline(150, expire: { session.close() }, {
            try await session.receive(max: Frame.maxHandshake)
        }), type == .pairConfirm else { return false }
        let name = String(decoding: body, as: UTF8.self)
        do {
            let peer = TrustedPeer(publicKey: session.peerKey, name: name.isEmpty ? "iPhone" : name,
                                   pairedAt: Int(Date().timeIntervalSince1970))
            try trust.pin(peer)
            try await session.send(.pairConfirm, Data(macName.utf8))
            onPaired?(peer)
            return true
        } catch {
            try? trust.revoke(publicKey: session.peerKey)
            return false
        }
    }
}

/// Phone side: pairs once, then uploads sealed envelopes over an authenticated session to the pinned Mac.
public final class PhoneSyncClient: SyncTransport {
    let identity: DeviceIdentity
    let trust: TrustStore
    /// The places to try, in order.
    private let routes: [(host: String?, connect: () async throws -> ByteStream)]
    /// The host that last answered with the paired Mac's key.
    public private(set) var reachedHost: String?
    /// The `.local` name the Mac last sent.
    public private(set) var macHostName: String?
    /// The addresses the Mac last sent.
    public private(set) var macAddresses: [String]?
    /// Asks the network for Macs that answer as NOOP; tried before `routes`.
    private let discover: (() async throws -> [() async throws -> ByteStream])?
    let handshakeTimeout: TimeInterval
    /// How long one upload or summary request may take, reply included.
    let requestTimeout: TimeInterval
    /// The Mac's last answer said more scores are on their way.
    public private(set) var scoresPending = false
    /// Goes to the Mac with the next score request, and records how each connection went.
    public var log: SyncLog?
    private let lock = NSLock()
    private var _session: SecureSession?, cancelled = false
    /// This Mac closes the session on messages newer than itself. Kept for this client's life.
    private var macTooOld = false
    /// The Mac on this connection has said what it holds.
    private var inventoried = false
    private var session: SecureSession? {
        get { lock.lock(); defer { lock.unlock() }; return _session }
        set { lock.lock(); _session = newValue; inventoried = false; lock.unlock() }
    }
    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    public init(identity: DeviceIdentity, trust: TrustStore, handshakeTimeout: TimeInterval = 15,
                requestTimeout: TimeInterval = 120, connect: @escaping () async throws -> ByteStream) {
        self.identity = identity; self.trust = trust; routes = [(nil, connect)]; discover = nil
        self.handshakeTimeout = handshakeTimeout; self.requestTimeout = requestTimeout
    }

    /// Tries the Macs `discover` finds, then `hosts` in order, until one proves to be the paired Mac. Pairing uses the first
    /// host, or the first Mac found when there is none; both users compare the code either way.
    public init(identity: DeviceIdentity, trust: TrustStore, hosts: [String], handshakeTimeout: TimeInterval = 15,
                requestTimeout: TimeInterval = 120, discover: (() async throws -> [() async throws -> ByteStream])? = nil,
                dial: @escaping (String) async throws -> ByteStream) {
        self.identity = identity; self.trust = trust; routes = hosts.map { h in (h, { try await dial(h) }) }
        self.discover = discover
        self.handshakeTimeout = handshakeTimeout; self.requestTimeout = requestTimeout
    }

    private func open(_ connect: () async throws -> ByteStream, accept: @escaping (Data) -> Bool) async throws -> SecureSession {
        let stream = try await connect()
        do {
            return try await withDeadline(handshakeTimeout, expire: { stream.close() }) {
                try await Handshake.initiate(on: stream, identity: identity, accept: accept)
            }
        } catch { stream.close(); throw error }
    }

    /// Pairs with the Mac at the other end of `connect`. `confirm` shows the code on the phone and returns the user's
    /// answer; the Mac's user must confirm the same code. Returns the pinned Mac.
    public func pair(phoneName: String, confirm: (String) async -> Bool) async throws -> TrustedPeer {
        var first = routes.first?.connect
        if first == nil { first = try await discover?().first }
        guard let first else { throw ChannelError.macNotFound }
        let s = try await open(first, accept: { _ in true })
        defer { s.close() }
        guard await confirm(s.pairingCode) else { throw ChannelError.pairingRefused }
        try await s.send(.pairConfirm, Data(phoneName.utf8))
        // The Mac's user may still be comparing the codes (its window is 120 s).
        let (type, body) = try await withDeadline(150, expire: { s.close() }) { try await s.receive() }
        guard type == .pairConfirm else { throw ChannelError.pairingRefused }
        let mac = TrustedPeer(publicKey: s.peerKey, name: String(decoding: body, as: UTF8.self),
                              pairedAt: Int(Date().timeIntervalSince1970))
        try trust.pin(mac)
        return mac
    }

    public func send(_ envelope: Data) async throws -> Data { try await request(.upload, envelope) }
    public func send(_ envelope: Data, progress: @escaping (Double) -> Void) async throws -> Data {
        try await request(.upload, envelope, sent: progress)
    }

    /// Asks the Mac for every daily summary newer than what `store` has cached and caches it. Returns days changed.
    /// The Mac scores on its own schedule; a day uploaded just now may appear on a later call. `zones` is this phone's
    /// time-zone log, so the Mac files the days on the wearer's clock.
    @discardableResult
    public func refreshScores(into store: WhoopStore, zones: [ZoneSighting] = [],
                              progress: ((Double) -> Void)? = nil) async throws -> Int {
        var changed = 0
        var toSend = zones.isEmpty ? nil : zones
        while true {
            let source = try await store.scoreCacheArchive()
            let since = try await store.cachedSummaryRevision()
            let entries = log?.waiting ?? []
            let data = try await request(.summaries, try JSONEncoder().encode(
                SummaryRequest(since: since, archiveId: source?.archiveId, generation: source?.generation, zones: toSend,
                               log: entries.isEmpty ? nil : entries)),
                received: progress)
            toSend = nil
            let page = try JSONDecoder().decode(SummaryPage.self, from: data)
            scoresPending = page.scoring ?? false
            if let id = page.logThrough, entries.contains(where: { $0.id == id }) { log?.delivered(through: id) }
            if let name = page.hostName.flatMap(MacHosts.valid) { macHostName = name }
            if let a = page.addresses { macAddresses = Array(a.filter(MacHosts.isPrivateIPv4).prefix(4)) }
            if page.reset {
                try await store.resetScoreCache(archive: SyncArchiveRef(archiveId: page.archiveId, generation: page.generation))
            }
            changed += try await store.cacheSummaries(page.summaries)
            if page.summaries.count < MacSyncEndpoint.pageSize { return changed }
        }
    }

    /// Shares this phone's alarms with the Mac.
    public func shareAlarms(_ share: AlarmShare) async throws -> AlarmShareReply {
        let data = try await request(.alarms, try JSONEncoder().encode(share))
        return try JSONDecoder().decode(AlarmShareReply.self, from: data)
    }

    /// True once per connection, unless the Mac turned out to be too old for the question.
    public var wantsInventory: Bool { lock.lock(); defer { lock.unlock() }; return !macTooOld && !inventoried }
    public var answersInventory: Bool { lock.lock(); defer { lock.unlock() }; return inventoried }
    func noteInventoried() { lock.lock(); inventoried = true; lock.unlock() }

    /// A request an older Mac doesn't know; nil when this Mac is one. It shows by the session closing, which a lost
    /// connection does too, so only a second close right after connecting counts. Failing to connect throws.
    func requestNewer(_ type: RecordType, _ body: Data) async throws -> Data? {
        if isTooOld { return nil }
        for fresh in [false, true] {
            if fresh { disconnect() }
            _ = try await currentSession()
            do { return try await attempt(type, body, nil, nil) } catch {
                if error as? ChannelError == .remote(MacSyncEndpoint.unknownMessage) { break }
                guard !isCancelled, Self.isLostConnection(error) else { throw error }
            }
        }
        disconnect()   // the Mac closed it: the next request starts on a new one
        noteTooOld()
        log?.add("this Mac's NOOP is older: it can't say what it holds or share scoring inputs")
        return nil
    }
    private func noteTooOld() { lock.lock(); macTooOld = true; lock.unlock() }
    private var isTooOld: Bool { lock.lock(); defer { lock.unlock() }; return macTooOld }

    /// Every request can be repeated safely (the Mac recognizes a batch it has), so when a session that worked before turns
    /// out to be dead (Wi-Fi changed, a device slept), it goes out once more over a new one.
    private func request(_ type: RecordType, _ body: Data, sent: ((Double) -> Void)? = nil,
                         received: ((Double) -> Void)? = nil) async throws -> Data {
        let reused = session != nil
        do { return try await attempt(type, body, sent, received) } catch {
            guard reused, !isCancelled, Self.isLostConnection(error) else { throw error }
            log?.add("connection lost (\(ChannelError.describe(error))); connecting again")
            return try await attempt(type, body, sent, received)
        }
    }

    private static func isLostConnection(_ e: Error) -> Bool { e is NWError || e as? ChannelError == .closed }

    private func attempt(_ type: RecordType, _ body: Data, _ sent: ((Double) -> Void)?,
                         _ received: ((Double) -> Void)?) async throws -> Data {
        do {
            let s = try await currentSession()
            let (reply, data) = try await withDeadline(requestTimeout, expire: { s.close() }) {
                try await s.send(type, body, progress: sent)
                return try await s.receive(progress: received)
            }
            guard reply == type else { throw ChannelError.authenticationFailed }
            return data
        } catch let error as ChannelError {
            // "No" is an answer: the connection is fine for the next request.
            if case .remote = error { throw error }
            session?.close(); session = nil
            throw error
        } catch {
            session?.close(); session = nil
            throw error
        }
    }

    /// False after a request that got no answer from the Mac.
    public var isConnected: Bool { session != nil }

    public func disconnect() { session?.close(); session = nil }

    /// Ends whatever is under way, from any thread. This client can't be used again.
    public func cancel() {
        lock.lock(); cancelled = true; let s = _session; _session = nil; lock.unlock()
        s?.close()
    }

    private func currentSession() async throws -> SecureSession {
        guard !isCancelled else { throw ChannelError.closed }
        if let session { return session }
        var failures: [Error] = [], found: [(host: String?, connect: () async throws -> ByteStream)] = []
        do { found = try await discover?().map { (nil, $0) } ?? [] } catch {
            failures.append(error)
            log?.add("search failed: \(ChannelError.describe(error))")
        }
        for route in found + routes {
            guard !isCancelled else { throw ChannelError.closed }
            do {
                let s = try await open(route.connect, accept: { self.trust.isTrusted($0) })
                guard !isCancelled else { s.close(); throw ChannelError.closed }
                log?.add("connected via \(route.host ?? "search")")
                session = s; if let h = route.host { reachedHost = h }
                return s
            } catch {
                failures.append(error)
                log?.add("no connection via \(route.host ?? "search"): \(ChannelError.describe(error))")
                if error as? ChannelError == .localNetworkDenied { throw error }   // no other host will do better
            }
        }
        // "Blocked" and "not paired" say more than "no answer" from an address the Mac has left.
        for telling in [ChannelError.localNetworkDenied, .unknownPeer] where failures.contains(where: { $0 as? ChannelError == telling }) {
            throw telling
        }
        throw failures.first ?? ChannelError.macNotFound
    }
}
