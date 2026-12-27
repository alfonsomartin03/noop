import XCTest
@testable import StrandSync

final class ScoringScheduleTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func decide(_ c: ScoringSchedule.Cause, ago: TimeInterval?, running: Bool = false, onScreen: Bool = true) -> ScoringSchedule.Decision {
        ScoringSchedule.decide(c, now: now, lastEnd: ago.map { now.addingTimeInterval(-$0) }, running: running, onScreen: onScreen)
    }

    func testSavedDataIsThrottled() {
        XCTAssertEqual(decide(.dataSaved, ago: nil), .now)
        XCTAssertEqual(decide(.dataSaved, ago: 60), .now)
        XCTAssertEqual(decide(.dataSaved, ago: 20), .later(now.addingTimeInterval(40)))
        XCTAssertEqual(decide(.dataSaved, ago: 60, onScreen: false), .later(now.addingTimeInterval(14 * 60)))
        XCTAssertEqual(decide(.dataSaved, ago: 900, onScreen: false), .now)
        XCTAssertEqual(decide(.dataSaved, ago: 5, running: true), .later(now.addingTimeInterval(60)))
    }

    func testClockSetBackDoesNotPostponeScoring() { XCTAssertEqual(decide(.dataSaved, ago: -7200), .now) }

    func testOtherCausesRunAtOnceOrRightAfter() {
        for c in [ScoringSchedule.Cause.downloadFinished, .opened, .dayChanged, .zoneChanged, .profileChanged, .handoff, .user] {
            XCTAssertEqual(decide(c, ago: 1, onScreen: false), .now)
            XCTAssertEqual(decide(c, ago: 1, running: true), .afterThisRun)
        }
    }

    func testUnchangedInputsNeedNoRun() {
        XCTAssertFalse(ScoringSchedule.needsRun(.opened, inputsChanged: false))
        XCTAssertTrue(ScoringSchedule.needsRun(.opened, inputsChanged: true))
        XCTAssertTrue(ScoringSchedule.needsRun(.user, inputsChanged: false))
        XCTAssertTrue(ScoringSchedule.needsRun(.handoff, inputsChanged: false))
    }
}
