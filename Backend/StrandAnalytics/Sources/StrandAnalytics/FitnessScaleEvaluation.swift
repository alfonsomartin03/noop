import Foundation

// FitnessScaleEvaluation.swift — scores fitness-scale predictions against directly measured VO₂peak/VO₂max (#114).
// Release thresholds are fixed here BEFORE any reference data exists (docs/FITNESS_SCALE.md §6); they are NOOP engineering
// choices, not values from a source. No reference data ships with NOOP, so nothing here establishes accuracy.

public enum FitnessScaleEvaluation {
    /// One prediction paired with one measured test. `reference` is CPET VO₂ in ml/kg/min; never a vendor score or NOOP's
    /// own HR-ratio estimate.
    public struct Pair: Equatable, Sendable {
        public let person: String
        public let predicted: Double?
        public let reference: Double
        /// Days between the snapshot's as-of date and the test.
        public let daysFromTest: Int
        /// Stratum labels for subgroup reporting, e.g. ["sex": "female", "age": "40-59", "bmi": "25-30", "device": "5.0"].
        public let groups: [String: String]
        public init(person: String, predicted: Double?, reference: Double, daysFromTest: Int, groups: [String: String] = [:]) {
            self.person = person; self.predicted = predicted; self.reference = reference
            self.daysFromTest = daysFromTest; self.groups = groups
        }
    }

    // Frozen release gate (§6).
    public static let maxDaysFromTest = 30
    public static let minPeople = 100
    public static let maxMAE = 3.5
    public static let maxAbsBias = 1.0
    public static let maxLoAHalfWidth = 7.0
    public static let minAvailability = 0.8
    /// An added input group must lower holdout MAE by at least this much to be accepted.
    public static let minMAEGain = 0.5
    /// Subgroups with at least this many people are reported and gated: MAE may not exceed the overall by more than 1.5.
    public static let minSubgroupPeople = 20
    public static let maxSubgroupExcessMAE = 1.5

    public struct Report: Equatable, Sendable {
        public let people: Int
        public let pairs: Int
        public let scored: Int
        public let availability: Double
        public let mae: Double?
        public let bias: Double?
        /// Bland–Altman 95 % limits of agreement: bias ± 1.96 SD of (predicted − reference).
        public let limitsOfAgreement: ClosedRange<Double>?
        public let subgroupMAE: [String: (mae: Double, people: Int)]
        public static func == (a: Report, b: Report) -> Bool {
            a.people == b.people && a.pairs == b.pairs && a.scored == b.scored && a.availability == b.availability
                && a.mae == b.mae && a.bias == b.bias && a.limitsOfAgreement == b.limitsOfAgreement
                && a.subgroupMAE.mapValues(\.mae) == b.subgroupMAE.mapValues(\.mae)
        }
    }

    /// One pair per person is used (the one closest to its test), so a person with many tests can't dominate.
    public static func evaluate(_ all: [Pair]) -> Report {
        let eligible = all.filter { abs($0.daysFromTest) <= maxDaysFromTest && $0.reference.isFinite && $0.reference > 0 }
        let perPerson = Dictionary(grouping: eligible, by: \.person).compactMap { $0.value.min { abs($0.daysFromTest) < abs($1.daysFromTest) } }
        let scored = perPerson.filter { $0.predicted?.isFinite == true }
        let err = scored.map { $0.predicted! - $0.reference }
        let n = Double(err.count)
        let bias = err.isEmpty ? nil : err.reduce(0, +) / n
        let mae = err.isEmpty ? nil : err.map(abs).reduce(0, +) / n
        var loa: ClosedRange<Double>?
        if let b = bias, err.count >= 2 {
            let sd = (err.map { ($0 - b) * ($0 - b) }.reduce(0, +) / (n - 1)).squareRoot()
            loa = (b - 1.96 * sd)...(b + 1.96 * sd)
        }
        var sub: [String: (Double, Int)] = [:]
        for key in Set(scored.flatMap(\.groups.keys)) {
            for (value, members) in Dictionary(grouping: scored.filter { $0.groups[key] != nil }, by: { $0.groups[key]! }) {
                sub["\(key)=\(value)"] = (members.map { abs($0.predicted! - $0.reference) }.reduce(0, +) / Double(members.count), members.count)
            }
        }
        return Report(people: perPerson.count, pairs: eligible.count, scored: scored.count,
                      availability: perPerson.isEmpty ? 0 : Double(scored.count) / Double(perPerson.count),
                      mae: mae, bias: bias, limitsOfAgreement: loa, subgroupMAE: sub.mapValues { (mae: $0.0, people: $0.1) })
    }

    /// Fold assignment by person, so no person is in both the fitting and the scoring side.
    public static func personFolds(_ people: [String], folds: Int) -> [String: Int] {
        let ids = Array(Set(people)).sorted()
        return Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0 % max(folds, 1)) })
    }

    public enum Decision: Equatable, Sendable {
        case insufficientReferences(people: Int)
        case release
        case withhold([String])
    }

    /// The numeric-release decision for a candidate model on held-out people.
    public static func decide(_ r: Report) -> Decision {
        guard r.people >= minPeople else { return .insufficientReferences(people: r.people) }
        var failed: [String] = []
        if (r.mae ?? .infinity) > maxMAE { failed.append("MAE above \(maxMAE) ml/kg/min") }
        if abs(r.bias ?? .infinity) > maxAbsBias { failed.append("bias beyond ±\(maxAbsBias)") }
        if let l = r.limitsOfAgreement, max(abs(l.lowerBound), abs(l.upperBound)) > maxLoAHalfWidth { failed.append("limits of agreement wider than ±\(maxLoAHalfWidth)") }
        if r.availability < minAvailability { failed.append("available for under \(Int(minAvailability * 100)) % of people") }
        if let overall = r.mae {
            for (k, v) in r.subgroupMAE where v.people >= minSubgroupPeople && v.mae > overall + maxSubgroupExcessMAE {
                failed.append("subgroup \(k) MAE \(String(format: "%.1f", v.mae))")
            }
        }
        return failed.isEmpty ? .release : .withhold(failed.sorted())
    }

    /// Whether an added input group earns its place: held-out MAE with it must beat without it by `minMAEGain`.
    public static func accepts(added: Report, without: Report) -> Bool {
        guard let a = added.mae, let b = without.mae else { return false }
        return b - a >= minMAEGain
    }
}
