import SwiftUI
import StrandDesign
import StrandAnalytics
import WhoopStore
import WhoopProtocol

// MARK: One day of heart-rate samples, summarised

/// Everything derived from the strap's stored HR samples for one day. Each sample is credited with the time until the
/// next (gaps over a minute count as "strap not recording"), so coverage, zone time and energy are all consistent.
struct DayHRStats {
    let samples: [HRSample]
    let zoneSet: HRZoneSet
    let inZone: TimeInZone
    /// Seconds of the day actually covered by recorded heart rate.
    let coveredS: Double
    /// The supported intervals behind `coveredS` (for the coverage caption; never changes scoring).
    let supportedIntervals: [(start: Int, end: Int)]
    /// Time-weighted mean over supported seconds.
    private let meanBPM: Double?
    /// Time-weighted energy estimate over the recorded time (Keytel), nil when there is no data.
    let kcal: Double?

    /// The profile values a summary needs, so it can be built away from the main actor.
    struct Inputs: Sendable {
        let age: Double, maxHROverride: Double?, body: UserProfile
        /// Display zones (#113); the HRmax below still comes from the calibration.
        let scheme: HRZoneScheme
        @MainActor init(_ profile: ProfileStore) {
            age = Double(profile.age)
            scheme = profile.zoneScheme
            maxHROverride = profile.hrMaxOverride > 0 ? Double(profile.hrMaxOverride) : nil
            body = UserProfile(weightKg: profile.weightKg, heightCm: profile.heightCm, age: Double(profile.age), sex: profile.sex)
        }
    }

    /// `maxHR` is the snapshot the day was scored with, when there is one, so zones here match its load.
    init(hr: [HRSample], inputs: Inputs, restingHR: Int?, maxHR: Double? = nil) {
        // Validated once: everything below reads the same supported seconds.
        let support = SupportedHR(raw: hr)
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

    /// Off the main actor: a day is ~86,000 samples.
    @MainActor
    static func build(hr: [HRSample], profile: ProfileStore, restingHR: Int?, maxHR: Double? = nil) async -> DayHRStats {
        let inputs = Inputs(profile)
        return await Task.detached(priority: .userInitiated) {
            DayHRStats(hr: hr, inputs: inputs, restingHR: restingHR, maxHR: maxHR)
        }.value
    }

    var isEmpty: Bool { samples.isEmpty }
    var low: HRSample? { samples.min { $0.bpm < $1.bpm } }
    var peak: HRSample? { samples.max { $0.bpm < $1.bpm } }
    var average: Int? { meanBPM.map { Int($0.rounded()) } }
    /// Minutes in Zone 2 or higher (moderate effort and up).
    var activeMin: Double { (2...5).reduce(0.0) { $0 + inZone.seconds(inZone: $1) } / 60 }
    /// Minutes in Zone 3 or higher (aerobic and up).
    var elevatedMin: Double { (3...5).reduce(0.0) { $0 + inZone.seconds(inZone: $1) } / 60 }
}
