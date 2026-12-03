import XCTest
@testable import StrandAnalytics

/// #114: candidate inputs and the frozen validation gate, on synthetic data only.
final class FitnessScaleTests: XCTestCase {
    private func days(_ n: Int, before asOf: String, _ make: (Int) -> FitnessScaleInputs.Day?) -> [FitnessScaleInputs.Day] {
        let labels = FitnessScaleInputs.labels(before: asOf, count: n)!
        return labels.enumerated().compactMap { i, l in make(i).map { d in
            .init(day: l, restingHR: d.restingHR, rmssd: d.rmssd, calibratedZoneSeconds: d.calibratedZoneSeconds, completeSteps: d.completeSteps)
        } }
    }
    private let profile = FitnessScaleInputs.Profile(ageYears: 34.5, sex: "female", heightCm: 170, weightKg: 65)

    func testWindowUsesOnlyCompletedDaysBeforeAsOf() throws {
        let all = days(28, before: "2026-12-03") { _ in .init(day: "", restingHR: 55, rmssd: 60) }
            + [.init(day: "2026-12-03", restingHR: 90, rmssd: 10), .init(day: "2026-12-04", restingHR: 90)]
        let s = try XCTUnwrap(FitnessScaleInputs.snapshot(days: all, profile: profile, asOfDay: "2026-12-03"))
        XCTAssertEqual(s.window.first, "2026-11-05"); XCTAssertEqual(s.window.last, "2026-12-02")
        XCTAssertEqual(s.value(.restingHR), 55, "the as-of day and later never count")
        XCTAssertEqual(s.value(.lnRMSSD)!, log(60), accuracy: 1e-9)
    }

    func testSparseFeaturesAreMissingNotZero() throws {
        // 13 nights of RHR, no load or steps at all.
        let d = days(28, before: "2026-12-03") { i in i < 13 ? .init(day: "", restingHR: 52) : nil }
        let s = try XCTUnwrap(FitnessScaleInputs.snapshot(days: d, profile: profile, asOfDay: "2026-12-03"))
        XCTAssertNil(s.value(.restingHR))
        XCTAssertEqual(s.values.first { $0.feature == .restingHR }?.reason, "13 of 14 valid days")
        XCTAssertNil(s.value(.vigorousMinPerDay)); XCTAssertNil(s.value(.stepsPerDay))
        XCTAssertTrue(s.missing.contains(.stepsPerDay))
    }

    func testVigorousMinutesUseCalibratedZone3AndUp() throws {
        // [<Z1, Z1, Z2, Z3, Z4, Z5] seconds: Z3+ = 600 + 300 + 0 = 15 min per day.
        let d = days(28, before: "2026-12-03") { _ in .init(day: "", calibratedZoneSeconds: [50_000, 3000, 1200, 600, 300, 0]) }
        let s = try XCTUnwrap(FitnessScaleInputs.snapshot(days: d, profile: profile, asOfDay: "2026-12-03"))
        XCTAssertEqual(s.value(.vigorousMinPerDay), 15)
    }

    func testHRVRelativeToCausalBaseline() throws {
        // Baseline (60 days before the window) at 50 ms, window at 60 ms.
        let window = days(28, before: "2026-12-03") { _ in .init(day: "", rmssd: 60) }
        let baseStart = FitnessScaleInputs.labels(before: "2026-12-03", count: 28)!.first!
        let base = days(60, before: baseStart) { _ in .init(day: "", rmssd: 50) }
        let s = try XCTUnwrap(FitnessScaleInputs.snapshot(days: window + base, profile: profile, asOfDay: "2026-12-03"))
        XCTAssertEqual(s.value(.lnRMSSDvsBaseline)!, log(60) - log(50), accuracy: 1e-9)
        let noBase = try XCTUnwrap(FitnessScaleInputs.snapshot(days: window, profile: profile, asOfDay: "2026-12-03"))
        XCTAssertNil(noBase.value(.lnRMSSDvsBaseline))
        XCTAssertNotNil(noBase.value(.lnRMSSD))
    }

    func testProfileFallbacksAreMissingAndBMI() throws {
        let s = try XCTUnwrap(FitnessScaleInputs.snapshot(days: [], profile: profile, asOfDay: "2026-12-03"))
        XCTAssertEqual(s.value(.bmi)!, 65 / (1.7 * 1.7), accuracy: 1e-9)
        XCTAssertEqual(s.value(.sex), 0)
        let blank = FitnessScaleInputs.Profile(ageYears: nil, sex: "nonbinary", heightCm: nil, weightKg: 70)
        let b = try XCTUnwrap(FitnessScaleInputs.snapshot(days: [], profile: blank, asOfDay: "2026-12-03"))
        XCTAssertNil(b.value(.age)); XCTAssertNil(b.value(.bmi))
        XCTAssertEqual(b.values.first { $0.feature == .sex }?.reason, "no reference stratum")
    }

    func testRepeatabilityOverWeeklySnapshots() throws {
        // 56 days of RHR rising 1 bpm per week; every snapshot has a full window.
        let all = days(56, before: "2026-12-03") { i in .init(day: "", restingHR: 55 + Double(i / 7)) }
        let snaps = ["2026-11-19", "2026-11-26", "2026-12-03"].compactMap {
            FitnessScaleInputs.snapshot(days: all, profile: profile, asOfDay: $0)
        }
        let r = try XCTUnwrap(FitnessScaleInputs.repeatability(snaps).first { $0.feature == .restingHR })
        XCTAssertEqual(r.pairs, 2)
        XCTAssertEqual(r.medianAbsChange, 1, "the 28-day median moves one weekly step")
        XCTAssertEqual(r.availability, 1)
    }

    // MARK: Validation gate

    private func pairs(_ n: Int, error: (Int) -> Double, groups: (Int) -> [String: String] = { _ in [:] }) -> [FitnessScaleEvaluation.Pair] {
        (0..<n).map { i in .init(person: "p\(i)", predicted: 40 + error(i), reference: 40, daysFromTest: 3, groups: groups(i)) }
    }

    func testMetricsOnePairPerPersonAndTestWindow() {
        let p = [FitnessScaleEvaluation.Pair(person: "a", predicted: 42, reference: 40, daysFromTest: 2),
                 .init(person: "a", predicted: 50, reference: 40, daysFromTest: 20),
                 .init(person: "b", predicted: 37, reference: 40, daysFromTest: 0),
                 .init(person: "c", predicted: 40, reference: 40, daysFromTest: 45),
                 .init(person: "d", predicted: nil, reference: 40, daysFromTest: 1)]
        let r = FitnessScaleEvaluation.evaluate(p)
        XCTAssertEqual(r.people, 3, "c's test is too far from its snapshot")
        XCTAssertEqual(r.scored, 2)
        XCTAssertEqual(r.mae, 2.5); XCTAssertEqual(r.bias, -0.5)
        XCTAssertEqual(r.availability, 2.0 / 3, accuracy: 1e-9)
    }

    func testReleaseGate() {
        XCTAssertEqual(FitnessScaleEvaluation.decide(FitnessScaleEvaluation.evaluate(pairs(40) { _ in 0 })),
                       .insufficientReferences(people: 40))
        let good = FitnessScaleEvaluation.evaluate(pairs(120) { i in i % 2 == 0 ? 2 : -2 })
        XCTAssertEqual(FitnessScaleEvaluation.decide(good), .release)
        let biased = FitnessScaleEvaluation.evaluate(pairs(120) { _ in 3 })
        guard case .withhold(let why) = FitnessScaleEvaluation.decide(biased) else { return XCTFail() }
        XCTAssertTrue(why.contains { $0.hasPrefix("bias") })
        // A subgroup of 30 with much larger error is withheld even when the overall passes.
        let sub = FitnessScaleEvaluation.evaluate(pairs(120, error: { i in i < 30 ? (i % 2 == 0 ? 6 : -6) : (i % 2 == 0 ? 1 : -1) },
                                                        groups: { i in ["sex": i < 30 ? "female" : "male"] }))
        guard case .withhold(let why2) = FitnessScaleEvaluation.decide(sub) else { return XCTFail() }
        XCTAssertTrue(why2.contains { $0.hasPrefix("subgroup sex=female") })
    }

    func testAddedInputMustEarnItsPlace() {
        let base = FitnessScaleEvaluation.evaluate(pairs(120) { i in i % 2 == 0 ? 3 : -3 })
        XCTAssertTrue(FitnessScaleEvaluation.accepts(added: FitnessScaleEvaluation.evaluate(pairs(120) { i in i % 2 == 0 ? 2.4 : -2.4 }), without: base))
        XCTAssertFalse(FitnessScaleEvaluation.accepts(added: FitnessScaleEvaluation.evaluate(pairs(120) { i in i % 2 == 0 ? 2.8 : -2.8 }), without: base))
    }

    func testPersonFoldsNeverSplitAPerson() {
        let folds = FitnessScaleEvaluation.personFolds(["a", "b", "a", "c", "d"], folds: 2)
        XCTAssertEqual(folds.count, 4)
        XCTAssertEqual(Set(folds.values), [0, 1])
    }
}
