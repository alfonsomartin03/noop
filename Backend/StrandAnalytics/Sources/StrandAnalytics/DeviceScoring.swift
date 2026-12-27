import Foundation
import WhoopProtocol
import WhoopStore

// DeviceScoring.swift — the one scoring pass both devices run: `IncrementalScorer`, then each rescored day's detail
// numbers and chart minutes. The iPhone and the Mac must call this with the same inputs to get the same results.

/// The profile values and corrections a score depends on. Either device may edit the profile; the newest edit wins.
public struct ScoringProfile: Equatable, Codable, Sendable {
    public var age: Int
    public var sex: String
    public var weightKg: Double
    public var heightCm: Double
    /// 0 = estimated from age.
    public var hrMaxOverride: Int
    /// Five custom zone cutoffs; nil = automatic.
    public var zoneCutoffs: [Int]?
    /// Unix seconds; age follows it when set.
    public var birthDate: Double?
    /// False until the user entered an age or birth date: sleep need must not run on the fallback age.
    public var ageEntered: Bool
    /// Unix seconds of the last edit; 0 = never edited (defaults), which loses to any real edit.
    public var updatedAt: Double
    /// Fields the user set, by name; nil = unknown. Decides which device's value wins, never a score.
    public var entered: [String]?
    public init(age: Int = 30, sex: String = "male", weightKg: Double = 75, heightCm: Double = 178, hrMaxOverride: Int = 0,
                zoneCutoffs: [Int]? = nil, birthDate: Double? = nil, ageEntered: Bool = false, updatedAt: Double = 0,
                entered: [String]? = nil) {
        self.age = age; self.sex = sex; self.weightKg = weightKg; self.heightCm = heightCm
        self.hrMaxOverride = hrMaxOverride; self.zoneCutoffs = zoneCutoffs; self.birthDate = birthDate
        self.ageEntered = ageEntered; self.updatedAt = updatedAt; self.entered = entered
    }
    public var body: UserProfile { UserProfile(weightKg: weightKg, heightCm: heightCm, age: Double(age), sex: sex) }
    public var declaredMaxHR: Double? { hrMaxOverride > 0 ? Double(hrMaxOverride) : nil }
    public var zoneScheme: HRZoneScheme { HRZoneScheme(persisted: zoneCutoffs) }
    /// Age for sleep need: only a declared one, never the fallback.
    public func sleepNeedAge(now: Int) -> Int? {
        if let birthDate {
            return Calendar.current.dateComponents([.year], from: Date(timeIntervalSince1970: birthDate),
                                                   to: Date(timeIntervalSince1970: TimeInterval(now))).year
        }
        return ageEntered ? age : nil
    }
}

public struct DeviceScoringOutcome: Equatable, Sendable {
    /// Days recomputed, oldest first, and why (`RecomputeReason` raw values).
    public var recomputed: [String] = []
    public var reasons: [String: String] = [:]
    /// Kept days whose raw data is complete here, so this device can (re)compute them.
    public var openDays: Set<String> = []
    /// Raw rows before this second serve none of the 10 kept days: the oldest kept day's start less its 16 h of context.
    public var keepFrom: Int = 0
    public var algorithmKey: String = ""
    public var seconds: Double = 0
    public init() {}
}

public enum DeviceScoring {
    /// Bump when scoring rules change. See `IntelligenceEngine` history: v6 (#113) stores per-BPM seconds.
    public static let version = 6

    /// Every version behind a score, without this device's own re-score count: equal on two devices means equal rules.
    public static var algorithmKey: String { IncrementalScorer.algorithmKey(scoringVersion: version, generation: 0) }

    /// Days committed at once while catching up, so an interrupted first run keeps what it finished.
    static let batchDays = 3
    /// Minutes the Mac may have recorded that this phone lacks before the Mac's day counts as the fuller one.
    static let missingMinutesAllowed = 5

    /// One pass on the iPhone: score what changed among days whose raw data is complete here (`rawFloor`), then rebuild
    /// detail and minutes of the rescored days. Never recomputes, blanks or deletes a settled day.
    public static func runOnPhone(store: WhoopStore, rawId: String, profile: ScoringProfile, now: Int) async throws -> DeviceScoringOutcome {
        let began = Date()
        ZoneTimeline.shared.refreshFromSystem()
        let computedId = rawId + "-noop"
        var out = DeviceScoringOutcome()
        out.algorithmKey = algorithmKey

        var kept: [(day: String, from: Int, to: Int)] = []
        var cursor = now
        for _ in 0..<PhoneRetention.days {
            let day = AnalyticsEngine.dayString(cursor)
            guard let r = ZoneTimeline.shared.dayRange(day) else { break }
            kept.append((day, r.from, r.to))
            cursor = r.from - 1
        }
        guard let oldest = kept.last else { return out }
        out.keepFrom = oldest.from - IncrementalScorer.contextBeforeS

        let states = try await store.dayScoreStates(deviceId: computedId)
        let floor = try await store.rawFloor() ?? Int.min
        out.openDays = try await openDays(kept, store: store, rawId: rawId, computedId: computedId, states: states, floor: floor)

        // Dates scored here that the calendar no longer has (a corrected zone): their raw data is here, so they may go.
        let today = kept[0].day
        let gone = states.values.filter {
            DayOrigin.isLocal($0) && $0.rangeStart - IncrementalScorer.contextBeforeS >= floor
                && ($0.day > today || ZoneTimeline.shared.dayRange($0.day) == nil)
        }.map(\.day)

        var request = ScoringRequest(rawId: rawId, profile: profile.body, maxHROverride: profile.declaredMaxHR, scoringVersion: version,
                                     now: now, maxDays: PhoneRetention.days, maxRecomputedDays: batchDays,
                                     computableDays: out.openDays.union(gone))
        var done: Set<String> = []
        for round in 0... {
            // Data arriving meanwhile can make finished days due again: after a full round, take the rest at once.
            if round > PhoneRetention.days / batchDays { request.maxRecomputedDays = nil }
            let r = try await IncrementalScorer.run(store: store, request: request)
            done.formUnion(r.recomputed)
            out.reasons.merge(r.reasons.mapValues(\.rawValue)) { a, _ in a }
            if r.remaining == 0 { break }
        }
        out.recomputed = done.sorted()

        // Details depend on more than the day's score: zones, labels, imported workouts, and whether sleep need applies.
        let pendingKey = IncrementalScorer.detailsPendingCursor(computedId), configKey = "score.detailConfig." + computedId
        let config = try await detailConfig(store: store, rawId: rawId, profile: profile, from: oldest.from, now: now)
        let pending = try await store.cursor(pendingKey) == 1, savedConfig = try await store.cursor(configKey)
        let open = kept.map(\.day).filter(out.openDays.contains)
        // Pending with nothing scored now = the last run stopped between scores and details.
        var rebuild = savedConfig != config || (pending && done.isEmpty) ? Set(open) : done.intersection(open)
        rebuild.formUnion(try await store.daysMissingExtras(deviceId: computedId, days: open))
        if pending || !rebuild.isEmpty || savedConfig != config {
            try await writeExtras(store: store, rawId: rawId, days: rebuild.sorted(), sleepNeedDays: open, profile: profile, now: now,
                                  cursors: [pendingKey: 0, configKey: config])
        }
        out.seconds = Date().timeIntervalSince(began)
        return out
    }

    /// Kept days this phone may compute: raw data complete here, and no fuller result from the Mac.
    private static func openDays(_ kept: [(day: String, from: Int, to: Int)], store: WhoopStore, rawId: String, computedId: String,
                                 states: [String: DayScoreRow], floor: Int) async throws -> Set<String> {
        let first = try await store.oldestHRSampleTs(deviceId: rawId)
        let cached = Set(try await store.cachedSummaries(fromDay: kept.last!.day).map(\.day))
        var open: Set<String> = []
        for (i, k) in kept.enumerated() {
            let start = k.from - IncrementalScorer.contextBeforeS
            guard start >= floor else { continue }
            let state = states[k.day], complete = first.map { $0 <= start } ?? false
            // Scored here before: it stays this phone's.
            if DayOrigin.isLocal(state) { open.insert(k.day); continue }
            if state == nil {
                if complete || !cached.contains(k.day) { open.insert(k.day) }
                continue
            }
            // The Mac's day. The strap may have been connected to the Mac for part of it, and what it sent there never came
            // here: take the day over only if this phone has the minutes the Mac recorded, evening before included.
            guard let first, first < k.to, let mac = try await store.dayMinutes(deviceId: computedId, day: k.day) else {
                if complete, state?.algorithmKey != DayOrigin.mac { open.insert(k.day) }
                continue
            }
            let eve = i + 1 < kept.count ? try await store.dayMinutes(deviceId: computedId, day: kept[i + 1].day) : nil
            if eve == nil, !complete { continue }
            let here = try await store.recordedHRMinutes(deviceId: rawId, from: start, to: k.to)
            var missing = 0
            for m in [mac, eve].compactMap({ $0 }) {
                for (j, b) in m.bpm.enumerated() where b > 0 {
                    let t = m.start + j * 60
                    if t >= start, t < k.to, !here.contains(t / 60) { missing += 1 }
                }
            }
            if missing <= missingMinutesAllowed { open.insert(k.day) }
        }
        return open
    }

    private static func detailConfig(store: WhoopStore, rawId: String, profile: ScoringProfile, from: Int, now: Int) async throws -> Int {
        let imported = try await store.workouts(deviceId: rawId, from: from - 86_400, to: now + 86_400, limit: 5000)
        let parts = ["detail-v1", profile.zoneScheme.identity, "\(SleepNeed.supportsAge(profile.sleepNeedAge(now: now)))",
                     "\(try await store.workoutLabels())", "\(imported)"]
        return Int(bitPattern: UInt(IncrementalScorer.fingerprint(parts.joined(separator: "|")), radix: 16)!)
    }

    /// Rebuilds the detail numbers and chart minutes of `days` from the store. Used by both devices. Settled days (this
    /// phone no longer has their raw data, or the Mac sent them) are left as they are. Neighbouring days whose sleep need
    /// depends on these get their sleep-need values refreshed.
    public static func buildDetails(store: WhoopStore, rawId: String, days: [String], profile: ScoringProfile, now: Int) async throws {
        let states = try await store.dayScoreStates(deviceId: rawId + "-noop"), floor = try await store.rawFloor() ?? Int.min
        func mine(_ day: String) -> Bool {
            if let s = states[day], !DayOrigin.isLocal(s) { return false }
            guard let r = ZoneTimeline.shared.dayRange(day) else { return false }
            return r.from - IncrementalScorer.contextBeforeS >= floor
        }
        let build = Set(days).filter(mine)
        guard !build.isEmpty else { return }
        // A night changes the seven estimates whose window holds it, and the evening before it (the target it was slept to).
        let near = Set(build.flatMap { [SleepNeed.previousDate($0)].compactMap { $0 } + SleepNeed.affectedWakeDates($0) })
        try await writeExtras(store: store, rawId: rawId, days: build.sorted(), sleepNeedDays: near.filter(mine).sorted(), profile: profile, now: now)
    }

    /// The sleep-need values of a day's detail.
    public static func sleepNeedValues(day: String, nights: [String: Double], age: Int?, exertion: SleepNeed.Exertion = .init()) -> [String: Double] {
        guard let estimate = SleepNeed.estimate(endingOn: day, asleepByDay: nights, age: age,
                                                historicalExertion: exertion.historicalMinutes,
                                                upcomingExertion: exertion.upcomingMinutes(day)) else { return [:] }
        var values = [
            "sleepNeedModel": Double(SleepNeed.modelVersion),
            "sleepTargetMin": estimate.upcomingMin,
            "sleepBaselineMin": estimate.baseMin,
            "sleepCatchUpMin": estimate.catchUpMin,
            "sleepExertionMin": estimate.exertionMin,
            "sleepDebtCoveredNights": Double(estimate.coveredNights)
        ]
        values["sleepDebtMin"] = estimate.debtMin
        values["sleepDebtAfterTargetMin"] = estimate.debtAfterTargetMin
        if let effort = exertion.upcoming[day] {
            values["sleepExertionStrain"] = effort.strain
            values["sleepExertionCoverage"] = effort.coverage
        }
        return values
    }

    private static func writeExtras(store: WhoopStore, rawId: String, days: [String], sleepNeedDays: [String], profile: ScoringProfile,
                                    now: Int, cursors: [String: Int] = [:]) async throws {
        let computedId = rawId + "-noop", shared = ZoneTimeline.shared
        let spans = (days + sleepNeedDays).compactMap(shared.dayRange)
        guard let lo = spans.map(\.from).min(), let hi = spans.map(\.to).max() else {
            return try await store.writeDayExtras(deviceId: computedId, days: [], cursors: cursors)
        }
        // Read once for all days: sleep need looks back over the ledger's nights, workouts over a session crossing midnight.
        let back = lo - (PhoneRetention.ledgerNights + 2) * 86_400
        let sleeps = try await store.sleepSessions(deviceId: computedId, from: back, to: now + 86_400, limit: 100_000)
        let detected = try await store.workouts(deviceId: computedId, from: back, to: now, limit: 100_000)
        let loadRows = try await store.loadRecords(deviceId: computedId, from: AnalyticsEngine.dayString(back), to: AnalyticsEngine.dayString(now + 86_400))
        let frontier = try await store.latestHRSampleTs(deviceId: rawId) ?? 0, through = min(now, frontier)
        let nights = SleepNeed.observedSleep(episodes: sleeps, knownThrough: through, dayForTimestamp: AnalyticsEngine.dayString)
        let exertion = SleepNeed.exertion(episodes: sleeps, workouts: detected, loads: loadRows.compactMap(SessionLoadRecord.init(row:)),
                                          through: through, dayForTimestamp: AnalyticsEngine.dayString, dayStart: { shared.dayRange($0)?.from })
        let age = profile.sleepNeedAge(now: now)
        func need(_ day: String) -> [String: Double] { sleepNeedValues(day: day, nights: nights, age: age, exertion: exertion) }

        let dailies = try await store.dailyMetrics(deviceId: computedId, from: "0000-00-00", to: AnalyticsEngine.dayString(now))
        let workouts = WorkoutLabels.applying(try await store.workoutLabels(), to: try await workoutRows(store: store, rawId: rawId, from: lo, to: hi))
        let dayLoads = Dictionary(loadRows.compactMap(DayLoadRecord.init(row:)).map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a })
        let inputs = DayHeartStats.Inputs(profile)

        var built: [(day: String, detail: SummaryDetail?, minutes: DayMinutes?)] = []
        for day in days {
            guard let range = shared.dayRange(day) else { continue }
            guard let daily = dailies.last(where: { $0.day == day }) else { built.append((day, nil, nil)); continue }
            let earlier = dailies.filter { $0.day < day }.suffix(14).compactMap(\.totalSleepMin)
            let (values, minutes) = try await dayValues(store: store, rawId: rawId, day: day, range: range, daily: daily, sleeps: sleeps,
                                                        load: dayLoads[day], recentSleep: earlier, inputs: inputs, frontier: frontier)
            let list = workouts.filter { AnalyticsEngine.dayString($0.startTs) == day }.sorted { $0.startTs < $1.startTs }.map { w in
                WorkoutSummary(sport: w.sport, startTs: w.startTs,
                               durationMin: ((w.durationS ?? Double(w.endTs - w.startTs)) / 60).rounded(),
                               strain: w.strain, avgHr: w.avgHr, maxHr: w.maxHr, kcal: w.energyKcal?.rounded(),
                               utcOffsetMin: shared.displayZone(at: w.startTs).secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(w.startTs))) / 60)
            }
            built.append((day, SummaryDetail(values: values.merging(need(day)) { a, _ in a }, workouts: list), minutes))
        }
        let refreshed = Dictionary(uniqueKeysWithValues: Set(sleepNeedDays).subtracting(days).map { ($0, need($0)) })
        try await store.writeDayExtras(deviceId: computedId, days: built, sleepNeed: refreshed, cursors: cursors)
    }

    /// One day's static numbers (the keys of `DailySummary.units`) and chart minutes. A value that isn't known is left out.
    private static func dayValues(store: WhoopStore, rawId: String, day: String, range r: (from: Int, to: Int), daily: DailyMetric,
                                  sleeps: [CachedSleepSession], load: DayLoadRecord?, recentSleep: [Double], inputs: DayHeartStats.Inputs,
                                  frontier: Int) async throws -> ([String: Double], DayMinutes) {
        var v: [String: Double] = [:]
        let episodes = mainSleepEpisodes(sleeps.filter { $0.endTs > r.from - 86_400 && $0.startTs < r.to }, wakingOn: day)
        // One read serves the day and the part of its night before midnight.
        let rows = try await store.hrSamples(deviceId: rawId, from: min(r.from, episodes.first?.startTs ?? r.from), to: r.to, limit: 400_000)
        let hr = Array(rows.drop { $0.ts < r.from })

        // Strain: heart-rate zones and energy over the recorded time of the day, on the HRmax its load was scored with.
        let stats = DayHeartStats(hr: hr, inputs: inputs, restingHR: daily.restingHr, maxHR: load?.calibration.hrMax)
        if !hr.isEmpty {
            v["kcal"] = stats.kcal?.rounded()
            v["avgHr"] = stats.average.map(Double.init)
            v["maxHr"] = stats.peak.map { Double($0.bpm) }
            v["minHr"] = stats.support.intervals.map(\.bpm).min().map(Double.init)
            v["activeMin"] = stats.activeMin.rounded()
            for z in 1...5 { v["zone\(z)Min"] = (stats.inZone.seconds(inZone: z) / 60).rounded() }
        }
        if let s = load?.summary {
            // Nothing recorded is unknown, not zero minutes in every zone.
            for (z, seconds) in (s.zoneSeconds(in: stats.zoneSet) ?? s.zoneSeconds).enumerated() where s.observedS > 0 {
                v["awakeZone\(z)Min"] = (Double(seconds) / 60).rounded()
            }
            v["awakeUnrecordedMin"] = (Double(s.unknownS) / 60).rounded()
        }

        // Sleep: the main night ending on this day; bed/wake times, time in bed, awake time, need and performance.
        let nights = Dictionary(grouping: sleeps.filter(\.isMainSleep)) { $0.sessionId ?? "row-\($0.startTs)" }.values
            .map { (start: $0.map(\.startTs).min()!, end: $0.map(\.endTs).max()!) }
            .filter { AnalyticsEngine.dayString($0.end) == day }
        if let night = nights.max(by: { ($0.end - $0.start, $1.start) < ($1.end - $1.start, $0.start) }) {
            let inBed = Double(night.end - night.start) / 60
            v["sleepStartTs"] = Double(night.start)
            v["sleepEndTs"] = Double(night.end)
            let zone = ZoneTimeline.shared.displayZone(forSpan: night.start, night.end)
            v["sleepUtcOffsetMin"] = Double(zone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(night.end))) / 60)
            v["timeInBedMin"] = inBed.rounded()
            if let asleep = daily.totalSleepMin { v["awakeMin"] = max(0, inBed - asleep).rounded() }
        }
        if let need = SleepNeed.summarize(officialNeed: nil, officialDebt: nil, asleep: daily.totalSleepMin, recentAsleep: recentSleep) {
            v["sleepNeedMin"] = need.needMin.rounded()
            v["sleepPerformance"] = min(100, (need.asleepMin / need.needMin * 100)).rounded()
        }
        v["maxHrv"] = try await nightlyMaxHRV(store: store, rawId: rawId, episodes: episodes, hr: rows)?.rmssd
        if let s = try await steps(store: store, rawId: rawId, range: r, hr: hr, frontier: frontier) {
            v["steps"] = Double(s.steps)
            if !s.isComplete { v["stepsPartial"] = 1 }
        }
        return (v, DayMinutes(start: r.from, bpm: DayHeartStats.minuteAverages(stats.support, from: r.from, to: r.to)))
    }

    /// Every episode of the NOOP main sleep whose final wake falls on `day`, oldest first (see the Mac's
    /// `Repository.mainSleepEpisodes`). With two main sessions waking that day, the longer one.
    static func mainSleepEpisodes(_ rows: [CachedSleepSession], wakingOn day: String) -> [CachedSleepSession] {
        let main: Set<String> = [SleepSessionKind.primary.rawValue, SleepSessionKind.interruptedPrimary.rawValue]
        let sessions = Dictionary(grouping: rows.filter { main.contains($0.kind ?? "") }) { $0.sessionId ?? "row-\($0.startTs)" }
        let asleep = { (s: [CachedSleepSession]) in s.reduce(0) { $0 + $1.endTs - $1.startTs } }
        return (sessions.values.filter { s in s.map(\.endTs).max().map(AnalyticsEngine.dayString) == day }
            .max { (asleep($0), $0.first?.startTs ?? 0) < (asleep($1), $1.first?.startTs ?? 0) } ?? []).sorted { $0.startTs < $1.startTs }
    }

    /// Highest clean 5-min RMSSD of the main sleep; nil with too few clean windows.
    private static func nightlyMaxHRV(store: WhoopStore, rawId: String, episodes: [CachedSleepSession], hr: [HRSample]) async throws -> NightlyMaxHRV? {
        var vitals: [SleepVitals] = []
        for e in episodes {
            let rr = try await store.rrIntervals(deviceId: rawId, from: e.startTs, to: e.endTs, limit: 200_000)
            guard !rr.isEmpty else { continue }
            let stages = (e.stagesJSON?.data(using: .utf8)).flatMap { try? JSONDecoder().decode([StageSegment].self, from: $0) } ?? []
            vitals.append(SleepVitalsCalculator.compute(start: e.startTs, end: e.endTs, stages: stages,
                                                        hr: HRQuality.clean(hr.filter { $0.ts >= e.startTs && $0.ts <= e.endTs }), rr: rr))
        }
        return NightlyMaxHRV.from(vitals)
    }

    /// The strap's step counter over the day (see the Mac's `Repository.strapSteps`); nil without step rows.
    private static func steps(store: WhoopStore, rawId: String, range r: (from: Int, to: Int), hr: [HRSample],
                              frontier: Int) async throws -> StepCounterSample.Window? {
        let rows = try await store.stepCounterSamples(deviceId: rawId, from: r.from - 86_400, to: r.to)
        let points = rows.map(\.ts).filter { $0 >= r.from && $0 < r.to }
        guard !points.isEmpty else { return nil }
        // Same runs as `StepCounterSample.knownRuns`, merged from two sorted lists instead of hashing 86,000 seconds.
        var known: [Range<Int>] = [], i = 0, j = 0
        while true {
            let a = i < hr.count && hr[i].ts < r.to ? hr[i].ts : Int.max, b = j < points.count ? points[j] : Int.max
            let t = min(a, b)
            if t == Int.max { break }
            if a == t { i += 1 }
            if b == t { j += 1 }
            if let last = known.last, last.upperBound >= t { known[known.count - 1] = last.lowerBound..<max(last.upperBound, t + 1) }
            else { known.append(t..<(t + 1)) }
        }
        return StepCounterSample.window(rows, from: r.from, to: r.to, until: (frontier > 0 ? frontier : rows.map(\.ts).max()!) + 1, known: known)
    }

    /// Workouts starting in [from, to): imported ones and detections no import covers, without labels.
    private static func workoutRows(store: WhoopStore, rawId: String, from: Int, to: Int) async throws -> [WorkoutRow] {
        var rows = try await store.workouts(deviceId: rawId, from: from - 86_400, to: to, limit: 5000)
        let detected = try await store.workouts(deviceId: rawId + "-noop", from: from - 86_400, to: to, limit: 5000)
        rows += WorkoutReconciliation.reconcile(detected.filter { w in !rows.contains { w.startTs < $0.endTs && $0.startTs < w.endTs } })
        return rows
    }

    /// `days` with every workout named by the labels stored now. The names saved with a day are from when its details were
    /// built, and a settled day's are never built again on the phone.
    public static func labelled(_ days: [PhoneDay], store: WhoopStore, rawId: String) async throws -> [PhoneDay] {
        let starts = days.flatMap { $0.summary.workouts ?? [] }.map(\.startTs)
        guard let first = starts.min(), let last = starts.max() else { return days }
        let labels = try await store.workoutLabels()
        let rows = Dictionary(try await workoutRows(store: store, rawId: rawId, from: first, to: last + 1).map { ($0.startTs, $0) },
                              uniquingKeysWith: { a, _ in a })
        return days.map { day in
            day.namingWorkouts { w in
                // Without its row (only the Mac's summary is here), the name it came with stands in for the import's.
                let row = rows[w.startTs] ?? WorkoutRow(startTs: w.startTs, endTs: w.endTs, sport: w.sport, source: "summary", durationS: nil,
                                                        energyKcal: nil, avgHr: nil, maxHr: nil, strain: nil, distanceM: nil,
                                                        zonesJSON: nil, notes: nil)
                return WorkoutLabels.resolve(row, labels: labels).name
            }
        }
    }
}
