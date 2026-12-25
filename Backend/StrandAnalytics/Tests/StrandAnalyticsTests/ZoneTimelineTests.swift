import XCTest
@testable import StrandAnalytics

final class ZoneTimelineTests: XCTestCase {
    private func ts(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ mi: Int = 0, utc: Bool = true) -> Int {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        return Int(c.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: mi))!.timeIntervalSince1970)
    }

    func testPastNightKeepsItsOwnZoneAfterTravel() {
        let tl = ZoneTimeline(entries: [])
        tl.record(TimeZone(identifier: "America/New_York")!, at: 0)
        let flight = ts(2026, 10, 20, 12)
        tl.record(TimeZone(identifier: "Europe/Madrid")!, at: flight)
        // 03:30 UTC Oct 18 = 23:30 Oct 17 in New York (before the trip), not 05:30 Oct 18 in Madrid.
        let t = ts(2026, 10, 18, 3, 30)
        XCTAssertEqual(tl.hourMinute(t).hour, 23)
        XCTAssertEqual(tl.dayString(t), "2026-10-17")
        // After the flight the same UTC clock reads in Madrid.
        let t2 = ts(2026, 10, 22, 6, 30)
        XCTAssertEqual(tl.hourMinute(t2).hour, 8)
        XCTAssertEqual(tl.dayString(t2), "2026-10-22")
    }

    func testRecordIgnoresUnchangedZoneAndNeverRewritesPast() {
        let tl = ZoneTimeline(entries: [])
        let ny = TimeZone(identifier: "America/New_York")!
        tl.record(ny, at: 100); tl.record(ny, at: 200)
        XCTAssertEqual(tl.snapshot.count, 1)
        tl.record(TimeZone(identifier: "Europe/Madrid")!, at: 500)
        tl.record(TimeZone(identifier: "Asia/Tokyo")!, at: 300)   // earlier than the newest entry: clamped forward
        XCTAssertEqual(tl.snapshot.last!.since, 500)
    }

    func testDayRangeHandlesDSTLength() {
        let tl = ZoneTimeline(entries: [])
        tl.record(TimeZone(identifier: "America/New_York")!, at: 0)
        let spring = tl.dayRange("2026-03-08")!   // 23 h day
        XCTAssertEqual(spring.to - spring.from, 23 * 3600)
        let fall = tl.dayRange("2026-11-01")!     // 25 h day
        XCTAssertEqual(fall.to - fall.from, 25 * 3600)
        XCTAssertEqual(tl.dayString(spring.from), "2026-03-08")
        XCTAssertEqual(tl.dayString(spring.to - 1), "2026-03-08")
        XCTAssertEqual(tl.dayString(spring.to), "2026-03-09")
    }

    func testSpanZoneUsesMidpoint() {
        let tl = ZoneTimeline(entries: [ZoneEntry(since: 0, id: "America/New_York"), ZoneEntry(since: 1000, id: "Europe/Madrid")])
        XCTAssertEqual(tl.zone(forSpan: 900, 1200).identifier, "Europe/Madrid")
        XCTAssertEqual(tl.zone(forSpan: 100, 500).identifier, "America/New_York")
    }

    // MARK: days across a zone change

    /// Every second is in exactly one day: ranges are back to back and agree with `dayString`.
    private func assertPartition(_ tl: ZoneTimeline, from: Int, to: Int, file: StaticString = #filePath, line: UInt = #line) {
        var cursor = from, last = ""
        while cursor < to {
            let day = tl.dayString(cursor)
            XCTAssertGreaterThan(day, last, file: file, line: line)
            guard let r = tl.dayRange(day) else { return XCTFail("no range for \(day)", file: file, line: line) }
            if !last.isEmpty { XCTAssertEqual(r.from, cursor, "gap or overlap before \(day)", file: file, line: line) }
            for t in stride(from: r.from, to: r.to, by: 907) { XCTAssertEqual(tl.dayString(t), day, file: file, line: line) }
            XCTAssertEqual(tl.dayString(r.to - 1), day, file: file, line: line)
            cursor = r.to; last = day
        }
    }

    private func trip(_ from: String, _ to: String, at ts: Int) -> ZoneTimeline {
        ZoneTimeline(entries: [ZoneEntry(since: 0, id: from), ZoneEntry(since: ts, id: to)])
    }

    func testDaysStayBackToBackForAnyChangeAtAnyHour() {
        let zones = ["America/New_York", "Europe/Madrid", "Asia/Tokyo", "Asia/Kathmandu", "Pacific/Honolulu", "Pacific/Kiritimati", "Pacific/Pago_Pago"]
        for a in zones { for b in zones where a != b { for h in stride(from: 0, to: 24, by: 5) {
            assertPartition(trip(a, b, at: ts(2026, 10, 20, h, 17)), from: ts(2026, 10, 16, 0), to: ts(2026, 10, 25, 0))
        } } }
        // Several hops in two days, across both DST changes of the season.
        let hops = ZoneTimeline(entries: [ZoneEntry(since: 0, id: "America/New_York"), ZoneEntry(since: ts(2026, 10, 24, 5), id: "Europe/Madrid"),
                                          ZoneEntry(since: ts(2026, 10, 24, 20), id: "Asia/Tokyo"), ZoneEntry(since: ts(2026, 10, 25, 22), id: "America/Los_Angeles")])
        assertPartition(hops, from: ts(2026, 10, 20, 0), to: ts(2026, 11, 4, 0))
    }

    func testFlyingEastShortensTheDayWithoutCountingHoursTwice() {
        let tl = trip("America/New_York", "Europe/Madrid", at: ts(2026, 10, 20, 12))
        let before = tl.dayRange("2026-10-19")!, travel = tl.dayRange("2026-10-20")!
        XCTAssertEqual(before.to, travel.from)
        XCTAssertEqual(travel.from, ts(2026, 10, 20, 4))      // New York midnight
        XCTAssertEqual(travel.to, ts(2026, 10, 20, 22))       // Madrid midnight
    }

    func testTheWholeTravelDayIsShownOnTheNewClock() {
        let change = ts(2026, 3, 4, 18)
        let tl = trip("America/New_York", "Europe/London", at: change)
        let flightSleep = (ts(2026, 3, 4, 4), ts(2026, 3, 4, 8)), napEnd = ts(2026, 3, 4, 17)
        XCTAssertEqual(tl.displayZone(forSpan: flightSleep.0, flightSleep.1).identifier, "Europe/London")
        XCTAssertEqual(tl.displayZone(at: napEnd).identifier, "Europe/London")
        XCTAssertEqual(tl.displayZone(at: change + 3 * 86_400).identifier, "Europe/London")
        XCTAssertEqual(tl.displayZone(at: ts(2026, 3, 3, 13)).identifier, "America/New_York", "earlier days keep their clock")
        XCTAssertEqual(tl.zone(at: napEnd).identifier, "America/New_York", "labels are still judged on the clock in force")
        // A night begun the evening before the move belongs to, and reads on the clock of, the day it ends on.
        XCTAssertEqual(tl.displayZone(forSpan: ts(2026, 3, 4, 3), ts(2026, 3, 4, 10)).identifier, "Europe/London")
        // Flying west behaves the same.
        let west = trip("Europe/Madrid", "America/New_York", at: ts(2026, 10, 20, 12))
        XCTAssertEqual(west.displayZone(at: ts(2026, 10, 20, 6)).identifier, "America/New_York")
        XCTAssertEqual(west.displayZone(at: ts(2026, 10, 19, 6)).identifier, "Europe/Madrid")
    }

    func testFlyingWestLengthensTheDay() {
        let tl = trip("Europe/Madrid", "America/New_York", at: ts(2026, 10, 20, 12))
        let travel = tl.dayRange("2026-10-20")!
        XCTAssertEqual(travel.from, ts(2026, 10, 19, 22))
        XCTAssertEqual(travel.to, ts(2026, 10, 21, 4))
    }

    func testClockTurnedBackPastMidnightStaysInTheDayAlreadyStarted() {
        // 10:00 on 20 Oct in Tokyo becomes 18:00 on 19 Oct in Los Angeles.
        let change = ts(2026, 10, 20, 1)
        let tl = trip("Asia/Tokyo", "America/Los_Angeles", at: change)
        XCTAssertEqual(tl.dayString(change), "2026-10-20")
        XCTAssertEqual(tl.hourMinute(change).hour, 18)        // clock times still read the real wall clock
        XCTAssertEqual(tl.dayRange("2026-10-20")!.to, ts(2026, 10, 21, 7))
    }

    func testDateSkippedAtTheDateLineHasNoRange() {
        // 23:30 on 19 Oct in Honolulu becomes 23:30 on 20 Oct on Kiritimati: the 20th lasts 30 minutes.
        let short = trip("Pacific/Honolulu", "Pacific/Kiritimati", at: ts(2026, 10, 20, 9, 30))
        XCTAssertEqual(short.dayRange("2026-10-20").map { $0.to - $0.from }, 1800)
        // Pago Pago (UTC-11) to Kiritimati (UTC+14), 25 h ahead: 23:30 on the 19th becomes 00:30 on the 21st.
        let skipped = trip("Pacific/Pago_Pago", "Pacific/Kiritimati", at: ts(2026, 10, 20, 10, 30))
        XCTAssertNil(skipped.dayRange("2026-10-20"))
        XCTAssertEqual(skipped.dayRange("2026-10-19")!.to, skipped.dayRange("2026-10-21")!.from)
    }

    // MARK: recording

    func testZoneLeftAgainWithinAnHourIsIgnored() {
        let ny = TimeZone(identifier: "America/New_York")!, tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let tl = ZoneTimeline()
        tl.record(ny, at: 100); tl.record(tokyo, at: 100_000); tl.record(ny, at: 100_000 + 1200)
        XCTAssertEqual(tl.snapshot, [ZoneEntry(since: 0, id: ny.identifier)])
        tl.record(tokyo, at: 200_000); tl.record(ny, at: 200_000 + 7200)
        XCTAssertEqual(tl.snapshot.count, 3)
    }

    func testChangeIsAnnouncedOnceAndOnlyWhenAZoneMoves() {
        let tl = ZoneTimeline()
        var posts = 0
        let o = NotificationCenter.default.addObserver(forName: ZoneTimeline.didChange, object: tl, queue: nil) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(o) }
        tl.record(TimeZone(identifier: "America/New_York")!, at: 100)      // first sighting: nothing was resolved before
        XCTAssertEqual(posts, 0)
        tl.record(TimeZone(identifier: "Europe/Madrid")!, at: 5000)
        tl.record(TimeZone(identifier: "Europe/Madrid")!, at: 6000)
        XCTAssertEqual(posts, 1)
        tl.merge([(since: 5500, id: "Europe/Madrid")], origin: "phone", now: 9000)   // the phone saw the same move
        XCTAssertEqual(posts, 1)
    }

    // MARK: the iPhone's changes

    func testPhoneMovesTheTimelineWhileTheMacStaysHome() {
        let ny = TimeZone(identifier: "America/New_York")!
        let t0 = ts(2026, 10, 1, 12), away = ts(2026, 10, 10, 12), back = ts(2026, 10, 17, 12), now = ts(2026, 10, 20, 12)
        let mac = ZoneTimeline()
        mac.record(ny, at: t0)
        let log = [(since: t0, id: ny.identifier), (since: away, id: "Europe/Madrid")]
        mac.merge(log, origin: "phone", now: now)
        mac.record(ny, at: now)                                             // the Mac re-reads its own, unchanged zone
        XCTAssertEqual(mac.zone(at: away + 60).identifier, "Europe/Madrid")
        XCTAssertEqual(mac.zone(at: now).identifier, "Europe/Madrid")
        mac.merge(log + [(since: back, id: ny.identifier)], origin: "phone", now: now)
        XCTAssertEqual(mac.zone(at: back).identifier, ny.identifier)
        XCTAssertEqual(mac.zone(at: away).identifier, "Europe/Madrid")
        XCTAssertEqual(mac.snapshot.count, 4, "a repeated log replaces itself")
        assertPartition(mac, from: ts(2026, 10, 5, 0), to: now)
    }

    func testReinstalledPhoneKeepsItsEarlierTripAndBadReportsAreIgnored() {
        let mac = ZoneTimeline(entries: [ZoneEntry(since: 0, id: "America/New_York")])
        mac.merge([(since: 1000, id: "Europe/Madrid"), (since: 90_000, id: "America/New_York")], origin: "phone", now: 200_000)
        mac.merge([(since: 150_000, id: "America/New_York")], origin: "phone", now: 200_000)
        XCTAssertEqual(mac.zone(at: 5000).identifier, "Europe/Madrid")
        let before = mac.snapshot
        mac.merge([(since: 160_000, id: "Mars/Olympus"), (since: 900_000, id: "Asia/Tokyo"), (since: 0, id: "Asia/Tokyo")], origin: "phone", now: 200_000)
        XCTAssertEqual(mac.snapshot, before)
    }

    func testForgettingAPhoneAbroadReturnsToTheMacsZone() {
        let mac = ZoneTimeline(entries: [ZoneEntry(since: 0, id: "America/New_York")])
        mac.merge([(since: 1000, id: "Europe/Madrid")], origin: "phone", now: 5000)
        mac.stopFollowing(origin: "phone", now: 6000)
        XCTAssertEqual(mac.zone(at: 5999).identifier, "Europe/Madrid")
        XCTAssertEqual(mac.zone(at: 6000).identifier, "America/New_York")
    }

    func testPhoneLogStatesOnlyWhatItSaw() {
        let phone = ZoneTimeline(coversEarlierHistory: false)
        phone.record(TimeZone(identifier: "Europe/Madrid")!, at: 7000)
        XCTAssertEqual(phone.snapshot, [ZoneEntry(since: 7000, id: "Europe/Madrid")])
    }

    func testLogSavedByEarlierVersionsStillDecodes() throws {
        let old = Data(#"[{"since":0,"id":"America/New_York"}]"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode([ZoneEntry].self, from: old), [ZoneEntry(since: 0, id: "America/New_York")])
    }
}
