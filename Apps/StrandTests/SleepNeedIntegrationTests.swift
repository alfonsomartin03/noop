import XCTest
import WhoopProtocol
import WhoopStore
@testable import StrandAnalytics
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
        XCTAssertEqual(estimate.upcomingMin, 540)

        let phone = SummaryDetailBuilder.sleepNeedValues(day: last, nights: repo.sleepNeedNights, age: nil)
        XCTAssertEqual(phone["sleepDebtMin"], estimate.debtMin)
        XCTAssertEqual(phone["sleepTargetMin"], estimate.upcomingMin)
        XCTAssertEqual(phone["sleepDebtCoveredNights"], Double(estimate.coveredNights))
        XCTAssertEqual(phone["sleepDebtAfterTargetMin"], estimate.debtAfterTargetMin)
        XCTAssertNil(phone["sleepExertionStrain"])

        // The graph's last day is the debt the card shows.
        let history = SleepNeed.debtHistory(endingOn: last, days: 14, asleepByDay: repo.sleepNeedNights, age: nil)
        XCTAssertEqual(history.last?.debtMin, estimate.debtMin)
        XCTAssertNil(history.first?.debtMin)
        XCTAssertNil(SleepDebtGraph.change(history, days: 7))       // a week earlier has no estimate: no comparison
        XCTAssertEqual(SleepDebtGraph.change(history, days: 1), 90)
    }

    /// Stored workout load reaches the target and the phone values through the repository.
    func testRepositoryUsesStoredWorkoutLoad() async throws {
        let store = try await WhoopStore.inMemory()
        let repo = Repository(deviceId: "fixture", store: store)
        let day = Repository.dayString(Calendar.current.date(byAdding: .day, value: -2, to: Date())!)
        let wake = try XCTUnwrap(DayMath.range(day)).from + 7 * 3600
        let night = CachedSleepSession(startTs: wake - 7 * 3600, endTs: wake, efficiency: 1, restingHr: nil, avgHrv: nil,
                                       stagesJSON: nil, kind: "primary")
        try await store.upsertSleepSessions([night], deviceId: "fixture-noop")
        let a = wake + 3600, b = wake + 2 * 3600
        let workout = WorkoutRow(startTs: a, endTs: b, sport: "Activity", source: "noop", durationS: 3600, energyKcal: nil,
                                 avgHr: 160, maxHr: 170, strain: nil, distanceM: nil, zonesJSON: nil, notes: nil)
        try await store.upsertWorkouts([workout], deviceId: "fixture-noop")
        try await store.insert(Streams(hr: [HRSample(ts: b + 3600, bpm: 65)]), deviceId: "fixture")
        await repo.refresh()
        XCTAssertEqual(repo.sleepExertion.upcoming[day]?.isPartial, true)   // no load record: nothing added, flagged
        XCTAssertEqual(repo.sleepExertion.upcomingMinutes(day), 0)

        let summary = LoadSummary(SupportedHR(raw: (a..<b).map { HRSample(ts: $0, bpm: 160) }), requestedS: b - a, hrMax: 200)
        let record = SessionLoadRecord(start: a, end: b, activeS: b - a, pausedS: 0, unknownS: 0, summary: summary,
                                       evidence: .heartRateStillWrist, movingFraction: nil,
                                       calibration: HRCalibration(hrMax: 200, hrMaxSource: .declared, restingHR: 53, restingSource: .sameDaySleep,
                                                                  effectiveDay: day, version: HRCalibration.version),
                                       loadVersion: CardioLoad.loadVersion, detectorVersion: "test")
        let range = try XCTUnwrap(DayMath.range(day))
        try await store.writeDerived(DerivedBatch(sleepSessions: [night], workouts: [workout],
                                                  loadRecords: [try XCTUnwrap(record.row(day: day))]),
                                     deviceId: "fixture-noop", scope: .replaceDays([day], ranges: [range.from...(range.to - 1)]))
        await repo.refresh()
        let effort = try XCTUnwrap(repo.sleepExertion.upcoming[day])
        XCTAssertFalse(effort.isPartial)
        XCTAssertEqual(effort.load, summary.zoneLoad, accuracy: 1e-9)
        let phone = SummaryDetailBuilder.sleepNeedValues(day: day, nights: repo.sleepNeedNights, age: nil, exertion: repo.sleepExertion)
        XCTAssertEqual(phone["sleepExertionMin"], effort.minutes)
        XCTAssertEqual(phone["sleepExertionStrain"], effort.strain)
        XCTAssertEqual(phone["sleepTargetMin"], 450 + effort.minutes)
    }

    /// The sleep-goal alarm measures against the evening's target, whichever side of midnight bedtime falls on.
    func testSleepGoalUsesTheTargetSetForTheNightInProgress() async throws {
        let store = try await WhoopStore.inMemory()
        let repo = Repository(deviceId: "fixture", store: store)
        let labels = (-8 ... -1).map { Repository.dayString(Calendar.current.date(byAdding: .day, value: $0, to: Date())!) }
        let eve = try XCTUnwrap(labels.last)
        let rows = try labels.map { day -> CachedSleepSession in
            let end = try XCTUnwrap(DayMath.range(day)).from + 7 * 3600, start = end - 6 * 3600
            let stages = try JSONEncoder().encode([StageSegment(start: start, end: end, stage: "asleep")])
            return CachedSleepSession(startTs: start, endTs: end, efficiency: 1, restingHr: nil, avgHrv: nil,
                                      stagesJSON: String(decoding: stages, as: UTF8.self), kind: "primary", sessionId: "s-\(day)")
        }
        try await store.upsertSleepSessions(rows, deviceId: "fixture-noop")
        let wake = try XCTUnwrap(rows.last?.endTs)
        try await store.insert(Streams(hr: [HRSample(ts: wake + 3600, bpm: 65)]), deviceId: "fixture")
        await repo.refresh()
        for start in [wake + 15 * 3600, wake + 18 * 3600] {   // 22:00 and 01:00
            XCTAssertEqual(repo.targetForNight(startingAt: start, sessionId: "tonight", age: nil), 540)
        }
        XCTAssertEqual(repo.targetForNight(startingAt: wake + 15 * 3600, sessionId: "tonight", age: nil),
                       SleepNeed.estimate(endingOn: eve, asleepByDay: repo.sleepNeedNights, age: nil)?.upcomingMin)
        XCTAssertNil(repo.targetForNight(startingAt: wake + 15 * 3600, sessionId: "tonight", age: 17))
    }

    func testGraphTicksCoverTheValues() {
        XCTAssertEqual(SleepDebtGraph.hourTicks(0), [0, 60])
        XCTAssertEqual(SleepDebtGraph.hourTicks(291), [0, 120, 240, 360])
    }

    /// The debt card lands on the graph: Trends ▸ Sleep ▸ Trends, whatever was open there before.
    func testDebtCardOpensTheSleepTrends() throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "noop.tests.sleepDebt"))
        defer { d.removePersistentDomain(forName: "noop.tests.sleepDebt") }
        d.set("Vitals", forKey: "noop.trends.segment"); d.set(true, forKey: "noop.trends.sleep.detail")
        SleepDebtCard.showTrends(d)
        XCTAssertEqual(d.string(forKey: "noop.trends.segment"), TrendsHub.Seg.sleep.rawValue)
        XCTAssertFalse(d.bool(forKey: "noop.trends.sleep.detail"))
    }
}
