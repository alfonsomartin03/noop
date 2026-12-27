import Foundation
import StrandAnalytics

// What the phone's pages say about a day. Plain rules over stored numbers, kept apart from the views so
// they can be tested. Nothing here changes a score.

public enum NightMoment {
    /// Between tonight's bedtime and its wake time, in minutes after midnight on the wearer's clock.
    public static func isPastBedtime(nowMin: Int, bedMin: Int, wakeMin: Int) -> Bool {
        func forward(_ b: Int) -> Int { ((b - bedMin) % 1440 + 1440) % 1440 }
        return forward(nowMin) < forward(wakeMin)
    }
}

/// The last five days against the five before them.
public struct TrendShift: Equatable, Sendable {
    public enum Direction: Equatable, Sendable { case up, down, steady }
    public let recent: Double, earlier: Double
    public let direction: Direction

    public static let halfDays = 5, minimumDays = 3
    /// A difference counts once it is this many standard errors, so a few uneven days don't read as a trend. A NOOP choice.
    static let errors = 1.5

    /// `points` are recorded days only. nil until each half has at least `minimumDays` of them. `tolerance` is the smallest
    /// difference worth naming, in the metric's own unit.
    public static func compare(_ points: [(day: String, value: Double)], through end: String, tolerance: Double,
                               calendar: Calendar = .current) -> TrendShift? {
        guard let middle = ScoreHistory.shift(end, by: -halfDays, calendar: calendar),
              let start = ScoreHistory.shift(middle, by: -halfDays, calendar: calendar) else { return nil }
        let recent = points.filter { $0.day > middle && $0.day <= end }.map(\.value)
        let earlier = points.filter { $0.day > start && $0.day <= middle }.map(\.value)
        guard recent.count >= minimumDays, earlier.count >= minimumDays else { return nil }
        func mean(_ v: [Double]) -> Double { v.reduce(0, +) / Double(v.count) }
        func squaredError(_ v: [Double]) -> Double {
            let m = mean(v)
            return v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(v.count - 1) / Double(v.count)
        }
        let d = mean(recent) - mean(earlier)
        let least = max(tolerance, errors * (squaredError(recent) + squaredError(earlier)).squareRoot())
        return .init(recent: mean(recent), earlier: mean(earlier), direction: abs(d) < least ? .steady : d > 0 ? .up : .down)
    }
}

/// Why a night has no recovery score, from the scorer's own conditions.
public enum RecoveryGap {
    /// `earlierNights`: nights with HRV before this one. nil when the stored numbers don't explain it.
    public static func reason(values v: [String: Double], earlierNights: Int, isToday: Bool, format: (Double) -> String) -> String {
        guard let asleep = v["totalSleepMin"] else {
            return isToday ? "No sleep recorded yet. Recovery comes from a night with the strap on."
                           : "No sleep was recorded for this night, and recovery comes from sleep."
        }
        let least = AnalyticsEngine.minRecoverySleepS / 60
        if asleep < least { return "Recovery needs at least \(format(least)) of sleep in one go." }
        if v["avgHrv"] == nil { return "Heart rate variability couldn't be measured this night, and recovery depends on it." }
        if v["restingHr"] == nil { return "Resting heart rate couldn't be measured this night, and recovery needs it." }
        if earlierNights < Baselines.minNightsSeed {
            return "Recovery compares you with yourself. It starts after \(Baselines.minNightsSeed) earlier nights; you have \(earlierNights)."
        }
        return "NOOP couldn't score recovery from this night's readings."
    }
}

extension SleepBrief {
    /// How far a night was from what it was slept towards.
    public static func againstGoal(asleep: Double, goal: Double, isTarget: Bool, format: (Double) -> String) -> String {
        let name = "your \(isTarget ? "" : "usual ")\(format(goal))\(isTarget ? " target" : "")", d = (asleep - goal).rounded()
        if d <= -1 { return "\(format(-d)) \(isTarget ? "short of" : "less than") \(name)." }
        if d < 1 { return isTarget ? "You reached \(name)." : "The same as \(name)." }
        return "\(format(d)) more than \(name)."
    }
}
