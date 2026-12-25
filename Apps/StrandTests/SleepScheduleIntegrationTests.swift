import XCTest
import WhoopProtocol
import WhoopStore
@testable import StrandAnalytics
@testable import NOOP

/// The Overview's bed/wake recommendation reads the merged main sleeps and tonight's target (synthetic nights).
@MainActor
final class SleepScheduleIntegrationTests: XCTestCase {
    func testRepositoryRecommendsFromUsualTimesAndAlarm() async throws {
        let store = try await WhoopStore.inMemory()
        let repo = Repository(deviceId: "fixture", store: store)
        let now = Date()
        let calendar = Calendar.current
        // Eight nights, 23:30 → 07:00 local (wake on each labelled day), all asleep.
        let rows = try (-9 ... -2).map { offset -> CachedSleepSession in
            let day = Repository.dayString(calendar.date(byAdding: .day, value: offset, to: now)!)
            let end = try XCTUnwrap(DayMath.range(day)).from + 7 * 3600
            let start = end - 450 * 60
            let stages = try JSONEncoder().encode([StageSegment(start: start, end: end, stage: "asleep")])
            return CachedSleepSession(startTs: start, endTs: end, efficiency: 0.9, restingHr: nil, avgHrv: nil,
                                      stagesJSON: String(decoding: stages, as: UTF8.self), kind: "primary")
        }
        try await store.upsertSleepSessions(rows, deviceId: "fixture-noop")
        await repo.refresh()

        let r = try XCTUnwrap(repo.sleepSchedule(now: now, age: nil, alarmDeadline: nil))
        XCTAssertEqual(r.wakeSource, .usual)
        XCTAssertEqual(r.usualWakeMin, 7 * 60)
        XCTAssertEqual(r.usualBedMin, 23 * 60 + 30)
        XCTAssertEqual(r.nights, 8)
        let target = repo.sleepEstimate(on: Repository.dayString(now), age: nil)?.upcomingMin ?? SleepNeed.floorMin
        XCTAssertEqual(r.targetMin, target)
        XCTAssertLessThanOrEqual(SleepSchedule.forward(from: r.bedMin, to: r.usualBedMin!), SleepSchedule.maximumShiftMin)

        // An alarm due within 24 h becomes the wake anchor; one further away is ignored.
        let soon = now.addingTimeInterval(10 * 3600)
        let withAlarm = try XCTUnwrap(repo.sleepSchedule(now: now, age: nil, alarmDeadline: soon))
        XCTAssertEqual(withAlarm.wakeSource, .alarm)
        let hm = ZoneTimeline.shared.hourMinute(Int(soon.timeIntervalSince1970))
        XCTAssertEqual(withAlarm.wakeMin, hm.hour * 60 + hm.minute)
        XCTAssertEqual(repo.sleepSchedule(now: now, age: nil, alarmDeadline: now.addingTimeInterval(30 * 3600))?.wakeSource, .usual)

        // Under 18: a 9-h target.
        XCTAssertEqual(repo.sleepSchedule(now: now, age: 16, alarmDeadline: nil)?.targetMin, 540)
    }

    func testNoRecommendationWithoutNightsOrAlarm() async throws {
        let repo = Repository(deviceId: "fixture", store: try await WhoopStore.inMemory())
        await repo.refresh()
        XCTAssertNil(repo.sleepSchedule(age: nil, alarmDeadline: nil))
        XCTAssertNotNil(repo.sleepSchedule(age: nil, alarmDeadline: Date().addingTimeInterval(8 * 3600)))
    }

    /// Pages reload a day's sleep only when `dataVersion` moves, so a night found by background scoring must move it.
    @MainActor
    func testANewlyScoredNightReloadsOpenPagesOnce() async throws {
        let store = try await WhoopStore.inMemory()
        let repo = Repository(deviceId: "my-whoop", store: store)
        await repo.refresh()
        let before = repo.dataVersion, now = Int(Date().timeIntervalSince1970)
        try await store.upsertSleepSessions([CachedSleepSession(startTs: now - 5 * 3600, endTs: now - 3600, efficiency: 0.9, restingHr: 52,
                                                                avgHrv: 50, stagesJSON: nil, kind: "primary", sessionId: "sleep-1")],
                                            deviceId: "my-whoop-noop")
        await repo.refresh()
        XCTAssertEqual(repo.sleeps.count, 1)
        XCTAssertEqual(repo.dataVersion, before + 1)
        await repo.refresh()
        XCTAssertEqual(repo.dataVersion, before + 1, "the same rows must not reload anything")
    }
}
