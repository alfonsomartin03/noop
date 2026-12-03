import Foundation

// SleepSchedule.swift — a recommended bedtime and wake time for the coming night (#107, experimental).
//
// Regular timing is kept first: the wake time is the anchor (an alarm set for that morning, else the median wake time of
// recent main sleeps), and the sleep target is met by moving bedtime. Bedtime moves at most `maximumShiftMin` earlier
// than the usual bedtime in one night, so a large catch-up is spread over several nights instead of breaking the
// routine; the part that does not fit is reported as `unmetMin`. A target smaller than usual never moves bedtime later:
// the usual bedtime is kept (up to `maximumExtraMin` extra in bed). All times are wall-clock minutes after local midnight, so DST does not move them.
// Missing nights are skipped, never counted as zero.

public enum SleepSchedule {
    public static let version = "sleep-schedule-v1"
    /// Nights looked back on for the usual times.
    public static let windowNights = 14
    /// Fewest main sleeps in the window before a usual time is stated.
    public static let minimumNights = 5
    /// Furthest one night's bedtime is moved earlier than usual.
    public static let maximumShiftMin = 60
    /// Most extra time in bed accepted to keep the usual bedtime when less sleep is needed.
    public static let maximumExtraMin = 90
    /// Awake time in bed assumed without recent efficiency, and the bounds applied to a measured one.
    public static let defaultAwakeMin = 30.0
    public static let awakeBounds = 10.0 ... 90.0

    /// One recent main sleep on the wall clock.
    public struct Night: Equatable, Sendable {
        /// Minutes after local midnight (0..<1440).
        public let bedMin: Int
        public let wakeMin: Int
        /// Asleep share of time in bed, 0–1 (a 0–100 value is accepted). Nil when unknown.
        public let efficiency: Double?
        public init(bedMin: Int, wakeMin: Int, efficiency: Double? = nil) {
            self.bedMin = bedMin; self.wakeMin = wakeMin; self.efficiency = efficiency
        }
    }

    public enum WakeSource: String, Equatable, Sendable { case alarm, usual }

    public struct Recommendation: Equatable, Sendable {
        /// Minutes after local midnight (0..<1440).
        public let bedMin: Int
        public let wakeMin: Int
        public let wakeSource: WakeSource
        /// Asleep minutes the schedule is built for.
        public let targetMin: Double
        /// Time in bed the schedule gives (wake − bed).
        public let inBedMin: Int
        /// Target minutes that do not fit tonight because bedtime moved no more than `maximumShiftMin`.
        public let unmetMin: Int
        /// Usual times over the window (nil with fewer than `minimumNights`).
        public let usualBedMin: Int?
        public let usualWakeMin: Int?
        /// Median absolute deviation of bedtimes / wake times in the window, minutes. Lower = more regular.
        public let bedSpreadMin: Int?
        public let wakeSpreadMin: Int?
        public let nights: Int
    }

    /// - Parameters:
    ///   - nights: recent main sleeps, any order; only the last `windowNights` supplied are used.
    ///   - targetMin: asleep minutes wanted (the sleep-need target); non-finite or ≤ 0 → no recommendation.
    ///   - alarmWakeMin: wall-clock deadline of an alarm set for the coming morning, if any.
    public static func recommend(nights: [Night], targetMin: Double, alarmWakeMin: Int? = nil) -> Recommendation? {
        guard targetMin.isFinite, targetMin > 0 else { return nil }
        let recent = Array(nights.suffix(windowNights))
        let enough = recent.count >= minimumNights
        let usualBed = enough ? circularMedian(recent.map(\.bedMin)) : nil
        let usualWake = enough ? circularMedian(recent.map(\.wakeMin)) : nil
        guard let wake = alarmWakeMin.map(normalize) ?? usualWake else { return nil }

        let awake = awakeMinutes(recent, targetMin: targetMin)
        let ideal = Int((targetMin + awake).rounded())
        var inBed = ideal
        if let usualBed {
            // Usual time in bed if the person went to bed at their usual time and woke at the anchor.
            let usualInBed = forward(from: usualBed, to: wake)
            if usualInBed >= ideal {
                // Keep the usual bedtime unless the anchor sits far later than usual (then it would mean hours extra in bed).
                inBed = usualInBed - ideal <= maximumExtraMin ? usualInBed : ideal
            } else {
                inBed = min(ideal, usualInBed + maximumShiftMin)
            }
        }
        inBed = min(max(inBed, 0), 1439)
        return Recommendation(
            bedMin: normalize(wake - inBed), wakeMin: wake, wakeSource: alarmWakeMin == nil ? .usual : .alarm,
            targetMin: targetMin, inBedMin: inBed, unmetMin: max(0, ideal - inBed),
            usualBedMin: usualBed, usualWakeMin: usualWake,
            bedSpreadMin: enough ? spread(recent.map(\.bedMin)) : nil,
            wakeSpreadMin: enough ? spread(recent.map(\.wakeMin)) : nil,
            nights: recent.count)
    }

    /// Awake time in bed for this target: from the median recent efficiency, bounded; a default without one.
    static func awakeMinutes(_ nights: [Night], targetMin: Double) -> Double {
        let eff = nights.compactMap { n -> Double? in
            guard let e = n.efficiency, e.isFinite, e > 0 else { return nil }
            let f = e > 1 ? e / 100 : e
            return f > 0 && f <= 1 ? f : nil
        }
        guard let e = median(eff), e > 0 else { return defaultAwakeMin }
        return min(max(targetMin / e - targetMin, awakeBounds.lowerBound), awakeBounds.upperBound)
    }

    /// Minutes from clock time `a` forward to clock time `b` (0..<1440).
    static func forward(from a: Int, to b: Int) -> Int { normalize(b - a) }

    static func normalize(_ m: Int) -> Int { ((m % 1440) + 1440) % 1440 }

    /// Median of clock times, unwrapped around their circular mean so 23:50 and 00:10 average to midnight.
    static func circularMedian(_ minutes: [Int]) -> Int? {
        guard let unwrapped = unwrap(minutes), let m = median(unwrapped.map(Double.init)) else { return nil }
        return normalize(Int(m.rounded()))
    }

    static func spread(_ minutes: [Int]) -> Int? {
        guard let unwrapped = unwrap(minutes), let m = median(unwrapped.map(Double.init)),
              let mad = median(unwrapped.map { abs(Double($0) - m) }) else { return nil }
        return Int(mad.rounded())
    }

    private static func unwrap(_ minutes: [Int]) -> [Int]? {
        guard !minutes.isEmpty else { return nil }
        let angles = minutes.map { Double(normalize($0)) / 1440 * 2 * .pi }
        let mean = atan2(angles.map(sin).reduce(0, +), angles.map(cos).reduce(0, +))
        let center = Int((mean / (2 * .pi) * 1440).rounded())
        return minutes.map { m in center + ((normalize(m - center) + 720) % 1440) - 720 }
    }

    private static func median(_ values: [Double]) -> Double? {
        let v = values.sorted()
        guard !v.isEmpty else { return nil }
        return v.count % 2 == 1 ? v[v.count / 2] : (v[v.count / 2 - 1] + v[v.count / 2]) / 2
    }
}
