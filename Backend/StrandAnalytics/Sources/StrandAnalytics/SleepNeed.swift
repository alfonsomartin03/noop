import Foundation
import WhoopStore

// SleepNeed.swift — how much sleep a night asked for, and how far short it fell.
//
// Prefers the need/debt WHOOP reported in the export. With no reported need, NOOP falls back to a
// simple estimate: the larger of 7.5 h and your recent average sleep. The estimate is only the
// shortfall for that one night, not WHOOP's accumulated debt, so the two are labelled differently.
// The legacy calculation remains the denominator for historical sleep-performance comparisons.

public enum SleepNeed {
    /// Floor for the estimated need, minutes (7.5 h).
    public static let floorMin = 450.0

    public struct Summary: Equatable, Sendable {
        public let needMin: Double
        public let asleepMin: Double
        /// Official: WHOOP's reported sleep debt. Estimate: this night's shortfall vs need.
        public let debtMin: Double
        /// True when need (and debt, if present) came from the WHOOP export.
        public let isOfficial: Bool
    }

    /// - Parameters:
    ///   - officialNeed / officialDebt: values from the WHOOP export for the same day, if any.
    ///   - asleep: minutes asleep that night. Nil → no summary.
    ///   - recentAsleep: recent nights' minutes asleep, used only for the fallback need.
    // Official WHOOP need wins; otherwise estimate = max(7.5 h, recent average) and debt = just this night's shortfall.
    public static func summarize(officialNeed: Double?, officialDebt: Double?,
                                 asleep: Double?, recentAsleep: [Double]) -> Summary? {
        guard let asleep, asleep > 0 else { return nil }
        if let need = officialNeed, need > 0 {
            return Summary(needMin: need, asleepMin: asleep,
                           debtMin: officialDebt ?? max(0, need - asleep), isOfficial: true)
        }
        let valid = recentAsleep.filter { $0 > 0 }
        let typical = valid.isEmpty ? 0 : valid.reduce(0, +) / Double(valid.count)
        let need = max(floorMin, typical)
        return Summary(needMin: need, asleepMin: asleep, debtMin: max(0, need - asleep), isOfficial: false)
    }
}

extension SleepNeed {
    public static let modelVersion = 3
    public static let debtWindowNights = 7
    public static let minimumCoveredNights = 5
    /// The most catch-up one target asks for, and the most one night above its need repays: meeting a target
    /// therefore always repays exactly the catch-up it showed.
    public static let maximumCatchUpMin = 90.0
    /// Share of the estimated balance a single night is asked to repay.
    public static let catchUpShare = 0.5
    /// Exertion minutes = `exertionPerStrainSquared` × strain², capped. Strain is the 0–21 index of the load measured
    /// between two main sleeps. Fitted on an earlier period and checked on a later one (docs/MEASUREMENT_VALIDITY.md).
    public static let exertionPerStrainSquared = 0.167
    public static let maximumExertionMin = 70.0
    /// Below this share of workout time with heart rate, the exertion is a lower bound.
    public static let minimumExertionCoverage = 0.80
    private static let minimumStageCoverage = 0.90

    /// One night of the ledger. A night without eligible sleep has `asleepMin` nil and changes nothing.
    public struct LedgerNight: Equatable, Sendable {
        public let day: String
        public let asleepMin: Double?
        public let baseMin: Double
        public let exertionMin: Double
        /// Estimated debt after this night.
        public let balanceMin: Double
        public var needMin: Double { baseMin + exertionMin }
        /// Minutes below (positive) or above (negative) this night's need, before the repayment cap.
        public var shortfallMin: Double? { asleepMin.map { needMin - $0 } }
    }

    public struct Estimate: Equatable, Sendable {
        public let baseMin: Double
        public let debtMin: Double?
        public let coveredNights: Int
        public let catchUpMin: Double
        public let exertionMin: Double
        /// The seven ledger nights, oldest first.
        public let nights: [LedgerNight]
        /// Estimated debt after a night that exactly meets `upcomingMin`; nil when the debt is unavailable.
        public let debtAfterTargetMin: Double?
        public var upcomingMin: Double { baseMin + catchUpMin + exertionMin }
    }

    /// The window includes the supplied wake date. Missing dates contribute no debit or credit.
    /// Each night uses the baseline and its pre-bed exertion. Catch-up applies only to the next target.
    public static func estimate(endingOn day: String, asleepByDay: [String: Double], age: Int?, historicalExertion: [String: Double] = [:], upcomingExertion: Double = 0) -> Estimate? {
        guard supportsAge(age), let dates = dates(from: day, offsets: (1 - debtWindowNights)...1), let next = dates.last else { return nil }
        let nights = ledger(dates.dropLast(), asleepByDay: asleepByDay, exertion: historicalExertion)
        let covered = nights.filter { $0.asleepMin != nil }.count
        let debt = covered >= minimumCoveredNights ? nights.last?.balanceMin : nil
        let exertion = boundedExertion(upcomingExertion)
        let catchUp = min(maximumCatchUpMin, catchUpShare * (debt ?? 0))
        let after = debt.flatMap { _ in
            ledger(dates.dropFirst(), asleepByDay: asleepByDay.merging([next: floorMin + exertion + catchUp]) { _, b in b },
                   exertion: historicalExertion.merging([next: exertion]) { _, b in b }).last?.balanceMin
        }
        return Estimate(baseMin: floorMin, debtMin: debt, coveredNights: covered, catchUpMin: catchUp,
                        exertionMin: exertion, nights: nights, debtAfterTargetMin: after)
    }

    private static func ledger(_ dates: ArraySlice<String>, asleepByDay: [String: Double],
                               exertion: [String: Double]) -> [LedgerNight] {
        var balance = 0.0
        return dates.map { day in
            let asleep = asleepByDay[day].flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            let extra = boundedExertion(exertion[day] ?? 0)
            if let asleep { balance = max(0, balance + max(-maximumCatchUpMin, floorMin + extra - asleep)) }
            return LedgerNight(day: day, asleepMin: asleep, baseMin: floorMin, exertionMin: extra, balanceMin: balance)
        }
    }

    /// One day of the debt graph: the same debt the card shows for that day, and that night against its need.
    public struct DebtPoint: Equatable, Sendable {
        public let day: String
        public let debtMin: Double?
        public let coveredNights: Int
        public let night: LedgerNight
    }

    /// `count` consecutive days ending on `day`, oldest first. Days whose debt is unavailable keep their place with nil.
    public static func debtHistory(endingOn day: String, days count: Int, asleepByDay: [String: Double], age: Int?,
                                   historicalExertion: [String: Double] = [:]) -> [DebtPoint] {
        guard count > 0, let days = dates(from: day, offsets: (1 - count)...0) else { return [] }
        return days.compactMap { d in
            guard let e = estimate(endingOn: d, asleepByDay: asleepByDay, age: age, historicalExertion: historicalExertion),
                  let night = e.nights.last else { return nil }
            return DebtPoint(day: d, debtMin: e.debtMin, coveredNights: e.coveredNights, night: night)
        }
    }

    private static func boundedExertion(_ minutes: Double) -> Double {
        minutes.isFinite ? min(maximumExertionMin, max(0, minutes)) : 0
    }

    /// Workout load measured between two main sleeps.
    public struct Effort: Equatable, Sendable {
        /// Summed zone load of the counted workouts (overlapping time once). Additive, unlike the index.
        public let load: Double
        public let workoutS: Int
        /// Part of `workoutS` with supported heart rate.
        public let observedS: Int
        public init(load: Double, workoutS: Int, observedS: Int) {
            self.load = load; self.workoutS = workoutS; self.observedS = observedS
        }
        public var strain: Double { StrainScorer.dayIndex(load: load) ?? 0 }
        public var coverage: Double { workoutS > 0 ? Double(observedS) / Double(workoutS) : 0 }
        /// Too much workout time had no heart rate: load, strain and minutes are lower bounds.
        public var isPartial: Bool { coverage < minimumExertionCoverage }
        public var minutes: Double { boundedExertion(exertionPerStrainSquared * strain * strain) }
    }

    public struct Exertion: Equatable, Sendable {
        /// By wake date: effort between the previous main wake and that night's start.
        public var historical: [String: Effort] = [:]
        /// By date: effort after that date's main wake, for the next target.
        public var upcoming: [String: Effort] = [:]
        public init() {}
        public var historicalMinutes: [String: Double] { historical.mapValues(\.minutes) }
        public func upcomingMinutes(_ day: String) -> Double { upcoming[day]?.minutes ?? 0 }
    }

    /// Completed NOOP workouts with their stored load records. Duration alone adds nothing: a workout without
    /// measured load lowers the coverage.
    public static func exertion(episodes: [CachedSleepSession], workouts: [WorkoutRow], loads: [SessionLoadRecord], through: Int,
                                dayForTimestamp: (Int) -> String, dayStart: (String) -> Int?) -> Exertion {
        let groups = Dictionary(grouping: episodes.filter(\.isMainSleep)) { $0.sessionId ?? String($0.startTs) }
        var nights: [String: TimeSpan] = [:]
        for group in groups.values {
            guard let start = group.map(\.startTs).min(), let end = group.map(\.endTs).max(),
                  end > start, through - end >= SleepStager.provisionalWindowMin * 60 else { continue }
            let day = dayForTimestamp(end)
            let span = TimeSpan(start, end)
            if let old = nights[day], (old.duration, old.end) >= (span.duration, span.end) { continue }
            nights[day] = span
        }
        let spans = workouts.filter { $0.source == "noop" && $0.endTs <= through && $0.endTs > $0.startTs }
        let byEnd = Dictionary(grouping: spans) { dayForTimestamp($0.endTs) }
        let recordByStart = Dictionary(loads.map { ($0.start, $0) }) { a, b in a.end >= b.end ? a : b }
        func effort(_ rows: [WorkoutRow], from: Int, to: Int) -> Effort? {
            // The most loaded workout claims shared time first; a later overlap counts for its uncovered share only.
            let found = rows.filter { $0.startTs >= from && $0.endTs <= to }.map { w -> (span: TimeSpan, load: Double, observed: Double) in
                let record = recordByStart[w.startTs].flatMap { $0.end == w.endTs ? $0 : nil }
                return (TimeSpan(w.startTs, w.endTs), record?.summary.zoneLoad ?? 0, record?.summary.coverage ?? 0)
            }.sorted { ($0.load, $1.span.start) > ($1.load, $0.span.start) }
            guard !found.isEmpty else { return nil }
            var claimed: [TimeSpan] = [], load = 0.0, observed = 0.0
            for f in found {
                let before = SleepAccounting.totalSeconds(claimed)
                claimed = SleepAccounting.union(claimed + [f.span])
                let added = Double(SleepAccounting.totalSeconds(claimed) - before)
                load += f.load * added / Double(f.span.duration)
                observed += min(1, f.observed) * added
            }
            return Effort(load: load, workoutS: SleepAccounting.totalSeconds(claimed), observedS: Int(observed.rounded()))
        }
        var result = Exertion()
        var days = Set(nights.keys).union(byEnd.keys)
        // After midnight, before sleep: the day just lived still counts towards the target being slept next.
        days.insert(dayForTimestamp(through))
        for day in days {
            guard let start = dayStart(day) else { continue }
            var from = nights[day]?.end ?? start
            var rows = byEnd[day, default: []], to = through
            // A workout that ends after midnight but before bed belongs to this evening's target.
            if let wake = nights[day]?.end, let next = affectedWakeDates(day).dropFirst().first,
               nights[next] != nil || through - wake < 24 * 3600 {
                rows += byEnd[next, default: []]
                to = min(through, nights[next]?.start ?? through)
            }
            if nights[day] == nil, let eve = previousDate(day), let wake = nights[eve]?.end, through - wake < 24 * 3600 {
                from = wake
                rows += byEnd[eve, default: []]
            }
            result.upcoming[day] = effort(rows, from: from, to: to)
        }
        let ordered = nights.keys.sorted()
        for (previous, day) in zip(ordered, ordered.dropFirst()) {
            guard affectedWakeDates(previous).dropFirst().first == day,
                  let wake = nights[previous]?.end, let bedtime = nights[day]?.start else { continue }
            result.historical[day] = effort(byEnd[previous, default: []] + byEnd[day, default: []], from: wake, to: bedtime)
        }
        return result
    }

    public static func supportsAge(_ age: Int?) -> Bool {
        age.map { $0 >= 18 } ?? true
    }

    public static func previousDate(_ day: String) -> String? { dates(from: day, offsets: -1 ... -1)?.first }

    /// A correction to a wake date can change the seven estimates whose window includes it.
    public static func affectedWakeDates(_ day: String) -> [String] {
        dates(from: day, offsets: 0...(debtWindowNights - 1)) ?? []
    }

    /// Reuse the scorer's confirmed stage intervals. Consecutive main wakes define disjoint
    /// windows, so a nap overlapping midnight or a main episode is credited at most once.
    public static func observedSleep(episodes: [CachedSleepSession], knownThrough: Int,
                                     dayForTimestamp: (Int) -> String) -> [String: Double] {
        let decoder = JSONDecoder()
        func stages(_ episode: CachedSleepSession) -> [StageSegment] {
            guard let json = episode.stagesJSON,
                  let segments = try? decoder.decode([StageSegment].self, from: Data(json.utf8)) else { return [] }
            return SleepAccounting.normalized(segments, period: TimeSpan(episode.startTs, episode.endTs))
        }
        let mainGroups = Dictionary(grouping: episodes.filter(\.isMainSleep)) {
            $0.sessionId ?? String($0.startTs)
        }
        var mainByDay: [String: (from: Int, wake: Int, stages: [StageSegment])] = [:]
        for main in mainGroups.values {
            guard let from = main.map(\.startTs).min(), let wake = main.map(\.endTs).max(),
                  wake > from, knownThrough - wake >= SleepStager.provisionalWindowMin * 60 else { continue }
            let period = TimeSpan(from, wake)
            let segments = main.sorted { $0.startTs < $1.startTs }.flatMap(stages)
            let accounting = SleepAccounting.summarize(segments, period: period)
            guard accounting.tstS > 0,
                  Double(accounting.periodS - accounting.unknownS) / Double(accounting.periodS) >= minimumStageCoverage
            else { continue }
            let day = dayForTimestamp(wake)
            if let other = mainByDay[day], (other.wake - other.from, other.wake) >= (wake - from, wake) { continue }
            mainByDay[day] = (from, wake, segments)
        }

        // Naps can cross midnight. Index each by its boundary dates so a wake window can
        // retrieve them using only its two calendar labels, then clip their actual timestamps.
        var napsByDay: [String: [[StageSegment]]] = [:]
        for nap in episodes where nap.kind == "nap" && nap.endTs > nap.startTs {
            let startDay = dayForTimestamp(nap.startTs), endDay = dayForTimestamp(nap.endTs)
            let segments = stages(nap)
            napsByDay[startDay, default: []].append(segments)
            if endDay != startDay { napsByDay[endDay, default: []].append(segments) }
        }

        let days = mainByDay.keys.sorted()
        var result: [String: Double] = [:]
        for (previous, current) in zip(days, days.dropFirst()) {
            guard affectedWakeDates(previous).dropFirst().first == current,
                  let earlier = mainByDay[previous], let later = mainByDay[current],
                  earlier.wake <= later.from, (12 * 3600...36 * 3600).contains(later.wake - earlier.wake)
            else { continue }
            let window = TimeSpan(earlier.wake, later.wake)
            let naps = napsByDay[previous, default: []] + napsByDay[current, default: []]
            result[current] = Double(SleepAccounting.sleepSeconds([later.stages] + naps, window: window)) / 60
        }
        return result
    }

    private static func dates(from label: String, offsets: ClosedRange<Int>) -> [String]? {
        let parts = label.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        // Arithmetic on date labels uses a fixed zone. Episode durations use elapsed seconds.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else {
            return nil
        }
        func labelForDate(_ date: Date) -> String {
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        }
        guard labelForDate(date) == label else { return nil }
        return offsets.compactMap { calendar.date(byAdding: .day, value: $0, to: date).map(labelForDate) }
    }
}
