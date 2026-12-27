import CryptoKit
import Foundation
import StrandAnalytics
import WhoopStore

// ScoringHandoff.swift — what the two devices tell each other so that both score alike (`RecordType.scoring`).
// Sent after data, scores and alarms: a Mac from before this message closes the session on it.

/// Phone → Mac.
public struct ScoringHandoffRequest: Codable, Equatable, Sendable {
    public var profile: ScoringProfile
    /// Digest per day the phone already holds from this Mac, so only changed days travel.
    public var have: [String: String]
    /// Digest of the baseline nights it holds.
    public var baselineDigest: String?
    public var algorithmKey: String
    /// Every workout label on this phone, removed ones included. nil = a phone from before labels went both ways.
    public var labels: [WorkoutLabelRow]?
    public init(profile: ScoringProfile, have: [String: String], baselineDigest: String?, algorithmKey: String, labels: [WorkoutLabelRow]? = nil) {
        self.labels = labels
        self.profile = profile; self.have = have; self.baselineDigest = baselineDigest; self.algorithmKey = algorithmKey
    }
}

/// Mac → phone.
public struct ScoringHandoffReply: Codable, Equatable, Sendable {
    /// The winner of the two profiles.
    public var profile: ScoringProfile
    public var corrections: [SleepCorrectionRow]
    /// After taking in the phone's: per workout the newest edit of either device.
    public var labels: [WorkoutLabelRow]
    /// true = this Mac took in the request's labels. nil = an older Mac, which never saw them.
    public var labelsMerged: Bool?
    /// Imported workouts of the last days: they attribute load.
    public var knownWorkouts: [WorkoutRow]
    /// First second `knownWorkouts` covers: a workout from then on that is missing there was deleted on the Mac.
    public var inputsFrom: Int?
    /// Changed or new days of the last `PhoneRetention.days`.
    public var days: [DayArchive]
    public var dayDigests: [String: String]
    /// nil = unchanged.
    public var baseline: [DayArchive]?
    public var baselineDigest: String
    public var algorithmKey: String
    public init(profile: ScoringProfile, corrections: [SleepCorrectionRow], labels: [WorkoutLabelRow], knownWorkouts: [WorkoutRow],
                days: [DayArchive], dayDigests: [String: String], baseline: [DayArchive]?, baselineDigest: String, algorithmKey: String,
                inputsFrom: Int? = nil, labelsMerged: Bool? = nil) {
        self.labelsMerged = labelsMerged
        self.inputsFrom = inputsFrom
        self.profile = profile; self.corrections = corrections; self.labels = labels; self.knownWorkouts = knownWorkouts
        self.days = days; self.dayDigests = dayDigests; self.baseline = baseline; self.baselineDigest = baselineDigest
        self.algorithmKey = algorithmKey
    }
}

extension PhoneSyncClient {
    /// Exchanges the scoring inputs. Throws `ChannelError` when the Mac is too old or unreachable.
    public func exchangeScoring(_ request: ScoringHandoffRequest) async throws -> ScoringHandoffReply {
        guard let data = try await requestNewer(.scoring, try JSONEncoder().encode(request)) else {
            throw ChannelError.remote("NOOP on your Mac is older: update it so both devices score alike")
        }
        return try JSONDecoder().decode(ScoringHandoffReply.self, from: data)
    }
}

public enum ScoringHandoff {
    static let rawId = "my-whoop", computedId = "my-whoop-noop"

    /// The rules this app scores by.
    public static var algorithmKey: String { DeviceScoring.algorithmKey }

    /// Changes whenever the content does. 63 bits, so the phone can keep it as a cursor.
    static func digest<T: Encodable>(_ value: T) throws -> Int {
        let hash = SHA256.hash(data: try SyncEnvelope.canonicalEncoder.encode(value))
        return Int(hash.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } >> 1)
    }

    /// The kept days, oldest first, on the wearer's own clock.
    static func keptDays(now: Int) -> [String] {
        var out: [String] = [], cursor = now
        for _ in 0..<PhoneRetention.days {
            let day = AnalyticsEngine.dayString(cursor)
            guard let r = ZoneTimeline.shared.dayRange(day) else { break }
            out.append(day); cursor = r.from - 1
        }
        return out.reversed()
    }

    /// Corrections, labels and workouts that end before this second can't reach a kept day: the oldest one's evening, plus
    /// a margin.
    private static func inputsFrom(_ days: [String]) -> Int {
        days.first.flatMap { ZoneTimeline.shared.dayRange($0) }.map { $0.from - 2 * 86_400 } ?? 0
    }

    // What the phone remembers of the Mac's days. Ten days in a row never share a day of the month, so 31 slots do; the
    // digest covers the date, so an old one in the slot never matches.
    private static func slot(_ day: String) -> String { "handoff.day." + day.suffix(2) }
    private static let baselineSlot = "handoff.baseline"

    /// The phone can still compute `day`: everything its score reads (16 h before it on) is at or above the raw floor.
    private static func computable(_ day: String, floor: Int?) -> Bool {
        guard let r = ZoneTimeline.shared.dayRange(day) else { return false }
        return floor.map { r.from - 16 * 3600 >= $0 } ?? true
    }

    /// Phone: the request for what this store holds.
    public static func request(store: WhoopStore, profile: ScoringProfile,
                               now: Int = Int(Date().timeIntervalSince1970)) async throws -> ScoringHandoffRequest {
        let floor = try await store.rawFloor(), states = try await store.dayScoreStates(deviceId: computedId)
        var have: [String: String] = [:]
        for day in keptDays(now: now) {
            guard let state = states[day], let digest = try await store.cursor(slot(day)) else { continue }
            // Scored here, and this phone can't any more: the Mac's version, not kept while the day was open, takes over.
            if DayOrigin.isLocal(state), !computable(day, floor: floor) { continue }
            have[day] = String(digest)
        }
        return ScoringHandoffRequest(profile: profile, have: have,
                                     baselineDigest: try await store.cursor(baselineSlot).map { String($0) },
                                     algorithmKey: algorithmKey, labels: try await store.workoutLabels())
    }

    /// Phone: saves corrections, labels, imported workouts, days and baseline nights. `request` is what `reply` answers.
    /// Returns days written.
    @discardableResult
    public static func install(_ reply: ScoringHandoffReply, to request: ScoringHandoffRequest? = nil, into store: WhoopStore,
                               openDays: Set<String>) async throws -> [String] {
        let from = reply.inputsFrom ?? inputsFrom(keptDays(now: Int(Date().timeIntervalSince1970)))
        // The Mac's corrections and imports are complete for the kept days, so what it no longer has was removed there.
        let had = try await store.sleepCorrections(from: 0, to: Int.max)
        for c in had where !reply.corrections.contains(where: { $0.id == c.id }) { try await store.deleteSleepCorrection(id: c.id) }
        for c in reply.corrections where !had.contains(c) { try await store.saveSleepCorrection(c) }
        // Labels are edited on both devices: one the Mac lacks may be new here, even made since the request. The Mac says
        // that one was removed with a row of its own. Those too old for a kept day go once the Mac has them.
        try await store.mergeWorkoutLabels(reply.labels, dropping: reply.labelsMerged == true ? request?.labels ?? [] : [], before: from)
        try await store.replaceImportedWorkouts(reply.knownWorkouts, deviceId: rawId, from: from, to: Int.max)

        let written = try await store.installDayArchives(reply.days, deviceId: computedId, openDays: openDays)
        if let nights = reply.baseline {
            try await store.installDayArchives(nights, deviceId: computedId, openDays: openDays)
        }
        // Last: a failure above leaves the old digests, and the Mac sends the same again.
        for d in reply.days {
            guard let digest = reply.dayDigests[d.day].flatMap(Int.init) else { continue }
            try await store.setCursor(slot(d.day), digest)
        }
        if reply.baseline != nil, let digest = Int(reply.baselineDigest) { try await store.setCursor(baselineSlot, digest) }
        return written
    }

    /// Mac: takes in the phone's workout labels and answers `request`. `profile` is the Mac's own; `labelsChanged` runs when
    /// a label of the phone's was new here.
    public static func reply(to request: ScoringHandoffRequest, store: WhoopStore, profile: ScoringProfile, now: Int,
                             labelsChanged: (() -> Void)? = nil) async throws -> ScoringHandoffReply {
        if let theirs = request.labels, try await store.mergeWorkoutLabels(theirs) { labelsChanged?() }
        let days = keptDays(now: now), from = inputsFrom(days)
        guard let first = days.first, let last = days.last else { throw ChannelError.remote("no calendar days to send") }
        let archives = try await store.dayArchives(deviceId: computedId, fromDay: first, toDay: last)
        var digests: [String: String] = [:]
        for a in archives { digests[a.day] = String(try digest(a)) }
        let nights = try await store.baselineArchives(deviceId: computedId, before: first, limit: PhoneRetention.baselineNights)
        let nightsDigest = String(try digest(nights))
        // The same two sources the scorer reads.
        let known = try await store.workouts(deviceId: rawId, from: from, to: Int.max, limit: 5000)
            + store.workouts(deviceId: "apple-health", from: from, to: Int.max, limit: 5000)
        return ScoringHandoffReply(
            profile: request.profile.updatedAt > profile.updatedAt ? request.profile : profile,
            corrections: try await store.sleepCorrections(from: from, to: Int.max),
            // An older phone takes this list as complete and knows no removal rows: for it a removed label is just absent.
            labels: try await store.workoutLabels().filter { $0.workoutEndTs >= from && (request.labels != nil || !WorkoutLabels.isRemoval($0)) },
            knownWorkouts: known,
            days: archives.filter { request.have[$0.day] != digests[$0.day] }, dayDigests: digests,
            baseline: nightsDigest == request.baselineDigest ? nil : nights, baselineDigest: nightsDigest,
            algorithmKey: algorithmKey, inputsFrom: from, labelsMerged: request.labels == nil ? nil : true)
    }
}

/// Mac → phone, before any upload (`RecordType.inventory`): what the archive holds from this phone.
public struct ArchiveInventory: Codable, Equatable, Sendable {
    public var archiveId: String
    public var generation: Int
    public var receipts: [SyncReceipt]
    /// Unix seconds of the newest heart rate in the archive.
    public var newestHR: Int?
    /// The archive holds exactly the batches the phone named; `receipts` is left empty.
    public var unchanged: Bool?
    public init(archiveId: String, generation: Int, receipts: [SyncReceipt], newestHR: Int?) {
        self.archiveId = archiveId; self.generation = generation; self.receipts = receipts; self.newestHR = newestHR
    }

    /// One digest over the batches a phone counts as confirmed, so that a year of receipts travels only when something differs.
    static func digest(archiveId: String, generation: Int, batches: [BatchStamp]) -> String {
        let text = batches.sorted { $0.sequence < $1.sequence }.map { "\($0.sequence):\($0.batchId):\($0.digest)" }
        return SHA256.hash(data: Data(([archiveId, String(generation)] + text).joined(separator: "\n").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Mac: the answer for one phone.
    static func make(store: WhoopStore, request: InventoryRequest, strap: String) async throws -> ArchiveInventory {
        let id = try await store.syncArchiveIdentity()
        let rows = try await store.syncReceipts(sourceId: request.sourceId)
        var out = ArchiveInventory(archiveId: id.archiveId, generation: id.generation, receipts: [],
                                   newestHR: try await store.latestHRSampleTs(deviceId: strap))
        let held = digest(archiveId: id.archiveId, generation: id.generation, batches: rows.map {
            BatchStamp(sequence: $0.sequence, batchId: $0.batchId, digest: $0.digest)
        })
        if request.confirmed == held { out.unchanged = true } else { out.receipts = rows.map { SyncReceipt($0, newlyArchived: false) } }
        return out
    }
}

struct InventoryRequest: Codable { let sourceId: String; var confirmed: String? = nil }

extension PhoneSyncClient {
    /// nil when the Mac is from before this message; the upload then relies on receipts alone, as before.
    public func inventory(sourceId: String) async throws -> ArchiveInventory? { try await inventory(sourceId: sourceId, confirmed: nil) }

    public func inventory(sourceId: String, confirmed: String?) async throws -> ArchiveInventory? {
        guard let data = try await requestNewer(.inventory, try JSONEncoder().encode(InventoryRequest(sourceId: sourceId, confirmed: confirmed)))
        else { return nil }
        let answer = try JSONDecoder().decode(ArchiveInventory.self, from: data)
        noteInventoried()
        return answer
    }
}
