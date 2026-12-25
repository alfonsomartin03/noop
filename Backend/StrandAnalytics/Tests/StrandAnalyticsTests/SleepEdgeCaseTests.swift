import XCTest
@testable import StrandAnalytics
import WhoopProtocol

/// Awkward sleeps on noisy synthetic days: travel, broken and short nights, naps, look-alikes that are not sleep, and bad
/// data. Each case states the whole expected answer (labels and rough times), so an extra session fails too.
/// Synthetic data: this pins down behaviour, it does not measure accuracy.
class SleepEdgeCaseFixture: XCTestCase {

    enum Part {
        case awake(Int, Int)          // minutes, bpm: moving every minute
        case bed(Int, Int)            // asleep in a bed: still, a turn every 9th minute
        case motionless(Int, Int)     // no movement at all
        case couch(Int, Int)          // sitting quietly: a movement every 3rd minute
        case cabinSleep(Int, Int)     // asleep in a vibrating seat
        case cabinAwake(Int, Int)     // awake in the same seat
        case cabinStill(Int, Int)     // sitting still in it, no movement of one's own
        case offWrist(Int)            // on a table: still, no heart rate
        case noHR(Int)                // asleep in bed, heart rate dropped out
        case gap(Int)                 // nothing recorded
        var minutes: Int {
            switch self {
            case .awake(let m, _), .bed(let m, _), .motionless(let m, _), .couch(let m, _), .cabinSleep(let m, _),
                 .cabinAwake(let m, _), .cabinStill(let m, _), .offWrist(let m), .noHR(let m), .gap(let m): return m
            }
        }
    }

    struct Rng: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
    }

    struct Day { var hr: [HRSample] = [], grav: [GravitySample] = [] }

    /// 2026-03-03 00:00 UTC; a case's clock starts at `startHour` on that day.
    static let midnight = 1_772_496_000
    let habit = SleepHabit(midpointMinute: 4 * 60, typicalMinutes: 480, nights: 21)

    func build(_ parts: [Part], startHour: Int, step: Int = 1, seed: UInt64 = 42) -> Day {
        var d = Day(), rng = Rng(s: seed), t = Self.midnight + startHour * 3600
        func rnd(_ a: Double) -> Double { Double.random(in: -a...a, using: &rng) }
        for p in parts {
            var bpm: Int?, noise = 0.0008, moveEvery = 0, shake = false
            switch p {
            case .awake(_, let b): bpm = b; moveEvery = 1
            case .bed(_, let b): bpm = b; moveEvery = 9
            case .motionless(_, let b): bpm = b
            case .couch(_, let b): bpm = b; moveEvery = 3
            case .cabinSleep(_, let b): bpm = b; shake = true; moveEvery = 14
            case .cabinAwake(_, let b): bpm = b; shake = true; moveEvery = 2
            case .cabinStill(_, let b): bpm = b; shake = true
            case .offWrist: noise = 0
            case .noHR: moveEvery = 9
            case .gap: t += p.minutes * 60; continue
            }
            for i in stride(from: 0, to: p.minutes * 60, by: step) {
                if let bpm { d.hr.append(HRSample(ts: t + i, bpm: bpm + Int.random(in: -2...2, using: &rng))) }
                let minute = i / 60
                let moving = moveEvery > 0 && minute % moveEvery == moveEvery - 1 && i % 60 < 12
                let a = moving ? 0.25 : (shake ? 0.0085 : noise)   // cabin: peaks of roughly 20–28 mg every minute
                d.grav.append(GravitySample(ts: t + i, x: rnd(a), y: rnd(a), z: 1 + rnd(a)))
            }
            t += p.minutes * 60
        }
        return d
    }

    func sessions(_ d: Day, hint: Double? = 50, habit h: SleepHabit? = nil, corrections: [SleepCorrection] = []) -> [ClassifiedSleepSession] {
        let utc = { (ts: Int) in ((ts % 86_400) + 86_400) % 86_400 / 60 }
        return SleepSessionClassifier.classify(SleepStager.detectSleep(hr: d.hr, gravity: d.grav, sleepHRHint: hint),
                                               habit: h ?? habit, corrections: corrections, minuteOfDay: utc, wakeDay: { "\($0 / 86_400)" })
    }

    /// "night 23:05-07:10", "nap …", "uncertain …": what the wearer would read.
    func describe(_ s: ClassifiedSleepSession) -> String {
        func c(_ t: Int) -> String { String(format: "%02d:%02d", t % 86_400 / 3600, t % 3600 / 60) }
        return "\(s.isPrimary ? "night" : s.kind.rawValue) \(c(s.start))-\(c(s.end))"
    }

    /// `expected`: (label, start, end) in minutes from the start of the case.
    func check(_ name: String, _ parts: [Part], at startHour: Int, hint: Double? = 50, habit: SleepHabit? = nil, tolerance: Int = 15,
               expect expected: [(String, Int, Int)], line: UInt = #line) {
        let got = sessions(build(parts, startHour: startHour), hint: hint, habit: habit)
        let t0 = Self.midnight + startHour * 3600
        let text = got.map(describe)
        guard got.count == expected.count else {
            return XCTFail("\(name): expected \(expected.map(\.0)), got \(text)", line: line)
        }
        for (g, e) in zip(got, expected) {
            XCTAssertEqual(g.isPrimary ? "night" : g.kind.rawValue, e.0, "\(name): \(text)", line: line)
            XCTAssertLessThanOrEqual(abs((g.start - t0) / 60 - e.1), tolerance, "\(name) start: \(text)", line: line)
            XCTAssertLessThanOrEqual(abs((g.end - t0) / 60 - e.2), tolerance, "\(name) end: \(text)", line: line)
        }
    }
}

final class SleepEdgeCaseTravelTests: SleepEdgeCaseFixture {
    func testShortBrokenFlightSleepIsTheNight() {
        check("red-eye", [.awake(300, 74), .cabinAwake(120, 66), .cabinSleep(110, 56), .cabinAwake(15, 60), .cabinSleep(75, 52), .cabinAwake(60, 66), .awake(120, 85)],
              at: 18, expect: [("night", 420, 620)])
    }
    func testOneSleepCycleOnAFlightIsTheNight() {
        check("90 min", [.awake(300, 74), .cabinAwake(150, 66), .cabinSleep(90, 54), .cabinAwake(90, 66), .awake(120, 85)],
              at: 18, expect: [("night", 450, 540)])
    }
    func testAwakePassengerIsNotAsleep() {
        check("reading", [.awake(300, 74), .cabinAwake(400, 64), .awake(120, 85)], at: 18, expect: [])
        check("sitting still, waking HR", [.awake(300, 74), .cabinStill(200, 68), .awake(120, 85)], at: 18, expect: [])
    }
    func testVibratingSpanWithoutHeartRateIsNotSleep() {
        var d = build([.awake(300, 74), .cabinStill(200, 55), .awake(120, 85)], startHour: 18)
        let a = Self.midnight + 23 * 3600
        d.hr.removeAll { $0.ts >= a && $0.ts < a + 200 * 60 }
        XCTAssertEqual(sessions(d).map(describe), [])
    }
    func testFlightSleepWithoutSleepingHRHistory() {
        check("deep dip", [.awake(300, 80), .cabinSleep(200, 54), .awake(120, 85)], at: 18, hint: nil, expect: [("night", 300, 500)])
        check("weak dip", [.awake(300, 74), .cabinSleep(200, 62), .awake(120, 85)], at: 18, hint: nil, expect: [])
    }
    func testFlightSleepThenHotelNap() {
        check("arrival day", [.awake(240, 74), .cabinSleep(200, 54), .awake(300, 85), .awake(80, 165), .awake(60, 85), .bed(150, 65), .awake(90, 80)],
              at: 18, expect: [("night", 240, 440), ("nap", 880, 1030)])
    }
    func testSleepingInTheCarByDayIsANap() {
        check("passenger nap", [.bed(480, 52), .awake(360, 76), .cabinSleep(60, 55), .awake(200, 78)], at: 0,
              expect: [("night", 0, 480), ("nap", 840, 900)])
    }
    func testFlightSleepIsNotStagedAsWake() throws {
        let d = build([.awake(300, 74), .cabinSleep(240, 54), .awake(120, 85)], startHour: 18)
        let s = try XCTUnwrap(sessions(d).first)
        XCTAssertGreaterThan(s.asleepSeconds, 200 * 60, "vibration must not read as waking movement")
    }
}

final class SleepEdgeCaseNightTests: SleepEdgeCaseFixture {
    func testOrdinaryAndLongNights() {
        check("8 h", [.awake(300, 74), .bed(480, 52), .awake(180, 76)], at: 18, expect: [("night", 300, 780)])
        check("12 h", [.awake(240, 74), .bed(720, 52), .awake(180, 76)], at: 18, expect: [("night", 240, 960)])
    }
    func testShortNights() {
        check("3.5 h", [.awake(480, 74), .bed(210, 53), .awake(300, 76)], at: 18, expect: [("night", 480, 690)])
        check("2 h", [.awake(500, 74), .bed(120, 53), .awake(300, 76)], at: 18, expect: [("night", 500, 620)])
        check("70 min", [.awake(540, 74), .bed(75, 53), .awake(300, 76)], at: 18, expect: [("night", 540, 615)])
    }
    func testBrokenNightIsOneNight() {
        check("up every hour", [.awake(300, 74), .bed(60, 53), .awake(20, 70), .bed(60, 53), .awake(20, 70), .bed(60, 53), .awake(20, 70),
                                .bed(60, 53), .awake(20, 70), .bed(60, 53), .awake(200, 76)], at: 18, expect: [("night", 300, 680)])
        check("two hours awake", [.awake(300, 74), .bed(180, 53), .awake(120, 72), .bed(150, 53), .awake(200, 76)], at: 18,
              expect: [("night", 300, 750)])
        check("40 min pieces", [.awake(360, 74), .bed(40, 53), .awake(45, 72), .bed(40, 53), .awake(45, 72), .bed(40, 53), .awake(300, 76)], at: 18,
              expect: [("night", 360, 570)])
    }
    func testNightAfterExerciseOrIllnessRunsHot() {
        check("high HR", [.awake(300, 88), .bed(450, 66), .awake(180, 84)], at: 18, expect: [("night", 300, 750)])
    }
    func testNightForLowWakingHR() {
        check("athlete", [.awake(300, 52), .bed(450, 41), .awake(180, 54)], at: 18, hint: 39, expect: [("night", 300, 750)])
    }
    func testDaySleeperKeepsADayTimeNight() {
        let shift = SleepHabit(midpointMinute: 13 * 60, typicalMinutes: 420, nights: 21)
        check("full", [.awake(300, 76), .bed(400, 54), .awake(200, 76)], at: 4, habit: shift, expect: [("night", 300, 700)])
        check("short", [.awake(300, 76), .bed(110, 54), .awake(200, 76)], at: 5, habit: shift, expect: [("night", 300, 410)])
    }
    func testFirstNightEver() {
        check("no history", [.awake(300, 74), .bed(420, 53), .awake(180, 76)], at: 18, hint: nil, habit: .fallback, expect: [("night", 300, 720)])
    }
    func testAlarmWakeWithRecordingJustEnding() {
        let s = sessions(build([.awake(300, 74), .bed(420, 53), .awake(3, 70)], startHour: 18))
        XCTAssertEqual(s.count, 1)
        XCTAssertTrue(s[0].isPrimary && s[0].episodes.contains(where: \.isProvisional))
    }
    func testEveningDozeDoesNotReplaceTheNight() {
        check("sofa then bed", [.awake(180, 74), .bed(60, 57), .awake(150, 74), .bed(420, 52), .awake(180, 76)], at: 17,
              expect: [("nap", 180, 240), ("night", 390, 810)])
    }
}

final class SleepEdgeCaseNapTests: SleepEdgeCaseFixture {
    private func day(_ nap: [Part], after: Int = 180) -> [Part] { [.bed(480, 52), .awake(300, 74)] + nap + [.awake(after, 76)] }

    func testNapLengths() {
        check("35 min", day([.bed(35, 57)]), at: 0, expect: [("night", 0, 480), ("nap", 780, 815)])
        check("90 min", day([.bed(90, 57)]), at: 0, expect: [("night", 0, 480), ("nap", 780, 870)])
        check("2.5 h", day([.bed(150, 58)]), at: 0, expect: [("night", 0, 480), ("nap", 780, 930)])
        check("3.5 h", day([.bed(210, 58)]), at: 0, expect: [("night", 0, 480), ("nap", 780, 990)])
    }
    func testNapAfterHardExerciseWithRaisedHR() {
        check("post-ride", [.bed(480, 52), .awake(300, 68), .awake(90, 172), .awake(100, 84), .bed(150, 66), .awake(90, 80)], at: 0,
              expect: [("night", 0, 480), ("nap", 970, 1120)])
    }
    func testNapOnADayOfQuietLowHeartRate() {
        check("desk day", [.bed(480, 52), .awake(500, 66), .awake(60, 78), .bed(80, 61), .awake(100, 78)], at: 0,
              expect: [("night", 0, 480), ("nap", 1040, 1120)])
    }
    func testTwoNaps() {
        check("two", day([.bed(60, 57), .awake(150, 76), .bed(45, 57)]), at: 0, expect: [("night", 0, 480), ("nap", 780, 840), ("nap", 990, 1035)])
    }
    func testNapWithABriefWake() {
        check("one nap", day([.bed(50, 57), .awake(10, 66), .bed(50, 57)]), at: 0, expect: [("night", 0, 480), ("nap", 780, 890)])
    }
    func testNapWithNoNightBefore() {
        check("all-nighter", [.awake(840, 76), .bed(100, 56), .awake(200, 78)], at: 0, expect: [("nap", 840, 940)])
    }
    func testNapEndsWhenTheWearerGetsUp() throws {
        let s = sessions(build(day([.motionless(60, 57)]), startHour: 0))
        let nap = try XCTUnwrap(s.last), t0 = Self.midnight
        XCTAssertEqual(Double(nap.start - t0) / 60, 780, accuracy: 2)
        XCTAssertEqual(Double(nap.end - t0) / 60, 840, accuracy: 2)
    }
}

final class SleepEdgeCaseNotSleepTests: SleepEdgeCaseFixture {
    private func day(_ rest: [Part]) -> [Part] { [.bed(480, 52), .awake(300, 74)] + rest + [.awake(180, 76)] }

    func testQuietWakingRestIsNotSleep() {
        check("TV", day([.couch(120, 64)]), at: 0, expect: [("night", 0, 480)])
        check("lying still, waking HR", day([.bed(60, 72)]), at: 0, expect: [("night", 0, 480)])
        check("couch after a workout", day([.awake(60, 165), .bed(50, 88)]), at: 0, expect: [("night", 0, 480)])
        check("couch while HR settles", day([.awake(60, 165), .awake(30, 95), .bed(50, 71)]), at: 0, expect: [("night", 0, 480)])
    }
    func testBriefStillnessIsNotSleep() { check("15 min", day([.motionless(15, 58)]), at: 0, expect: [("night", 0, 480)]) }
    func testStrapOnATableIsNotSleep() throws {
        let s = sessions(build(day([.offWrist(120)]), startHour: 0))
        XCTAssertFalse(s.dropFirst().contains { $0.kind != .uncertain }, "\(s.map(describe))")
    }
    func testStrapOnATableAllNightIsNotANight() {
        let s = sessions(build([.awake(300, 74), .offWrist(480), .awake(180, 76)], startHour: 18))
        XCTAssertFalse(s.contains { $0.kind != .uncertain }, "\(s.map(describe))")
    }
    func testAwakeAllDayAndNight() { check("no sleep", [.awake(1500, 78)], at: 8, expect: []) }
}

final class SleepEdgeCaseDataTests: SleepEdgeCaseFixture {
    private let night: [Part] = [.awake(300, 74), .bed(420, 52), .awake(180, 76)]

    func testStrapOffDuringTheNight() {
        check("40 min gap", [.awake(300, 74), .bed(180, 52), .gap(40), .bed(180, 52), .awake(180, 76)], at: 18, expect: [("night", 300, 700)])
    }
    func testRecordingStartsOrStopsAsleep() {
        check("starts asleep", [.bed(300, 52), .awake(300, 76)], at: 2, expect: [("night", 0, 300)])
        check("battery died", [.awake(300, 74), .bed(300, 52), .gap(300), .awake(200, 76)], at: 18, expect: [("night", 300, 600)])
    }
    func testHeartRateDropsOutForPartOfTheNight() {
        check("1 h without HR", [.awake(300, 74), .bed(180, 52), .noHR(60), .bed(180, 52), .awake(180, 76)], at: 18, expect: [("night", 300, 720)])
    }
    func testSparseSamplesGiveTheSameNight() {
        XCTAssertEqual(sessions(build(night, startHour: 18, step: 5)).map(\.isPrimary), [true])
    }
    func testShuffledAndRepeatedSamplesChangeNothing() {
        let d = build(night, startHour: 18)
        var r = Rng(s: 7), m = d
        m.hr.shuffle(using: &r); m.grav.shuffle(using: &r)
        XCTAssertEqual(sessions(m).map(describe), sessions(d).map(describe))
        m = d; m.hr += d.hr.prefix(20_000); m.grav += d.grav.prefix(20_000)
        XCTAssertEqual(sessions(m).map(describe), sessions(d).map(describe))
    }
    func testEmptyAndTinyInputs() {
        XCTAssertTrue(sessions(Day()).isEmpty)
        XCTAssertTrue(sessions(Day(hr: [HRSample(ts: 1, bpm: 50)], grav: [])).isEmpty)
        XCTAssertTrue(sessions(Day(hr: [], grav: [GravitySample(ts: 60, x: 0, y: 0, z: 1), GravitySample(ts: 61, x: 0, y: 0, z: 1)])).isEmpty)
    }
    func testCorrectionsSurviveOnAFlightNight() throws {
        let d = build([.awake(300, 74), .cabinSleep(200, 54), .awake(120, 85)], startHour: 18)
        let s = try XCTUnwrap(sessions(d).first)
        let nap = SleepCorrection(action: .markNap, start: s.start, end: s.end), no = SleepCorrection(action: .reject, start: s.start, end: s.end)
        XCTAssertEqual(sessions(d, corrections: [nap]).map(\.kind), [.nap])
        XCTAssertEqual(sessions(d, corrections: [no]).map(\.kind), [])
    }
    func testEveryRuleVersionIsInTheAlgorithmKey() {
        let key = IncrementalScorer.algorithmKey(scoringVersion: 1, generation: 0)
        for v in [SleepStager.napDetectionVersion, SleepStager.vibrationVersion, SleepSessionClassifier.version] { XCTAssertTrue(key.contains(v)) }
    }
}
