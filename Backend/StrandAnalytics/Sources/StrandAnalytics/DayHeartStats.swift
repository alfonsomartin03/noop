import Foundation
@preconcurrency import WhoopProtocol

// DayHeartStats.swift — one day of stored heart rate, summarised for display. Both devices' pages and the stored day detail
// read this, so zone minutes, energy and coverage cannot differ between them.

/// Everything derived from the strap's stored HR samples for one day. Each sample is credited with the time until the
/// next (a dropout past the hold counts as "strap not recording"), so coverage, zone time and energy are all consistent.
public struct DayHeartStats: Sendable {
    public let samples: [HRSample]
    public let zoneSet: HRZoneSet
    public let inZone: TimeInZone
    /// Seconds of the day actually covered by recorded heart rate.
    public let coveredS: Double
    /// The supported intervals behind `coveredS` (for the coverage caption; never changes scoring).
    public let supportedIntervals: [(start: Int, end: Int)]
    /// Time-weighted mean over supported seconds.
    private let meanBPM: Double?
    /// Time-weighted energy estimate over the recorded time (Keytel), nil when there is no data.
    public let kcal: Double?
    let support: SupportedHR

    /// The profile values a summary needs, so it can be built away from the main actor.
    public struct Inputs: Sendable {
        public let age: Double, maxHROverride: Double?, body: UserProfile
        /// Display zones (#113); the HRmax below still comes from the calibration.
        public let scheme: HRZoneScheme
        public init(age: Double, maxHROverride: Double?, body: UserProfile, scheme: HRZoneScheme) {
            self.age = age; self.maxHROverride = maxHROverride; self.body = body; self.scheme = scheme
        }
        public init(_ p: ScoringProfile) {
            self.init(age: Double(p.age), maxHROverride: p.declaredMaxHR, body: p.body, scheme: p.zoneScheme)
        }
    }

    /// `maxHR` is the snapshot the day was scored with, when there is one, so zones here match its load.
    public init(hr: [HRSample], inputs: Inputs, restingHR: Int?, maxHR: Double? = nil) {
        // Validated once: everything below reads the same supported seconds.
        support = SupportedHR(raw: hr)
        samples = hr.sorted { $0.ts < $1.ts }
        let calibrated = HRZones.zones(age: inputs.age, maxHROverride: maxHR ?? inputs.maxHROverride)
        zoneSet = inputs.scheme.zoneSet(maxHR: calibrated.maxHR)
        inZone = HRZones.timeInZone(support, zoneSet: zoneSet)
        coveredS = Double(support.observedSeconds)
        supportedIntervals = support.intervals.map { ($0.start, $0.end) }
        meanBPM = LoadSummary(support, requestedS: 0, hrMax: zoneSet.maxHR).meanHR
        kcal = hr.isEmpty ? nil : Calories.estimateDayCalories(support, profile: inputs.body, hrmax: zoneSet.maxHR,
                                                               restingHR: restingHR.map(Double.init))
    }

    public var isEmpty: Bool { samples.isEmpty }
    public var low: HRSample? { samples.min { $0.bpm < $1.bpm } }
    public var peak: HRSample? { samples.max { $0.bpm < $1.bpm } }
    public var average: Int? { meanBPM.map { Int($0.rounded()) } }
    /// Minutes in Zone 2 or higher (moderate effort and up).
    public var activeMin: Double { (2...5).reduce(0.0) { $0 + inZone.seconds(inZone: $1) } / 60 }
    /// Minutes in Zone 3 or higher (aerobic and up).
    public var elevatedMin: Double { (3...5).reduce(0.0) { $0 + inZone.seconds(inZone: $1) } / 60 }

    /// Mean of the validated readings of each minute of [from, to); 0 = nothing recorded.
    static func minuteAverages(_ support: SupportedHR, from: Int, to: Int) -> [UInt8] {
        let n = max(0, (to - from + 59) / 60)
        var sum = [Int](repeating: 0, count: n), count = sum
        for x in support.intervals where x.support == .measured && x.readingTs >= from && x.readingTs < to {
            let i = (x.readingTs - from) / 60
            sum[i] += x.bpm; count[i] += 1
        }
        return zip(sum, count).map { $1 == 0 ? 0 : UInt8(clamping: (2 * $0 + $1) / (2 * $1)) }
    }
}
