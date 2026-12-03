import XCTest
@testable import StrandAnalytics
import WhoopProtocol

/// #112 stage diagnostics on synthetic HR (HRmax 200 → entry 100, exit 95). They describe the baseline; they tune nothing.
final class WorkoutEndTraceTests: XCTestCase {
    private func segment(_ start: Int, _ seconds: Int, _ bpm: Int) -> [HRSample] {
        (0..<seconds).map { HRSample(ts: start + $0, bpm: bpm) }
    }
    private func traces(_ hr: [HRSample]) -> [WorkoutDetector.EndTrace] {
        let cleaned = HRQuality.clean(hr)
        return WorkoutDetector.endTraces(cleaned: cleaned, support: SupportedHR(cleaned: cleaned), hrMax: 200)
    }

    func testRecoveryTailAboveExitLineKeepsTheEndLate() throws {
        // 30 min at 150 bpm, then 25 min of recovery walking at 104 bpm (above entry), then rest at 70.
        let hr = segment(0, 600, 70) + segment(600, 1800, 150) + segment(2400, 1500, 104) + segment(3900, 1200, 70)
        let t = try XCTUnwrap(traces(hr).first { $0.accepted })
        XCTAssertEqual(t.endStage, .rawRunExit)
        XCTAssertEqual(t.final?.end, 3900, "the end carries the whole recovery tail")
        XCTAssertEqual(t.lastEffortEnd, 2400)
        XCTAssertEqual(t.tailS, 1500)
        XCTAssertEqual(t.entryBPM, 100); XCTAssertEqual(t.exitBPM, 95)
    }

    func testCooldownBelowEntryIsTrimmedAtTheEdge() throws {
        // Effort, then 8 min at 97 (between exit 95 and entry 100: kept by hysteresis), then rest.
        let hr = segment(0, 600, 70) + segment(600, 1800, 150) + segment(2400, 480, 97) + segment(2880, 1200, 70)
        let t = try XCTUnwrap(traces(hr).first { $0.accepted })
        XCTAssertEqual(t.endStage, .edgeTrim)
        XCTAssertEqual(t.final?.end, 2400)
        XCTAssertEqual(t.tailS, 0)
    }

    func testShortPauseThenBurstIsBridged() throws {
        // 20 min effort, 3 min rest, 6 min effort (more active than the pause, so not an edge fragment).
        let hr = segment(0, 300, 70) + segment(300, 1200, 150) + segment(1500, 180, 70) + segment(1680, 360, 150)
            + segment(2040, 900, 70)
        let t = try XCTUnwrap(traces(hr).first { $0.accepted })
        XCTAssertEqual(t.endStage, .bridge)
        XCTAssertEqual(t.final?.end ?? 0, 2040, accuracy: 60)
    }

    func testLongEffortsJoined() throws {
        // Two 20-min efforts 15 min apart: one session via the long join.
        let hr = segment(0, 300, 70) + segment(300, 1200, 150) + segment(1500, 900, 70) + segment(2400, 1200, 150)
            + segment(3600, 900, 70)
        let accepted = traces(hr).filter(\.accepted)
        XCTAssertEqual(accepted.count, 1)
        XCTAssertEqual(accepted.first?.endStage, .longJoin)
    }

    func testTracesMatchDetectedSessions() {
        let hr = segment(0, 600, 70) + segment(600, 1800, 150) + segment(2400, 1500, 104) + segment(3900, 1200, 70)
        let cleaned = HRQuality.clean(hr)
        let support = SupportedHR(cleaned: cleaned)
        let spans = WorkoutDetector.episodes(cleaned, support: support, hrMax: 200).map { TimeSpan($0.start, $0.end) }
        XCTAssertEqual(traces(hr).filter(\.accepted).compactMap(\.final), spans)
    }
}
