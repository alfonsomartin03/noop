import Foundation
import WhoopStore

/// "Send me the daily summaries that changed after revision `since`", with the archive the phone's cache came from.
/// Replies are pages of at most `pageSize`. Revisions only mean something within one archive: when the phone's
/// archive is missing or different (restored, replaced, a fresh copy), the Mac answers from 0 with `reset`.
/// `zones` is the phone's own time-zone log (it travels with the wearer; the Mac may not). Optional both ways: an older
/// Mac ignores it and an older phone leaves it out.
struct SummaryRequest: Codable { let since: Int64; let archiveId: String?; let generation: Int?; var zones: [ZoneSighting]? = nil }
/// `hostName` is the Mac's current `.local` name, for when its address changes. Optional: an older Mac leaves it out.
struct SummaryPage: Codable {
    let archiveId: String; let generation: Int; let reset: Bool; let summaries: [DailySummary]
    var hostName: String? = nil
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
    /// This Mac's `.local` name, sent with the scores so the phone still finds it at a new address.
    public var hostName: (() -> String?)?
    private let lock = NSLock()

    public static let pageSize = 400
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
        guard let session = try? await withDeadline(handshakeTimeout, expire: { stream.close() }, {
            try await Handshake.respond(on: stream, identity: identity, accept: { key in
                self.trust.isTrusted(key) || pairingWindow != nil
            })
        }) else { stream.close(); return }
        defer { session.close() }
        if !trust.isTrusted(session.peerKey) {
            guard let w = pairingWindow, w.take(), await pair(session) else { return }
        }
        while let (type, body) = try? await session.receive() {
            guard trust.isTrusted(session.peerKey) else {   // revoked mid-session
                try? await session.send(.error, Data("not paired".utf8)); return
            }
            switch type {
            case .upload:
                do {
                    let receipt = try await ingestor.ingest(body)
                    try await session.send(.upload, try JSONEncoder().encode(receipt))
                    if receipt.newlyArchived { onUpload?(receipt) }
                } catch {
                    try? await session.send(.error, Data("upload refused: \(error)".utf8))
                }
            case .summaries:
                do {
                    let req = try JSONDecoder().decode(SummaryRequest.self, from: body)
                    if let zones = req.zones, !zones.isEmpty { onZones?(zones, session.peerKey) }
                    let id = try await ingestor.store.syncArchiveIdentity()
                    let reset = req.archiveId != id.archiveId || req.generation != id.generation
                    let page = try await ingestor.store.dailySummaries(deviceId: summaryDeviceId,
                                                                       since: reset ? 0 : req.since, limit: Self.pageSize)
                    try await session.send(.summaries, try JSONEncoder().encode(
                        SummaryPage(archiveId: id.archiveId, generation: id.generation, reset: reset, summaries: page,
                                    hostName: hostName?())))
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
            default:
                try? await session.send(.error, Data("unexpected message".utf8)); return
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
    let handshakeTimeout: TimeInterval
    /// How long one upload or summary request may take, reply included.
    let requestTimeout: TimeInterval
    private var session: SecureSession?

    public init(identity: DeviceIdentity, trust: TrustStore, handshakeTimeout: TimeInterval = 15,
                requestTimeout: TimeInterval = 120, connect: @escaping () async throws -> ByteStream) {
        self.identity = identity; self.trust = trust; routes = [(nil, connect)]
        self.handshakeTimeout = handshakeTimeout; self.requestTimeout = requestTimeout
    }

    /// Tries `hosts` in order until one proves to be the paired Mac. Pairing only ever uses the first.
    public init(identity: DeviceIdentity, trust: TrustStore, hosts: [String], handshakeTimeout: TimeInterval = 15,
                requestTimeout: TimeInterval = 120, dial: @escaping (String) async throws -> ByteStream) {
        self.identity = identity; self.trust = trust; routes = hosts.map { h in (h, { try await dial(h) }) }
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
        guard let first = routes.first else { throw ChannelError.closed }
        let s = try await open(first.connect, accept: { _ in true })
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

    /// Asks the Mac for every daily summary newer than what `store` has cached and caches it. Returns days changed.
    /// The Mac scores on its own schedule; a day uploaded just now may appear on a later call. `zones` is this phone's
    /// time-zone log, so the Mac files the days on the wearer's clock.
    @discardableResult
    public func refreshScores(into store: WhoopStore, zones: [ZoneSighting] = []) async throws -> Int {
        var changed = 0
        var toSend = zones.isEmpty ? nil : zones
        while true {
            let source = try await store.scoreCacheArchive()
            let since = try await store.cachedSummaryRevision()
            let data = try await request(.summaries, try JSONEncoder().encode(
                SummaryRequest(since: since, archiveId: source?.archiveId, generation: source?.generation, zones: toSend)))
            toSend = nil
            let page = try JSONDecoder().decode(SummaryPage.self, from: data)
            if let name = page.hostName.flatMap(MacHosts.valid) { macHostName = name }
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

    private func request(_ type: RecordType, _ body: Data) async throws -> Data {
        do {
            let s = try await currentSession()
            let (reply, data) = try await withDeadline(requestTimeout, expire: { s.close() }) {
                try await s.send(type, body)
                return try await s.receive()
            }
            guard reply == type else { throw ChannelError.authenticationFailed }
            return data
        } catch {
            session?.close(); session = nil
            throw error
        }
    }

    public func disconnect() { session?.close(); session = nil }

    private func currentSession() async throws -> SecureSession {
        if let session { return session }
        var failures: [Error] = []
        for route in routes {
            do {
                let s = try await open(route.connect, accept: { self.trust.isTrusted($0) })
                session = s; reachedHost = route.host
                return s
            } catch {
                failures.append(error)
                if error as? ChannelError == .localNetworkDenied { throw error }   // no other host will do better
            }
        }
        // "Not paired" says more than "no answer" from an address the Mac has left.
        throw failures.first { $0 as? ChannelError == .unknownPeer } ?? failures.first ?? ChannelError.closed
    }
}
