import Foundation

// FitnessScaleInputs.swift — the candidate inputs for a NOOP fitness scale (#114), as one versioned, deterministic snapshot
// per as-of date. Specification: docs/FITNESS_SCALE.md. This file computes INPUTS and their coverage only: no coefficient,
// score or percentile exists until the reference validation in the spec passes (see `FitnessScaleEvaluation`).
//
// Rules carried here:
//   • only completed local days strictly before the as-of day count, so a value never uses later data;
//   • NOOP nightly values only (imported WHOOP rows are another measurement and are never spliced in);
//   • missing is never zero: a partial step day, a partial load day or an absent night is missing, and a feature below its
//     minimum valid days is unavailable with a reason;
//   • intensity is measured on the calibrated %HRmax bands each day was scored with (`LoadSummary.zoneSeconds`), never on
//     user display zones (#113), so editing zones cannot move fitness;
//   • profile values the user never entered (ProfileStore fallbacks) are missing, not defaults.

public enum FitnessScaleInputs {
    public static let version = "fitness-inputs-v1"
    /// Window of completed local days before the as-of day.
    public static let windowDays = 28
    /// Minimum valid days (or nights) in the window for a behavioural/recovery feature.
    public static let minValidDays = 14
    /// Personal HRV baseline: the 60 completed days before the window, needing this many nights.
    public static let hrvBaselineDays = 60
    public static let minBaselineNights = 20
    /// Fixed intensity definition: calibrated Zone 3 and above (≥ 70 % HRmax).
    public static let vigorousFromZone = 3

    /// One completed local day of NOOP-derived observations. Every field is optional; absent means not observed.
    public struct Day: Equatable, Sendable {
        public let day: String
        /// Nightly resting HR, bpm, and nightly RMSSD, ms (the night ending on this day).
        public let restingHR: Double?
        public let rmssd: Double?
        /// Awake calibrated-band seconds below Zone 1 then Zones 1…5, from a `complete` day load record; nil otherwise.
        public let calibratedZoneSeconds: [Int]?
        /// Strap step count for the day when `StepCounterSample.Window.isComplete`; nil otherwise.
        public let completeSteps: Int?
        public init(day: String, restingHR: Double? = nil, rmssd: Double? = nil, calibratedZoneSeconds: [Int]? = nil,
                    completeSteps: Int? = nil) {
            self.day = day; self.restingHR = restingHR; self.rmssd = rmssd
            self.calibratedZoneSeconds = calibratedZoneSeconds; self.completeSteps = completeSteps
        }
    }

    /// Profile values with whether the user actually entered them.
    public struct Profile: Equatable, Sendable {
        /// Age in years on the as-of date (continuous from a birth date, or a declared whole age); nil when not entered.
        public let ageYears: Double?
        public let sex: String?
        public let heightCm: Double?
        public let weightKg: Double?
        public init(ageYears: Double?, sex: String?, heightCm: Double?, weightKg: Double?) {
            self.ageYears = ageYears; self.sex = sex; self.heightCm = heightCm; self.weightKg = weightKg
        }
    }

    public enum Feature: String, CaseIterable, Sendable {
        case age, sex, heightCm, weightKg, bmi
        case restingHR = "resting_hr"
        case lnRMSSD = "ln_rmssd"
        case lnRMSSDvsBaseline = "ln_rmssd_vs_baseline"
        case vigorousMinPerDay = "vigorous_min_per_day"
        case stepsPerDay = "steps_per_day"
    }

    public struct Value: Equatable, Sendable {
        public let feature: Feature
        public let value: Double?
        /// Valid days (nights) behind the value; nil for profile features.
        public let validDays: Int?
        public let reason: String?
    }

    public struct Snapshot: Equatable, Sendable {
        public let version: String
        public let asOfDay: String
        public let window: [String]
        public let values: [Value]
        public func value(_ f: Feature) -> Double? { values.first { $0.feature == f }?.value }
        public var missing: [Feature] { values.filter { $0.value == nil }.map(\.feature) }
    }

    /// - Parameters:
    ///   - days: NOOP days in any order; only the `windowDays` completed days before `asOfDay` (and the HRV baseline days
    ///     before those) are read.
    ///   - asOfDay: local day label ("yyyy-MM-dd"); that day itself is never read.
    public static func snapshot(days: [Day], profile: Profile, asOfDay: String) -> Snapshot? {
        guard let window = labels(before: asOfDay, count: windowDays),
              let baseline = labels(before: window.first ?? asOfDay, count: hrvBaselineDays) else { return nil }
        let byDay = Dictionary(days.map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a })
        let inWindow = window.compactMap { byDay[$0] }

        func median(_ v: [Double]) -> Double? {
            let s = v.sorted(); guard !s.isEmpty else { return nil }
            return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        }
        func daily(_ f: Feature, _ pick: (Day) -> Double?) -> Value {
            let v = inWindow.compactMap(pick).filter(\.isFinite)
            return v.count >= minValidDays
                ? Value(feature: f, value: median(v), validDays: v.count, reason: nil)
                : Value(feature: f, value: nil, validDays: v.count, reason: "\(v.count) of \(minValidDays) valid days")
        }
        func profileValue(_ f: Feature, _ v: Double?) -> Value {
            Value(feature: f, value: v.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }, validDays: nil, reason: v == nil ? "not entered" : nil)
        }

        let lnR: (Day) -> Double? = { d in d.rmssd.flatMap { $0 > 0 ? log($0) : nil } }
        let ln = daily(.lnRMSSD, lnR)
        let base = baseline.compactMap { byDay[$0] }.compactMap(lnR).filter(\.isFinite)
        let relative: Value = {
            guard let current = ln.value else { return Value(feature: .lnRMSSDvsBaseline, value: nil, validDays: ln.validDays, reason: ln.reason) }
            guard base.count >= minBaselineNights, let b = median(base) else {
                return Value(feature: .lnRMSSDvsBaseline, value: nil, validDays: base.count,
                             reason: "\(base.count) of \(minBaselineNights) baseline nights")
            }
            return Value(feature: .lnRMSSDvsBaseline, value: current - b, validDays: ln.validDays, reason: nil)
        }()
        let bmi: Double? = {
            guard let h = profile.heightCm, let w = profile.weightKg, h > 0, w > 0 else { return nil }
            return w / pow(h / 100, 2)
        }()
        let sexCode: Double? = profile.sex.flatMap { ["male": 1, "female": 0][$0.lowercased()] }

        var values = [
            profileValue(.age, profile.ageYears),
            Value(feature: .sex, value: sexCode, validDays: nil,
                  reason: sexCode == nil ? (profile.sex == nil ? "not entered" : "no reference stratum") : nil),
            profileValue(.heightCm, profile.heightCm), profileValue(.weightKg, profile.weightKg), profileValue(.bmi, bmi),
            daily(.restingHR) { $0.restingHR },
            ln, relative,
            daily(.vigorousMinPerDay) { d in
                d.calibratedZoneSeconds.flatMap { z in z.count >= 6 ? Double(z[vigorousFromZone...].reduce(0, +)) / 60 : nil }
            },
            daily(.stepsPerDay) { $0.completeSteps.map(Double.init) },
        ]
        values.sort { Feature.allCases.firstIndex(of: $0.feature)! < Feature.allCases.firstIndex(of: $1.feature)! }
        return Snapshot(version: version, asOfDay: asOfDay, window: window, values: values)
    }

    /// Week-to-week repeatability of each feature over consecutive snapshots: median and 90th percentile of |Δ| between
    /// snapshots 7 days apart. Personal archive replay can establish stability and coverage only, never accuracy.
    public struct Repeatability: Equatable, Sendable {
        public let feature: Feature
        public let pairs: Int
        public let medianAbsChange: Double?
        public let p90AbsChange: Double?
        /// Share of snapshots where the feature was available.
        public let availability: Double
    }

    public static func repeatability(_ snapshots: [Snapshot]) -> [Repeatability] {
        let byDay = Dictionary(snapshots.map { ($0.asOfDay, $0) }, uniquingKeysWith: { a, _ in a })
        return Feature.allCases.map { f in
            var deltas: [Double] = []
            for s in snapshots {
                guard let next = labels(after: s.asOfDay, count: 7)?.last, let t = byDay[next],
                      let a = s.value(f), let b = t.value(f) else { continue }
                deltas.append(abs(b - a))
            }
            let d = deltas.sorted()
            func q(_ p: Double) -> Double? {
                guard !d.isEmpty else { return nil }
                let h = Double(d.count - 1) * p, lo = Int(h), hi = min(lo + 1, d.count - 1)
                return d[lo] + (h - Double(lo)) * (d[hi] - d[lo])
            }
            let available = snapshots.filter { $0.value(f) != nil }.count
            return Repeatability(feature: f, pairs: d.count, medianAbsChange: q(0.5), p90AbsChange: q(0.9),
                                 availability: snapshots.isEmpty ? 0 : Double(available) / Double(snapshots.count))
        }
    }

    // MARK: - Day labels (fixed-zone arithmetic on "yyyy-MM-dd")

    private static let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }()
    private static func date(_ label: String) -> Date? {
        let p = label.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, let d = utc.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) else { return nil }
        return string(d) == label ? d : nil
    }
    private static func string(_ d: Date) -> String {
        let c = utc.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    /// The `count` labels before `label`, oldest first.
    static func labels(before label: String, count: Int) -> [String]? {
        guard let d = date(label) else { return nil }
        return (1...count).reversed().compactMap { utc.date(byAdding: .day, value: -$0, to: d).map(string) }
    }
    /// The `count` labels after `label`, oldest first.
    static func labels(after label: String, count: Int) -> [String]? {
        guard let d = date(label) else { return nil }
        return (1...count).compactMap { utc.date(byAdding: .day, value: $0, to: d).map(string) }
    }
}
