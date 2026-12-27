import Foundation
import WhoopStore

/// Daily summaries arranged once for display, so a redraw looks days up instead of rebuilding dictionaries. Same rules as
/// `ScoreHistory`: days are the labels they were scored under, removed days are left out, and missing is never 0.
public struct ScoreIndex: Equatable, Sendable {
    /// Oldest first, one summary per day (the newest revision).
    public let days: [DailySummary]
    private let position: [String: Int]

    public init(_ summaries: [DailySummary] = []) {
        let best = Dictionary(summaries.filter { !$0.removed }.map { ($0.day, $0) },
                              uniquingKeysWith: { $0.revision >= $1.revision ? $0 : $1 })
        days = best.values.sorted { $0.day < $1.day }
        position = Dictionary(uniqueKeysWithValues: days.enumerated().map { ($1.day, $0) })
    }

    public static func == (a: ScoreIndex, b: ScoreIndex) -> Bool { a.days == b.days }

    public var isEmpty: Bool { days.isEmpty }
    public var newest: String? { days.last?.day }
    public var oldest: String? { days.first?.day }
    public subscript(day: String) -> DailySummary? { position[day].map { days[$0] } }

    /// The summaries of the `count` calendar days ending on `end`, oldest first.
    public func window(_ count: Int, through end: String, calendar: Calendar = .current) -> ArraySlice<DailySummary> {
        guard count > 0, let start = ScoreHistory.shift(end, by: 1 - count, calendar: calendar) else { return [] }
        let from = days.partitioningIndex { $0.day >= start }, to = days.partitioningIndex { $0.day > end }
        return from < to ? days[from..<to] : []
    }

    /// Mean of `key` over those days; nil when none has a value.
    public func average(_ key: String, days count: Int, through end: String, calendar: Calendar = .current) -> ScoreHistory.Average? {
        let v = window(count, through: end, calendar: calendar).compactMap { $0.values[key] }
        guard !v.isEmpty else { return nil }
        return .init(value: v.reduce(0, +) / Double(v.count), daysWithValue: v.count, daysAsked: count)
    }

    /// What a day is compared with, as on the Mac (`DayMath.baseline`): the mean of the last 30 recorded values before
    /// `day`, however old; nil with fewer than 3.
    public func usual(_ key: String, before day: String) -> Double? {
        var sum = 0.0, n = 0
        for d in days[..<days.partitioningIndex { $0.day >= day }].reversed() where n < 30 {
            if let v = d.values[key] { sum += v; n += 1 }
        }
        return n >= 3 ? sum / Double(n) : nil
    }
}

private extension Array {
    /// First index whose element satisfies `after`, in an array where all such elements come last.
    func partitioningIndex(where after: (Element) -> Bool) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if after(self[mid]) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }
}

/// One plain sentence about a night, from its stored numbers only.
public enum SleepBrief {
    /// Closer than this reads as "about your usual".
    public static let nearMin = 15.0

    public static func sentence(asleep: Double?, usual: Double?, format: (Double) -> String) -> String? {
        guard let asleep else { return nil }
        guard let usual else { return "You slept \(format(asleep))." }
        let d = asleep - usual
        if abs(d) < nearMin { return "You slept \(format(asleep)), about your usual." }
        return "You slept \(format(asleep)), \(format(abs(d))) \(d > 0 ? "more" : "less") than usual."
    }
}
