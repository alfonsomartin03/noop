import XCTest
@testable import StrandSync

final class AutoSyncTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func runs(_ c: AutoSync.Cause, after s: TimeInterval?, failed: Bool = false, busy: Bool = false) -> Bool {
        AutoSync.shouldRun(c, now: t0, lastTry: s.map { t0.addingTimeInterval(-$0) }, failed: failed, busy: busy)
    }

    func testClearReasonsAlwaysSync() {
        for c in [AutoSync.Cause.opened, .joinedWiFi, .downloadFinished, .changed] {
            XCTAssertTrue(runs(c, after: 0, failed: true, busy: true))
        }
    }

    func testALongDownloadIsSentAsItArrives() {
        XCTAssertTrue(runs(.dataSaved, after: nil))
        XCTAssertFalse(runs(.dataSaved, after: 9))
        XCTAssertTrue(runs(.dataSaved, after: 10))
        XCTAssertFalse(runs(.dataSaved, after: 60, busy: true))
        XCTAssertFalse(runs(.dataSaved, after: 60, failed: true), "the Mac is away: wait for the end of the download")
    }

    func testAStrapReportOnlyRetriesAFailedSync() {
        XCTAssertFalse(runs(.strapWoke, after: 3600))
        XCTAssertTrue(runs(.strapWoke, after: 600, failed: true))
        XCTAssertFalse(runs(.strapWoke, after: 300, failed: true))
        XCTAssertFalse(runs(.strapWoke, after: 600, failed: true, busy: true))
    }

    func testOnlyJoiningANetworkCounts() {
        var d = WiFiWatcher.JoinDetector()
        XCTAssertTrue(d.update(connected: true, network: ["192.168.1.1"]), "already on Wi-Fi at launch")
        XCTAssertFalse(d.update(connected: true, network: ["192.168.1.1"]))
        XCTAssertFalse(d.update(connected: false, network: []))
        XCTAssertTrue(d.update(connected: true, network: ["192.168.1.1"]), "back home")
        XCTAssertTrue(d.update(connected: true, network: ["10.0.0.1"]), "straight to another network")
    }

    func testRetriesSoonAtFirstThenEveryMinute() {
        XCTAssertEqual((0..<7).map { AutoSync.retryDelay(attempt: $0) }, [2, 5, 10, 20, 30, 60, 60])
    }

    func testProgressOnlyMovesForwardAndFollowsTheStrap() {
        var p = SyncProgress()
        p.received(0.5, from: .strap)
        p.sent(1, strap: 0.5)
        XCTAssertEqual(p.sending, 0.5, "all sent so far, but the strap is only half way")
        p.sent(0.1, strap: 0.6)      // the next part starts
        XCTAssertEqual(p.sending, 0.5)
        p.received(0.4, from: .strap)
        XCTAssertEqual(p.receiving, 0.5)
        p.received(0.2, from: .mac)
        XCTAssertEqual(p.receiving, 0.2, "scores are a new transfer")
        p.sent(1); p.received(.nan, from: .mac); p.received(7, from: .mac)
        XCTAssertEqual(p.sending, 1); XCTAssertEqual(p.receiving, 1)
    }

    func testTheMacsPartIsOneLineThatNeverStepsBack() {
        var p = SyncProgress()
        p.received(0, from: .strap); p.received(0.9, from: .strap)
        XCTAssertEqual(p.mac, 0, "the strap's download isn't the Mac's progress")
        p.sent(1)
        XCTAssertEqual(p.mac, 0.5)
        p.received(0, from: .mac)
        XCTAssertEqual(p.mac, 0.5, "the Mac's results start")
        p.received(1, from: .mac)
        XCTAssertEqual(p.mac, 1)
    }
}
