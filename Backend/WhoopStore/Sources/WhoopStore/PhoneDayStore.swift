import Foundation
import GRDB
import WhoopProtocol

// PhoneDayStore.swift — what the iPhone keeps once it scores by itself (migration v26).
//
// Rules (docs/sprints/PHONE_FIRST_SCORING.md):
// - Raw rows leave the phone when the Mac has confirmed them AND they are older than the 10 kept days (`keepFrom`).
// - `rawFloor` is the first second with complete raw data on this phone. A day whose scoring window starts below it is
//   settled: this phone never computes it again, and the Mac's result replaces the local one when they differ.
// - Full derived days are kept for `PhoneRetention.days`; older ones shrink to the few numbers baselines need.

public enum PhoneRetention {
    /// Days (today included) whose raw data, scores, sleep, workouts and chart minutes stay on the phone.
    public static let days = 10
    /// Older nights kept as baseline inputs only (a few numbers each, never displayed as a day).
    public static let baselineNights = 120
    /// Of those, the newest keep full sleep rows, NOOP workouts and session loads: the oldest shown day's sleep debt runs
    /// over the 7 nights ending on it, and the first of those needs the wake before it.
    public static let ledgerNights = 8
    /// Events, battery and steps (a few hundred rows a day) stay this much longer than the other streams: an off-wrist
    /// event up to two days earlier can still be open, and a day's first step count needs the point before it.
    static let tailS = 2 * 86_400
}

/// A day's heart rate reduced to one average per minute from `start`; 0 = nothing recorded. About 1.4 KB a day.
public struct DayMinutes: Equatable, Codable, Sendable {
    public let start: Int
    public let bpm: [UInt8]
    public init(start: Int, bpm: [UInt8]) { self.start = start; self.bpm = bpm }
}

/// Everything derived for one day. The Mac sends these so that a phone starts with full days, and to replace settled ones.
public struct DayArchive: Equatable, Codable, Sendable {
    public var day: String
    public var daily: DailyMetric?
    public var sleep: [CachedSleepSession]
    public var workouts: [WorkoutRow]
    public var series: [MetricPoint]
    public var provenance: [ProvenanceRecord]
    public var loads: [LoadRecordRow]
    public var detail: SummaryDetail?
    public var minutes: DayMinutes?
    /// The day's own [start, end) in unix seconds, as it was scored: which sleep and workout rows belong to it.
    public var rangeStart: Int?
    public var rangeEnd: Int?
    /// true = only what later days' baselines and sleep debt need, not a day to show. nil = a full day.
    public var baselineOnly: Bool?
    public init(day: String, daily: DailyMetric? = nil, sleep: [CachedSleepSession] = [], workouts: [WorkoutRow] = [],
                series: [MetricPoint] = [], provenance: [ProvenanceRecord] = [], loads: [LoadRecordRow] = [],
                detail: SummaryDetail? = nil, minutes: DayMinutes? = nil,
                rangeStart: Int? = nil, rangeEnd: Int? = nil, baselineOnly: Bool? = nil) {
        self.rangeStart = rangeStart; self.rangeEnd = rangeEnd; self.baselineOnly = baselineOnly
        self.day = day; self.daily = daily; self.sleep = sleep; self.workouts = workouts; self.series = series
        self.provenance = provenance; self.loads = loads; self.detail = detail; self.minutes = minutes
    }
}

public enum ScoreOrigin: String, Codable, Sendable { case phone, mac }

/// One day as the phone shows it.
public struct PhoneDay: Equatable, Sendable {
    /// `revision` is 0 for a day scored here; `changedAt` is when it was scored.
    public let summary: DailySummary
    public let origin: ScoreOrigin
    /// The day can still change here: its raw data is on this phone.
    public let open: Bool
    public let sleep: [CachedSleepSession]
    public let minutes: DayMinutes?
    public init(summary: DailySummary, origin: ScoreOrigin, open: Bool, sleep: [CachedSleepSession], minutes: DayMinutes?) {
        self.summary = summary; self.origin = origin; self.open = open; self.sleep = sleep; self.minutes = minutes
    }
    /// The same day with other workout names.
    public func namingWorkouts(_ name: (WorkoutSummary) -> String) -> PhoneDay {
        guard let ws = summary.workouts, !ws.isEmpty else { return self }
        let s = DailySummary(day: summary.day, revision: summary.revision, changedAt: summary.changedAt, values: summary.values,
                             coverage: summary.coverage, removed: summary.removed, workouts: ws.map { $0.named(name($0)) })
        return PhoneDay(summary: s, origin: origin, open: open, sleep: sleep, minutes: minutes)
    }
}

/// The same day scored on both devices, for diagnostics.
public struct ScoreParity: Equatable, Sendable {
    public struct Difference: Equatable, Sendable {
        public let key: String
        public let phone: Double?
        public let mac: Double?
        public init(key: String, phone: Double?, mac: Double?) { self.key = key; self.phone = phone; self.mac = mac }
    }
    public let day: String
    /// Values that differ by more than their tolerance. Empty = the two agree.
    public let differences: [Difference]
    public init(day: String, differences: [Difference]) { self.day = day; self.differences = differences }
}

/// Sizes and spans for Diagnostics.
public struct PhoneRawStatus: Equatable, Sendable {
    /// Close, not exact: taken from the span of row ids.
    public let rowsByTable: [String: Int]
    public let rawFloor: Int?
    public let newestHR: Int?
    public let derivedDays: Int
    public let baselineNights: Int
    public init(rowsByTable: [String: Int], rawFloor: Int?, newestHR: Int?, derivedDays: Int, baselineNights: Int) {
        self.rowsByTable = rowsByTable; self.rawFloor = rawFloor; self.newestHR = newestHR
        self.derivedDays = derivedDays; self.baselineNights = baselineNights
    }
}

/// Who produced a stored day. Kept in `dayScoreState.algorithmKey`, so a day from the Mac never looks like one scored here
/// and is scored again as soon as this phone can.
public enum DayOrigin {
    public static let mac = "mac"
    /// Reduced nights, with and without what the sleep-debt ledger reads.
    static let ledger = "baseline-ledger"
    static let baseline = "baseline"
    static func isBaseline(_ key: String) -> Bool { key == ledger || key == baseline }
    /// Scored by this device, as opposed to installed or reduced.
    public static func isLocal(_ s: DayScoreRow?) -> Bool { s.map { $0.algorithmKey != mac && !isBaseline($0.algorithmKey) } ?? false }
}

extension DayMinutes {
    /// Minutes this has a heart rate for that `other` lacks, by the clock.
    public func recordedMinutes(missingFrom other: DayMinutes?) -> Int {
        var n = 0
        for (i, b) in bpm.enumerated() where b > 0 {
            guard let other else { n += 1; continue }
            let k = (start + i * 60 - other.start) / 60
            if start + i * 60 < other.start || k >= other.bpm.count || other.bpm[k] == 0 { n += 1 }
        }
        return n
    }
}

extension DayArchive {
    /// Provenance keys later baselines read (StrandAnalytics `ProvenanceKey`), plus the vitals Health compares.
    static let baselineKeys: Set<String> = ["avgHrv", "restingHr", "respRateBpm", "noop.skin_temp_night_c"]

    /// What later days need of this night. `ledger` also keeps what the sleep-need ledger reads.
    func reduced(ledger: Bool) -> DayArchive {
        let d = daily.map {
            DailyMetric(day: $0.day, totalSleepMin: $0.totalSleepMin, efficiency: nil, deepMin: nil, remMin: nil, lightMin: nil,
                        disturbances: nil, restingHr: $0.restingHr, avgHrv: $0.avgHrv, recovery: nil, strain: nil,
                        exerciseCount: nil, spo2Pct: $0.spo2Pct, skinTempDevC: $0.skinTempDevC, respRateBpm: $0.respRateBpm)
        }
        let nights = ledger ? sleep : sleep.filter(\.isMainSleep).map {
            CachedSleepSession(startTs: $0.startTs, endTs: $0.endTs, efficiency: $0.efficiency, restingHr: $0.restingHr,
                               avgHrv: $0.avgHrv, stagesJSON: nil, kind: $0.kind, sessionId: $0.sessionId)
        }
        return DayArchive(day: day, daily: d, sleep: nights, workouts: ledger ? workouts : [],
                          series: series.filter { Self.baselineKeys.contains($0.key) },
                          provenance: provenance.filter { Self.baselineKeys.contains($0.key) },
                          loads: ledger ? loads.filter { $0.scope == LoadRecordRow.sessionScope } : [],
                          rangeStart: rangeStart, rangeEnd: rangeEnd, baselineOnly: true)
    }

    var originKey: String {
        guard baselineOnly == true else { return DayOrigin.mac }
        return workouts.isEmpty && loads.isEmpty && !sleep.contains { $0.stagesJSON != nil } ? DayOrigin.baseline : DayOrigin.ledger
    }
}

extension WhoopStore {
    // MARK: Phone and Mac: derived extras written with a scored day

    public func setDayMinutes(deviceId: String, day: String, _ minutes: DayMinutes?) async throws {
        try syncWrite { db in try Self.writeMinutes(db, deviceId: deviceId, day: day, minutes) }
    }

    public func dayMinutes(deviceId: String, day: String) async throws -> DayMinutes? {
        try syncRead { db in try Self.minutes(db, deviceId: deviceId, day: day) }
    }

    /// Days in `days` whose detail or minutes are missing although a result is stored.
    public func daysMissingExtras(deviceId: String, days: [String]) async throws -> [String] {
        try syncRead { db in
            try days.filter {
                try Bool.fetchOne(db, sql: """
                    SELECT EXISTS (SELECT 1 FROM dailyMetric WHERE deviceId = :id AND day = :d)
                       AND NOT (EXISTS (SELECT 1 FROM summaryDetail WHERE deviceId = :id AND day = :d)
                                AND EXISTS (SELECT 1 FROM dayMinutes WHERE deviceId = :id AND day = :d))
                    """, arguments: ["id": deviceId, "d": $0]) ?? false
            }
        }
    }

    /// Detail and minutes of rescored days, sleep-need values that moved with them, and cursors, in one transaction.
    /// A day with nil detail has no result (any more).
    public func writeDayExtras(deviceId: String, days: [(day: String, detail: SummaryDetail?, minutes: DayMinutes?)],
                               sleepNeed: [String: [String: Double]] = [:], cursors: [String: Int] = [:]) async throws {
        try syncWrite { db in
            for d in days {
                if let detail = d.detail { try Self.writeDetail(db, deviceId: deviceId, day: d.day, detail) } else {
                    try db.execute(sql: "DELETE FROM summaryDetail WHERE deviceId = ? AND day = ?", arguments: [deviceId, d.day])
                }
                try Self.writeMinutes(db, deviceId: deviceId, day: d.day, d.minutes)
            }
            for (day, values) in sleepNeed { try Self.refreshSleepNeed(db, deviceId: deviceId, day: day, values: values) }
            for (name, value) in cursors {
                try db.execute(sql: "INSERT OR REPLACE INTO cursors (name, value) VALUES (?, ?)", arguments: [name, value])
            }
        }
    }

    // MARK: Mac side of the handoff

    /// Full derived days in [fromDay, toDay] for `deviceId` (e.g. `my-whoop-noop`), oldest first.
    public func dayArchives(deviceId: String, fromDay: String, toDay: String) async throws -> [DayArchive] {
        try syncRead { db in
            let states = try Self.scoreStates(db, deviceId: deviceId)
            return try String.fetchAll(db, sql: "SELECT day FROM dailyMetric WHERE deviceId = ? AND day >= ? AND day <= ? ORDER BY day",
                                       arguments: [deviceId, fromDay, toDay])
                .map { try Self.archive(db, deviceId: deviceId, day: $0, state: states[$0]) }
        }
    }

    /// Baseline inputs of up to `limit` days before `day`, oldest first: HRV, resting HR, breathing rate, SpO2, skin
    /// temperature, sleep total, their provenance, and the main sleep's times. The newest `ledgerNights` also keep their
    /// stages, naps, NOOP workouts and session loads.
    public func baselineArchives(deviceId: String, before day: String, limit: Int) async throws -> [DayArchive] {
        let ledgerFrom = Self.day(day, plus: -PhoneRetention.ledgerNights)
        return try syncRead { db in
            let states = try Self.scoreStates(db, deviceId: deviceId)
            return try String.fetchAll(db, sql: "SELECT day FROM dailyMetric WHERE deviceId = ? AND day < ? ORDER BY day DESC LIMIT ?",
                                       arguments: [deviceId, day, limit])
                .reversed().map { try Self.archive(db, deviceId: deviceId, day: $0, state: states[$0]).reduced(ledger: $0 >= ledgerFrom) }
        }
    }

    // MARK: Phone side

    /// Installs days from the Mac under `deviceId`. Atomic. Returns the days written. Left alone:
    /// - a day still open here and scored here, unless the Mac recorded more than 10 minutes that this phone's stored
    ///   minutes lack (the strap was connected to the Mac; if the phone does have that data, its next run takes the day back);
    /// - a full day, when only its baseline inputs arrive;
    /// - any stored day the Mac has no result for.
    @discardableResult
    public func installDayArchives(_ days: [DayArchive], deviceId: String, openDays: Set<String>) async throws -> [String] {
        try syncWrite { db in
            let states = try Self.scoreStates(db, deviceId: deviceId)
            var written: [String] = []
            for a in days where a.daily != nil {
                let state = states[a.day]
                if a.baselineOnly == true {
                    let full = try state.map { !DayOrigin.isBaseline($0.algorithmKey) }
                        ?? (Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM dailyMetric WHERE deviceId = ? AND day = ?)",
                                          arguments: [deviceId, a.day]) ?? false)
                    if full { continue }
                } else if openDays.contains(a.day), DayOrigin.isLocal(state), state?.hasResult == true {
                    guard let mine = try Self.minutes(db, deviceId: deviceId, day: a.day),
                          (a.minutes?.recordedMinutes(missingFrom: mine) ?? 0) > 10 else { continue }
                }
                try Self.replaceDay(db, deviceId: deviceId, with: a, old: state, key: a.originKey)
                written.append(a.day)
            }
            return written.sorted()
        }
    }

    /// Makes the imported workouts of `deviceId` starting in [from, to) exactly `rows`: one deleted on the Mac goes here too.
    /// Atomic. NOOP's own detections (`-noop`) are not imports and are never touched.
    public func replaceImportedWorkouts(_ rows: [WorkoutRow], deviceId: String, from: Int, to: Int) async throws {
        guard !deviceId.hasSuffix("-noop") else { return }
        try syncWrite { db in
            try db.execute(sql: "DELETE FROM workout WHERE deviceId = ? AND startTs >= ? AND startTs < ?", arguments: [deviceId, from, to])
            _ = try Self.upsertWorkoutRows(db, rows, deviceId: deviceId)
        }
    }

    public func rawFloor() async throws -> Int? { try syncRead { db in try Self.rawFloor(db) } }

    /// First heart-rate second stored for `deviceId`.
    public func oldestHRSampleTs(deviceId: String) async throws -> Int? {
        try syncRead { db in try Int.fetchOne(db, sql: "SELECT MIN(ts) FROM hrSample WHERE deviceId = ?", arguments: [deviceId]) }
    }

    /// Whole minutes since 1970 in [from, to) holding a heart rate.
    public func recordedHRMinutes(deviceId: String, from: Int, to: Int) async throws -> Set<Int> {
        try syncRead { db in
            try Int.fetchSet(db, sql: "SELECT DISTINCT ts / 60 FROM hrSample WHERE deviceId = ? AND ts >= ? AND ts < ?",
                             arguments: [deviceId, from, to])
        }
    }

    /// Deletes confirmed batches that end before `keepFrom` and raises the raw floor in the same transaction as each
    /// batch. Unconfirmed rows are never touched. Returns rows deleted.
    @discardableResult
    public func releaseConfirmedRaw(keepFrom: Int, now: Date = Date()) async throws -> Int {
        let stamp = Int(now.timeIntervalSince1970), tailBefore = keepFrom - PhoneRetention.tailS
        let trusted = "receiptedAt IS NOT NULL AND receiptArchiveId = (SELECT archiveId FROM syncCurrentArchive WHERE id = 1) "
            + "AND receiptGeneration = (SELECT generation FROM syncCurrentArchive WHERE id = 1)"
        let candidates = try syncRead { db in
            try Int64.fetchAll(db, sql: """
                SELECT sequence FROM syncOutbox WHERE deletedAt IS NULL AND \(trusted) AND (tsHi IS NULL OR tsHi < ?) ORDER BY sequence
                """, arguments: [keepFrom])
        }
        var deleted = 0
        for sequence in candidates {
            deleted += try syncWrite { db in
                // Checked again inside: a receipt can be withdrawn between batches.
                guard let row = try Row.fetchOne(db, sql: "SELECT * FROM syncOutbox WHERE sequence = ? AND deletedAt IS NULL AND \(trusted)",
                                                 arguments: [sequence]) else { return 0 }
                let meta = try Self.meta(row)
                var lo: Int? = row["tsLo"], hi: Int? = row["tsHi"]
                if hi == nil {
                    // Once per batch: its rows never change. A strap clock error can date rows ahead of their batch.
                    for (table, r) in meta.ranges where table != "syncUndecoded" {
                        let span = try Row.fetchOne(db, sql: """
                            SELECT MIN(ts) AS a, MAX(ts) AS b FROM \(table) WHERE rowid BETWEEN ? AND ? AND deviceId = ? AND ts <= ?
                            """, arguments: [r.lo, r.hi, meta.deviceId, meta.createdAt + 86_400])
                        if let a: Int = span?["a"] { lo = min(lo ?? a, a) }
                        if let b: Int = span?["b"] { hi = max(hi ?? b, b) }
                    }
                    try db.execute(sql: "UPDATE syncOutbox SET tsLo = ?, tsHi = ? WHERE sequence = ?", arguments: [lo, hi, sequence])
                }
                guard (hi ?? meta.createdAt) < keepFrom else { return 0 }
                let tailToo = (hi ?? meta.createdAt) < tailBefore
                let n = try Self.deleteRows(db, meta, tables: Self.outboxTables.filter { tailToo || !Self.tailTables.contains($0) })
                try db.execute(sql: "UPDATE syncOutbox SET deletedAt = ?, tailDeletedAt = ? WHERE sequence = ?",
                               arguments: [stamp, tailToo ? stamp : nil, sequence])
                if let hi { try Self.raiseRawFloor(db, to: hi + 1) }
                return n
            }
            await Task.yield()   // saving strap data waits for one batch at most
        }
        deleted += try syncWrite { db in
            var n = 0
            for row in try Row.fetchAll(db, sql: """
                SELECT * FROM syncOutbox WHERE deletedAt IS NOT NULL AND tailDeletedAt IS NULL AND COALESCE(tsHi, createdAt) < ?
                """, arguments: [tailBefore]) {
                let meta = try Self.meta(row)
                n += try Self.deleteRows(db, meta, tables: Self.tailTables)
                try db.execute(sql: "UPDATE syncOutbox SET tailDeletedAt = ? WHERE sequence = ?", arguments: [stamp, meta.sequence])
            }
            return n
        }
        // Best effort: a reader on another handle can hold the log; the next release tries again.
        if deleted > 0 { try? await checkpointWAL() }
        return deleted
    }

    /// Shrinks derived days before `keepDay` to baseline inputs, drops nights beyond `PhoneRetention.baselineNights`,
    /// and drops cached Mac summaries before `keepDay`. Never touches raw rows.
    public func pruneDerived(deviceId: String, keepDay: String) async throws {
        let ledgerFrom = Self.day(keepDay, plus: -PhoneRetention.ledgerNights)
        try syncWrite { db in
            let states = try Self.scoreStates(db, deviceId: deviceId)
            let old = try String.fetchAll(db, sql: "SELECT day FROM dailyMetric WHERE deviceId = ? AND day < ? ORDER BY day DESC",
                                          arguments: [deviceId, keepDay])
            for (i, day) in old.enumerated() {
                let state = states[day]
                if i >= PhoneRetention.baselineNights {
                    try Self.clearDay(db, deviceId: deviceId, day: day, range: Self.range(state, day: day))
                    continue
                }
                let ledger = day >= ledgerFrom, key = ledger ? DayOrigin.ledger : DayOrigin.baseline
                if state?.algorithmKey == key || state?.algorithmKey == DayOrigin.baseline { continue }
                let a = try Self.archive(db, deviceId: deviceId, day: day, state: state).reduced(ledger: ledger)
                try Self.replaceDay(db, deviceId: deviceId, with: a, old: state, key: key)
            }
            // Days that never had a result, and leftovers of days that lost theirs.
            for t in ["dayScoreState", "summaryDetail", "dayMinutes", "metricSeries", "metricProvenance", "loadRecord"] {
                try db.execute(sql: """
                    DELETE FROM \(t) WHERE deviceId = ? AND day < ? AND day NOT IN (SELECT day FROM dailyMetric WHERE deviceId = ?)
                    """, arguments: [deviceId, keepDay, deviceId])
            }
            // The highest revision stays as an empty marker: it is what the phone asks the Mac to continue from.
            if let top = try Row.fetchOne(db, sql: "SELECT day, revision FROM scoreCache ORDER BY revision DESC LIMIT 1") {
                let day: String = top["day"]
                try db.execute(sql: "DELETE FROM scoreCache WHERE day < ? AND day != ?", arguments: [keepDay, day])
                if day < keepDay {
                    let marker = DailySummary(day: day, revision: top["revision"], changedAt: 0, values: [:], coverage: [:], removed: true)
                    try db.execute(sql: "UPDATE scoreCache SET payloadJSON = ? WHERE day = ?",
                                   arguments: [String(decoding: try JSONEncoder().encode(marker), as: UTF8.self), day])
                }
            }
        }
    }

    /// The days to show, oldest first, from `fromDay` on. A day scored here wins while open; once settled the Mac's wins.
    /// Nights reduced to baseline inputs are included with the few values they keep and without minutes.
    public func phoneDays(deviceId: String, fromDay: String, openDays: Set<String>) async throws -> [PhoneDay] {
        try syncRead { db in
            let local = try Self.summaryContents(db, deviceId: deviceId, fromDay: fromDay)
            let states = try Self.scoreStates(db, deviceId: deviceId)
            let cached = Dictionary(uniqueKeysWithValues: try Self.cached(db, fromDay: fromDay).map { ($0.day, $0) })
            return try Set(local.keys).union(cached.keys).sorted().map { day in
                let state = states[day], open = openDays.contains(day), mine = DayOrigin.isLocal(state)
                let sleep = local[day] == nil ? [] : try Self.sleep(db, deviceId: deviceId, range: Self.range(state, day: day))
                let minutes = try Self.minutes(db, deviceId: deviceId, day: day)
                if let c = cached[day], !(open && mine && local[day] != nil) {
                    // Keys an installed day has and the summary lacks still come from the Mac.
                    let extra = state?.algorithmKey == DayOrigin.mac ? local[day]?.values ?? [:] : [:]
                    let s = DailySummary(day: day, revision: c.revision, changedAt: c.changedAt, values: c.values.merging(extra) { a, _ in a },
                                         coverage: c.coverage, removed: false, workouts: c.workouts)
                    return PhoneDay(summary: s, origin: .mac, open: open, sleep: sleep, minutes: minutes)
                }
                let c = local[day]!
                return PhoneDay(summary: DailySummary(day: day, revision: 0, changedAt: state?.scoredAt ?? 0, values: c.values,
                                                      coverage: c.coverage, removed: false, workouts: c.workouts),
                                origin: mine ? .phone : .mac, open: open, sleep: sleep, minutes: minutes)
            }
        }
    }

    /// How far two devices may differ before it counts: rounding, not a rule of its own. Anything not listed is minutes.
    static let parityTolerance: [String: Double] = [
        "recovery": 1, "strain": 0.1, "sleepExertionStrain": 0.1, "avgHrv": 0.5, "maxHrv": 0.5, "respRateBpm": 0.3, "spo2Pct": 1,
        "skinTempDevC": 0.1, "efficiency": 1, "sleepPerformance": 1, "sleepExertionCoverage": 0.02, "kcal": 10, "steps": 10,
        "restingHr": 1, "avgHr": 1, "maxHr": 1, "minHr": 1, "sleepStartTs": 60, "sleepEndTs": 60, "exerciseCount": 0,
        "sleepDebtCoveredNights": 0, "sleepNeedModel": 0, "stepsPartial": 0, "sleepUtcOffsetMin": 0
    ]

    /// Local results against the Mac's cached summaries, for days that have both, newest first. A day that wasn't over when
    /// it was scored here is left out: the Mac sees its latest data only at the next sync.
    public func scoreParity(deviceId: String, fromDay: String) async throws -> [ScoreParity] {
        try syncRead { db in
            let local = try Self.summaryContents(db, deviceId: deviceId, fromDay: fromDay)
            let states = try Self.scoreStates(db, deviceId: deviceId)
            let macs = try Self.cached(db, fromDay: fromDay)
            // A key one side never reports is an older app, not a different result.
            let macKeys = Set(macs.flatMap(\.values.keys)), myKeys = Set(local.values.flatMap(\.values.keys))
            return macs.reversed().compactMap { mac in
                guard let mine = local[mac.day], let s = states[mac.day], DayOrigin.isLocal(s),
                      s.finalized || (s.scoredAt ?? 0) >= s.rangeEnd else { return nil }
                let differences = Set(mine.values.keys).union(mac.values.keys).sorted().compactMap { key -> ScoreParity.Difference? in
                    let a = mine.values[key], b = mac.values[key]
                    if let a, let b { if abs(a - b) <= (Self.parityTolerance[key] ?? 1) + 1e-6 { return nil } }
                    else if !(macKeys.contains(key) && myKeys.contains(key)) { return nil }
                    return .init(key: key, phone: a, mac: b)
                }
                return ScoreParity(day: mac.day, differences: differences)
            }
        }
    }

    public func phoneRawStatus(deviceId: String) async throws -> PhoneRawStatus {
        let raw = deviceId.hasSuffix("-noop") ? String(deviceId.dropLast(5)) : deviceId
        return try syncRead { db in
            var rows: [String: Int] = [:]
            // From rowids, not by counting: millions of rows would hold up scoring and saving. Rows go oldest first, so the
            // range has almost no holes.
            for t in Self.outboxTables {
                rows[t] = try Int.fetchOne(db, sql: "SELECT (SELECT MAX(rowid) FROM \(t)) - (SELECT MIN(rowid) FROM \(t)) + 1") ?? 0
            }
            let states = try Self.scoreStates(db, deviceId: raw + "-noop").values.filter(\.hasResult)
            let nights = states.filter { DayOrigin.isBaseline($0.algorithmKey) }.count
            return PhoneRawStatus(rowsByTable: rows, rawFloor: try Self.rawFloor(db),
                                  newestHR: try Int.fetchOne(db, sql: "SELECT MAX(ts) FROM hrSample WHERE deviceId = ?", arguments: [raw]),
                                  derivedDays: states.count - nights, baselineNights: nights)
        }
    }

    // MARK: helpers

    static let tailTables = ["event", "battery", "stepCounterSample"]

    static func rawFloor(_ db: Database) throws -> Int? { try Int.fetchOne(db, sql: "SELECT floor FROM rawFloor WHERE id = 1") }

    /// The floor only ever rises.
    static func raiseRawFloor(_ db: Database, to ts: Int) throws {
        try db.execute(sql: "INSERT INTO rawFloor (id, floor) VALUES (1, ?) ON CONFLICT(id) DO UPDATE SET floor = MAX(floor, excluded.floor)",
                       arguments: [ts])
    }

    /// Deletes a batch's rows in `tables`, keeping each table's newest row so rowids never restart below a claimed range.
    static func deleteRows(_ db: Database, _ meta: OutboxBatchMeta, tables: [String]) throws -> Int {
        var n = 0
        for table in tables {
            guard let r = meta.ranges[table] else { continue }
            if table == "syncUndecoded" {
                try db.execute(sql: "DELETE FROM syncUndecoded WHERE id BETWEEN ? AND ?", arguments: [r.lo, r.hi])
            } else {
                try db.execute(sql: """
                    DELETE FROM \(table) WHERE rowid BETWEEN ? AND ? AND deviceId = ? AND rowid < (SELECT MAX(rowid) FROM \(table))
                    """, arguments: [r.lo, r.hi, meta.deviceId])
            }
            n += db.changesCount
        }
        return n
    }

    static func writeMinutes(_ db: Database, deviceId: String, day: String, _ m: DayMinutes?) throws {
        guard let m else {
            try db.execute(sql: "DELETE FROM dayMinutes WHERE deviceId = ? AND day = ?", arguments: [deviceId, day])
            return
        }
        try db.execute(sql: "INSERT OR REPLACE INTO dayMinutes (deviceId, day, startTs, bpm) VALUES (?, ?, ?, ?)",
                       arguments: [deviceId, day, m.start, Data(m.bpm)])
    }

    static func minutes(_ db: Database, deviceId: String, day: String) throws -> DayMinutes? {
        try Row.fetchOne(db, sql: "SELECT startTs, bpm FROM dayMinutes WHERE deviceId = ? AND day = ?", arguments: [deviceId, day])
            .map { DayMinutes(start: $0["startTs"], bpm: [UInt8]($0["bpm"] as Data)) }
    }

    static func cached(_ db: Database, fromDay: String) throws -> [DailySummary] {
        try String.fetchAll(db, sql: "SELECT payloadJSON FROM scoreCache WHERE day >= ? ORDER BY day", arguments: [fromDay])
            .compactMap { try? JSONDecoder().decode(DailySummary.self, from: Data($0.utf8)) }
            .filter { !$0.removed }
    }

    static func sleep(_ db: Database, deviceId: String, range: (from: Int, to: Int)) throws -> [CachedSleepSession] {
        try Row.fetchAll(db, sql: "SELECT * FROM sleepSession WHERE deviceId = ? AND endTs >= ? AND endTs < ? ORDER BY startTs",
                         arguments: [deviceId, range.from, range.to]).map {
            CachedSleepSession(startTs: $0["startTs"], endTs: $0["endTs"], efficiency: $0["efficiency"], restingHr: $0["restingHr"],
                               avgHrv: $0["avgHrv"], stagesJSON: $0["stagesJSON"], kind: $0["kind"], sessionId: $0["sessionId"],
                               reason: $0["reason"], confidence: $0["confidence"])
        }
    }

    /// The span a day was scored over; a row from before that was recorded falls back to this device's own calendar day.
    static func range(_ s: DayScoreRow?, day: String) -> (from: Int, to: Int) {
        if let s, s.rangeEnd > s.rangeStart { return (s.rangeStart, s.rangeEnd) }
        guard let p = dayParts(day) else { return (0, 0) }
        let c = Calendar.current
        guard let start = c.date(from: p), let end = c.date(byAdding: .day, value: 1, to: start) else { return (0, 0) }
        return (Int(start.timeIntervalSince1970), Int(end.timeIntervalSince1970))
    }

    private static func dayParts(_ day: String) -> DateComponents? {
        let p = day.split(separator: "-").compactMap { Int($0) }
        return p.count == 3 ? DateComponents(year: p[0], month: p[1], day: p[2]) : nil
    }

    /// Date-label arithmetic, no time zone involved.
    static func day(_ day: String, plus n: Int) -> String {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let p = dayParts(day), let d = c.date(from: p), let e = c.date(byAdding: .day, value: n, to: d) else { return day }
        let q = c.dateComponents([.year, .month, .day], from: e)
        return String(format: "%04d-%02d-%02d", q.year!, q.month!, q.day!)
    }

    static func archive(_ db: Database, deviceId: String, day: String, state: DayScoreRow?) throws -> DayArchive {
        let r = range(state, day: day), key: StatementArguments = [deviceId, day]
        let daily = try Row.fetchOne(db, sql: "SELECT * FROM dailyMetric WHERE deviceId = ? AND day = ?", arguments: key).map {
            DailyMetric(day: $0["day"], totalSleepMin: $0["totalSleepMin"], efficiency: $0["efficiency"], deepMin: $0["deepMin"],
                        remMin: $0["remMin"], lightMin: $0["lightMin"], disturbances: $0["disturbances"], restingHr: $0["restingHr"],
                        avgHrv: $0["avgHrv"], recovery: $0["recovery"], strain: $0["strain"], exerciseCount: $0["exerciseCount"],
                        spo2Pct: $0["spo2Pct"], skinTempDevC: $0["skinTempDevC"], respRateBpm: $0["respRateBpm"])
        }
        let workouts = try Row.fetchAll(db, sql: "SELECT * FROM workout WHERE deviceId = ? AND startTs >= ? AND startTs < ? ORDER BY startTs, sport",
                                        arguments: [deviceId, r.from, r.to]).map {
            WorkoutRow(startTs: $0["startTs"], endTs: $0["endTs"], sport: $0["sport"], source: $0["source"], durationS: $0["durationS"],
                       energyKcal: $0["energyKcal"], avgHr: $0["avgHr"], maxHr: $0["maxHr"], strain: $0["strain"],
                       distanceM: $0["distanceM"], zonesJSON: $0["zonesJSON"], notes: $0["notes"])
        }
        let series = try Row.fetchAll(db, sql: "SELECT key, value FROM metricSeries WHERE deviceId = ? AND day = ? ORDER BY key", arguments: key)
            .map { MetricPoint(day: day, key: $0["key"], value: $0["value"]) }
        let loads = try Row.fetchAll(db, sql: "SELECT * FROM loadRecord WHERE deviceId = ? AND day = ? ORDER BY scope, startTs", arguments: key).map {
            LoadRecordRow(day: day, scope: $0["scope"], startTs: $0["startTs"], algorithmVersion: $0["algorithmVersion"], payload: $0["payload"])
        }
        return DayArchive(day: day, daily: daily, sleep: try sleep(db, deviceId: deviceId, range: r), workouts: workouts, series: series,
                          provenance: try provenanceRows(db, deviceId: deviceId, from: day, to: day), loads: loads,
                          detail: try detail(db, deviceId: deviceId, day: day), minutes: try minutes(db, deviceId: deviceId, day: day),
                          rangeStart: r.from, rangeEnd: r.to)
    }

    static func clearDay(_ db: Database, deviceId: String, day: String, range r: (from: Int, to: Int)) throws {
        for t in derivedDayTables + ["summaryDetail", "dayMinutes"] {
            try db.execute(sql: "DELETE FROM \(t) WHERE deviceId = ? AND day = ?", arguments: [deviceId, day])
        }
        try db.execute(sql: "DELETE FROM sleepSession WHERE deviceId = ? AND endTs >= ? AND endTs < ?", arguments: [deviceId, r.from, r.to])
        try db.execute(sql: "DELETE FROM workout WHERE deviceId = ? AND startTs >= ? AND startTs < ?", arguments: [deviceId, r.from, r.to])
    }

    static func replaceDay(_ db: Database, deviceId: String, with a: DayArchive, old: DayScoreRow?, key: String) throws {
        let r = a.rangeStart.flatMap { s in a.rangeEnd.map { (from: s, to: $0) } } ?? range(old, day: a.day)
        if let old { try clearDay(db, deviceId: deviceId, day: a.day, range: range(old, day: a.day)) }
        try clearDay(db, deviceId: deviceId, day: a.day, range: r)
        if let d = a.daily { _ = try upsertDailyMetricRows(db, [d], deviceId: deviceId) }
        _ = try upsertSleepSessionRows(db, a.sleep, deviceId: deviceId)
        _ = try upsertWorkoutRows(db, a.workouts, deviceId: deviceId)
        _ = try upsertMetricSeriesRows(db, a.series, deviceId: deviceId)
        try upsertProvenanceRows(db, a.provenance, deviceId: deviceId)
        for l in a.loads {
            try db.execute(sql: "INSERT OR REPLACE INTO loadRecord (deviceId, day, scope, startTs, algorithmVersion, payload) VALUES (?, ?, ?, ?, ?, ?)",
                           arguments: [deviceId, l.day, l.scope, l.startTs, l.algorithmVersion, l.payload])
        }
        if let d = a.detail { try writeDetail(db, deviceId: deviceId, day: a.day, d) }
        try writeMinutes(db, deviceId: deviceId, day: a.day, a.minutes)
        try writeScoreState(db, DayScoreRow(day: a.day, algorithmKey: key, configKey: "", inputRevision: 0, calibrationKey: "",
                                            baselineKey: "", knownSessionsKey: "", rangeStart: r.from, rangeEnd: r.to, finalized: true,
                                            hasResult: a.daily != nil, scoredAt: old?.scoredAt), deviceId: deviceId)
    }
}

/// One batch as each side knows it. The Mac writes a batch's rows and its receipt in one transaction, so a matching entry
/// proves that the rows are there.
public struct BatchStamp: Equatable, Codable, Sendable {
    public let sequence: Int64
    public let batchId: String
    public let digest: String
    public init(sequence: Int64, batchId: String, digest: String) { self.sequence = sequence; self.batchId = batchId; self.digest = digest }
}

public struct InventoryOutcome: Equatable, Sendable {
    /// Batches the phone thought confirmed but the Mac doesn't have: queued again.
    public var requeued = 0
    /// Batches the Mac already had without the phone knowing: confirmed without sending them again.
    public var alreadyThere = 0
    /// Batches the Mac lacks whose rows are gone from this phone.
    public var newlyPossiblyLost = 0
    public init() {}
}

extension WhoopStore {
    /// Phone: every sealed batch this phone has cut, oldest first (deleted ones included).
    public func outboxStamps() async throws -> [BatchStamp] {
        try syncRead { db in
            try Row.fetchAll(db, sql: "SELECT sequence, batchId, digest FROM syncOutbox WHERE digest IS NOT NULL ORDER BY sequence")
                .map { BatchStamp(sequence: $0["sequence"], batchId: $0["batchId"], digest: $0["digest"]) }
        }
    }

    /// Mac: the receipts held for the phone `sourceId`, under the current archive identity. One from before a restore is
    /// stamped again: its rows were restored with it (same transaction), so this archive does hold the batch.
    public func syncReceipts(sourceId: String) async throws -> [SyncReceiptRow] {
        try durableWrite { db in
            let id = try Self.archiveIdentity(db)
            try db.execute(sql: """
                UPDATE syncReceipt SET archiveId = ?, generation = ? WHERE sourceId = ? AND (archiveId != ? OR generation != ?)
                """, arguments: [id.archiveId, id.generation, sourceId, id.archiveId, id.generation])
            return try Row.fetchAll(db, sql: "SELECT * FROM syncReceipt WHERE sourceId = ? ORDER BY sequence", arguments: [sourceId]).map {
                SyncReceiptRow(batchId: $0["batchId"], sourceId: $0["sourceId"], sequence: $0["sequence"], digest: $0["digest"],
                               archiveId: $0["archiveId"], generation: $0["generation"], committedAt: $0["committedAt"])
            }
        }
    }

    /// Phone: brings the outbox in line with what the Mac says it holds. `receipts` maps sequence → encoded receipt that
    /// was already checked against the batch's id and digest. Atomic. An answer from an older generation than the phone
    /// already trusts changes nothing.
    public func reconcileOutbox(archive: SyncArchiveRef, receipts: [Int64: String], now: Date = Date()) async throws -> InventoryOutcome {
        try syncWrite { db in
            var out = InventoryOutcome()
            let current = try Self.currentArchive(db)
            if let c = current, c.archiveId == archive.archiveId, archive.generation < c.generation { return out }
            if current != archive {
                try db.execute(sql: """
                    INSERT INTO syncCurrentArchive (id, archiveId, generation) VALUES (1, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET archiveId = excluded.archiveId, generation = excluded.generation
                    """, arguments: [archive.archiveId, archive.generation])
            }
            for row in try Row.fetchAll(db, sql: """
                SELECT sequence, receiptedAt, receiptArchiveId, receiptGeneration, deletedAt, possiblyLost FROM syncOutbox
                """) {
                let sequence: Int64 = row["sequence"]
                let confirmed = (row["receiptedAt"] as Int?) != nil, deleted = (row["deletedAt"] as Int?) != nil
                if let json = receipts[sequence] {
                    if !confirmed { out.alreadyThere += 1 }
                    let same = confirmed && row["receiptArchiveId"] == archive.archiveId && row["receiptGeneration"] == archive.generation
                    if same && !(row["possiblyLost"] as Bool) { continue }
                    try db.execute(sql: """
                        UPDATE syncOutbox SET receiptJSON = ?, receiptedAt = COALESCE(receiptedAt, ?), receiptArchiveId = ?,
                               receiptGeneration = ?, possiblyLost = 0 WHERE sequence = ?
                        """, arguments: [json, Int(now.timeIntervalSince1970), archive.archiveId, archive.generation, sequence])
                } else if deleted {
                    guard !(row["possiblyLost"] as Bool) else { continue }
                    try db.execute(sql: "UPDATE syncOutbox SET possiblyLost = 1 WHERE sequence = ?", arguments: [sequence])
                    out.newlyPossiblyLost += 1
                } else if confirmed {
                    try db.execute(sql: """
                        UPDATE syncOutbox SET receiptJSON = NULL, receiptedAt = NULL, receiptArchiveId = NULL, receiptGeneration = NULL
                        WHERE sequence = ?
                        """, arguments: [sequence])
                    out.requeued += 1
                }
            }
            return out
        }
    }
}
