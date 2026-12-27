import XCTest
@testable import Strand

final class BackfillPolicyTests: XCTestCase {
    func testTheStrapsReportFetchesHistoryOnlyWhenWantedAndDue() {
        func asks(_ since: TimeInterval?, wanted: Bool = true, wakeWindow: Bool = false) -> Bool {
            BackfillPolicy.reportAsksForSync(wanted: wanted, wakeWindow: wakeWindow, now: 10_000, lastBackfillAt: since.map { 10_000 - $0 })
        }
        XCTAssertTrue(asks(540)); XCTAssertTrue(asks(601)); XCTAssertTrue(asks(nil)); XCTAssertTrue(asks(-50), "clock set back")
        XCTAssertFalse(asks(539))
        XCTAssertFalse(asks(9999, wanted: false))
        XCTAssertFalse(asks(9999, wakeWindow: true))
        // What it asks for passes the existing limiter as well.
        XCTAssertTrue(BackfillPolicy.shouldRun(trigger: .strap, now: 10_000, lastBackfillAt: 10_000 - BackfillPolicy.reportFloorSeconds))
        XCTAssertFalse(BackfillPolicy.shouldRun(trigger: .strap, now: 10_000, lastBackfillAt: 9_950))
    }
}
