import Foundation
import StrandAnalytics
import StrandDesign
import StrandSync
import WhoopStore

/// The night that ends on a day: its episodes as one session (an interrupted night has several), as on the Mac.
struct PhoneNight {
    let start: Int, end: Int
    let kind: String
    let awakeGaps: Int
    let efficiency: Double?
    /// Timestamped stages in seconds from `start`; empty when only totals exist (nothing is drawn from totals).
    let stages: [SleepInterval]
    let zone: TimeZone

    /// First and last moment asleep; the session's own bounds without stages.
    var fellAsleep: Int { stages.first { $0.stage != .awake }.map { start + Int($0.start) } ?? start }
    var wokeUp: Int { stages.last { $0.stage != .awake }.map { start + Int($0.end) } ?? end }
    var minutes: Double { Double(end - start) / 60 }
    func clock(_ ts: Int) -> String { ZoneTimeline.shared.clock(ts, in: zone) }

    init?(_ rows: [CachedSleepSession], decoder: JSONDecoder) {
        let e = rows.sorted { $0.startTs < $1.startTs }
        guard let first = e.first, let last = e.last, last.endTs > first.startTs else { return nil }
        start = first.startTs; end = last.endTs; kind = first.kind ?? "primary"; awakeGaps = e.count - 1
        let span = Double(last.endTs - first.startTs)
        efficiency = e.contains { $0.efficiency != nil }
            ? e.reduce(0) { $0 + ($1.efficiency ?? 0) * Double($1.endTs - $1.startTs) } / span : nil
        zone = ZoneTimeline.shared.displayZone(forSpan: first.startTs, last.endTs)
        var segs: [StageSegment] = []
        for (i, ep) in e.enumerated() {
            guard let st = ep.stagesJSON.flatMap({ try? decoder.decode([StageSegment].self, from: Data($0.utf8)) }), !st.isEmpty else { continue }
            if i > 0, !segs.isEmpty { segs.append(StageSegment(start: e[i - 1].endTs, end: ep.startTs, stage: "wake")) }
            segs += st
        }
        let origin = first.startTs
        stages = segs.sorted { $0.start < $1.start }.compactMap { s in
            let stage: SleepStage
            switch s.stage {
            case "wake": stage = .awake
            case "light": stage = .light
            case "deep": stage = .deep
            case "rem": stage = .rem
            default: return nil
            }
            return SleepInterval(stage: stage, start: TimeInterval(s.start - origin), end: TimeInterval(s.end - origin))
        }
    }
}

/// Everything a page draws for one day that takes work to prepare: curves, stages, activation and the Health Monitor.
/// Built once per day and data version (`PhoneFactsCache`), never in a redraw.
struct PhoneDayFacts {
    let day: String
    let record: PhoneDay?
    /// The local day's real bounds (23 to 25 h across DST).
    let from: Int, to: Int
    /// Heart rate split at gaps: a gap is drawn as a gap.
    let runs: [[DayTimeAxis.Point]]
    let recordedMin: Int
    let low: DayTimeAxis.Point?
    let peak: DayTimeAxis.Point?
    let night: PhoneNight?
    /// Naps and unconfirmed sessions, oldest first.
    let otherSleep: [PhoneNight]
    /// nil until a night gave a resting heart rate.
    let activation: [HRActivation.Bin]?
    let resting: (bpm: Double, day: String)?
    /// Sleep and workouts of the day, for marking the chart.
    let sleepSpans: [(Int, Int)]
    let workoutSpans: [(Int, Int)]
    let monitor: HealthMonitorSummary

    var values: [String: Double] { record?.summary.values ?? [:] }
    var workouts: [WorkoutSummary] { record?.summary.workouts ?? [] }
    func reading(_ m: HealthMetric) -> HealthMetricReading? { monitor.readings.first { $0.metric == m } }
    /// What this night was slept towards, and how much of it was reached: the target set the evening before, or the usual
    /// need when that isn't known. Today and Sleep show the same percentage.
    func sleepGoal(_ index: ScoreIndex) -> (minutes: Double?, isTarget: Bool, share: Double?) {
        let target = ScoreHistory.shift(day, by: -1, calendar: PhoneDays.cal).flatMap { index[$0]?.values["sleepTargetMin"] }
        let goal = target ?? values["sleepNeedMin"]
        return (goal, target != nil, values["totalSleepMin"].flatMap { a in goal.map { $0 > 0 ? a / $0 : 0 } })
    }
    func axis(now: Date) -> DayTimeAxis { DayTimeAxis(start: from, end: to, now: Int(now.timeIntervalSince1970)) }

    init(day: String, record: PhoneDay?, points: [HealthMetric: [HealthPoint]], hrMax: Int) {
        self.day = day; self.record = record
        let r = ZoneTimeline.shared.dayRange(day) ?? (from: record?.minutes?.start ?? 0, to: (record?.minutes?.start ?? 0) + 86_400)
        from = r.from; to = r.to
        // One average per minute; 0 = nothing recorded.
        let minutes: [(ts: Int, bpm: Int)] = record?.minutes.map { m in
            m.bpm.enumerated().compactMap { i, b in b == 0 ? nil : (ts: m.start + i * 60 + 30, bpm: Int(b)) }
        } ?? []
        recordedMin = minutes.count
        runs = DayTimeAxis(start: r.from, end: r.to, now: r.to).hrRuns(minutes)
        low = minutes.min { $0.bpm < $1.bpm }.map { .init(ts: $0.ts, bpm: Double($0.bpm)) }
        peak = minutes.max { $0.bpm < $1.bpm }.map { .init(ts: $0.ts, bpm: Double($0.bpm)) }

        let decoder = JSONDecoder()
        let sessions = Dictionary(grouping: record?.sleep ?? []) { $0.sessionId ?? "s\($0.startTs)" }.values
            .compactMap { PhoneNight($0, decoder: decoder) }.sorted { $0.start < $1.start }
        let main = { (n: PhoneNight) in n.kind == "primary" || n.kind == "interruptedPrimary" }
        let night = sessions.filter(main).max { $0.end - $0.start < $1.end - $1.start }
        self.night = night
        otherSleep = sessions.filter { $0.start != night?.start }
        // Unconfirmed sessions are not marked as sleep, as on the Mac.
        let asleep = sessions.filter { main($0) || $0.kind == "nap" }.map { ($0.start, $0.end) }.filter { $0.1 > r.from && $0.0 < r.to }
        let moving = (record?.summary.workouts ?? []).map { ($0.startTs, $0.endTs) }
        sleepSpans = asleep; workoutSpans = moving

        resting = points[.restingHR]?.last { $0.day <= day }.map { ($0.value, $0.day) }
        let end = min(r.to, Int(Date().timeIntervalSince1970))
        // The timeline credits a reading with at most 5 s, so each minute stands for its twelve 5-second steps.
        activation = resting.map { rest in
            HRActivation.timeline(samples: minutes.flatMap { m in (0..<12).map { (ts: m.ts - 30 + $0 * 5, bpm: m.bpm) } },
                                  from: r.from, to: end, restingHR: rest.bpm, maxHR: Double(hrMax), sleep: asleep, workouts: moving)
        }
        monitor = HealthMonitor.summary(noop: points, imported: [:], today: day)
    }
}

/// Prepared days, kept until their data changes. The comparisons are cheap: unchanged arrays share storage.
@MainActor
final class PhoneFactsCache {
    private var days: [PhoneDay] = [], baseline = ScoreIndex(), hrMax = 0
    private var points: [HealthMetric: [HealthPoint]] = [:]
    private var made: [String: PhoneDayFacts] = [:]
    private var trends: PhoneTrendData?
    /// The day `trends` was made on: today is left out of averages until it ends.
    private var trendsDay = ""
    private static let keys: [(HealthMetric, String)] = [(.respiratoryRate, "respRateBpm"), (.spo2, "spo2Pct"), (.restingHR, "restingHr"),
                                                         (.hrv, "avgHrv"), (.skinTemp, "skinTempDevC")]

    private func check(_ board: PhoneScoreboard, _ max: Int) {
        guard max != hrMax || board.days != days || board.baseline != baseline else { return }
        days = board.days; baseline = board.baseline; hrMax = max
        made = [:]; trends = nil
        points = Dictionary(uniqueKeysWithValues: Self.keys.map { m, key in
            (m, baseline.days.compactMap { d in d.values[key].map { HealthPoint(day: d.day, value: $0) } })
        })
    }

    func facts(_ day: String, _ board: PhoneScoreboard, _ profile: ProfileStore) -> PhoneDayFacts {
        check(board, profile.hrMax)
        if let f = made[day] { return f }
        let f = PhoneDayFacts(day: day, record: board.day(day), points: points, hrMax: hrMax)
        made[day] = f
        return f
    }

    func trends(_ board: PhoneScoreboard, _ profile: ProfileStore) -> PhoneTrendData {
        check(board, profile.hrMax)
        let today = PhoneDays.today
        if let trends, trendsDay == today { return trends }
        let t = PhoneTrendData(board.index, today: today)
        trends = t; trendsDay = today
        return t
    }

    func restingHR(_ board: PhoneScoreboard, _ profile: ProfileStore) -> [HealthPoint] {
        check(board, profile.hrMax)
        return points[.restingHR] ?? []
    }
}

/// Tonight's bed and wake times and how steady they have been, from the stored nights (the Mac's rules).
enum PhoneSleepPlan {
    private struct Bed { let day: String, start: Int, end: Int, bed: Int, wake: Int, efficiency: Double? }

    private static func nights(_ index: ScoreIndex) -> [Bed] {
        index.days.compactMap { d in
            guard let s = d.values["sleepStartTs"], let e = d.values["sleepEndTs"], e > s else { return nil }
            let zone = d.values["sleepUtcOffsetMin"].flatMap { TimeZone(secondsFromGMT: Int($0) * 60) }
                ?? ZoneTimeline.shared.displayZone(forSpan: Int(s), Int(e))
            let b = ZoneTimeline.shared.hourMinute(Int(s), in: zone), w = ZoneTimeline.shared.hourMinute(Int(e), in: zone)
            return Bed(day: d.day, start: Int(s), end: Int(e), bed: b.hour * 60 + b.minute, wake: w.hour * 60 + w.minute,
                       efficiency: d.values["efficiency"])
        }
    }

    /// nil until today's target is known and there are enough nights or an alarm.
    static func tonight(_ index: ScoreIndex, target: Double?, age: Int?, alarm: Date?, now: Date) -> SleepSchedule.Recommendation? {
        guard let goal = SleepNeed.supportsAge(age) ? target : 540 else { return nil }
        let ts = Int(now.timeIntervalSince1970)
        let recent = nights(index).filter { $0.end <= ts && ts - $0.end <= SleepSchedule.windowNights * 86_400 }
            .map { SleepSchedule.Night(bedMin: $0.bed, wakeMin: $0.wake, efficiency: $0.efficiency) }
        let wake = alarm.flatMap { d -> Int? in
            let t = Int(d.timeIntervalSince1970)
            guard t > ts, t - ts <= 86_400 else { return nil }
            let c = ZoneTimeline.shared.hourMinute(t)
            return c.hour * 60 + c.minute
        }
        return SleepSchedule.recommend(nights: recent, targetMin: goal, alarmWakeMin: wake)
    }

    /// Whether the coming night is what matters now, by the same moment that orders Today.
    static func tonightLeads(_ index: ScoreIndex, age: Int?, alarm: PhoneAlarmGlance, now: Date) -> Bool {
        var i = TodayOrder.Input(now: now, timeZone: .current)
        let target = target(index, now: now), plan = tonight(index, target: target ?? 480, age: age, alarm: alarm.next, now: now)
        i.usualBedMin = plan?.usualBedMin; i.usualWakeMin = plan?.usualWakeMin
        i.recommendedBedMin = target == nil ? nil : plan?.bedMin
        i.nextAlarm = alarm.next; i.ringing = alarm.ringing; i.alarmHandledAt = alarm.handledAt
        let last = index.days.last { $0.values["sleepEndTs"] != nil }?.values
        i.sleepStart = last?["sleepStartTs"].map(Date.init(timeIntervalSince1970:)); i.sleepEnd = last?["sleepEndTs"].map(Date.init(timeIntervalSince1970:))
        let moment = TodayOrder.arrange(i).moment
        return moment == .evening || moment == .night
    }

    /// How steady bed and wake times are across the last 7 nights: 100 = identical, 0 = 2 h of spread or more.
    static func consistency(_ index: ScoreIndex, through day: String) -> (score: Double, bed: Double, wake: Double)? {
        let recent = nights(index).filter { $0.day <= day }.suffix(7)
        guard recent.count >= 3 else { return nil }
        func sd(_ v: [Double]) -> Double {
            let mean = v.reduce(0, +) / Double(v.count)
            return (v.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(v.count)).squareRoot()
        }
        // Bedtimes wrap past midnight.
        let bed = sd(recent.map { Double(($0.bed + 720) % 1440) }), wake = sd(recent.map { Double($0.wake) })
        return (max(0, 100 - (bed + wake) / 2 / 1.2), bed, wake)
    }
}
