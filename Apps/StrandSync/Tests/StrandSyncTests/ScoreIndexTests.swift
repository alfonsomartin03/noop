import XCTest
import WhoopStore
@testable import StrandSync

/// The phone's display index must give the same answers as `ScoreHistory`, only faster.
final class ScoreIndexTests: XCTestCase {
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private func s(_ day: String, _ values: [String: Double], rev: Int64 = 1, removed: Bool = false) -> DailySummary {
        DailySummary(day: day, revision: rev, changedAt: 0, values: values, coverage: [:], removed: removed)
    }

    func testKeepsTheNewestRevisionAndDropsRemovedDays() {
        let i = ScoreIndex([s("2026-03-02", ["recovery": 50], rev: 2), s("2026-03-02", ["recovery": 70], rev: 9),
                            s("2026-03-01", ["recovery": 40]), s("2026-03-03", [:], removed: true)])
        XCTAssertEqual(i.days.map(\.day), ["2026-03-01", "2026-03-02"])
        XCTAssertEqual(i["2026-03-02"]?.values["recovery"], 70)
        XCTAssertEqual(i.newest, "2026-03-02")
        XCTAssertNil(i["2026-03-03"])
        XCTAssertNil(ScoreIndex().newest)
    }

    func testAveragesMatchScoreHistoryAcrossGaps() {
        let all = ScoreHistory.lastDays(120, through: "2026-04-30", calendar: utc)
        let sums = all.enumerated().compactMap { i, d in i % 7 == 3 ? nil : s(d, i % 5 == 0 ? [:] : ["strain": Double(i % 13)]) }
        let index = ScoreIndex(sums.shuffled())
        for (count, end) in [(30, "2026-04-30"), (91, "2026-04-30"), (30, "2026-02-11"), (7, "2026-01-02"), (30, "2025-06-01")] {
            let days = ScoreHistory.lastDays(count, through: end, calendar: utc)
            XCTAssertEqual(index.average("strain", days: count, through: end, calendar: utc),
                           ScoreHistory.average(ScoreHistory.series("strain", days: days, in: sums)), "\(count) to \(end)")
        }
    }

    /// The same rule as the Mac's 30-day average: earlier recorded values only, at least 3, at most the last 30.
    func testUsualLeavesOutTheDayItselfAndNeedsThreeValues() {
        let i = ScoreIndex([s("2026-02-20", ["avgHrv": 50]), s("2026-03-01", ["avgHrv": 40]), s("2026-03-02", ["avgHrv": 60]),
                            s("2026-03-03", ["avgHrv": 500])])
        XCTAssertEqual(i.usual("avgHrv", before: "2026-03-03"), 50)
        XCTAssertNil(i.usual("avgHrv", before: "2026-03-02"), "two values are not an average yet")
        XCTAssertNil(i.usual("avgHrv", before: "2026-02-20"))
        XCTAssertNil(i.usual("recovery", before: "2026-03-03"))
    }

    func testUsualTakesTheLastThirtyValuesAndSkipsMissingDays() {
        let all = ScoreHistory.lastDays(80, through: "2026-04-30", calendar: utc)
        let sums = all.enumerated().map { i, d in s(d, i % 2 == 0 ? ["restingHr": Double(i)] : [:]) }
        // Before the last day: even positions 78, 76 … 20 are the newest 30 values.
        XCTAssertEqual(ScoreIndex(sums).usual("restingHr", before: "2026-04-30"), 49)
    }

    func testDayLabelsRoundTripAndRejectMalformedDays() {
        XCTAssertEqual(ScoreHistory.noon("2026-03-08", calendar: utc).map { ScoreHistory.day($0, calendar: utc) }, "2026-03-08")
        for bad in ["", "2026-3-8", "2026-02-30", "2026-13-01", "not-a-day", "2026-03-08-1"] {
            XCTAssertNil(ScoreHistory.noon(bad, calendar: utc), bad)
        }
    }

    func testSleepSentence() {
        let f: (Double) -> String = { "\(Int($0))m" }
        XCTAssertNil(SleepBrief.sentence(asleep: nil, usual: 450, format: f), "no sleep is not 0 minutes")
        XCTAssertEqual(SleepBrief.sentence(asleep: 400, usual: nil, format: f), "You slept 400m.")
        XCTAssertEqual(SleepBrief.sentence(asleep: 440, usual: 450, format: f), "You slept 440m, about your usual.")
        XCTAssertEqual(SleepBrief.sentence(asleep: 400, usual: 450, format: f), "You slept 400m, 50m less than usual.")
        XCTAssertEqual(SleepBrief.sentence(asleep: 500, usual: 450, format: f), "You slept 500m, 50m more than usual.")
    }
}
