import XCTest
import WhoopProtocol
import WhoopStore
@testable import StrandAnalytics

/// Synthetic streams only: these check the rules, not whether the estimate matches how anyone feels.
final class StressAnalyzerTests: XCTestCase {
    private let w = StressAnalyzer.windowS, t0 = 1_774_008_000 / 300 * 300
    private var savedZones: [ZoneEntry] = []

    // The shared log is saved between test runs on a Mac: start from a known one.
    override func setUp() { savedZones = ZoneTimeline.shared.replaceForTesting([.init(since: 0, id: "UTC")]) }
    override func tearDown() { _ = ZoneTimeline.shared.replaceForTesting(savedZones) }

    // MARK: streams

    private struct Sample { var hr: [HRSample] = [], rr: [RRInterval] = [], gravity: [GravitySample] = [], steps: [StepCounterSample] = [] }

    /// Clean, still data: beats alternate ±`wobble` ms around the heart rate's interval, so RMSSD = 2 × wobble.
    private func still(from: Int, to: Int, bpm: Int = 60, wobble: Int = 20) -> Sample {
        var s = Sample(), ms = 0, up = false
        for t in from..<to {
            s.hr.append(HRSample(ts: t, bpm: bpm)); s.gravity.append(GravitySample(ts: t, x: 0, y: 0, z: 1))
            while ms < 1000 { let v = 60_000 / bpm + (up ? wobble : -wobble); s.rr.append(RRInterval(ts: t, rrMs: v)); ms += v; up.toggle() }
            ms -= 1000
        }
        return s
    }

    private func one(_ s: Sample, off: [WristWear.OffInterval] = []) -> StressWindowRow {
        StressAnalyzer.windows(from: t0, to: t0 + w, hr: s.hr, rr: s.rr, gravity: s.gravity, steps: s.steps, offWrist: off)[0]
    }

    func testStillWindowIsMeasured() throws {
        let r = one(still(from: t0, to: t0 + w))
        XCTAssertEqual(r.state, "measured")
        XCTAssertEqual(try XCTUnwrap(r.hr), 60, accuracy: 0.01)
        XCTAssertEqual(exp(try XCTUnwrap(r.lnRMSSD)), 40, accuracy: 0.01)
    }

    func testEachExclusionLeavesNoNumbers() {
        let base = still(from: t0, to: t0 + w)
        func check(_ state: StressAnalyzer.State, off: [WristWear.OffInterval] = [], line: UInt = #line, _ edit: (inout Sample) -> Void = { _ in }) {
            var s = base; edit(&s)
            let r = one(s, off: off)
            XCTAssertEqual(r.state, state.rawValue, line: line)
            XCTAssertNil(r.hr, line: line); XCTAssertNil(r.lnRMSSD, line: line)
        }
        check(.noData) { $0.hr.removeLast(121) }
        check(.noData) { $0.gravity.removeLast(121) }
        check(.moving) { s in s.gravity = s.gravity.map { GravitySample(ts: $0.ts, x: $0.ts % 2 == 0 ? 0.06 : 0, y: 0, z: 1) } }
        check(.moving) { $0.steps = [.init(ts: self.t0 + 1, counter: 0, activity: 0), .init(ts: self.t0 + 60, counter: 11, activity: 0)] }
        check(.moving) { $0.steps = [.init(ts: self.t0 - 60, counter: 0, activity: 1), .init(ts: self.t0 + 5, counter: 1, activity: 0)] }
        check(.settling) { $0.steps = [.init(ts: self.t0 - 400, counter: 0, activity: 0), .init(ts: self.t0 - 300, counter: 51, activity: 0)] }
        check(.poorBeats) { s in s.rr = s.rr.filter { $0.ts % 5 < 2 } }
        check(.poorBeats) { s in s.rr = s.rr.flatMap { [$0, $0] } }
        check(.offWrist, off: [.init(start: t0 - 900, end: t0 - 200, openEnded: false)])
        check(.offWrist, off: [.init(start: t0 + 299, end: t0 + 400, openEnded: false)])
        XCTAssertEqual(one(base, off: [.init(start: t0 - 900, end: t0 - 300, openEnded: false)]).state, "measured")
        check(.noData) { $0 = Sample() }
    }

    func testNothingAfterTheEndIsRead() {
        let a = still(from: t0, to: t0 + w), b = still(from: t0, to: t0 + 4 * w, bpm: 60), later = still(from: t0 + w, to: t0 + 4 * w, bpm: 120)
        var mixed = a
        mixed.hr += later.hr; mixed.rr += later.rr; mixed.gravity += later.gravity
        mixed.steps = [.init(ts: t0 + w, counter: 0, activity: 0), .init(ts: t0 + w + 9, counter: 500, activity: 1)]
        XCTAssertEqual(one(mixed), one(a))
        XCTAssertEqual(one(b), one(a))
    }

    func testSleepAndWorkoutMarksWithTheirMargins() {
        let r = [StressWindowRow(start: t0, state: "measured", hr: 60, lnRMSSD: 3.5)]
        func mark(sleepEnd: Int? = nil, workoutEnd: Int? = nil) -> String? {
            StressAnalyzer.applying(sleep: sleepEnd.map { [($0 - 9000, $0)] } ?? [], workouts: workoutEnd.map { [($0 - 1800, $0)] } ?? [], to: r)[0].context
        }
        XCTAssertEqual(mark(sleepEnd: t0 - 1799), "sleep"); XCTAssertNil(mark(sleepEnd: t0 - 1800))
        XCTAssertEqual(mark(workoutEnd: t0 - 7199), "workout"); XCTAssertNil(mark(workoutEnd: t0 - 7200))
        XCTAssertNil(mark(workoutEnd: t0 + w + 1800), "one that starts as the window ends")
        var marked = r[0]; marked.context = "sleep"
        XCTAssertNil(StressAnalyzer.applying(sleep: [], workouts: [], to: [marked])[0].context, "a removed night frees its windows")
    }

    // MARK: baseline and scores

    private let day0 = "2026-03-20"
    private func dayOf(_ ts: Int) -> String { ScoreDays.label(ts) }

    /// `n` measured windows a day at noon, over days `back` before day 0.
    private func history(_ back: ClosedRange<Int>, _ n: Int = 12, hr: Double = 60, ln: Double = 3.5) -> [StressWindowRow] {
        back.flatMap { b in (0..<n).map { i in
            StressWindowRow(start: ScoreDays.noon - b * 86_400 + i * w, state: "measured", hr: hr + Double(i % 3 - 1) * 2, lnRMSSD: ln + Double(i % 3 - 1) * 0.1)
        } }
    }

    func testBuildingABaselineGivesNoLevels() {
        let today = history(0...0)
        for (rows, days, ready) in [(history(1...4), 4, false), (history(1...5), 5, true), (history(1...5, 11), 5, false), (history(1...9, 5), 0, false)] {
            let d = StressAnalyzer.score(days: [day0], rows: rows + today, dayOf: dayOf)[0]
            XCTAssertEqual(d.progress.days, days); XCTAssertEqual(d.progress.ready, ready)
            XCTAssertEqual(d.readings.count, 12)
            XCTAssertTrue(d.readings.allSatisfy { ($0.z != nil) == ready && ($0.gap == .noBaseline) == !ready })
        }
    }

    func testBaselineUsesOnlyTheFourteenDaysBefore() {
        let past = history(1...14), today = history(0...0, hr: 75, ln: 3.0)
        let d = StressAnalyzer.score(days: [day0], rows: past + today, dayOf: dayOf)[0]
        XCTAssertEqual(d.progress, .init(days: 14, windows: 14 * 12))
        // Later days, today's other windows and anything older than 14 days change nothing.
        let more = StressAnalyzer.score(days: [day0], rows: past + today + history(15...20, hr: 100) + history((-3)...(-1), hr: 100), dayOf: dayOf)[0]
        XCTAssertEqual(more, d)
        let fewer = StressAnalyzer.score(days: [day0], rows: past + today.prefix(1), dayOf: dayOf)[0]
        XCTAssertEqual(fewer.readings, Array(d.readings.prefix(1)))
        XCTAssertTrue(d.readings.allSatisfy { $0.level == .high }); XCTAssertTrue(d.runsHigh)
        // Excluded windows of earlier days never enter the baseline.
        var asleep = history(1...14, hr: 40); for i in asleep.indices { asleep[i].context = "sleep" }
        let shifted = asleep.map { StressWindowRow(start: $0.start + 7200, state: $0.state, context: $0.context, hr: $0.hr, lnRMSSD: $0.lnRMSSD) }
        XCTAssertEqual(StressAnalyzer.score(days: [day0], rows: past + today + shifted, dayOf: dayOf)[0], d)
    }

    func testMissingStaysMissing() {
        let rows = history(1...14) + [StressWindowRow(start: ScoreDays.noon, state: "moving"), StressWindowRow(start: ScoreDays.noon + w, state: "noData"),
                                      StressWindowRow(start: ScoreDays.noon + 2 * w, state: "measured", context: "workout", hr: 90, lnRMSSD: 3),
                                      StressWindowRow(start: ScoreDays.noon + 3 * w, state: "a later version's word")]
        let d = StressAnalyzer.score(days: [day0], rows: rows, dayOf: dayOf)[0]
        XCTAssertEqual(d.readings.map(\.gap), [.moving, .noData, .workout, .noData])
        XCTAssertTrue(d.readings.allSatisfy { $0.z == nil && $0.level == nil })
        XCTAssertFalse(d.runsHigh)
    }

    func testLevelsNeedBothHeartRateAndHRVOnlyForAlerts() {
        XCTAssertEqual([-0.6, -0.5, 0.74, 0.75, 1.24, 1.25].map(StressAnalyzer.Level.init(z:)), [.calm, .usual, .usual, .raised, .raised, .high])
        XCTAssertTrue(StressAlert.isHigh(.init(start: 0, day: "", zHR: 2, zHRV: 0.5)))
        XCTAssertFalse(StressAlert.isHigh(.init(start: 0, day: "", zHR: 3, zHRV: 0.4)))
        XCTAssertFalse(StressAlert.isHigh(.init(start: 0, day: "", zHR: 0.9, zHRV: 3)))
    }

    // MARK: the alert

    /// Today's readings ending at noon: `earlier` steady ones, then `z` one window after the other; nil = not measured. With
    /// three in `z`, the last steady one still belongs to the 20 minutes looked at.
    private func readings(earlier: Int = 7, level: Double = 0, _ z: [Double?]) -> [StressAnalyzer.Reading] {
        let all = [Double?](repeating: level, count: earlier) + z
        return all.enumerated().map { i, z in
            .init(start: ScoreDays.noon - (all.count - i) * w, day: day0, zHR: z, zHRV: z, gap: z == nil ? .moving : nil)
        }
    }
    private func decide(_ r: [StressAnalyzer.Reading], now: Int = ScoreDays.noon, enabled: Bool = true,
                        quiet: StressAlert.Quiet? = .init(bedMin: 23 * 60, wakeMin: 7 * 60), alerted: [Int] = [],
                        minute: Int = 12 * 60) -> StressAlert.Decision {
        StressAlert.decide(readings: r, now: now, enabled: enabled, quiet: quiet, alerted: alerted, minuteOfDay: { _ in minute }, dayOf: dayOf)
    }
    private var episode: [StressAnalyzer.Reading] { readings([2, 2, 2]) }

    func testSustainedEpisodeAlerts() {
        let start = ScoreDays.noon - w
        XCTAssertEqual(decide(episode), .alert(window: start))
        XCTAssertEqual(decide(readings([2, 2, nil, 2])), .alert(window: start))
        XCTAssertEqual(decide(readings([2, 2, 1, 2])), .alert(window: start))
        XCTAssertEqual(decide(readings([2, 2])), .none(.notSustained))
        XCTAssertEqual(decide(readings([2, 2, nil, nil, 2])), .none(.notSustained))
        XCTAssertEqual(decide(readings([2, 2, 2, 1])), .none(.notSustained), "it has already come down")
        XCTAssertEqual(decide([]), .none(.nothingRecent))
    }

    func testAWholeHighDayIsNotAnEpisode() {
        XCTAssertEqual(decide(readings(level: 1.6, [2, 2, 2])), .none(.wholeDayHigh))
        XCTAssertEqual(decide(readings(level: 1.5, [2, 2, 2])), .alert(window: ScoreDays.noon - w))
        XCTAssertEqual(decide(readings(earlier: 6, [2, 2, 2])), .none(.tooFewEarlier))
        // Yesterday's windows are no measure of today.
        let old = readings(earlier: 6, [2, 2, 2]) + (0..<9).map { StressAnalyzer.Reading(start: ScoreDays.noon - 86_400 + $0 * w, day: "2026-03-19", zHR: 0, zHRV: 0) }
        XCTAssertEqual(decide(old), .none(.tooFewEarlier))
    }

    func testOffByDefaultInputAndFreshness() {
        XCTAssertEqual(decide(episode, enabled: false), .none(.off))
        XCTAssertEqual(decide(episode, now: ScoreDays.noon + 1200), .alert(window: ScoreDays.noon - w))
        XCTAssertEqual(decide(episode, now: ScoreDays.noon + 1201), .none(.nothingRecent))
        XCTAssertEqual(decide(episode, now: ScoreDays.noon - 1), .none(.notSustained), "a window that isn't over is not read")
    }

    func testCooldownSurvivesARelaunchThroughTheStoredTimes() throws {
        // What the app stores is a list of times; decoded again it must block the same episode.
        let saved = try JSONDecoder().decode([Int].self, from: JSONEncoder().encode([ScoreDays.noon - 600]))
        XCTAssertEqual(decide(episode, alerted: saved), .none(.cooldown))
        XCTAssertEqual(decide(episode, alerted: [ScoreDays.noon - 7199]), .none(.cooldown))
        XCTAssertEqual(decide(episode, alerted: [ScoreDays.noon + 600]), .none(.cooldown), "clock set back")
        XCTAssertEqual(decide(episode, alerted: [ScoreDays.noon - 7200]), .alert(window: ScoreDays.noon - w))
    }

    func testTwoADay() {
        XCTAssertEqual(decide(episode, alerted: [ScoreDays.noon - 9000, ScoreDays.noon - 18_000]), .none(.dailyLimit))
        XCTAssertEqual(decide(episode, alerted: [ScoreDays.noon - 9000, ScoreDays.noon - 86_400]), .alert(window: ScoreDays.noon - w))
    }

    func testQuietTimeFollowsTheUsualSleep() {
        XCTAssertEqual(decide(episode, quiet: nil), .none(.noSchedule))
        for (m, quiet) in [(21 * 60 + 59, false), (22 * 60, true), (3 * 60, true), (7 * 60 + 29, true), (7 * 60 + 30, false)] {
            XCTAssertEqual(decide(episode, minute: m) == .none(.quietTime), quiet, "\(m)")
        }
        // Someone who sleeps through the morning.
        let late = StressAlert.Quiet(bedMin: 4 * 60, wakeMin: 12 * 60)
        for (m, quiet) in [(2 * 60, false), (3 * 60, true), (12 * 60 + 29, true), (12 * 60 + 30, false), (23 * 60, false)] {
            XCTAssertEqual(late.contains(m), quiet, "\(m)")
        }
    }

    func testTimeZoneChange() {
        // Flying west at noon UTC: clock and day follow the new zone, elapsed time doesn't.
        let zones = ZoneTimeline(entries: [.init(since: 0, id: "UTC"), .init(since: ScoreDays.noon - 100, id: "America/Los_Angeles")])
        func d(_ alerted: [Int]) -> StressAlert.Decision {
            StressAlert.decide(readings: episode, now: ScoreDays.noon, enabled: true, quiet: .init(bedMin: 23 * 60, wakeMin: 7 * 60), alerted: alerted,
                               minuteOfDay: zones.minuteOfDay, dayOf: zones.dayString)
        }
        XCTAssertEqual(d([]), .none(.quietTime), "05:00 in Los Angeles")
        let east = ZoneTimeline(entries: [.init(since: 0, id: "UTC"), .init(since: ScoreDays.noon - 100, id: "Asia/Kolkata")])
        XCTAssertEqual(StressAlert.decide(readings: episode, now: ScoreDays.noon, enabled: true, quiet: .init(bedMin: 23 * 60, wakeMin: 7 * 60),
                                          alerted: [ScoreDays.noon - 3600], minuteOfDay: east.minuteOfDay, dayOf: east.dayString),
                       .none(.cooldown), "the clock jumped hours ahead, but only one passed")
        XCTAssertEqual(StressAlert.decide(readings: episode, now: ScoreDays.noon, enabled: true, quiet: .init(bedMin: 23 * 60, wakeMin: 7 * 60),
                                          alerted: [ScoreDays.noon - 9000, ScoreDays.noon - 18_000], minuteOfDay: east.minuteOfDay, dayOf: east.dayString),
                       .none(.dailyLimit), "still the same date")
    }

    // MARK: the store pass

    func testRunIsRepeatableIncrementalAndFindsLateNights() async throws {
        let store = try await WhoopStore.inMemory(), id = "strap"
        let now = ScoreDays.noon, a = now - 4 * 3600
        func insert(_ s: Sample) async throws {
            var x = Streams(); x.hr = s.hr; x.rr = s.rr; x.gravity = s.gravity
            try await store.insert(x, deviceId: id)
        }
        try await insert(still(from: a + 100, to: a + 3600 + 100))
        _ = try await DeviceStress.run(store: store, rawId: id, now: now)
        let first = try await store.stressWindows(deviceId: id, from: 0, to: now)
        XCTAssertEqual(first.map(\.start), Array(stride(from: a + 300, to: a + 3600, by: 300)), "only windows whose data is complete")
        XCTAssertTrue(first.allSatisfy { $0.state == "measured" })
        _ = try await DeviceStress.run(store: store, rawId: id, now: now)
        let again = try await store.stressWindows(deviceId: id, from: 0, to: now)
        XCTAssertEqual(again, first)

        try await insert(still(from: a + 3700, to: a + 7200, bpm: 80))
        let r = try await DeviceStress.run(store: store, rawId: id, now: now)
        let more = try await store.stressWindows(deviceId: id, from: 0, to: now)
        XCTAssertEqual(Array(more.prefix(11)), first); XCTAssertEqual(more.count, 23)
        XCTAssertEqual(more.last?.hr ?? 0, 80, accuracy: 0.01)
        XCTAssertNil(r.quiet); XCTAssertEqual(r.days.count, PhoneRetention.days)
        XCTAssertTrue(r.days.last!.readings.allSatisfy { $0.gap == .noBaseline })

        _ = try await store.upsertSleepSessions([CachedSleepSession(startTs: a, endTs: a + 1200, efficiency: nil, restingHr: nil, avgHrv: nil, stagesJSON: nil, kind: "nap")],
                                                deviceId: id + "-noop")
        _ = try await DeviceStress.run(store: store, rawId: id, now: now)
        let marked = try await store.stressWindows(deviceId: id, from: 0, to: now)
        XCTAssertEqual(marked.filter { $0.context == "sleep" }.map(\.start), Array(stride(from: a + 300, to: a + 3000, by: 300)))
    }

    func testUsualTimesNeedFiveNights() {
        func nights(_ n: Int) -> [CachedSleepSession] {
            (1...n).map { i in
                let end = ScoreDays.noon - i * 86_400
                return CachedSleepSession(startTs: end - 8 * 3600, endTs: end, efficiency: nil, restingHr: nil, avgHrv: nil, stagesJSON: nil, kind: "primary", sessionId: "\(i)")
            }
        }
        XCTAssertNil(DeviceStress.quiet(nights(4), now: ScoreDays.noon))
        let q = DeviceStress.quiet(nights(5), now: ScoreDays.noon)
        XCTAssertEqual(q.map { SleepSchedule.normalize($0.wakeMin - $0.bedMin) }, 480)
    }
}

/// Fixed UTC days for the pure rules.
private enum ScoreDays {
    static let noon = 1_774_008_000   // 2026-03-20 12:00 UTC
    private static let zones = ZoneTimeline(entries: [.init(since: 0, id: "UTC")])
    static func label(_ ts: Int) -> String { zones.dayString(ts) }
}
