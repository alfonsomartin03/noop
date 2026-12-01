import XCTest
import WhoopProtocol
import WhoopStore
@testable import StrandAnalytics

final class SleepNeedTests: XCTestCase {
    // WHOOP-reported need and debt are used as-is.
    func testOfficialValuesWin() {
        let s = SleepNeed.summarize(officialNeed: 500, officialDebt: 75, asleep: 420, recentAsleep: [300])!
        XCTAssertTrue(s.isOfficial)
        XCTAssertEqual(s.needMin, 500); XCTAssertEqual(s.debtMin, 75)
    }
    func testOfficialNeedWithoutDebtDerivesShortfall() {
        let s = SleepNeed.summarize(officialNeed: 480, officialDebt: nil, asleep: 400, recentAsleep: [])!
        XCTAssertEqual(s.debtMin, 80)
    }
    // No official need: use max(7.5 h, recent average).
    func testEstimateUsesFloorAndRecentMean() {
        let low = SleepNeed.summarize(officialNeed: nil, officialDebt: nil, asleep: 400, recentAsleep: [360, 380])!
        XCTAssertFalse(low.isOfficial); XCTAssertEqual(low.needMin, 450); XCTAssertEqual(low.debtMin, 50)
        let high = SleepNeed.summarize(officialNeed: nil, officialDebt: nil, asleep: 500, recentAsleep: [480, 520])!
        XCTAssertEqual(high.needMin, 500); XCTAssertEqual(high.debtMin, 0)
    }
    // No sleep recorded => nothing to summarise.
    func testNoSleepNoSummary() {
        XCTAssertNil(SleepNeed.summarize(officialNeed: 480, officialDebt: 10, asleep: nil, recentAsleep: []))
    }
}

extension SleepNeedTests {
    func testRollingDebtUsesFixedBaselineAndFiveNightsAddCatchUp() throws {
        let dates = SleepNeed.affectedWakeDates("2026-10-29")
        XCTAssertEqual(dates.last, "2026-11-04")
        var sleep = Dictionary(uniqueKeysWithValues: dates.map { ($0, 390.0) })
        sleep["2026-11-05"] = 900
        let result = try XCTUnwrap(SleepNeed.estimate(endingOn: "2026-11-04", asleepByDay: sleep, age: 30))
        XCTAssertEqual(result.debtMin, 420)
        XCTAssertEqual(result.upcomingMin, 540)   // half of 420, capped at 90
        sleep.removeValue(forKey: "2026-10-31")
        let partial = try XCTUnwrap(SleepNeed.estimate(endingOn: "2026-11-04", asleepByDay: sleep, age: nil))
        XCTAssertEqual(partial.debtMin, 360)
        XCTAssertEqual(partial.coveredNights, 6)
        XCTAssertEqual(partial.upcomingMin, 540)
        XCTAssertNil(SleepNeed.estimate(endingOn: "2026-11-04", asleepByDay: sleep, age: 17))
    }

    func testMissingNightsAndSurplusCannotEraseUnrelatedDebt() throws {
        let day = "2026-11-07"
        let thin = try XCTUnwrap(SleepNeed.estimate(endingOn: day, asleepByDay: [day: 120], age: nil))
        XCTAssertNil(thin.debtMin)
        XCTAssertEqual(thin.coveredNights, 1)
        let dates = SleepNeed.affectedWakeDates("2026-11-01")
        let sleep = Dictionary(uniqueKeysWithValues: zip(dates, [600.0, 400, 400, 400, 600, 450, 450]))
        let estimate = try XCTUnwrap(SleepNeed.estimate(endingOn: day, asleepByDay: sleep, age: 65))
        XCTAssertEqual(estimate.debtMin, 60)   // 150 short, then 90 of the 150 surplus
        XCTAssertNil(SleepNeed.estimate(endingOn: "2026-11-31", asleepByDay: sleep, age: nil))
    }

    func testWakeWindowsUseElapsedTimeAndCreditNapsOnce() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let calendar: Calendar = {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = zone
            return cal
        }()
        func time(_ day: Int, _ hour: Int) throws -> Int {
            let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour)))
            return Int(date.timeIntervalSince1970)
        }
        let timeline = ZoneTimeline(entries: [.init(since: 0, id: zone.identifier)])
        let first = try time(1, 7), second = try time(2, 7), third = try time(3, 7)
        func episode(_ start: Int, _ end: Int, _ kind: String, knownEnd: Int? = nil) throws -> CachedSleepSession {
            let data = try JSONEncoder().encode([StageSegment(start: start, end: knownEnd ?? end, stage: "asleep")])
            return CachedSleepSession(startTs: start, endTs: end, efficiency: nil, restingHr: nil,
                                      avgHrv: nil, stagesJSON: String(decoding: data, as: UTF8.self), kind: kind)
        }
        let episodes = try [
            episode(time(1, 0), first, "primary"),
            episode(time(1, 23), second, "primary"),
            episode(time(2, 23), third, "primary", knownEnd: time(3, 4)),
            episode(time(1, 14), time(1, 15), "nap"),
            episode(time(1, 23), time(2, 1), "nap"),
            episode(time(1, 16), time(1, 17), "uncertain")
        ]
        let observed = SleepNeed.observedSleep(episodes: Array(episodes.reversed()), knownThrough: third + 3600,
                                               dayForTimestamp: timeline.dayString)
        XCTAssertEqual(observed, ["2026-11-02": 540])
        let provisional = SleepNeed.observedSleep(episodes: episodes, knownThrough: second + 3599,
                                                  dayForTimestamp: timeline.dayString)
        XCTAssertTrue(provisional.isEmpty)
    }
}

/// Synthetic nights at fixed times; every span is UTC seconds from the first night's midnight.
private enum Nights {
    static let labels = SleepNeed.affectedWakeDates("2026-11-18")   // 18 … 24
    static let midnight = 1_795_000_000
    static let hour = 3600
    static func day(_ ts: Int) -> String {
        let i = Int((Double(ts - midnight) / 86_400).rounded(.down))
        return i < 0 ? "2026-11-17" : i < labels.count ? labels[i] : "2026-11-25"
    }
    static func start(_ label: String) -> Int? { (labels + ["2026-11-25"]).firstIndex(of: label).map { midnight + $0 * 86_400 } }
    static func wake(_ i: Int) -> Int { midnight + i * 86_400 + 7 * hour }
    static func night(_ i: Int, minutes: Int = 480) -> CachedSleepSession {
        CachedSleepSession(startTs: wake(i) - minutes * 60, endTs: wake(i), efficiency: nil, restingHr: nil, avgHrv: nil, stagesJSON: nil)
    }
    static func workout(_ start: Int, _ end: Int, source: String = "noop") -> WorkoutRow {
        .init(startTs: start, endTs: end, sport: "Activity", source: source, durationS: nil,
              energyKcal: nil, avgHr: nil, maxHr: nil, strain: nil, distanceM: nil, zonesJSON: nil, notes: nil)
    }
    /// `observed` = share of the session with heart rate, held at `bpm` (HRmax 200).
    static func load(_ start: Int, _ end: Int, bpm: Int, observed: Double = 1) -> SessionLoadRecord {
        let seconds = Int(Double(end - start) * observed)
        let hr = (start..<(start + seconds)).map { HRSample(ts: $0, bpm: bpm) }
        let summary = LoadSummary(SupportedHR(raw: hr), requestedS: end - start, hrMax: 200)
        return SessionLoadRecord(start: start, end: end, activeS: end - start, pausedS: 0, unknownS: 0, summary: summary,
                                 evidence: .heartRateStillWrist, movingFraction: nil,
                                 calibration: HRCalibration(hrMax: 200, hrMaxSource: .declared, restingHR: 53,
                                                            restingSource: .sameDaySleep, effectiveDay: "2026-11-24", version: HRCalibration.version),
                                 loadVersion: CardioLoad.loadVersion, detectorVersion: "test")
    }
    static func exertion(_ episodes: [CachedSleepSession], _ workouts: [WorkoutRow], _ loads: [SessionLoadRecord], through: Int) -> SleepNeed.Exertion {
        SleepNeed.exertion(episodes: episodes, workouts: workouts, loads: loads, through: through,
                           dayForTimestamp: day, dayStart: start)
    }
}

extension SleepNeedTests {
    func testExertionUsesPreBedLoadForDebtAndAfterWakeLoadForNextTarget() throws {
        let h = Nights.hour, wake5 = Nights.wake(5), wake6 = Nights.wake(6)
        let evening = (wake5 + 10 * h, wake5 + 12 * h), morning = (wake6 + h, wake6 + 2 * h)
        let e = Nights.exertion(
            [Nights.night(5), Nights.night(6)],
            [Nights.workout(evening.0, evening.1), Nights.workout(morning.0, morning.1),
             Nights.workout(morning.0, morning.1, source: "whoop"),
             Nights.workout(wake6 + 2 * h, wake6 + 3 * h)],                       // not finished by `through`
            [Nights.load(evening.0, evening.1, bpm: 150), Nights.load(morning.0, morning.1, bpm: 150)],
            through: wake6 + 2 * h)
        let before = try XCTUnwrap(e.historical["2026-11-24"]), after = try XCTUnwrap(e.upcoming["2026-11-24"])
        XCTAssertEqual(before.workoutS, 2 * h); XCTAssertEqual(after.workoutS, h)
        XCTAssertGreaterThan(before.minutes, after.minutes)
        XCTAssertFalse(before.isPartial)
        let result = try XCTUnwrap(SleepNeed.estimate(
            endingOn: "2026-11-24", asleepByDay: Dictionary(uniqueKeysWithValues: Nights.labels.map { ($0, 450.0) }),
            age: nil, historicalExertion: e.historicalMinutes, upcomingExertion: e.upcomingMinutes("2026-11-24")))
        XCTAssertEqual(try XCTUnwrap(result.debtMin), before.minutes, accuracy: 1e-9)
        XCTAssertEqual(result.upcomingMin, 450 + after.minutes + before.minutes / 2, accuracy: 1e-9)
    }

    // #107 acceptance: equal sleep and duration, more measured strain → a higher target.
    func testHigherMeasuredStrainRaisesTheTargetAndUnmeasuredTimeDoesNot() throws {
        let h = Nights.hour, wake = Nights.wake(6), span = (wake + h, wake + 3 * h)
        func target(bpm: Int, observed: Double = 1) throws -> (target: Double, effort: SleepNeed.Effort) {
            let e = Nights.exertion([Nights.night(5), Nights.night(6)], [Nights.workout(span.0, span.1)],
                                    [Nights.load(span.0, span.1, bpm: bpm, observed: observed)], through: span.1 + h)
            let effort = try XCTUnwrap(e.upcoming["2026-11-24"])
            let r = try XCTUnwrap(SleepNeed.estimate(
                endingOn: "2026-11-24", asleepByDay: Dictionary(uniqueKeysWithValues: Nights.labels.map { ($0, 400.0) }),
                age: 30, historicalExertion: e.historicalMinutes, upcomingExertion: effort.minutes))
            return (r.upcomingMin, effort)
        }
        let easy = try target(bpm: 110), hard = try target(bpm: 150), hardest = try target(bpm: 185)
        XCTAssertEqual(easy.effort.workoutS, hard.effort.workoutS)
        XCTAssertLessThan(easy.target, hard.target); XCTAssertLessThan(hard.target, hardest.target)
        XCTAssertLessThanOrEqual(hardest.effort.minutes, SleepNeed.maximumExertionMin)
        // A third of the session measured: a lower bound, flagged, never above the fully measured session.
        let partial = try target(bpm: 150, observed: 0.33)
        XCTAssertTrue(partial.effort.isPartial)
        XCTAssertLessThan(partial.target, hard.target)
        // No load record at all: duration alone adds nothing and says so.
        let none = Nights.exertion([Nights.night(5), Nights.night(6)], [Nights.workout(span.0, span.1)], [], through: span.1 + h)
        XCTAssertEqual(none.upcomingMinutes("2026-11-24"), 0)
        XCTAssertEqual(none.upcoming["2026-11-24"]?.isPartial, true)
    }

    func testOverlappingWorkoutsCountSharedTimeOnce() throws {
        let h = Nights.hour, wake = Nights.wake(6), a = (wake + h, wake + 3 * h)
        func effort(_ spans: [(Int, Int)]) throws -> SleepNeed.Effort {
            try XCTUnwrap(Nights.exertion([Nights.night(6)], spans.map { Nights.workout($0.0, $0.1) },
                                          spans.map { Nights.load($0.0, $0.1, bpm: 150) }, through: wake + 5 * h).upcoming["2026-11-24"])
        }
        let alone = try effort([a]), nested = try effort([a, (wake + 2 * h, wake + 3 * h)])
        XCTAssertEqual(nested.load, alone.load, accuracy: 1e-9); XCTAssertEqual(nested.workoutS, alone.workoutS)
        XCTAssertGreaterThan(try effort([a, (wake + 2 * h, wake + 4 * h)]).load, alone.load)
    }

    // Before: at 00:30 the date flips, and the hard day just lived vanished from the target about to be slept.
    func testExertionSurvivesMidnightUntilTheNextSleep() {
        let h = Nights.hour, wake = Nights.wake(6), span = (wake + 8 * h, wake + 12 * h)
        func at(_ through: Int) -> SleepNeed.Exertion {
            Nights.exertion([Nights.night(5), Nights.night(6)], [Nights.workout(span.0, span.1)],
                            [Nights.load(span.0, span.1, bpm: 150)], through: through)
        }
        let late = at(wake + 17 * h + 1800)
        XCTAssertGreaterThan(late.upcomingMinutes("2026-11-25"), 0)
        XCTAssertEqual(late.upcoming["2026-11-25"], late.upcoming["2026-11-24"])
        XCTAssertNil(at(wake + 25 * h).upcoming["2026-11-25"])   // a night passed without tracked sleep
    }

    func testWorkoutEndingAfterMidnightCountsForThatEveningsTarget() {
        let h = Nights.hour, wake = Nights.wake(5), span = (wake + 16 * h + 1800, wake + 18 * h)   // 23:30 – 01:00
        let e = Nights.exertion([Nights.night(4), Nights.night(5), Nights.night(6, minutes: 300)], [Nights.workout(span.0, span.1)],
                                [Nights.load(span.0, span.1, bpm: 150)], through: Nights.wake(6) + 2 * h)
        XCTAssertGreaterThan(e.upcomingMinutes("2026-11-23"), 0)
        XCTAssertEqual(e.upcoming["2026-11-23"], e.historical["2026-11-24"])
        XCTAssertNil(e.upcoming["2026-11-24"])
    }

    // #107 acceptance: equal exertion, less prior sleep → more estimated debt.
    func testMoreSleepLossMeansMoreDebtAndAHigherTarget() throws {
        func result(_ lastNight: Double) throws -> SleepNeed.Estimate {
            var sleep = Dictionary(uniqueKeysWithValues: Nights.labels.map { ($0, 460.0) })
            sleep["2026-11-24"] = lastNight
            return try XCTUnwrap(SleepNeed.estimate(endingOn: "2026-11-24", asleepByDay: sleep, age: 23, upcomingExertion: 40))
        }
        let all = try [440.0, 380, 300, 210].map(result)
        for (a, b) in zip(all, all.dropFirst()) {
            XCTAssertLessThan(try XCTUnwrap(a.debtMin), try XCTUnwrap(b.debtMin))
            XCTAssertLessThanOrEqual(a.upcomingMin, b.upcomingMin)
        }
        XCTAssertLessThan(all[0].upcomingMin, all[1].upcomingMin)
    }

    /// Regression for the reported sequence, with synthetic values of the same shape: a night under four hours, then a
    /// day of very high measured load. The performance denominator shown as "sleep need" was 7 h 41 min.
    func testShortNightThenVeryHardDay() throws {
        let asleep: [Double] = [480, 480, 480, 480, 480, 480, 218]
        let sleep = Dictionary(uniqueKeysWithValues: zip(Nights.labels, asleep))
        let effort = SleepNeed.Effort(load: 190, workoutS: 12 * 3600, observedS: 11 * 3600)
        XCTAssertFalse(effort.isPartial)
        XCTAssertEqual(effort.strain, 20.1, accuracy: 0.05)
        XCTAssertEqual(effort.minutes, 67.5, accuracy: 0.5)
        let r = try XCTUnwrap(SleepNeed.estimate(endingOn: "2026-11-24", asleepByDay: sleep, age: 30, upcomingExertion: effort.minutes))
        XCTAssertEqual(r.nights.map(\.day), Nights.labels)
        XCTAssertEqual(r.nights.last?.shortfallMin, 232)
        XCTAssertEqual(r.debtMin, 232)
        XCTAssertEqual(r.catchUpMin, 90)
        XCTAssertEqual(r.upcomingMin, 450 + effort.minutes + 90, accuracy: 1e-9)
        // Meeting the target repays the catch-up and leaves the rest: it does not clear the balance.
        XCTAssertEqual(r.debtAfterTargetMin, 142)
        // The denominator is the mean of the 14 earlier nights: the short night lowers it and strain never enters.
        let legacy = try XCTUnwrap(SleepNeed.summarize(officialNeed: nil, officialDebt: nil, asleep: 600,
                                                       recentAsleep: [Double](repeating: 480, count: 7) + asleep))
        XCTAssertEqual(legacy.needMin, 461.3, accuracy: 0.1)
        XCTAssertGreaterThan(r.upcomingMin, legacy.needMin)
    }

    func testMeetingTheTargetRepaysExactlyTheCatchUp() throws {
        let sleep = Dictionary(uniqueKeysWithValues: zip(Nights.labels, [450.0, 450, 450, 450, 450, 350, 350]))
        let r = try XCTUnwrap(SleepNeed.estimate(endingOn: "2026-11-24", asleepByDay: sleep, age: nil, upcomingExertion: 30))
        XCTAssertEqual(r.debtMin, 200); XCTAssertEqual(r.catchUpMin, 90)
        XCTAssertEqual(r.debtAfterTargetMin, 110)
        // Below five nights there is neither debt, catch-up nor a projection.
        let thin = try XCTUnwrap(SleepNeed.estimate(endingOn: "2026-11-24", asleepByDay: ["2026-11-24": 200], age: nil))
        XCTAssertNil(thin.debtMin); XCTAssertNil(thin.debtAfterTargetMin); XCTAssertEqual(thin.catchUpMin, 0)
    }

    func testDebtHistoryMatchesTheCardAndKeepsMissingDays() throws {
        var sleep = Dictionary(uniqueKeysWithValues: Nights.labels.map { ($0, 420.0) })
        sleep["2026-11-21"] = nil
        let h = SleepNeed.debtHistory(endingOn: "2026-11-24", days: 10, asleepByDay: sleep, age: nil)
        XCTAssertEqual(h.count, 10); XCTAssertEqual(h.first?.day, "2026-11-15")
        XCTAssertNil(h.first?.debtMin)
        XCTAssertNil(h[6].night.asleepMin)                       // the 21st keeps its place
        XCTAssertEqual(h.last?.debtMin, SleepNeed.estimate(endingOn: "2026-11-24", asleepByDay: sleep, age: nil)?.debtMin)
        XCTAssertEqual(h.last?.debtMin, 180)
        XCTAssertTrue(SleepNeed.debtHistory(endingOn: "2026-11-24", days: 10, asleepByDay: sleep, age: 17).isEmpty)
    }
}
