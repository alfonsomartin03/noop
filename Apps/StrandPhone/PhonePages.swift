import StrandAnalytics
import StrandDesign
import StrandSync
import SwiftUI
import WhoopStore

// The three score pages, with the Mac's sections in the Mac's order: the score, its curves, then the numbers behind it.

/// "In line with your 30-day average" or "▲ 4 bpm vs 30-day avg"; colored only where a direction is good or bad.
struct PhoneDelta {
    let text: String?
    let tint: Color

    init(_ value: Double?, usual: Double?, decimals: Int = 0, unit: String = "", tolerance: Double, higherIsBetter: Bool? = nil) {
        guard let value, let usual else { text = nil; tint = StrandPalette.textSecondary; return }
        let d = value - usual
        guard abs(d) >= tolerance else { text = "In line with your 30-day average"; tint = StrandPalette.textSecondary; return }
        text = "\(d > 0 ? "▲" : "▼") \(String(format: "%.\(decimals)f", abs(d)))\(unit) vs 30-day avg"
        tint = higherIsBetter.map { $0 == (d > 0) ? StrandPalette.statusPositiveInk : StrandPalette.statusWarningInk } ?? StrandPalette.textSecondary
    }
}

struct PhoneRecoveryPage: View {
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var nav: PhoneNav
    @State private var detail: HealthMetricReading?

    var body: some View {
        PhoneDayPage(title: "Recovery", tint: StrandPalette.recovery078) { f in
            let score = f.values["recovery"]
            PhoneHero(value: score.map { "\(PhoneFormat.whole($0))%" }, fraction: (score ?? 0) / 100,
                      word: score.map(PhoneFormat.recoveryWord) ?? "No data", sentence: Self.summary(score, f.reading(.hrv), f.day),
                      tint: score.map { StrandPalette.recoveryColor($0) } ?? StrandPalette.scoreMissing)
            if score != nil {
                Text("NOOP estimate · weighs HRV ~60%, resting HR ~20%, sleep ~15%, breathing ~5%")
                    .font(.caption).foregroundStyle(StrandPalette.textTertiary).padding(.leading, 4)
            }
            tiles(f)
        }
        .sheet(item: $detail) { PhoneMetricDetail(reading: $0) }
    }

    private func tiles(_ f: PhoneDayFacts) -> some View {
        let v = f.values
        return PhoneTiles {
            vital(f, .hrv, "Heart rate variability", "avgHrv", unit: "ms", tint: StrandPalette.metricPurple, tolerance: 2, higherIsBetter: true)
            PhoneTile(label: "Nightly maximum HRV (NOOP)", value: v["maxHrv"].map(PhoneFormat.whole), unit: "ms",
                      note: v["maxHrv"] == nil ? "Not recorded for this night" : "Highest 5-minute reading asleep",
                      details: ["Not used for recovery"], tint: StrandPalette.metricPurple, spark: spark("maxHrv", f.day))
            vital(f, .restingHR, "Resting heart rate", "restingHr", unit: "bpm", tint: StrandPalette.metricRose, tolerance: 1, higherIsBetter: false)
            vital(f, .respiratoryRate, "Respiratory rate", "respRateBpm", unit: "br/min", decimals: 1, tint: StrandPalette.metricCyan, tolerance: 0.3)
            vital(f, .spo2, "Blood oxygen", "spo2Pct", unit: "%", tint: StrandPalette.accent, tolerance: 1, higherIsBetter: true,
                  fixedNote: v["spo2Pct"] == nil ? "Not reported for this night" : "Average during sleep")
            vital(f, .skinTemp, "Skin temperature", "skinTempDevC", unit: "°C", decimals: 1, tint: StrandPalette.metricAmber, tolerance: 0.2,
                  fixedNote: "Change from your baseline (NOOP)")
            Button { nav.tab = .sleep } label: {
                PhoneTile(label: "Sleep", value: v["totalSleepMin"].map(PhoneFormat.hm),
                          note: v["efficiency"].map { "\(PhoneFormat.whole($0))% efficiency" }, tint: StrandPalette.sleepLight, spark: spark("totalSleepMin", f.day))
            }
            .buttonStyle(PhonePressStyle()).accessibilityHint("Opens this night's sleep")
        }
    }

    private func spark(_ key: String, _ day: String) -> [Double] { board.index.days.filter { $0.day <= day }.compactMap { $0.values[key] } }

    /// A vital with its comparison and the Health Monitor's verdict. The verdict only speaks for this night's own value.
    private func vital(_ f: PhoneDayFacts, _ m: HealthMetric, _ label: String, _ key: String, unit: String, decimals: Int = 0, tint: Color,
                       tolerance: Double, higherIsBetter: Bool? = nil, fixedNote: String? = nil) -> some View {
        let value = f.values[key], r = f.reading(m), own = r?.latest?.day == f.day
        let delta = PhoneDelta(value, usual: board.baseline.usual(key, before: f.day), decimals: decimals, unit: " \(unit)", tolerance: tolerance, higherIsBetter: higherIsBetter)
        let verdict = own ? [r?.phoneStatus, r?.baseline.map { "\(m.text($0.low)) to \(m.text($0.high))" }].compactMap { $0 }.joined(separator: " · ") : ""
        return Button { detail = r } label: {
            PhoneTile(label: label, value: value.map { m == .skinTemp ? m.text($0) : String(format: "%.\(decimals)f", $0) }, unit: unit,
                      note: fixedNote ?? delta.text ?? (value == nil ? "Not recorded for this night" : nil),
                      noteTint: fixedNote == nil ? delta.tint : StrandPalette.textSecondary,
                      details: verdict.isEmpty ? [] : [verdict], tint: tint, spark: spark(key, f.day))
        }
        .buttonStyle(PhonePressStyle()).disabled(r?.latest == nil).accessibilityHint("Opens history and personal range")
    }

    static func summary(_ score: Double?, _ hrv: HealthMetricReading?, _ day: String) -> String {
        guard let score else { return "No recovery score for this day yet. Wear the strap overnight." }
        let lead = score >= 67 ? "Your body is well recovered" : score >= 34 ? "Recovery is moderate" : "Recovery is low"
        guard let hrv, hrv.latest?.day == day, let p = hrv.position else { return lead + "." }
        switch p {
        case .typical: return lead + ", with HRV typical for you."
        case .higherThanUsual: return lead + ", with HRV within your range and higher than usual."
        case .lowerThanUsual: return lead + ", with HRV within your range but lower than usual."
        case .aboveRange: return lead + ", with HRV above your usual range."
        case .belowRange: return lead + ", with HRV below your usual range."
        }
    }
}

// MARK: - Sleep

struct PhoneSleepPage: View {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard

    var body: some View {
        PhoneDayPage(title: "Sleep", tint: StrandPalette.sleepDeep, second: ("Tonight", $nav.tonight)) { f in
            let v = f.values, asleep = v["totalSleepMin"], hm = PhoneFormat.hm
            let (goal, isTarget, share) = f.sleepGoal(board.index)
            PhoneHero(value: asleep.map(hm), unit: "asleep", fraction: share ?? 0,
                      word: share.map { "\(PhoneFormat.whole($0 * 100))%" } ?? (asleep == nil ? "No data" : "Asleep"),
                      sentence: asleep == nil ? "No sleep recorded for this night. Wear the strap overnight."
                          : (goal.map { isTarget ? "of your \(hm($0)) target" : "of your usual \(hm($0))" } ?? "Your usual appears after more nights."),
                      tint: StrandPalette.sleepLight)
            if asleep != nil { PhoneNightCard(facts: f) }
            tiles(f)
            PhoneSessionsCard(facts: f)
        } other: {
            PhoneTonightView()
        }
    }

    private func tiles(_ f: PhoneDayFacts) -> some View {
        let v = f.values, steady = PhoneSleepPlan.consistency(board.index, through: f.day)
        let restorative = v["deepMin"].flatMap { d in v["remMin"].map { d + $0 } }
        func usual(_ key: String) -> Double? { board.baseline.usual(key, before: f.day) }
        let eff = PhoneDelta(v["efficiency"], usual: usual("efficiency"), unit: "%", tolerance: 1, higherIsBetter: true)
        let rhr = PhoneDelta(v["restingHr"], usual: usual("restingHr"), unit: " bpm", tolerance: 1, higherIsBetter: false)
        return PhoneTiles {
            PhoneTile(label: "Consistency", value: steady.map { PhoneFormat.whole($0.score) }, unit: "%",
                      note: steady.map { "Bed ±\(PhoneFormat.hm($0.bed)) · wake ±\(PhoneFormat.hm($0.wake))" } ?? "Needs 3 nights", tint: StrandPalette.lavender)
            PhoneTile(label: "Efficiency", value: v["efficiency"].map(PhoneFormat.whole), unit: "%", note: eff.text ?? "Of time in bed asleep",
                      noteTint: eff.tint, tint: StrandPalette.statusPositive)
            PhoneTile(label: "Restorative", value: restorative.map(PhoneFormat.hm),
                      note: restorative.flatMap { r in v["totalSleepMin"].flatMap { $0 > 0 ? "\(PhoneFormat.whole(r / $0 * 100))% deep + REM" : nil } } ?? "Deep + REM",
                      tint: StrandPalette.sleepDeep)
            PhoneTile(label: "Disturbances", value: v["disturbances"].map(PhoneFormat.whole), note: "Wake-ups in the night", tint: StrandPalette.sleepAwake)
            PhoneTile(label: "Resting HR", value: v["restingHr"].map(PhoneFormat.whole), unit: "bpm", note: rhr.text, noteTint: rhr.tint, tint: StrandPalette.metricRose)
        }
    }
}

/// The night: when it started and ended, its stages over time, and the totals.
private struct PhoneNightCard: View {
    let facts: PhoneDayFacts

    var body: some View {
        let v = facts.values, n = facts.night, zone = v["sleepUtcOffsetMin"]
        VStack(alignment: .leading, spacing: 14) {
            PhoneCardHeader(title: PhoneFormat.nightName(facts.day), symbol: "bed.double.fill", tint: StrandPalette.sleepLight)
            HStack(alignment: .top) {
                fact("Fell asleep", n.map { $0.clock($0.fellAsleep) } ?? v["sleepStartTs"].map { PhoneFormat.time($0, utcOffsetMin: zone) })
                fact("Woke up", n.map { $0.clock($0.wokeUp) } ?? v["sleepEndTs"].map { PhoneFormat.time($0, utcOffsetMin: zone) })
                fact("Time in bed", (v["timeInBedMin"] ?? n?.minutes).map(PhoneFormat.hm))
            }
            if let n, !n.stages.isEmpty {
                Hypnogram(intervals: n.stages, height: 170, showsStageAxis: true,
                          nightStart: Date(timeIntervalSince1970: TimeInterval(n.start)), scrubsByMinute: true, showsTimeAxis: true, timeZone: n.zone)
            } else if v["deepMin"] != nil || v["remMin"] != nil {
                Text("Stage totals only: this night has no timed stages on this iPhone.").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
            stages(v)
        }
        .phoneCard()
    }

    private func fact(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(StrandPalette.textSecondary)
            Text(value ?? "—").font(.headline.monospacedDigit()).foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
        }
        .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func stages(_ v: [String: Double]) -> some View {
        let rows: [(SleepStage, Double?)] = [(.awake, v["awakeMin"]), (.rem, v["remMin"]), (.light, v["lightMin"]), (.deep, v["deepMin"])]
        let total = rows.reduce(0) { $0 + ($1.1 ?? 0) }
        return VStack(spacing: 0) {
            ForEach(rows, id: \.0) { stage, minutes in
                PhoneRow(stage.label, minutes.map { "\(PhoneFormat.hm($0))" + (total > 0 ? " · \(PhoneFormat.whole($0 / total * 100))%" : "") },
                         dot: StrandPalette.sleepStageColor(stage))
            }
        }
    }
}

/// Main sleep, naps and sessions NOOP isn't sure of, as on the Mac.
private struct PhoneSessionsCard: View {
    let facts: PhoneDayFacts
    var body: some View {
        let all = ([facts.night].compactMap { $0 } + facts.otherSleep).sorted { $0.start < $1.start }
        if !facts.otherSleep.isEmpty || (facts.night?.awakeGaps ?? 0) > 0 {
            VStack(alignment: .leading, spacing: 4) {
                PhoneCardHeader(title: "Sleep sessions", symbol: "list.bullet", tint: StrandPalette.sleepLight)
                ForEach(all, id: \.start) { s in
                    PhoneRow(name(s), "\(s.clock(s.start)) – \(s.clock(s.end))", dot: s.kind == "uncertain" ? StrandPalette.textTertiary : StrandPalette.sleepLight)
                }
            }
            .phoneCard()
        }
    }

    private func name(_ s: PhoneNight) -> String {
        switch s.kind {
        case "nap": return "Nap · \(PhoneFormat.hm(s.minutes))"
        case "uncertain": return "Unconfirmed"
        default: return s.awakeGaps > 0 || s.kind == "interruptedPrimary" ? "Main sleep · interrupted" : "Main sleep"
        }
    }
}

/// Sleep ▸ Tonight: when to go to bed, the target and what it is made of, and sleep debt.
private struct PhoneTonightView: View {
    @EnvironmentObject private var board: PhoneScoreboard

    var body: some View {
        let v = board.index[PhoneDays.today]?.values ?? [:], hm = PhoneFormat.hm
        PhoneTonightCard()
        VStack(alignment: .leading, spacing: 10) {
            PhoneCardHeader(title: "Tonight's target", symbol: "moon.stars.fill", tint: StrandPalette.lavender)
            // Exertion from a partly recorded day is a lower bound.
            let least = (v["sleepExertionCoverage"] ?? 1) < 0.8, sign = least ? "≥ " : ""
            Text(v["sleepTargetMin"].map { sign + hm($0) } ?? "—").font(.largeTitle.bold().monospacedDigit())
                .foregroundStyle(v["sleepTargetMin"] == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                .accessibilityLabel(v["sleepTargetMin"].map { (least ? "At least " : "") + hm($0) } ?? "Unavailable")
            if v["sleepTargetMin"] == nil {
                Text("Appears once today has been scored.").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            } else {
                parts(v)
                PhoneRow("Baseline", v["sleepBaselineMin"].map(hm), dot: StrandPalette.sleepNeedBase)
                PhoneRow("Exertion", v["sleepExertionMin"].map { "\(sign)+\(hm($0))" }, dot: StrandPalette.sleepNeedExertion)
                PhoneRow("Catch-up", v["sleepCatchUpMin"].map { "+\(hm($0))" }, dot: StrandPalette.sleepNeedCatchUp)
                if let left = v["sleepDebtAfterTargetMin"], (v["sleepDebtMin"] ?? 0) >= 1 {
                    Divider()
                    PhoneRow("Debt after", PhoneFormat.debt(left))
                }
            }
        }
        .phoneCard()
        debt(v)
        Text("Your full sleep debt history is in NOOP on your Mac.").font(.caption).foregroundStyle(StrandPalette.textTertiary)
    }

    private func parts(_ v: [String: Double]) -> some View {
        let p = [("sleepBaselineMin", StrandPalette.sleepNeedBase), ("sleepExertionMin", StrandPalette.sleepNeedExertion),
                 ("sleepCatchUpMin", StrandPalette.sleepNeedCatchUp)].compactMap { k, c in v[k].flatMap { $0 >= 1 ? ($0, c) : nil } }
        let total = max(1, p.reduce(0) { $0 + $1.0 })
        return GeometryReader { g in
            HStack(spacing: 2) {
                ForEach(Array(p.enumerated()), id: \.offset) { _, x in
                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(x.1)
                        .frame(width: max(2, (g.size.width - 2 * CGFloat(max(p.count - 1, 0))) * x.0 / total))
                }
            }
        }
        .frame(height: 10).accessibilityHidden(true)
    }

    private func debt(_ v: [String: Double]) -> some View {
        let days = board.index.days.compactMap { d in d.values["sleepDebtMin"].map { (day: d.day, min: $0) } }
        return VStack(alignment: .leading, spacing: 10) {
            PhoneCardHeader(title: "Sleep debt", symbol: "hourglass", tint: StrandPalette.sleepNeedCatchUp)
            Text(v["sleepDebtMin"].map(PhoneFormat.debt) ?? "—").font(.largeTitle.bold().monospacedDigit())
                .foregroundStyle(v["sleepDebtMin"] == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
            if let n = v["sleepDebtCoveredNights"] { Text("\(Int(n)) of 7 nights tracked").font(.footnote).foregroundStyle(StrandPalette.textSecondary) }
            if days.count >= 2 {
                PhoneTrendLine(points: days.map { ($0.day, $0.min) }, tint: StrandPalette.sleepNeedCatchUp, range: 0...max(60, (days.map(\.min).max() ?? 0) * 1.15),
                               height: 110, format: PhoneFormat.debt)
            }
        }
        .phoneCard()
    }
}

// MARK: - Strain

struct PhoneStrainPage: View {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard

    var body: some View {
        PhoneDayPage(title: "Strain", tint: StrandPalette.metricAmber, second: ("Workouts", $nav.workouts)) { f in
            let score = f.values["strain"]
            PhoneHero(value: score.map(PhoneFormat.one), unit: "of 21", fraction: (score ?? 0) / 21,
                      word: score.map(PhoneFormat.strainWord) ?? "No data",
                      sentence: score == nil ? "No strain for this day yet. It appears once enough heart rate is recorded."
                          : f.day == PhoneDays.today ? "Cardiovascular load so far today." : "Cardiovascular load from your awake-time heart rate.",
                      tint: score.map { StrandPalette.strainColor($0) } ?? StrandPalette.scoreMissing)
            PhoneHeartRateCard(facts: f, usualResting: board.baseline.usual("restingHr", before: f.day), insights: false)
            PhoneZonesCard(facts: f)
            tiles(f)
            PhoneWorkoutList(facts: f)
            Text("Strain is on a 0–21 scale. A high score means a high load, not a bad day. Muscular work isn't measured.")
                .font(.caption).foregroundStyle(StrandPalette.textTertiary).padding(.leading, 4)
        } other: {
            PhoneWorkoutsView()
        }
    }

    private func tiles(_ f: PhoneDayFacts) -> some View {
        let v = f.values, least = v["stepsPartial"] == 1
        return PhoneTiles {
            PhoneTile(label: "Active time", value: v["activeMin"].map(PhoneFormat.hm), note: "Zone 2 or higher", tint: StrandPalette.zone2)
            PhoneTile(label: "Energy burned", value: v["kcal"].map { Int($0.rounded()).formatted() }, unit: "kcal", note: "Estimated", tint: StrandPalette.metricAmber)
            PhoneTile(label: "Average heart rate", value: v["avgHr"].map(PhoneFormat.whole), unit: "bpm", tint: StrandPalette.metricRose)
            PhoneTile(label: "Peak heart rate", value: v["maxHr"].map(PhoneFormat.whole), unit: "bpm", tint: StrandPalette.statusCritical)
            PhoneTile(label: "Workouts", value: f.record?.summary.workouts.map { "\($0.count)" },
                      note: f.workouts.isEmpty ? "None detected" : "\(PhoneFormat.hm(f.workouts.reduce(0) { $0 + $1.durationMin })) total", tint: StrandPalette.accent)
            PhoneTile(label: "Steps", value: v["steps"].map { (least ? "≥ " : "") + Int($0).formatted() },
                      note: v["steps"] == nil ? "Not recorded" : least ? "At least; part of the day is missing" : "Counted by your strap", tint: StrandPalette.statusPositive)
        }
    }
}

/// Awake time per heart-rate zone, with unrecorded time as its own slice.
private struct PhoneZonesCard: View {
    let facts: PhoneDayFacts
    @EnvironmentObject private var profile: ProfileStore

    var body: some View {
        let v = facts.values, awake = (0...5).compactMap { v["awakeZone\($0)Min"] }, active = (1...5).compactMap { v["zone\($0)Min"] }
        VStack(alignment: .leading, spacing: 12) {
            PhoneCardHeader(title: awake.count == 6 ? "Awake-time heart-rate zones" : "Heart-rate zones", symbol: "chart.bar.fill", tint: StrandPalette.zone4)
            if awake.count == 6 {
                ZoneSpectrum(awake.enumerated().map { .init(zone: $0, seconds: Int($1 * 60), range: range($0)) },
                             gapSeconds: Int((v["awakeUnrecordedMin"] ?? 0) * 60))
            } else if active.count == 5 {
                ZoneSpectrum(active.enumerated().map { .init(zone: $0 + 1, seconds: Int($1 * 60), range: range($0 + 1)) })
            } else {
                Text("Zone time appears after this day is scored from the strap's heart rate.").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
        }
        .phoneCard()
    }

    /// Only for days scored here: a day from the Mac may have used other zones.
    private func range(_ z: Int) -> String? {
        guard facts.record?.origin == .phone else { return nil }
        let zones = profile.displayZones().zones
        guard zones.count == 5 else { return nil }
        return z == 0 ? "<\(Int(zones[0].lower.rounded())) bpm" : "\(Int(zones[z - 1].lower.rounded()))–\(Int(zones[z - 1].upper.rounded())) bpm"
    }
}
