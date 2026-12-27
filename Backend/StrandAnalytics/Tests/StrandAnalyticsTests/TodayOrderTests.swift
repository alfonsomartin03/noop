import XCTest
@testable import StrandAnalytics

/// Times are made up. "Usual" is bed 23:00, wake 07:00 unless a test says otherwise.
final class TodayOrderTests: XCTestCase {
    private let berlin = TimeZone(identifier: "Europe/Berlin")!, newYork = TimeZone(identifier: "America/New_York")!

    private func at(_ day: Int, _ h: Int, _ m: Int = 0, zone: TimeZone? = nil) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone ?? berlin
        return c.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
    }

    private func input(_ day: Int, _ h: Int, _ m: Int = 0, bed: Int? = 23 * 60, wake: Int? = 7 * 60,
                       _ change: (inout TodayOrder.Input) -> Void = { _ in }) -> TodayOrder.Input {
        var i = TodayOrder.Input(now: at(day, h, m), timeZone: berlin)
        i.usualBedMin = bed; i.usualWakeMin = wake
        change(&i)
        return i
    }

    private func moment(_ i: TodayOrder.Input) -> TodayOrder.Moment { TodayOrder.arrange(i).moment }
    private func sections(_ i: TodayOrder.Input) -> [TodayOrder.Section] { TodayOrder.arrange(i).sections }

    // MARK: the part of the day

    func testBordersFollowTheUsualTimes() {
        XCTAssertEqual(moment(input(10, 19, 59)), .day)
        XCTAssertEqual(moment(input(10, 20)), .evening)
        XCTAssertEqual(moment(input(10, 22, 59)), .evening)
        XCTAssertEqual(moment(input(10, 23)), .night)
        XCTAssertEqual(moment(input(10, 23, 59)), .night)
        XCTAssertEqual(moment(input(11, 0)), .night, "midnight changes nothing")
        XCTAssertEqual(moment(input(11, 5, 59)), .night)
        XCTAssertEqual(moment(input(11, 6)), .morning)
        XCTAssertEqual(moment(input(11, 9, 59)), .morning)
        XCTAssertEqual(moment(input(11, 10)), .day)
    }

    func testBedtimeAfterMidnight() {
        let late = { (h: Int, m: Int) in self.moment(self.input(11, h, m, bed: 90, wake: 9 * 60 + 30)) }
        XCTAssertEqual(late(22, 29), .day)
        XCTAssertEqual(late(22, 30), .evening)
        XCTAssertEqual(late(0, 30), .evening)
        XCTAssertEqual(late(1, 30), .night)
        XCTAssertEqual(late(8, 30), .morning)
    }

    func testShiftWorkerWhoSleepsByDay() {
        let shift = { (h: Int) in self.moment(self.input(11, h, bed: 8 * 60, wake: 16 * 60)) }
        XCTAssertEqual(shift(4), .day)
        XCTAssertEqual(shift(5), .evening)
        XCTAssertEqual(shift(8), .night)
        XCTAssertEqual(shift(12), .night)
        XCTAssertEqual(shift(15), .morning)
        XCTAssertEqual(shift(18), .morning)
        XCTAssertEqual(shift(19), .day)
        XCTAssertEqual(shift(23), .day)
    }

    func testRecommendedBedtimeStartsTheEvening() {
        XCTAssertEqual(moment(input(10, 19, 15) { $0.recommendedBedMin = 22 * 60 + 10 }), .evening)
        XCTAssertEqual(moment(input(10, 19, 15)), .day)
        // Built on a nap alarm at 15:00: not a bedtime.
        XCTAssertEqual(moment(input(10, 9) { $0.recommendedBedMin = 6 * 60 + 40 }), .morning)
    }

    func testAlarmMovesTheMorning() {
        let early = { (h: Int) in self.input(11, h) { $0.nextAlarm = self.at(11, 5) } }
        XCTAssertEqual(moment(early(3)), .night)
        XCTAssertEqual(moment(early(4)), .morning)
        // The usual wake time would say morning; the alarm says two more hours of sleep.
        XCTAssertEqual(moment(input(11, 7) { $0.nextAlarm = self.at(11, 9) }), .night)
        // A nap alarm in the afternoon doesn't make it morning, but it matters within the hour.
        let nap = input(11, 14, 30) { $0.nextAlarm = self.at(11, 15) }
        XCTAssertEqual(moment(nap), .day)
        XCTAssertTrue(TodayOrder.arrange(nap).alarmLeads)
        XCTAssertFalse(TodayOrder.arrange(input(11, 13) { $0.nextAlarm = self.at(11, 15) }).alarmLeads)
        // Monday's alarm says nothing about today.
        XCTAssertEqual(moment(input(11, 7) { $0.nextAlarm = self.at(14, 9) }), .morning)
    }

    func testActualNightBeatsTheUsualTimes() {
        func woke(_ h: Int, _ m: Int = 0, now: (Int, Int)) -> TodayOrder.Input {
            input(11, now.0, now.1) { $0.sleepStart = self.at(10, 23); $0.sleepEnd = self.at(11, h, m) }
        }
        XCTAssertEqual(moment(woke(4, 30, now: (5, 0))), .morning, "up early")
        XCTAssertEqual(moment(woke(4, 30, now: (8, 0))), .day, "up for hours, though it is only 8")
        XCTAssertEqual(moment(woke(10, 30, now: (12, 0))), .morning, "slept in")
        XCTAssertEqual(moment(woke(10, 30, now: (13, 30))), .day)
        XCTAssertEqual(moment(woke(3, now: (3, 10))), .night, "awake for a moment")
        XCTAssertEqual(moment(woke(10, now: (20, 30))), .evening)
    }

    func testYesterdaysNightSaysNothingAboutThisOne() {
        let i = input(11, 6, 30) { $0.sleepStart = self.at(9, 23); $0.sleepEnd = self.at(10, 7) }
        XCTAssertEqual(moment(i), .morning)
        XCTAssertFalse(sections(i).contains(.sleep), "still asleep for all we know")
        XCTAssertEqual(moment(input(11, 2) { $0.sleepStart = self.at(9, 23); $0.sleepEnd = self.at(10, 7) }), .night)
    }

    func testSleptAtAnUnusualTime() {
        // A night shift on top of a usual 23 to 7: slept 14:00 to 21:00.
        let i = input(11, 21, 30) { $0.sleepStart = self.at(11, 14); $0.sleepEnd = self.at(11, 21) }
        XCTAssertEqual(moment(i), .morning)
        // An hour on the sofa that was taken for the main sleep.
        XCTAssertEqual(moment(input(11, 21, 30) { $0.sleepStart = self.at(11, 20); $0.sleepEnd = self.at(11, 21) }), .evening)
    }

    func testStoppedAlarmStartsTheMorning() {
        let i = input(11, 5, 10) { $0.alarmHandledAt = self.at(11, 5); $0.nextAlarm = self.at(14, 5) }
        XCTAssertEqual(moment(i), .morning)
        XCTAssertTrue(TodayOrder.arrange(i).alarmLeads)
        XCTAssertTrue(sections(i).contains(.sleep))
        let later = input(11, 6, 1) { $0.alarmHandledAt = self.at(11, 5); $0.nextAlarm = self.at(14, 5) }
        XCTAssertEqual(moment(later), .morning)
        XCTAssertFalse(TodayOrder.arrange(later).alarmLeads)
        XCTAssertEqual(moment(input(11, 15, 10) { $0.alarmHandledAt = self.at(11, 15) }), .day, "a nap")
    }

    func testTimeZoneChange() {
        // The same instant: evening in Berlin, afternoon after landing in New York, where the usual times apply on the new clock.
        var i = input(10, 21)
        XCTAssertEqual(moment(i), .evening)
        i.timeZone = newYork
        XCTAssertEqual(moment(i), .day)
        i.now = at(10, 21, zone: newYork)
        XCTAssertEqual(moment(i), .evening)
    }

    func testNightWhenClocksChange() {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = berlin
        for (month, day) in [(3, 29), (10, 25)] {   // 2026: forward, back
            for (h, expected) in [(1, TodayOrder.Moment.night), (6, .morning), (10, .day)] {
                var i = TodayOrder.Input(now: c.date(from: DateComponents(year: 2026, month: month, day: day, hour: h, minute: 5))!, timeZone: berlin)
                i.usualBedMin = 23 * 60; i.usualWakeMin = 7 * 60
                XCTAssertEqual(moment(i), expected)
            }
        }
    }

    func testNoScheduleYet() {
        let new = { (h: Int) in self.input(11, h, bed: nil, wake: nil) }
        XCTAssertEqual(moment(new(8)), .morning)
        XCTAssertEqual(moment(new(13)), .day)
        XCTAssertEqual(moment(new(20)), .evening)
        XCTAssertEqual(moment(new(23)), .night)
        // An alarm is the only hint about a new wearer's nights.
        let alarm = { (h: Int) in self.input(11, h, bed: nil, wake: nil) { $0.nextAlarm = self.at(h < 16 ? 11 : 12, 16) } }
        XCTAssertEqual(moment(alarm(12)), .night)
        XCTAssertEqual(moment(alarm(15)), .morning)
        XCTAssertEqual(moment(alarm(5)), .evening)
    }

    // MARK: the order

    func testScoresComeFirstAndEverythingStaysReachable() {
        let always: Set<TodayOrder.Section> = [.scores, .alarm, .health, .stress, .heartRate, .activity, .sync]
        for h in 0..<24 {
            for (alarm, unusual, high) in [(false, false, false), (true, true, false), (true, false, true), (false, true, true)] {
                let s = sections(input(11, h) {
                    $0.hasActivity = true; $0.healthUnusual = unusual; $0.stressHigh = high; $0.syncNeedsHelp = unusual
                    if alarm { $0.nextAlarm = self.at(h < 7 ? 11 : 12, 7) }
                })
                XCTAssertEqual(s.first, .scores)
                XCTAssertTrue(always.isSubset(of: s), "\(h): \(s)")
                XCTAssertEqual(Set(s).count, s.count, "nothing twice")
            }
        }
    }

    func testMorning() {
        let before = input(11, 6, 40) { $0.nextAlarm = self.at(11, 7) }
        XCTAssertEqual(sections(before), [.scores, .alarm, .stress, .heartRate, .health, .sync])
        let after = input(11, 7, 20) { $0.sleepStart = self.at(10, 23); $0.sleepEnd = self.at(11, 7); $0.alarmHandledAt = self.at(11, 7) }
        XCTAssertEqual(sections(after), [.scores, .alarm, .sleep, .stress, .heartRate, .health, .sync])
        let noAlarm = input(11, 7, 20) { $0.sleepStart = self.at(10, 23); $0.sleepEnd = self.at(11, 7) }
        XCTAssertEqual(sections(noAlarm), [.scores, .sleep, .stress, .heartRate, .alarm, .health, .sync])
        // Up before the alarm: it can still ring.
        let up = input(11, 6) { $0.sleepStart = self.at(10, 22); $0.sleepEnd = self.at(11, 5, 45); $0.nextAlarm = self.at(11, 7) }
        XCTAssertEqual(Array(sections(up).prefix(3)), [.scores, .alarm, .sleep])
        XCTAssertTrue(sections(input(11, 8)).contains(.sleep), "awake, but the night hasn't reached the phone")
    }

    func testDay() {
        XCTAssertEqual(sections(input(11, 14) { $0.hasActivity = true; $0.nextAlarm = self.at(12, 7) }),
                       [.scores, .stress, .heartRate, .activity, .alarm, .health, .sync])
    }

    func testEveningAndNight() {
        for i in [input(11, 21), input(12, 1), input(11, 21) { $0.nextAlarm = self.at(12, 7) }] {
            XCTAssertEqual(sections(i), [.scores, .alarm, .stress, .heartRate, .health, .sync])
        }
    }

    func testUrgentThingsStandAboveTheScores() {
        let i = input(11, 7) { $0.ringing = true; $0.strapNeedsHelp = true; $0.nextAlarm = self.at(12, 7) }
        XCTAssertEqual(Array(sections(i).prefix(4)), [.ringing, .strap, .scores, .alarm])
        XCTAssertEqual(Array(sections(input(11, 7) { $0.ringing = true; $0.isNow = false }).prefix(2)), [.ringing, .scores])
    }

    func testWhatNeedsAttentionMovesUp() {
        let i = input(11, 14) { $0.stressHigh = true; $0.healthUnusual = true; $0.syncNeedsHelp = true; $0.untypedWorkoutEnd = self.at(11, 13) }
        XCTAssertEqual(sections(i), [.scores, .stress, .workout, .health, .sync, .heartRate, .alarm])
    }

    func testWorkoutIsAskedAboutForAWhile() {
        let asks = { (now: Date, end: Date?) in
            self.sections({ var i = self.input(11, 14); i.now = now; i.untypedWorkoutEnd = end; return i }()).contains(.workout)
        }
        XCTAssertTrue(asks(at(11, 14), at(11, 14)))
        XCTAssertTrue(asks(at(11, 17, 59), at(11, 14)))
        XCTAssertFalse(asks(at(11, 18), at(11, 14)))
        XCTAssertFalse(asks(at(11, 13), at(11, 14)), "not over yet")
        XCTAssertFalse(asks(at(11, 14), nil))
        XCTAssertTrue(asks(at(12, 0, 30), at(11, 23, 50)), "across midnight")
    }

    func testPastDaysHaveOneOrderAndNoNowCards() {
        var seen = Set<[TodayOrder.Section]>()
        for h in 0..<24 {
            let a = TodayOrder.arrange(input(11, h) {
                $0.isNow = false; $0.hasActivity = true; $0.stressHigh = h % 2 == 0; $0.healthUnusual = h % 3 == 0
                $0.nextAlarm = self.at(12, 7); $0.untypedWorkoutEnd = $0.now
            })
            XCTAssertEqual(a.moment, .past)
            seen.insert(a.sections)
        }
        XCTAssertEqual(seen, [[.scores, .health, .stress, .heartRate, .activity]])
    }

    func testNothingScored() {
        let empty = { (h: Int, now: Bool) in self.sections(self.input(11, h) { $0.hasScores = false; $0.isNow = now }) }
        XCTAssertEqual(empty(14, true), [.scores, .alarm, .sync])
        XCTAssertEqual(empty(21, true), [.scores, .alarm, .sync])
        XCTAssertEqual(empty(14, false), [.scores])
    }
}
