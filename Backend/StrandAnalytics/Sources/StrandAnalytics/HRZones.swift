import Foundation
import WhoopProtocol

// HRZones.swift — HR-max + 5 heart-rate zones and time-in-zone from an HR stream.
//
// HR-max uses Tanaka et al. (2001): HRmax = 208 − 0.7 × age (gender-independent),
// with an optional manual override. The five zones are the conventional %HRmax
// bands used across consumer wearables:
//
//   Zone 1 (50–60% HRmax) — very light / recovery
//   Zone 2 (60–70% HRmax) — light / fat-burn
//   Zone 3 (70–80% HRmax) — moderate / aerobic
//   Zone 4 (80–90% HRmax) — hard / threshold
//   Zone 5 (90–100% HRmax) — maximum
//
// This is the one zone system behind displayed zones, workout zone percentages, the fitted zone load and Edwards load
// (see CardioLoad.swift). The %HRR-band variant is a separately named method, never a silent substitute.

/// A single heart-rate zone defined as a bpm interval [lower, upper).
// One zone: bpm bounds plus the %HRmax it came from (kept for display labels).
public struct HRZone: Equatable, Sendable {
    /// Zone number 1...5.
    public let number: Int
    /// Lower bound (bpm), inclusive.
    public let lower: Double
    /// Upper bound (bpm); exclusive except for the top zone where it is inclusive.
    public let upper: Double
    /// Fraction-of-HRmax lower bound (e.g. 0.50 for Zone 1).
    public let lowerPct: Double
    /// Fraction-of-HRmax upper bound (e.g. 0.60 for Zone 1).
    public let upperPct: Double

    public init(number: Int, lower: Double, upper: Double, lowerPct: Double, upperPct: Double) {
        self.number = number
        self.lower = lower
        self.upper = upper
        self.lowerPct = lowerPct
        self.upperPct = upperPct
    }
}

/// Five HR zones derived from a max HR, plus the max HR itself and its source.
public struct HRZoneSet: Equatable, Sendable {
    /// The five zones, z1...z5, in ascending order.
    public let zones: [HRZone]
    /// Max HR (bpm) the zones were built from.
    public let maxHR: Double
    /// "tanaka" (age formula) or "manual" (caller override).
    public let source: String

    public init(zones: [HRZone], maxHR: Double, source: String) {
        self.zones = zones
        self.maxHR = maxHR
        self.source = source
    }

    /// Return the zone number (1...5) for a bpm value, or 0 when below Zone 1.
    // Top zone is inclusive so exactly-HRmax counts as zone 5; anything under zone 1's floor returns 0.
    public func zoneNumber(forBPM bpm: Double) -> Int {
        for z in zones {
            // Top zone is inclusive at its upper edge so HRmax itself lands in z5.
            if z.number == 5 {
                if bpm >= z.lower { return 5 }
            } else if bpm >= z.lower && bpm < z.upper {
                return z.number
            }
        }
        return 0
    }
}

/// Time spent in each zone (seconds), including below-Zone-1 time as `belowZone1`.
public struct TimeInZone: Equatable, Sendable {
    /// Seconds in each of the five zones, indexed z1...z5 (zone[0] == Zone 1).
    public let seconds: [Double]
    /// Seconds spent below Zone 1 (HR under 50% HRmax).
    public let belowZone1: Double

    public init(seconds: [Double], belowZone1: Double) {
        self.seconds = seconds
        self.belowZone1 = belowZone1
    }

    /// Total counted seconds (Zone 1...5 plus below-Zone-1).
    public var total: Double { seconds.reduce(0, +) + belowZone1 }

    /// Seconds in a specific zone (1...5); 0 for out-of-range zone numbers.
    public func seconds(inZone zone: Int) -> Double {
        guard zone >= 1 && zone <= 5 else { return 0 }
        return seconds[zone - 1]
    }
}

public enum HRZones {

    /// %HRmax band edges for zones 1...5: [0.50, 0.60, 0.70, 0.80, 0.90, 1.00].
    public static let zoneEdges: [Double] = [0.50, 0.60, 0.70, 0.80, 0.90, 1.00]

    /// Tanaka (2001) age-predicted max HR: 208 − 0.7 × age (gender-independent).
    public static func tanakaMaxHR(age: Double) -> Double {
        208.0 - 0.7 * age
    }

    /// Build the 5-zone set from age (Tanaka) or a manual `maxHROverride`.
    ///
    /// - Parameters:
    ///   - age: age in years (used only when `maxHROverride` is nil).
    ///   - maxHROverride: explicit HRmax (bpm); when provided, `source == "manual"`.
    public static func zones(age: Double, maxHROverride: Double? = nil) -> HRZoneSet {
        let maxHR: Double
        let source: String
        if let override = maxHROverride {
            maxHR = override
            source = "manual"
        } else {
            maxHR = tanakaMaxHR(age: age)
            source = "tanaka"
        }
        return zones(maxHR: maxHR, source: source)
    }

    /// Build the 5-zone set directly from a known max HR.
    public static func zones(maxHR: Double, source: String = "manual") -> HRZoneSet {
        var built: [HRZone] = []
        for i in 0..<5 {
            let loPct = zoneEdges[i]
            let hiPct = zoneEdges[i + 1]
            built.append(HRZone(
                number: i + 1,
                lower: loPct * maxHR,
                upper: hiPct * maxHR,
                lowerPct: loPct,
                upperPct: hiPct
            ))
        }
        return HRZoneSet(zones: built, maxHR: maxHR, source: source)
    }

    /// Time-in-zone (seconds) over the supported seconds of an HR stream (see `SupportedHR`): a sensor gap adds no time
    /// to any zone. Input is validated and sorted first.
    ///
    /// - Parameters:
    ///   - hr: `[HRSample]` in any order.
    ///   - zoneSet: the zone definitions to bucket against.
    public static func timeInZone(_ hr: [HRSample], zoneSet: HRZoneSet) -> TimeInZone {
        timeInZone(SupportedHR(raw: hr), zoneSet: zoneSet)
    }

    public static func timeInZone(_ support: SupportedHR, zoneSet: HRZoneSet) -> TimeInZone {
        var zoneSeconds = [Double](repeating: 0, count: 5)
        var below: Double = 0
        for x in support.intervals {
            let z = zoneSet.zoneNumber(forBPM: Double(x.bpm))
            if z >= 1 { zoneSeconds[z - 1] += Double(x.seconds) } else { below += Double(x.seconds) }
        }
        return TimeInZone(seconds: zoneSeconds, belowZone1: below)
    }
}

// MARK: - Display zone scheme (#113)
//
// Users may replace the automatic %HRmax bands with five fixed BPM cutoffs for *classification and display only*: live
// zone, day/workout zone time, Activity trends and the phone summary's zone minutes. The calibrated bands above stay
// behind fitted load, strain, workout detection and sleep-need exertion, so editing display cutoffs never moves a score.
//
// Contract (`zones-display-v1`): one lower cutoff per zone in whole BPM, strictly increasing, each in `acceptedBPM`.
// Below the Zone 1 cutoff is unzoned (0); a reading exactly on a cutoff is in the higher zone; Zone 5 is open-ended.
// Custom cutoffs are absolute and do not follow age or HRmax. Anything invalid falls back to automatic.

public enum HRZoneScheme: Equatable, Sendable {
    case automatic
    case custom(HRZoneCutoffs)

    public static let contractVersion = "zones-display-v1"

    /// Stable identity for caches and stored projections that depend on the scheme.
    public var identity: String {
        switch self {
        case .automatic: return "\(Self.contractVersion):auto"
        case .custom(let c): return "\(Self.contractVersion):custom:" + c.lowerBPM.map(String.init).joined(separator: ",")
        }
    }

    public var isCustom: Bool { if case .custom = self { return true } else { return false } }

    /// The zones to show for a calibrated HRmax (the day's snapshot or the profile's current value).
    public func zoneSet(maxHR: Double) -> HRZoneSet {
        switch self {
        case .automatic: return HRZones.zones(maxHR: maxHR, source: "automatic")
        case .custom(let c): return c.zoneSet(maxHR: maxHR)
        }
    }

    /// Persisted form: a valid five-value array (whole numbers, or their decimal text) is custom; anything else (missing,
    /// wrong length, out of range, not increasing, non-integer) is automatic.
    public init(persisted: [Any]?) {
        guard let raw = persisted else { self = .automatic; return }
        let ints = raw.compactMap { v -> Int? in
            if let i = v as? Int { return i }
            if let d = v as? Double, d.isFinite, d == d.rounded() { return Int(d) }
            if let t = v as? String { return Int(t) }   // launch-argument arrays arrive as text
            return nil
        }
        if ints.count == raw.count, let c = try? HRZoneCutoffs(ints) { self = .custom(c) } else { self = .automatic }
    }
}

public struct HRZoneCutoffs: Equatable, Sendable {
    /// Lower cutoffs for Zones 1…5, BPM.
    public let lowerBPM: [Int]
    /// Accepted range for any cutoff, BPM (resting floor to a ceiling above any plausible adult maximum).
    public static let acceptedBPM = 40...240

    public enum Invalid: Error, Equatable, Sendable {
        case count(Int)
        case outOfRange(zone: Int, bpm: Int)
        case notIncreasing(zone: Int)
    }

    public init(_ lowerBPM: [Int]) throws {
        guard lowerBPM.count == 5 else { throw Invalid.count(lowerBPM.count) }
        for (i, v) in lowerBPM.enumerated() where !Self.acceptedBPM.contains(v) { throw Invalid.outOfRange(zone: i + 1, bpm: v) }
        for i in 1..<5 where lowerBPM[i] <= lowerBPM[i - 1] { throw Invalid.notIncreasing(zone: i + 1) }
        self.lowerBPM = lowerBPM
    }

    /// The automatic bands for `maxHR`, rounded to whole BPM: the starting point for an edit.
    public static func automatic(maxHR: Double) -> [Int] {
        (0..<5).map { Int((HRZones.zoneEdges[$0] * maxHR).rounded()) }
    }

    /// Zone 5's upper edge is only a label (Zone 5 is open-ended): HRmax, or one above the cutoff when HRmax is lower.
    public func zoneSet(maxHR: Double) -> HRZoneSet {
        let top = max(maxHR, Double(lowerBPM[4] + 1))
        let zones = (0..<5).map { i -> HRZone in
            let lo = Double(lowerBPM[i]), hi = i < 4 ? Double(lowerBPM[i + 1]) : top
            return HRZone(number: i + 1, lower: lo, upper: hi, lowerPct: maxHR > 0 ? lo / maxHR : 0, upperPct: maxHR > 0 ? hi / maxHR : 0)
        }
        return HRZoneSet(zones: zones, maxHR: maxHR, source: "custom")
    }
}

/// Supported seconds per whole BPM, so stored time can be re-bucketed under any zone scheme without the raw stream.
public struct BPMHistogram: Codable, Equatable, Sendable {
    /// BPM of `seconds[0]`.
    public let start: Int
    public let seconds: [Int]

    public init(start: Int, seconds: [Int]) { self.start = start; self.seconds = seconds }

    init(_ support: SupportedHR) {
        let bpms = support.intervals.map(\.bpm)
        guard let lo = bpms.min(), let hi = bpms.max() else { self.init(start: 0, seconds: []); return }
        var s = [Int](repeating: 0, count: hi - lo + 1)
        for x in support.intervals { s[x.bpm - lo] += x.seconds }
        self.init(start: lo, seconds: s)
    }

    public var totalSeconds: Int { seconds.reduce(0, +) }

    /// Seconds below Zone 1, then in Zones 1…5 (six entries), for `zoneSet`.
    public func zoneSeconds(_ zoneSet: HRZoneSet) -> [Int] {
        var out = [Int](repeating: 0, count: 6)
        for (i, s) in seconds.enumerated() where s > 0 { out[zoneSet.zoneNumber(forBPM: Double(start + i))] += s }
        return out
    }
}
