import XCTest
@testable import StrandAnalytics

/// Alarm scheduling and smart-wake decisions on a simulated clock (no BLE, no timers).
final class AlarmEngineTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()
    func d(_ month: Int, _ day: Int, _ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: h, minute: m))!
    }

    // MARK: scheduling

    func testExactNextOccurrenceToday() {
        let a = AlarmSpec(hour: 7, minute: 0)
        let o = AlarmPlanner.next(a, after: d(11, 2, 6), calendar: cal)
        XCTAssertEqual(o?.deadline, d(11, 2, 7))
        XCTAssertEqual(o?.windowStart, o?.deadline)
    }

    func testRollsToTomorrowAfterTime() {
        let o = AlarmPlanner.next(AlarmSpec(hour: 7, minute: 0), after: d(11, 2, 7, 1), calendar: cal)
        XCTAssertEqual(o?.deadline, d(11, 3, 7))
    }

    func testWeekdaysOnly() {
        // 2026-11-07 is a Saturday; weekdays Mon–Fri (2…6) → next is Monday 11-09.
        let a = AlarmSpec(hour: 7, minute: 0, weekdays: [2, 3, 4, 5, 6])
        XCTAssertEqual(AlarmPlanner.next(a, after: d(11, 7, 8), calendar: cal)?.deadline, d(11, 9, 7))
    }

    func testSmartWindowStart() {
        let a = AlarmSpec(hour: 7, minute: 0, mode: .smart(windowMin: 30))
        XCTAssertEqual(AlarmPlanner.next(a, after: d(11, 2, 1), calendar: cal)?.windowStart, d(11, 2, 6, 30))
    }

    func testDSTFallBackRingsOnce() {
        // 2026-11-01 01:30 happens twice in New York; the alarm rings the first time only.
        let a = AlarmSpec(hour: 1, minute: 30)
        let first = AlarmPlanner.next(a, after: d(10, 31, 23), calendar: cal)!
        let second = AlarmPlanner.next(a, after: first.deadline, calendar: cal)!
        XCTAssertEqual(second.deadline.timeIntervalSince(first.deadline), 25 * 3600)   // next day, not an hour later
    }

    func testDSTSpringForwardSkippedTime() {
        // 2027-03-14 02:30 does not exist in New York; the alarm rings at the next valid time, not never.
        let a = AlarmSpec(hour: 2, minute: 30)
        let after = cal.date(from: DateComponents(year: 2027, month: 3, day: 14, hour: 0))!
        let o = AlarmPlanner.next(a, after: after, calendar: cal)!
        XCTAssertLessThan(o.deadline.timeIntervalSince(after), 4 * 3600)
    }

    func testOverrideRingsOnlyOnItsDay() {
        let a = AlarmSpec(hour: 6, minute: 15, weekdays: [2, 3, 4, 5, 6], mode: .smart(windowMin: 20),
                          replaces: "parent", onlyOn: DateComponents(year: 2026, month: 11, day: 3))
        XCTAssertTrue(a.isOverride)
        let o = AlarmPlanner.next(a, after: d(11, 2, 22), calendar: cal)
        XCTAssertEqual(o?.deadline, d(11, 3, 6, 15))
        XCTAssertEqual(o?.windowStart, d(11, 3, 5, 55))
        XCTAssertNil(AlarmPlanner.next(a, after: d(11, 3, 6, 15), calendar: cal), "never repeats, even on its weekdays")
        XCTAssertEqual(AlarmPlanner.day(of: d(11, 3, 7), calendar: cal), DateComponents(year: 2026, month: 11, day: 3))
    }

    func testSpecsStoredBeforeOverridesStillDecode() throws {
        let old = #"[{"id":"a","hour":7,"minute":0,"weekdays":[2],"mode":{"exact":{}},"enabled":true}]"#
        let specs = try JSONDecoder().decode([AlarmSpec].self, from: Data(old.utf8))
        XCTAssertNil(specs.first?.replaces)
        XCTAssertNil(specs.first?.onlyOn)
    }

    func testDisabledAndMultipleAlarms() {
        let off = AlarmSpec(hour: 5, minute: 0, enabled: false)
        let late = AlarmSpec(hour: 8, minute: 0), early = AlarmSpec(hour: 6, minute: 45)
        XCTAssertNil(AlarmPlanner.next(off, after: d(11, 2, 1), calendar: cal))
        XCTAssertEqual(AlarmPlanner.nextAcross([off, late, early], after: d(11, 2, 1), calendar: cal)?.alarmId, early.id)
    }

    // Smart-wake decisions: SmartWakeTests.swift (timestamped, duration-based evidence).

    // MARK: evidence + states

    func testWakeEvidenceHeuristic() {
        XCTAssertFalse(WakeEvidence.estimate(at: Date(), moveFraction: nil, hrRatio: nil).usable)
        XCTAssertEqual(WakeEvidence.estimate(at: Date(), moveFraction: 0.4, hrRatio: 1.25).wakeLikelihood, 1, accuracy: 1e-9)
        XCTAssertEqual(WakeEvidence.estimate(at: Date(), moveFraction: 0, hrRatio: 1.0).wakeLikelihood, 0, accuracy: 1e-9)
        XCTAssertEqual(WakeEvidence.estimate(at: Date(), moveFraction: nil, hrRatio: 1.125).wakeLikelihood, 0.5, accuracy: 1e-9)
    }

    func testStateMachineRejectsMisleadingJumps() {
        XCTAssertFalse(AlarmStateMachine.canMove(from: .draft, to: .confirmedOnDevice))      // never "on strap" without sync
        XCTAssertFalse(AlarmStateMachine.canMove(from: .pendingSync, to: .triggered))
        XCTAssertTrue(AlarmStateMachine.canMove(from: .pendingSync, to: .confirmedOnDevice))
        XCTAssertTrue(AlarmStateMachine.canMove(from: .pendingSync, to: .failed))
        XCTAssertTrue(AlarmStateMachine.canMove(from: .triggered, to: .dismissed))
        XCTAssertFalse(AlarmStateMachine.canMove(from: .canceled, to: .triggered))
    }
}
