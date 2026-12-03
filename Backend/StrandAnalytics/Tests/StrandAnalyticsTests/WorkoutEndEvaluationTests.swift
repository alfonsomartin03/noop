import XCTest
@testable import StrandAnalytics

/// The frozen #112 scoring rules (docs/WORKOUT_END_EVALUATION.md), on synthetic spans only.
final class WorkoutEndEvaluationTests: XCTestCase {
    private func ref(_ s: Int, _ e: Int, _ c: WorkoutEndEvaluation.Confidence = .timestamped, truncated: Bool = false)
        -> WorkoutEndEvaluation.Reference { .init(span: TimeSpan(s, e), confidence: c, truncated: truncated) }

    func testLateEndStillMatchesByReferenceCoverage() {
        // 30-min session detected with a 40-min late end: IoU 0.43 would miss it; coverage is 100 %.
        let r = WorkoutEndEvaluation.evaluate([ref(0, 1800)], detected: [TimeSpan(0, 4200)])
        XCTAssertEqual(r.matched, 1)
        XCTAssertEqual(r.signedEndErrorsS, [2400])
        XCTAssertEqual(r.medianSignedEndS, 2400)
    }

    func testPrematureCutAcceptableAndOnset() {
        let refs = [ref(0, 3600), ref(10_000, 13_600), ref(20_000, 23_600)]
        let det = [TimeSpan(60, 3400), TimeSpan(10_000, 13_700), TimeSpan(20_300, 23_600)]
        let r = WorkoutEndEvaluation.evaluate(refs, detected: det)
        XCTAssertEqual(r.signedEndErrorsS, [-200, 100, 0])
        XCTAssertEqual(r.prematureCuts, 1, "200 s early is past the 120 s rule")
        XCTAssertEqual(r.withinAcceptable, 2, "-200 s is outside ±180 s")
        XCTAssertEqual(r.medianAbsOnsetS, 60)
        XCTAssertEqual(r.prematureCutRate!, 1.0 / 3, accuracy: 1e-9)
    }

    func testMissedUnmatchedFragmentedMerged() {
        let refs = [ref(0, 3600), ref(5000, 6000), ref(6100, 7000), ref(20_000, 21_000)]
        // Ref 0 split in two; refs 1 and 2 merged into one detection; ref 3 missed; one detection with no reference.
        let det = [TimeSpan(0, 2000), TimeSpan(2200, 3600), TimeSpan(5000, 7000), TimeSpan(40_000, 41_000)]
        let r = WorkoutEndEvaluation.evaluate(refs, detected: det)
        XCTAssertEqual(r.fragmented, 1)
        XCTAssertEqual(r.merged, 1)
        XCTAssertEqual(r.matched, 2, "ref 0 via the bigger half; ref 1 or 2 via the merged one")
        XCTAssertEqual(r.missed, 2)
        XCTAssertEqual(r.unmatchedDetections, 2)
    }

    func testTruncatedEndsAreNotScored() {
        let r = WorkoutEndEvaluation.evaluate([ref(0, 1800, truncated: true), ref(5000, 6800)],
                                              detected: [TimeSpan(0, 1500), TimeSpan(5000, 7400)])
        XCTAssertEqual(r.truncated, 1)
        XCTAssertEqual(r.signedEndErrorsS, [600])
    }

    func testSplitIsChronologicalAndConfidentOnly() {
        let refs = (0..<10).map { ref($0 * 1000, $0 * 1000 + 500) } + [ref(99_000, 99_500, .recalled)]
        let s = WorkoutEndEvaluation.split(refs.shuffled())
        XCTAssertEqual(s.tuning.map(\.span.start), [0, 1000, 2000, 3000, 4000, 5000])
        XCTAssertEqual(s.holdout.map(\.span.start), [6000, 7000, 8000, 9000])
        XCTAssertEqual(s.other.count, 1)
    }

    func testQuantile() {
        XCTAssertEqual(WorkoutEndEvaluation.quantile([0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100], 0.9), 90)
        XCTAssertEqual(WorkoutEndEvaluation.quantile([1, 2, 3, 4], 0.5), 2.5)
        XCTAssertNil(WorkoutEndEvaluation.quantile([], 0.5))
    }

    func testReleaseRule() {
        let refs = (0..<12).map { ref($0 * 10_000, $0 * 10_000 + 3600) }
        let base = WorkoutEndEvaluation.evaluate(refs, detected: refs.map { TimeSpan($0.span.start, $0.span.end + 1200) })
        let good = WorkoutEndEvaluation.evaluate(refs, detected: refs.map { TimeSpan($0.span.start, $0.span.end + 60) })
        XCTAssertEqual(WorkoutEndEvaluation.decide(baseline: base, candidate: good), .ship)
        let cuts = WorkoutEndEvaluation.evaluate(refs, detected: refs.map { TimeSpan($0.span.start, $0.span.end - 600) })
        guard case .reject(let why) = WorkoutEndEvaluation.decide(baseline: base, candidate: cuts) else { return XCTFail() }
        XCTAssertTrue(why.contains("premature-cut rate too high"))
        let few = WorkoutEndEvaluation.evaluate(Array(refs.prefix(9)), detected: [])
        XCTAssertEqual(WorkoutEndEvaluation.decide(baseline: few, candidate: few), .insufficientEvidence(holdout: 9))
    }
}
