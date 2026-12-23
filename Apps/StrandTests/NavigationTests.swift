import XCTest
@testable import NOOP

/// Window navigation (`AppRouter`): links keep Back with the day they showed, the pill starts fresh but keeps the day,
/// and every former destination has a home.
@MainActor
final class NavigationTests: XCTestCase {

    /// Today on Tuesday → Recovery → its night in Sleep → Back → Back: Tuesday all the way.
    func testRecoverySleepLinkKeepsTheDayThroughBack() {
        let r = AppRouter()
        r.pick(day: "2026-12-01")
        r.open(.domain(.recovery), day: "2026-12-01")
        r.open(.domain(.sleep), day: "2026-12-01")
        XCTAssertEqual(r.location.screen, .domain(.sleep))
        XCTAssertEqual(r.backTitle, "Recovery")
        // Browsing another night in Sleep does not change what Back returns to.
        r.pick(day: "2026-11-29")
        r.back()
        XCTAssertEqual(r.location.screen, .domain(.recovery))
        XCTAssertEqual(r.day, "2026-12-01")
        r.back()
        XCTAssertEqual(r.location.screen, .today)
        XCTAssertEqual(r.day, "2026-12-01")
        XCTAssertFalse(r.canGoBack)
    }

    /// Tonight is the clock's night, Sleep's own view: a past selected day is kept for Back, Tonight opens the alarm manager.
    func testTonightFromAPastDayOpensAlarmsAndKeepsTheDay() {
        let r = AppRouter()
        r.open(.domain(.recovery), day: "2026-12-01")
        r.open(.domain(.sleep), mode: .tonight)
        XCTAssertEqual(r.location.mode, .tonight)
        XCTAssertEqual(r.day, "2026-12-01")
        r.showAlarms()
        XCTAssertTrue(r.alarmsShown)
        // Following a link out of the manager closes it.
        r.open(.domain(.sleep), mode: .trends)
        XCTAssertFalse(r.alarmsShown)
        XCTAssertEqual(r.location.mode, .trends)
        r.back()
        XCTAssertEqual(r.location.mode, .tonight)
        XCTAssertEqual(r.day, "2026-12-01")
        r.back()
        XCTAssertEqual(r.location.screen, .domain(.recovery))
        XCTAssertNil(r.location.anchor, "Back does not scroll again")
    }

    /// A Scores stat opens a domain's trends on the same window; Back restores Scores with the window it had.
    func testTrendRangeTravelsWithLinksAndBack() {
        let r = AppRouter()
        r.select(.scores)
        r.show(range: .half)
        XCTAssertFalse(r.canGoBack, "changing the window is not a history step")
        r.open(.domain(.recovery), mode: .trends, range: .half)
        XCTAssertEqual(r.location.range, .half)
        r.show(range: .year)
        r.back()
        XCTAssertEqual(r.location.screen, .scores)
        XCTAssertEqual(r.location.range, .half)
        r.select(.domain(.strain))
        XCTAssertNil(r.location.range, "the pill starts fresh")
    }

    /// Zone card → Settings at the zone editor → Back to Strain on the same day.
    func testZoneSettingsLinkReturnsToStrainDay() {
        let r = AppRouter()
        r.select(.domain(.strain))
        r.pick(day: "2026-11-24")
        r.open(.settings, anchor: "zone-editor")
        XCTAssertEqual(r.location.anchor, "zone-editor")
        XCTAssertEqual(r.backTitle, "Strain")
        r.back()
        XCTAssertEqual(r.location.screen, .domain(.strain))
        XCTAssertEqual(r.day, "2026-11-24")
    }

    /// The pill and ⌘1–7 start fresh (no Back) and carry the selected day.
    func testPillClearsHistoryAndKeepsTheDay() {
        let r = AppRouter()
        r.pick(day: "2026-11-30")
        r.open(.health)
        XCTAssertTrue(r.canGoBack)
        r.select(.domain(.strain))
        XCTAssertFalse(r.canGoBack)
        XCTAssertEqual(r.day, "2026-11-30")
        XCTAssertEqual(r.location.mode, .day)
    }

    func testHistoryIsBounded() {
        let r = AppRouter()
        for i in 0..<(AppRouter.historyLimit + 10) { r.open(.domain(.sleep), day: String(format: "2026-10-%02d", i % 28 + 1)) ; r.open(.today) }
        XCTAssertEqual(r.history.count, AppRouter.historyLimit)
    }

    /// No picked day = the newest day with data, else today's date.
    func testActiveDayFallsBackToNewestThenToday() {
        let r = AppRouter()
        XCTAssertEqual(r.activeDay(newest: "2026-12-02"), "2026-12-02")
        XCTAssertEqual(r.activeDay(newest: nil, now: Date(timeIntervalSince1970: 1_764_800_000)),
                       Repository.dayString(Date(timeIntervalSince1970: 1_764_800_000)))
        r.pick(day: "2026-11-01")
        XCTAssertEqual(r.activeDay(newest: "2026-12-02"), "2026-11-01")
    }

    /// Every former tab or segment has a destination (fixture names double as the old tab names).
    func testDomainOrderAndModes() {
        XCTAssertEqual(Domain.allCases, [.recovery, .sleep, .strain])
        XCTAssertEqual(NavItem.allCases.map(\.title), ["Today", "Recovery", "Sleep", "Strain", "Scores", "Health", "Highlights"])
        XCTAssertEqual(NavItem.allCases.filter(\.startsGroup), [.scores])
        XCTAssertEqual(DomainMode.modes(for: .recovery), [.day, .trends])
        XCTAssertEqual(DomainMode.modes(for: .strain), [.day, .trends, .workouts])
        XCTAssertEqual(DomainMode.modes(for: .sleep), [.day, .tonight, .trends])
        XCTAssertEqual(DomainMode.day.label(for: .sleep), "Night")
        XCTAssertEqual(DomainMode.day.label(for: .strain), "Day")
    }

    /// Day keys step across DST without skipping or repeating, and the Tonight label is the clock's night.
    func testDayKeysAcrossDST() {
        XCTAssertEqual(DayKey.shift("2026-11-01", by: 1), "2026-11-02")
        XCTAssertEqual(DayKey.shift("2026-03-08", by: -1), "2026-03-07")
        XCTAssertEqual(DayKey.shift("2026-12-31", by: 1), "2027-01-01")
        XCTAssertTrue(DayKey.nightName("2026-12-01").contains("→"))
    }

    /// A day key is a date: its label and week don't depend on the zone the app launched in or is in now.
    func testDayLabelsDoNotDependOnTheSystemZone() {
        let saved = NSTimeZone.default
        defer { NSTimeZone.default = saved }
        let labels = ["Pacific/Pago_Pago", "America/New_York", "Asia/Tokyo", "Pacific/Kiritimati"].map { id -> [String] in
            NSTimeZone.default = TimeZone(identifier: id)!
            return [DayKey.long("2026-12-01"), DayKey.nightName("2026-12-01")] + DayKey.week(containing: "2026-12-01")
        }
        XCTAssertEqual(Set(labels).count, 1)
        XCTAssertTrue(labels[0][0].contains("1"))
        XCTAssertEqual(Array(labels[0].suffix(7)), ["2026-11-30", "2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-05", "2026-12-06"])
    }
}
