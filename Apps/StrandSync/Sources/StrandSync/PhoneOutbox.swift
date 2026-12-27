import Foundation
import WhoopStore

/// How the phone reaches the Mac. The real local-network transport is #79; tests use `InMemoryTransport`.
public protocol SyncTransport {
    /// Sends one sealed envelope and returns the Mac's encoded `SyncReceipt`. Throws if no reply arrived.
    func send(_ envelope: Data) async throws -> Data
    /// The same, reporting how much of the envelope (0…1) has gone out.
    func send(_ envelope: Data, progress: @escaping (Double) -> Void) async throws -> Data
    /// Whether to ask what the archive holds before sending: once per connection.
    var wantsInventory: Bool { get }
    /// It already answered on this connection.
    var answersInventory: Bool { get }
    /// What the archive holds from this phone; nil when the Mac can't say. `confirmed` is the digest of what the phone
    /// believes, so that an archive that agrees needs no list.
    func inventory(sourceId: String, confirmed: String?) async throws -> ArchiveInventory?
}

public extension SyncTransport {
    var wantsInventory: Bool { false }
    var answersInventory: Bool { false }
    func inventory(sourceId: String, confirmed: String?) async throws -> ArchiveInventory? { nil }
    func send(_ envelope: Data, progress: @escaping (Double) -> Void) async throws -> Data {
        let reply = try await send(envelope)
        progress(1)
        return reply
    }
}

/// Phone side of one sync pass (#77): compare with what the Mac's archive holds, resend pending batches oldest first, then
/// cut new ones, and keep a batch pending until a receipt that confirms exactly what was sent is stored.
public struct PhoneOutbox {
    public struct Status: Equatable, Sendable {
        public let pendingBatches: Int
        public let unbatchedRows: Int
        public let lastReceiptAt: Int?
    }

    public struct PassResult: Equatable, Sendable {
        public var confirmed: [Int64] = []
        /// Batches sent again because the Mac's archive was restored or replaced (#81).
        public var requeued = 0
        /// Already-deleted batches whose data may now be on neither device (see `PhoneStorage.possiblyLost`).
        public var newlyPossiblyLost = 0
        /// The pass stopped at this batch (no reply, or a reply that didn't confirm it); it stays pending.
        public var stoppedAt: Int64?
        /// Why it stopped, as the Mac or the network put it.
        public var stopReason: String?
        /// The Mac said what it holds, in this pass or earlier on this connection. False = it is too old to.
        public var inventoryAnswered = false
        /// What the comparison changed; nil when none was made in this pass. Also counted in the fields above.
        public var inventory: InventoryOutcome?
        /// Unix seconds of the newest heart rate in the Mac's archive; nil when it didn't say in this pass.
        public var macNewestHR: Int?
    }

    let store: WhoopStore
    let deviceId: String
    let maxRowsPerTable: Int

    public init(store: WhoopStore, deviceId: String = "my-whoop", maxRowsPerTable: Int = 20_000) {
        self.store = store; self.deviceId = deviceId; self.maxRowsPerTable = maxRowsPerTable
    }

    /// Deletes confirmed data older than `keepFrom` (`DeviceScoringOutcome.keepFrom`), then truncates the WAL. Freed pages are
    /// reused by new collection (the file stops growing; it is not shrunk, which would need a full VACUUM during
    /// collection). Returns rows deleted.
    @discardableResult
    public func cleanUp(keepFrom: Int, now: Date = Date()) async throws -> Int {
        try await store.releaseConfirmedRaw(keepFrom: keepFrom, now: now)
    }

    /// Asks the archive what it holds and brings the outbox in line. False when the pass must stop.
    private func compare(over transport: SyncTransport, now: Date, into result: inout PassResult) async throws -> Bool {
        let source = try await store.syncSourceId(), stamps = try await store.outboxStamps()
        let pending = Set(try await store.pendingOutboxBatches().map(\.sequence))
        let trusted = try await store.currentSyncArchive()
        let confirmed = trusted.map { t in
            ArchiveInventory.digest(archiveId: t.archiveId, generation: t.generation, batches: stamps.filter { !pending.contains($0.sequence) })
        }
        let answer: ArchiveInventory?
        do { answer = try await transport.inventory(sourceId: source, confirmed: confirmed) } catch {
            // "No" is an answer: go on with receipts alone. Anything else means the Mac can't be reached.
            if case .remote? = error as? ChannelError { return true }
            var waiting = pending.min()
            if waiting == nil { waiting = try await store.cutOutboxBatch(deviceId: deviceId, maxRowsPerTable: maxRowsPerTable, now: now)?.sequence }
            guard let waiting else { throw error }
            result.stoppedAt = waiting; result.stopReason = ChannelError.describe(error)
            return false
        }
        guard let answer else { return true }
        result.inventoryAnswered = true
        result.macNewestHR = answer.newestHR
        if answer.unchanged == true { result.inventory = InventoryOutcome(); return true }
        if let t = trusted, t.archiveId == answer.archiveId, answer.generation < t.generation {
            result.stoppedAt = pending.min(); result.stopReason = Self.staleArchive
            return false
        }
        // Only a receipt for exactly the batch this phone cut counts.
        let bySequence = Dictionary(stamps.map { ($0.sequence, $0) }, uniquingKeysWith: { a, _ in a })
        var held: [Int64: String] = [:]
        for r in answer.receipts where r.sourceId == source && r.archiveId == answer.archiveId && r.generation == answer.generation {
            guard let s = bySequence[r.sequence], s.batchId == r.batchId, s.digest == r.digest else { continue }
            held[r.sequence] = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        }
        let outcome = try await store.reconcileOutbox(archive: SyncArchiveRef(archiveId: answer.archiveId, generation: answer.generation),
                                                      receipts: held, now: now)
        result.inventory = outcome
        result.requeued += outcome.requeued; result.newlyPossiblyLost += outcome.newlyPossiblyLost
        return true
    }
    private static let staleArchive = "the Mac answered from an older copy of its archive"

    /// The sealed envelope for a batch, rebuilt from its ranges. The digest is stored on first seal and must match later.
    public func envelope(sequence: Int64) async throws -> SyncEnvelope {
        let c = try await store.outboxBatch(sequence: sequence)
        let batch = SyncBatch(batchId: c.meta.batchId, sourceId: c.meta.sourceId, sequence: c.meta.sequence,
                              deviceId: c.meta.deviceId, createdAt: c.meta.createdAt, streams: c.streams,
                              rrSeq: c.rrSeq, undecoded: c.undecoded)
        let env = try SyncEnvelope.seal(batch)
        try await store.setOutboxDigest(sequence: sequence, digest: env.digest)
        return env
    }

    /// One pass: compare with the archive (once per connection), pending batches first (in order), then new batches until nothing is left or a send fails.
    /// `progress` gets the share (0…1) of what waited at the start that has gone out; 1 once everything is confirmed.
    public func sync(over transport: SyncTransport, now: Date = Date(),
                     progress: @escaping (Double) -> Void = { _ in }) async throws -> PassResult {
        var result = PassResult()
        if transport.wantsInventory {
            guard try await compare(over: transport, now: now, into: &result) else { return result }
        } else { result.inventoryAnswered = transport.answersInventory }
        let total = Double(max(1, try await store.outboxPending().rows))
        var done = 0.0
        var queue = try await store.pendingOutboxBatches().map(\.sequence)
        while true {
            if queue.isEmpty {
                guard let cut = try await store.cutOutboxBatch(deviceId: deviceId, maxRowsPerTable: maxRowsPerTable,
                                                               now: now) else { break }
                queue = [cut.sequence]
            }
            let seq = queue.removeFirst()
            let env = try await envelope(sequence: seq)
            let before = done, rows = Double(env.batch.recordCount)
            let reply: Data
            do {
                // Just under 1 until the Mac has confirmed it all.
                reply = try await transport.send(try env.encoded()) { progress(min(0.99, (before + $0 * rows) / total)) }
            } catch {
                result.stoppedAt = seq
                result.stopReason = ChannelError.describe(error)
                break
            }
            guard let receipt = try? JSONDecoder().decode(SyncReceipt.self, from: reply), receipt.confirms(env) else {
                result.stoppedAt = seq; result.stopReason = "the Mac's reply didn't match what was sent"; break
            }
            let outcome = try await store.recordOutboxReceipt(
                sequence: seq, receiptJSON: String(decoding: reply, as: UTF8.self),
                archive: SyncArchiveRef(archiveId: receipt.archiveId, generation: receipt.generation), now: now)
            switch outcome {
            case .stale:
                result.stoppedAt = seq; result.stopReason = Self.staleArchive
                return result
            case .archiveChanged(let requeued, let lost):
                result.requeued += requeued; result.newlyPossiblyLost += lost
                queue = try await store.pendingOutboxBatches().map(\.sequence).filter { $0 != seq }
            case .recorded: break
            }
            result.confirmed.append(seq)
            if let had = result.macNewestHR, let sent = env.batch.streams.hr.map(\.ts).max() { result.macNewestHR = max(had, sent) }
            done += rows
        }
        if result.stoppedAt == nil { progress(1) }
        return result
    }

    public func status() async throws -> Status {
        let pending = try await store.pendingOutboxBatches()
        return Status(pendingBatches: pending.count, unbatchedRows: try await store.unbatchedRowCount(),
                      lastReceiptAt: try await store.lastOutboxReceiptAt())
    }
}

/// Test/in-process transport straight into a `MacArchiveIngestor`. `dropReplies` simulates a reply lost after the Mac
/// committed; `failSends` simulates the Mac being unreachable.
public final class InMemoryTransport: SyncTransport {
    public let mac: MacArchiveIngestor
    public var dropReplies = 0
    public var failSends = false
    public private(set) var sent = 0

    public init(mac: MacArchiveIngestor) { self.mac = mac }

    struct Unreachable: Error {}
    struct ReplyLost: Error {}

    public func send(_ envelope: Data) async throws -> Data {
        if failSends { throw Unreachable() }
        sent += 1
        let receipt = try await mac.ingest(envelope)
        if dropReplies > 0 { dropReplies -= 1; throw ReplyLost() }
        return try JSONEncoder().encode(receipt)
    }
}
