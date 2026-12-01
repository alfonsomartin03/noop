import XCTest
import WhoopStore
@testable import StrandAnalytics

final class SleepNeedTests: XCTestCase {
    // WHOOP-reported need and debt are used as-is.
    func testOfficialValuesWin() {
        let s = SleepNeed.summarize(officialNeed: 500, officialDebt: 75, asleep: 420, recentAsleep: [300])!
        XCTAssertTrue(s.isOfficial)
        XCTAssertEqual(s.needMin, 500); XCTAssertEqual(s.debtMin, 75)
    }
    func testOfficialNeedWithoutDebtDerivesShortfall() {
        let s = SleepNeed.summarize(officialNeed: 480, officialDebt: nil, asleep: 400, recentAsleep: [])!
        XCTAssertEqual(s.debtMin, 80)
    }
    // No official need: use max(7.5 h, recent average).
    func testEstimateUsesFloorAndRecentMean() {
        let low = SleepNeed.summarize(officialNeed: nil, officialDebt: nil, asleep: 400, recentAsleep: [360, 380])!
        XCTAssertFalse(low.isOfficial); XCTAssertEqual(low.needMin, 450); XCTAssertEqual(low.debtMin, 50)
        let high = SleepNeed.summarize(officialNeed: nil, officialDebt: nil, asleep: 500, recentAsleep: [480, 520])!
        XCTAssertEqual(high.needMin, 500); XCTAssertEqual(high.debtMin, 0)
    }
    // No sleep recorded => nothing to summarise.
    func testNoSleepNoSummary() {
        XCTAssertNil(SleepNeed.summarize(officialNeed: 480, officialDebt: 10, asleep: nil, recentAsleep: []))
    }
}

extension SleepNeedTests {
    func testRollingDebtUsesFixedBaselineAndOnlyCompleteWindowsAddCatchUp() throws {
        let dates = SleepNeed.affectedWakeDates("2026-10-29")
        XCTAssertEqual(dates.last, "2026-11-04")
        var sleep = Dictionary(uniqueKeysWithValues: dates.map { ($0, 390.0) })
        sleep["2026-11-05"] = 900
        let result = try XCTUnwrap(SleepNeed.estimate(endingOn: "2026-11-04", asleepByDay: sleep, age: 30))
        XCTAssertEqual(result.debtMin, 420)
        XCTAssertEqual(result.upcomingMin, 480)
        sleep.removeValue(forKey: "2026-10-31")
        let partial = try XCTUnwrap(SleepNeed.estimate(endingOn: "2026-11-04", asleepByDay: sleep, age: nil))
        XCTAssertEqual(partial.debtMin, 360)
        XCTAssertEqual(partial.coveredNights, 6)
        XCTAssertEqual(partial.upcomingMin, 450)
        XCTAssertNil(SleepNeed.estimate(endingOn: "2026-11-04", asleepByDay: sleep, age: 17))
    }

    func testMissingNightsAndSurplusCannotEraseUnrelatedDebt() throws {
        let day = "2026-11-07"
        let thin = try XCTUnwrap(SleepNeed.estimate(endingOn: day, asleepByDay: [day: 120], age: nil))
        XCTAssertNil(thin.debtMin)
        XCTAssertEqual(thin.coveredNights, 1)
        let dates = SleepNeed.affectedWakeDates("2026-11-01")
        let sleep = Dictionary(uniqueKeysWithValues: zip(dates, [600.0, 400, 400, 400, 600, 450, 450]))
        let estimate = try XCTUnwrap(SleepNeed.estimate(endingOn: day, asleepByDay: sleep, age: 65))
        XCTAssertEqual(estimate.debtMin, 90)
        XCTAssertNil(SleepNeed.estimate(endingOn: "2026-11-31", asleepByDay: sleep, age: nil))
    }

    func testWakeWindowsUseElapsedTimeAndCreditNapsOnce() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let calendar: Calendar = {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = zone
            return cal
        }()
        func time(_ day: Int, _ hour: Int) throws -> Int {
            let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour)))
            return Int(date.timeIntervalSince1970)
        }
        let timeline = ZoneTimeline(entries: [.init(since: 0, id: zone.identifier)])
        let first = try time(1, 7), second = try time(2, 7), third = try time(3, 7)
        func episode(_ start: Int, _ end: Int, _ kind: String, knownEnd: Int? = nil) throws -> CachedSleepSession {
            let data = try JSONEncoder().encode([StageSegment(start: start, end: knownEnd ?? end, stage: "asleep")])
            return CachedSleepSession(startTs: start, endTs: end, efficiency: nil, restingHr: nil,
                                      avgHrv: nil, stagesJSON: String(decoding: data, as: UTF8.self), kind: kind)
        }
        let episodes = try [
            episode(time(1, 0), first, "primary"),
            episode(time(1, 23), second, "primary"),
            episode(time(2, 23), third, "primary", knownEnd: time(3, 4)),
            episode(time(1, 14), time(1, 15), "nap"),
            episode(time(1, 23), time(2, 1), "nap"),
            episode(time(1, 16), time(1, 17), "uncertain")
        ]
        let observed = SleepNeed.observedSleep(episodes: Array(episodes.reversed()), knownThrough: third + 3600,
                                               dayForTimestamp: timeline.dayString)
        XCTAssertEqual(observed, ["2026-11-02": 540])
        let provisional = SleepNeed.observedSleep(episodes: episodes, knownThrough: second + 3599,
                                                  dayForTimestamp: timeline.dayString)
        XCTAssertTrue(provisional.isEmpty)
    }
}
