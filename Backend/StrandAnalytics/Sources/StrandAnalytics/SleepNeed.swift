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
    public static let modelVersion = 1
    public static let debtWindowNights = 7
    public static let minimumCoveredNights = 5
    public static let maximumCatchUpMin = 30.0
    private static let maximumSurplusCreditMin = 60.0
    private static let minimumStageCoverage = 0.90

    public struct Estimate: Equatable, Sendable {
        public let baseMin: Double
        public let debtMin: Double?
        public let coveredNights: Int
        public let catchUpMin: Double
        public var upcomingMin: Double { baseMin + catchUpMin }
    }

    /// The window includes the supplied wake date. Missing dates contribute no debit or credit.
    /// The debt ledger always uses the baseline. Only the upcoming target can include catch-up.
    public static func estimate(endingOn day: String, asleepByDay: [String: Double], age: Int?) -> Estimate? {
        guard supportsAge(age), let dates = dates(from: day, offsets: (1 - debtWindowNights)...0) else { return nil }
        let observed = dates.compactMap { asleepByDay[$0] }.filter { $0.isFinite && $0 > 0 }
        let debt = observed.reduce(0.0) { balance, asleep in
            max(0, balance + max(-maximumSurplusCreditMin, floorMin - asleep))
        }
        return Estimate(baseMin: floorMin,
                        debtMin: observed.count >= minimumCoveredNights ? debt : nil,
                        coveredNights: observed.count,
                        catchUpMin: observed.count == debtWindowNights ? min(maximumCatchUpMin, debt) : 0)
    }

    public static func supportsAge(_ age: Int?) -> Bool {
        age.map { $0 >= 18 } ?? true
    }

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
