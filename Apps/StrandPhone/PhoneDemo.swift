#if DEBUG
import StrandAnalytics
import StrandDesign
import StrandSync
import SwiftUI
import WhoopStore

/// Made-up days for looking at the pages without a strap: `-noop.demo YES`, debug builds only. Nothing here is read
/// from or written to the store, and a marker stays on screen. `-noop.demo.tab`, `-noop.demo.sheet` and
/// `-noop.demo.second YES` (Tonight / Workouts) pick a page, `-noop.demo.scroll 0…1` where it starts,
/// `-noop.demo.back n` a day n days ago, `-noop.demo.empty YES` an iPhone without scores.
/// `-noop.demo.moment morning|day|evening|night` stands at 7:20, 14:30, 21:00 or 0:30 of the present day (curves still end their
/// axis at the real time), with an alarm unless `-noop.demo.alarm none|ringing|stopped|phone|strapless` says otherwise.
/// `-noop.demo.sync 0…1` shows a sync with the Mac that far along.
/// `-noop.demo.ask YES` adds a workout without a type that ended 40 minutes ago.
enum PhoneDemo {
    static var on: Bool { UserDefaults.standard.bool(forKey: "noop.demo") }
    static var syncLine: Double? { on ? text("sync").flatMap(Double.init) : nil }

    private static func text(_ key: String) -> String? { UserDefaults.standard.string(forKey: "noop.demo.\(key)") }

    private static func clock(_ h: Int, _ m: Int, day: Int = 0) -> Date {
        let cal = PhoneDays.cal, start = cal.startOfDay(for: Date())
        return cal.date(bySettingHour: h, minute: m, second: 0, of: cal.date(byAdding: .day, value: day, to: start)!)!
    }

    static let now: Date = switch text("moment") {
    case "morning": clock(7, 20)
    case "day": clock(14, 30)
    case "evening": clock(21, 0)
    case "night": clock(0, 30)
    default: Date()
    }

    /// nil without a chosen moment or alarm: then the page shows the real, empty alarm list.
    static let alarm: PhoneAlarmGlance? = {
        guard text("moment") != nil || text("alarm") != nil else { return nil }
        let today = clock(7, 45), next = today > now ? today : clock(7, 45, day: 1)
        switch text("alarm") {
        case "none": return .init(next: nil, delivery: .stored)
        case "ringing": return .init(ringing: true, next: next, delivery: .stored)
        case "stopped": return .init(next: clock(7, 45, day: 1), delivery: .stored, handledAt: now.addingTimeInterval(-300))
        case "phone": return .init(next: next, delivery: .notYet)
        case "strapless": return .init(next: next, delivery: nil)
        default: return .init(next: next, delivery: .stored, canSkip: true)
        }
    }()

    @MainActor static func board() -> PhoneScoreboard {
        let b = PhoneScoreboard()
        if UserDefaults.standard.bool(forKey: "noop.demo.empty") { b.show(days: [], baseline: ScoreIndex()); return b }
        let cal = PhoneDays.cal, today = PhoneDays.today, now = Int(PhoneDemo.now.timeIntervalSince1970)
        let labels = ScoreHistory.lastDays(40, through: today, calendar: cal)
        func wave(_ i: Int, _ k: Double) -> Double { sin(Double(i) * k) }
        let nights = labels.enumerated().map { i, day in
            DailySummary(day: day, revision: 0, changedAt: now, values: [
                "avgHrv": 62 + 9 * wave(i, 1.3), "restingHr": 52 + 3 * wave(i, 0.9), "respRateBpm": 14.6 + 0.4 * wave(i, 1.7),
                "spo2Pct": 96 + wave(i, 0.7), "skinTempDevC": 0.25 * wave(i, 2.1), "totalSleepMin": 440 + 45 * wave(i, 1.1)], coverage: [:], removed: false)
        }
        // One of the ten days is left out, to show a gap.
        let kept = Array(labels.enumerated().suffix(PhoneRetention.days)).filter { $0.offset != 34 }
        let days = kept.compactMap { i, day in make(i, day, nights[i].values, now: now, today: day == today) }
        b.show(days: days, baseline: ScoreIndex(Array(nights.prefix(30)) + days.map(\.summary)))
        return b
    }

    private static func make(_ i: Int, _ day: String, _ night: [String: Double], now: Int, today: Bool) -> PhoneDay? {
        guard let r = ZoneTimeline.shared.dayRange(day) else { return nil }
        let asleep = night["totalSleepMin"]!, wake = r.from + 7 * 3600 + (i % 3) * 900, inBed = Int(asleep * 1.09) * 60, bed = wake - inBed
        var stages: [StageSegment] = [], t = bed, k = 0
        let cycle: [(String, Int)] = [("wake", 9), ("light", 34), ("deep", 38), ("light", 22), ("rem", 24), ("light", 31), ("wake", 4), ("light", 26), ("rem", 35)]
        while t < wake { let c = cycle[k % cycle.count], e = min(wake, t + c.1 * 60); stages.append(.init(start: t, end: e, stage: c.0)); t = e; k += 1 }
        func minutes(_ s: String) -> Double { Double(stages.filter { $0.stage == s }.reduce(0) { $0 + $1.end - $1.start }) / 60 }
        let json = (try? JSONEncoder().encode(stages)).map { String(decoding: $0, as: UTF8.self) }

        let asks = today && UserDefaults.standard.bool(forKey: "noop.demo.ask")
        let length = 46, workout = asks ? now - 40 * 60 - length * 60 : r.from + 18 * 3600, end = min(r.to, now), trains = i % 2 == 1 || asks
        let bpm: [UInt8] = (0..<(r.to - r.from) / 60).map { m in
            let ts = r.from + m * 60
            if ts >= end || (m > 800 && m < 850) { return 0 }   // upcoming, and a stretch off the wrist
            let noise = 4 * sin(Double(m) * 0.7) + 3 * sin(Double(m) * 0.13)
            if ts < wake { return UInt8(54 + noise / 2) }
            if trains, ts >= workout, ts < workout + length * 60 { return UInt8(118 + 38 * sin(Double(ts - workout) / 60 / Double(length) * .pi) + noise) }
            return UInt8(76 + 12 * sin(Double(m) / 90) + noise)
        }
        let recorded = bpm.filter { $0 > 0 }.map(Double.init), exercised = trains && workout + length * 60 <= end
        let strain = exercised ? 13.4 : 7.2 + sin(Double(i))
        var v = night
        v.merge([
            "recovery": 58 + 24 * sin(Double(i) * 1.3), "strain": strain, "efficiency": asleep / (Double(inBed) / 60) * 100, "timeInBedMin": Double(inBed) / 60,
            "deepMin": minutes("deep"), "remMin": minutes("rem"), "lightMin": minutes("light"), "awakeMin": minutes("wake"),
            "totalSleepMin": minutes("deep") + minutes("rem") + minutes("light"), "disturbances": 6, "maxHrv": night["avgHrv"]! + 41,
            "sleepNeedMin": 465, "sleepStartTs": Double(bed), "sleepEndTs": Double(wake), "sleepTargetMin": 492, "sleepBaselineMin": 465,
            "sleepExertionMin": 12, "sleepCatchUpMin": 15, "sleepDebtMin": 64 + 20 * sin(Double(i)), "sleepDebtAfterTargetMin": 42, "sleepDebtCoveredNights": 7,
            "sleepExertionCoverage": 0.95, "kcal": exercised ? 2740 : 2210, "avgHr": recorded.reduce(0, +) / Double(max(recorded.count, 1)),
            "maxHr": recorded.max() ?? 0, "minHr": recorded.min() ?? 0, "activeMin": exercised ? 51 : 37, "zone1Min": 80, "zone2Min": 16, "zone3Min": 21,
            "zone4Min": exercised ? 14 : 0, "zone5Min": 0, "awakeZone0Min": 700, "awakeZone1Min": 80, "awakeZone2Min": 16, "awakeZone3Min": 21,
            "awakeZone4Min": exercised ? 14 : 0, "awakeZone5Min": 0, "awakeUnrecordedMin": 50, "steps": 8123 + Double(i * 37), "stepsPartial": today ? 1 : 0,
        ]) { $1 }
        let ws = exercised ? [WorkoutSummary(sport: asks || i % 4 == 1 ? "Unknown" : i % 3 == 0 ? "Cycling" : "Running", startTs: workout, durationMin: Double(length), strain: 11.8, avgHr: 142, maxHr: 158, kcal: 480)] : []
        var sleep = [CachedSleepSession(startTs: bed, endTs: wake, efficiency: asleep / (Double(inBed) / 60) * 100, restingHr: nil, avgHrv: nil, stagesJSON: json, kind: "primary", sessionId: "demo-\(i)")]
        let nap = r.from + 14 * 3600
        if i % 4 == 1, nap + 1500 < end { sleep.append(CachedSleepSession(startTs: nap, endTs: nap + 1500, efficiency: 90, restingHr: nil, avgHrv: nil, stagesJSON: nil, kind: "nap", sessionId: "demo-nap-\(i)")) }
        if wake > now {   // the night isn't over
            for k in Array(night.keys) + ["recovery", "efficiency", "timeInBedMin", "deepMin", "remMin", "lightMin", "awakeMin", "disturbances",
                                          "maxHrv", "sleepStartTs", "sleepEndTs", "sleepTargetMin", "strain", "kcal", "activeMin", "steps"] { v[k] = nil }
            sleep = []
        }
        return PhoneDay(summary: DailySummary(day: day, revision: 0, changedAt: now - 240, values: v, coverage: [:], removed: false, workouts: ws),
                        origin: i % 5 == 2 ? .mac : .phone, open: today, sleep: sleep, minutes: DayMinutes(start: r.from, bpm: bpm))
    }
}

/// The app over the made-up days, with a marker that never goes away.
struct PhoneDemoFrame<Content: View>: View {
    @StateObject private var board = PhoneDemo.board()
    @StateObject private var profile = ProfileStore(defaults: UserDefaults(suiteName: "noop.demo") ?? .init())
    @ViewBuilder let content: () -> Content

    var body: some View {
        content().environmentObject(board).environmentObject(profile)
            .modifier(PhoneDemoMark())
    }
}

/// The marker and start position, for the tabs and each sheet. Does nothing outside demo mode.
struct PhoneDemoMark: ViewModifier {
    func body(content: Content) -> some View {
        if PhoneDemo.on {
            content.defaultScrollAnchor(UnitPoint(x: 0.5, y: UserDefaults.standard.double(forKey: "noop.demo.scroll")))
                .overlay(alignment: .bottomTrailing) {
                    Text("Demo data").font(.caption2.bold()).foregroundStyle(.white).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(StrandPalette.statusCritical, in: Capsule()).padding(.trailing, 8).padding(.bottom, 56).allowsHitTesting(false)
                }
        } else {
            content
        }
    }
}
#endif
