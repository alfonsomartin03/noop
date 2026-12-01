import XCTest
import WhoopProtocol
import WhoopStore
import StrandAnalytics
@testable import NOOP

@MainActor
final class SleepNeedIntegrationTests: XCTestCase {
    func testRepositoryAndPhoneUseTheSameNightLedger() async throws {
        let store = try await WhoopStore.inMemory()
        let repo = Repository(deviceId: "fixture", store: store)
        let now = Date()
        let calendar = Calendar.current
        let labels = (-9 ... -2).map { offset in
            Repository.dayString(calendar.date(byAdding: .day, value: offset, to: now)!)
        }
        let last = try XCTUnwrap(labels.last)
        let wake = try XCTUnwrap(DayMath.range(last)).from + 7 * 3600
        let rows = try labels.map { day -> CachedSleepSession in
            let end = try XCTUnwrap(DayMath.range(day)).from + 7 * 3600
            let start = end - 6 * 3600
            let stages = try JSONEncoder().encode([StageSegment(start: start, end: end, stage: "asleep")])
            return CachedSleepSession(startTs: start, endTs: end, efficiency: 1, restingHr: nil,
                                      avgHrv: nil, stagesJSON: String(decoding: stages, as: UTF8.self), kind: "primary")
        }
        try await store.upsertSleepSessions(rows, deviceId: "fixture-noop")
        try await store.insert(Streams(hr: [HRSample(ts: wake + 3600, bpm: 65)]), deviceId: "fixture")
        // A longer imported episode shares the wake day. It cannot enter NOOP's ledger.
        let imported = CachedSleepSession(startTs: wake - 10 * 3600, endTs: wake, efficiency: 1,
                                          restingHr: nil, avgHrv: nil, stagesJSON: rows.last?.stagesJSON)
        try await store.upsertSleepSessions([imported], deviceId: "fixture")
        await repo.refresh()

        let estimate = try XCTUnwrap(SleepNeed.estimate(endingOn: last, asleepByDay: repo.sleepNeedNights, age: nil))
        XCTAssertEqual(estimate.coveredNights, 7)
        XCTAssertEqual(estimate.debtMin, 630)
        XCTAssertEqual(estimate.upcomingMin, 480)

        let phone = SummaryDetailBuilder.sleepNeedValues(day: last, nights: repo.sleepNeedNights, age: nil)
        XCTAssertEqual(phone["sleepDebtMin"], estimate.debtMin)
        XCTAssertEqual(phone["sleepTargetMin"], estimate.upcomingMin)
        XCTAssertEqual(phone["sleepDebtCoveredNights"], Double(estimate.coveredNights))
    }
}
