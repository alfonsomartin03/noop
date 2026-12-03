import Foundation

// FitnessScale.swift — the Health page's Fitness Scale result (#115) on the #114 contract (docs/FITNESS_SCALE.md).
//
// The numeric release is gated: until `FitnessScaleEvaluation.decide` releases a model on CPET references, the result
// carries contributors, coverage and a state, and `score` is always nil. No score enters history. Pure and deterministic:
// the same days, profile and as-of day give the same result, so late data or a profile edit only changes what it touches.

public enum FitnessScale {
    public static let version = "fitness-scale-v1"
    /// False until a model passes the #114 gate. While false no number is computed or shown.
    public static let numericRelease = false
    /// The newest valid night older than this before the as-of day makes the result stale.
    public static let staleAfterDays = 3
    /// Supported population while unvalidated: adults.
    public static let minAge = 18.0

    public enum State: Equatable, Sendable {
        /// Outside the supported population (e.g. under 18): nothing is computed.
        case unsupported(String)
        /// No band input has its minimum valid days yet.
        case collecting
        /// Some accepted inputs are missing (`missing`).
        case incomplete
        /// Inputs exist but the newest night is older than `staleAfterDays`.
        case stale
        /// Every accepted input is present; the score itself is waiting for validation.
        case awaitingValidation
    }

    public enum Role: String, Sendable { case accepted, candidate }

    public struct Contributor: Equatable, Sendable {
        public let feature: FitnessScaleInputs.Feature
        public let role: Role
        public let value: Double?
        public let validDays: Int?
        public let requiredDays: Int?
        public let reason: String?
    }

    public struct Result: Equatable, Sendable {
        public let version: String
        public let inputsVersion: String
        public let asOfDay: String
        /// First and last day of the 28-day window.
        public let windowStart: String
        public let windowEnd: String
        public let state: State
        public let contributors: [Contributor]
        /// Accepted inputs that are missing, with why.
        public let missing: [String]
        /// Always nil while `numericRelease` is false.
        public let score: Double?
        /// Newest day with a valid night in the window, if any.
        public let newestNight: String?
    }

    static let accepted: [FitnessScaleInputs.Feature] = [.age, .sex, .bmi, .restingHR]
    static let candidates: [FitnessScaleInputs.Feature] = [.lnRMSSDvsBaseline, .lnRMSSD, .vigorousMinPerDay]

    public static func evaluate(days: [FitnessScaleInputs.Day], profile: FitnessScaleInputs.Profile, asOfDay: String) -> Result? {
        guard let snap = FitnessScaleInputs.snapshot(days: days, profile: profile, asOfDay: asOfDay),
              let start = snap.window.first, let end = snap.window.last else { return nil }
        let windowSet = Set(snap.window)
        let newest = days.filter { windowSet.contains($0.day) && ($0.restingHR != nil || $0.rmssd != nil) }.map(\.day).max()
        func contributor(_ f: FitnessScaleInputs.Feature, _ role: Role) -> Contributor {
            let v = snap.values.first { $0.feature == f }
            return Contributor(feature: f, role: role, value: v?.value, validDays: v?.validDays,
                               requiredDays: v?.validDays == nil ? nil : (f == .lnRMSSDvsBaseline ? FitnessScaleInputs.minBaselineNights : FitnessScaleInputs.minValidDays),
                               reason: v?.reason)
        }
        let contributors = accepted.map { contributor($0, .accepted) } + candidates.map { contributor($0, .candidate) }
        let missing = contributors.filter { $0.role == .accepted && $0.value == nil }.map { c in
            "\(label(c.feature)): \(c.reason ?? "missing")"
        }
        let state: State
        if let age = profile.ageYears, age < minAge {
            state = .unsupported("Not available under \(Int(minAge))")
        } else if !contributors.contains(where: { [.restingHR, .lnRMSSD, .vigorousMinPerDay].contains($0.feature) && $0.value != nil }) {
            state = .collecting
        } else if !missing.isEmpty {
            state = .incomplete
        } else if let n = newest, let gap = daysBetween(n, asOfDay), gap > staleAfterDays {
            state = .stale
        } else {
            state = .awaitingValidation
        }
        if case .unsupported = state {
            return Result(version: version, inputsVersion: snap.version, asOfDay: asOfDay, windowStart: start, windowEnd: end,
                          state: state, contributors: [], missing: [], score: nil, newestNight: newest)
        }
        return Result(version: version, inputsVersion: snap.version, asOfDay: asOfDay, windowStart: start, windowEnd: end,
                      state: state, contributors: contributors, missing: missing, score: nil, newestNight: newest)
    }

    public static func label(_ f: FitnessScaleInputs.Feature) -> String {
        switch f {
        case .age: return "Age"
        case .sex: return "Sex"
        case .heightCm: return "Height"
        case .weightKg: return "Weight"
        case .bmi: return "Body size (BMI)"
        case .restingHR: return "Resting heart rate"
        case .lnRMSSD: return "HRV"
        case .lnRMSSDvsBaseline: return "HRV vs your baseline"
        case .vigorousMinPerDay: return "Vigorous minutes"
        case .stepsPerDay: return "Steps"
        }
    }

    /// Display text for a contributor value. HRV is shown in ms (exp of the ln median); the baseline difference in percent.
    public static func valueText(_ c: Contributor) -> String? {
        guard let v = c.value else { return nil }
        switch c.feature {
        case .age: return String(format: "%.1f y", v)
        case .sex: return v == 1 ? "Male" : "Female"
        case .bmi: return String(format: "%.1f kg/m²", v)
        case .heightCm: return String(format: "%.0f cm", v)
        case .weightKg: return String(format: "%.1f kg", v)
        case .restingHR: return String(format: "%.0f bpm", v)
        case .lnRMSSD: return String(format: "%.0f ms", exp(v))
        case .lnRMSSDvsBaseline:
            let pct = (exp(v) - 1) * 100
            return String(format: "%@%.0f %%", pct >= 0 ? "+" : "−", abs(pct))
        case .vigorousMinPerDay: return String(format: "%.0f min/day", v)
        case .stepsPerDay: return String(format: "%.0f/day", v)
        }
    }

    static func daysBetween(_ a: String, _ b: String) -> Int? {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!
        func d(_ s: String) -> Date? {
            let p = s.split(separator: "-").compactMap { Int($0) }
            return p.count == 3 ? c.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) : nil
        }
        guard let x = d(a), let y = d(b) else { return nil }
        return c.dateComponents([.day], from: x, to: y).day
    }
}
