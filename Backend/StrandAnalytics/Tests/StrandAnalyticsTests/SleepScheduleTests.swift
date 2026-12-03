import XCTest
@testable import StrandAnalytics

final class SleepScheduleTests: XCTestCase {
    private func hm(_ h: Int, _ m: Int = 0) -> Int { h * 60 + m }
    private func nights(bed: Int, wake: Int, count: Int = 10, efficiency: Double? = 0.9) -> [SleepSchedule.Night] {
        (0..<count).map { _ in .init(bedMin: bed, wakeMin: wake, efficiency: efficiency) }
    }

    func testUnavailableWithFewNightsAndNoAlarm() {
        XCTAssertNil(SleepSchedule.recommend(nights: nights(bed: hm(23), wake: hm(7), count: 4), targetMin: 450))
    }

    func testAlarmAloneGivesScheduleWithoutUsualTimes() throws {
        let r = try XCTUnwrap(SleepSchedule.recommend(nights: [], targetMin: 450, alarmWakeMin: hm(6, 30)))
        XCTAssertEqual(r.wakeSource, .alarm)
        XCTAssertEqual(r.wakeMin, hm(6, 30))
        // 450 asleep + 30 default awake = 8 h in bed → 22:30.
        XCTAssertEqual(r.bedMin, hm(22, 30))
        XCTAssertNil(r.usualBedMin)
        XCTAssertEqual(r.unmetMin, 0)
    }

    func testUsualWakeIsTheAnchorAndBedtimeComesFromTheTarget() throws {
        // Usual 23:30 → 07:00 (7.5 h in bed). Target 450 at 90 % efficiency = 500 in bed → 22:40 (50 min earlier).
        let r = try XCTUnwrap(SleepSchedule.recommend(nights: nights(bed: hm(23, 30), wake: hm(7)), targetMin: 450))
        XCTAssertEqual(r.wakeSource, .usual)
        XCTAssertEqual(r.wakeMin, hm(7))
        XCTAssertEqual(r.inBedMin, 500)
        XCTAssertEqual(r.bedMin, hm(22, 40))
        XCTAssertEqual(r.unmetMin, 0)
        XCTAssertEqual(r.bedSpreadMin, 0)
    }

    func testBedtimeMovesAtMostAnHourEarlier() throws {
        // Target 9 h at 90 % = 600 in bed; usual 450 in bed → capped at 510, 90 min unmet.
        let r = try XCTUnwrap(SleepSchedule.recommend(nights: nights(bed: hm(23, 30), wake: hm(7)), targetMin: 540))
        XCTAssertEqual(r.bedMin, hm(22, 30))
        XCTAssertEqual(r.inBedMin, 510)
        XCTAssertEqual(r.unmetMin, 90)
    }

    func testSmallerTargetKeepsTheUsualBedtime() throws {
        // Usual 22:00 → 07:00 (540 in bed) and a 450 target: bedtime stays at 22:00 for regularity.
        let r = try XCTUnwrap(SleepSchedule.recommend(nights: nights(bed: hm(22), wake: hm(7)), targetMin: 450))
        XCTAssertEqual(r.bedMin, hm(22))
        XCTAssertEqual(r.inBedMin, 540)
    }

    func testFarLaterAlarmDoesNotKeepHoursExtraInBed() throws {
        let r = try XCTUnwrap(SleepSchedule.recommend(nights: nights(bed: hm(22), wake: hm(6)), targetMin: 450,
                                                      alarmWakeMin: hm(11)))
        XCTAssertEqual(r.wakeMin, hm(11))
        XCTAssertEqual(r.inBedMin, 500)
        XCTAssertEqual(r.bedMin, hm(2, 40))
    }

    func testEarlierAlarmMovesBedtimeWithinTheCap() throws {
        // Usual 23:00 → 07:00; alarm 05:30 → usual bedtime gives 390 in bed; ideal 500 → cap 450, 50 unmet.
        let r = try XCTUnwrap(SleepSchedule.recommend(nights: nights(bed: hm(23), wake: hm(7)), targetMin: 450,
                                                      alarmWakeMin: hm(5, 30)))
        XCTAssertEqual(r.bedMin, hm(22))
        XCTAssertEqual(r.unmetMin, 50)
        XCTAssertEqual(r.usualWakeMin, hm(7))
    }

    func testMedianAcrossMidnight() throws {
        let beds = [hm(23, 40), hm(23, 50), hm(0, 0), hm(0, 10), hm(0, 20)]
        let n = beds.map { SleepSchedule.Night(bedMin: $0, wakeMin: hm(8), efficiency: 0.9) }
        let r = try XCTUnwrap(SleepSchedule.recommend(nights: n, targetMin: 450))
        XCTAssertEqual(r.usualBedMin, 0)
        XCTAssertEqual(r.bedSpreadMin, 10)
        XCTAssertEqual(SleepSchedule.circularMedian([hm(23, 50), hm(0, 10)]), 0)
    }

    func testIrregularWakesShowSpreadAndUseTheMedian() throws {
        let wakes = [hm(6), hm(6, 30), hm(7), hm(9), hm(10), hm(6, 45), hm(7, 15)]
        let n = wakes.map { SleepSchedule.Night(bedMin: hm(23), wakeMin: $0, efficiency: 0.9) }
        let r = try XCTUnwrap(SleepSchedule.recommend(nights: n, targetMin: 450))
        XCTAssertEqual(r.wakeMin, hm(7))
        XCTAssertEqual(r.wakeSpreadMin, 30)
    }

    func testOnlyTheLastFourteenNightsCount() throws {
        let old = nights(bed: hm(1), wake: hm(9), count: 20)
        let recent = nights(bed: hm(22, 30), wake: hm(6, 30), count: 14)
        let r = try XCTUnwrap(SleepSchedule.recommend(nights: old + recent, targetMin: 450))
        XCTAssertEqual(r.usualWakeMin, hm(6, 30))
        XCTAssertEqual(r.nights, 14)
    }

    func testAwakeTimeUsesBoundsAndPercentEfficiency() {
        XCTAssertEqual(SleepSchedule.awakeMinutes(nights(bed: 0, wake: 0, efficiency: 90), targetMin: 450), 50, accuracy: 0.01)
        XCTAssertEqual(SleepSchedule.awakeMinutes(nights(bed: 0, wake: 0, efficiency: 0.99), targetMin: 450), 10)
        XCTAssertEqual(SleepSchedule.awakeMinutes(nights(bed: 0, wake: 0, efficiency: 0.5), targetMin: 450), 90)
        XCTAssertEqual(SleepSchedule.awakeMinutes(nights(bed: 0, wake: 0, efficiency: nil), targetMin: 450), 30)
    }

    func testInvalidTargetGivesNothing() {
        XCTAssertNil(SleepSchedule.recommend(nights: nights(bed: hm(23), wake: hm(7)), targetMin: .nan))
        XCTAssertNil(SleepSchedule.recommend(nights: nights(bed: hm(23), wake: hm(7)), targetMin: 0))
    }
}
