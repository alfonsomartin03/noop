import XCTest
import StrandAnalytics
@testable import StrandSync

final class DayStoryTests: XCTestCase {
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private let f: (Double) -> String = { "\(Int($0.rounded()))m" }

    func testPastBedtimeWrapsMidnight() {
        let past = { NightMoment.isPastBedtime(nowMin: $0, bedMin: 1380, wakeMin: 420) }
        XCTAssertFalse(past(1379)); XCTAssertTrue(past(1380)); XCTAssertTrue(past(60)); XCTAssertFalse(past(420))
    }

    private func points(_ values: [Double?], end: String = "2026-03-10") -> [(day: String, value: Double)] {
        zip(ScoreHistory.lastDays(values.count, through: end, calendar: utc), values).compactMap { d, v in v.map { (day: d, value: $0) } }
    }
    private func shift(_ values: [Double?], tolerance: Double = 3) -> TrendShift? {
        TrendShift.compare(points(values), through: "2026-03-10", tolerance: tolerance, calendar: utc)
    }

    func testShiftNamesAClearChange() {
        let up = shift([50, 52, 48, 51, 49, 60, 62, 58, 61, 59])
        XCTAssertEqual(up?.earlier, 50); XCTAssertEqual(up?.recent, 60); XCTAssertEqual(up?.direction, .up)
        XCTAssertEqual(shift([60, 62, 58, 61, 59, 50, 52, 48, 51, 49])?.direction, .down)
    }

    func testShiftStaysSteadyBelowToleranceOrInNoise() {
        XCTAssertEqual(shift([50, 50, 50, 50, 50, 52, 52, 52, 52, 52])?.direction, .steady, "under the tolerance")
        XCTAssertEqual(shift([20, 80, 30, 70, 50, 85, 25, 90, 35, 55])?.direction, .steady, "uneven days")
    }

    func testShiftNeedsThreeRecordedDaysInEachHalfAndSkipsMissingOnes() {
        XCTAssertNil(shift([50, 50, nil, nil, nil, 60, 60, 60, 60, 60]))
        XCTAssertNil(shift([60, 60, 60, 60, 60]))
        let gaps = shift([50, nil, 50, 50, nil, 60, nil, 60, nil, 60])
        XCTAssertEqual(gaps?.earlier, 50, "a missing day is not 0"); XCTAssertEqual(gaps?.recent, 60)
        XCTAssertEqual(shift([999, 50, 50, 50, 50, 50, 60, 60, 60, 60, 60])?.earlier, 50, "only ten days count")
    }

    func testRecoveryGapNamesTheFirstUnmetCondition() {
        func why(_ v: [String: Double], nights: Int = 20, today: Bool = false) -> String {
            RecoveryGap.reason(values: v, earlierNights: nights, isToday: today, format: f)
        }
        let full = ["totalSleepMin": 420, "avgHrv": 60, "restingHr": 52.0]
        XCTAssertTrue(why([:]).contains("No sleep was recorded"))
        XCTAssertTrue(why([:], today: true).contains("yet"))
        XCTAssertTrue(why(["totalSleepMin": 100]).contains("at least 180m"))
        XCTAssertTrue(why(["totalSleepMin": 420, "restingHr": 52]).contains("Heart rate variability"))
        XCTAssertTrue(why(["totalSleepMin": 420, "avgHrv": 60]).contains("Resting heart rate"))
        XCTAssertTrue(why(full, nights: 2).contains("after \(Baselines.minNightsSeed) earlier nights; you have 2"))
        XCTAssertTrue(why(full).contains("couldn't score recovery"))
    }

    func testSleepAgainstItsGoal() {
        XCTAssertEqual(SleepBrief.againstGoal(asleep: 420, goal: 480, isTarget: true, format: f), "60m short of your 480m target.")
        XCTAssertEqual(SleepBrief.againstGoal(asleep: 480.3, goal: 480, isTarget: true, format: f), "You reached your 480m target.")
        XCTAssertEqual(SleepBrief.againstGoal(asleep: 500, goal: 480, isTarget: true, format: f), "20m more than your 480m target.")
        XCTAssertEqual(SleepBrief.againstGoal(asleep: 420, goal: 450, isTarget: false, format: f), "30m less than your usual 450m.")
    }
}
