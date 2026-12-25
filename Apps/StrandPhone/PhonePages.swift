import StrandDesign
import StrandSync
import SwiftUI
import WhoopStore

// The three score pages. Each reads top to bottom as: the score and what it means, the few numbers behind it, then the
// rest under "More details".

struct PhoneRecoveryPage: View {
    @EnvironmentObject private var nav: PhoneNav
    var body: some View {
        PhoneDayPage(title: "Recovery", tint: StrandPalette.recovery078) { s, index in
            let v = s.values, score = v["recovery"]
            PhoneHero(value: score.map { "\(PhoneFormat.whole($0))%" }, fraction: (score ?? 0) / 100,
                      word: score.map(PhoneFormat.recoveryWord) ?? "No score",
                      sentence: score == nil ? "Recovery needs a tracked night of sleep."
                                             : "How ready your body is, from last night's heart rate and sleep.",
                      tint: score.map { StrandPalette.recoveryColor($0) } ?? StrandPalette.scoreMissing)
            PhoneTiles {
                PhoneVitalTile(vital: .hrv, day: s, index: index)
                PhoneVitalTile(vital: .restingHr, day: s, index: index)
                PhoneVitalTile(vital: .respiration, day: s, index: index)
                PhoneSkinTempTile(day: s)
                if v["spo2Pct"] != nil { PhoneVitalTile(vital: .oxygen, day: s, index: index) }
            }
            Text("Usual is your average over the 30 days before.").font(.caption).foregroundStyle(StrandPalette.textTertiary)
                .padding(.leading, 4)
            Button { nav.tab = .sleep } label: { PhoneSleepCard(values: v) }.buttonStyle(PhonePressStyle())
                .accessibilityHint("Opens this night's sleep")
        }
    }
}

struct PhoneSleepPage: View {
    private static let stages: [(String, String, Color)] = [
        ("Deep", "deepMin", StrandPalette.sleepDeep), ("Light", "lightMin", StrandPalette.sleepLight),
        ("REM", "remMin", StrandPalette.sleepREM), ("Awake", "awakeMin", StrandPalette.sleepAwake)]

    var body: some View {
        PhoneDayPage(title: "Sleep", tint: StrandPalette.sleepDeep) { s, _ in
            let v = s.values, asleep = v["totalSleepMin"], perf = v["sleepPerformance"], hm = PhoneFormat.hm
            PhoneHero(value: perf.map { "\(PhoneFormat.whole($0))%" }, unit: "of usual", fraction: (perf ?? 0) / 100,
                      word: asleep.map(hm) ?? "No sleep",
                      sentence: asleep == nil ? "No sleep was recorded for this day."
                          : [v["sleepNeedMin"].map { "Your usual is \(hm($0))." }, PhoneFormat.night(v)]
                              .compactMap { $0 }.joined(separator: "\n"),
                      tint: StrandPalette.sleepLight)
            if asleep != nil { stageCard(v) }
            PhoneTiles {
                PhoneTile(label: "Efficiency", value: v["efficiency"].map { "\(PhoneFormat.whole($0))%" }, note: "of time in bed asleep")
                PhoneTile(label: "Restorative", value: restorative(v).map(hm), note: "deep and REM")
            }
            if let target = v["sleepTargetMin"] { targetCard(target, v) }
            PhoneMore {
                PhoneRow("Fell asleep around", v["sleepStartTs"].map { PhoneFormat.time($0, utcOffsetMin: v["sleepUtcOffsetMin"]) })
                PhoneRow("Woke up", v["sleepEndTs"].map { PhoneFormat.time($0, utcOffsetMin: v["sleepUtcOffsetMin"]) })
                PhoneRow("Time in bed", v["timeInBedMin"].map(hm))
                PhoneRow("Disturbances", v["disturbances"].map(PhoneFormat.whole))
                PhoneRow("Breathing rate", v["respRateBpm"].map { "\(PhoneFormat.one($0)) /min" })
            }
        }
    }

    /// Deep + REM; nil when neither was staged.
    private func restorative(_ v: [String: Double]) -> Double? {
        let parts = [v["deepMin"], v["remMin"]].compactMap { $0 }
        return parts.isEmpty ? nil : parts.reduce(0, +)
    }

    private func stageCard(_ v: [String: Double]) -> some View {
        let total = Self.stages.compactMap { v[$0.1] }.reduce(0, +)
        return VStack(alignment: .leading, spacing: 6) {
            PhoneCardHeader(title: "Stages", symbol: "chart.bar.fill", tint: StrandPalette.sleepLight)
            PhoneStageBar(values: v).padding(.vertical, 6)
            ForEach(Self.stages, id: \.1) { name, key, color in
                PhoneRow(name, v[key].map { m in
                    total > 0 ? "\(PhoneFormat.hm(m)) · \(PhoneFormat.whole(m / total * 100))%" : PhoneFormat.hm(m)
                }, dot: color)
            }
        }
        .phoneCard()
    }

    private func targetCard(_ target: Double, _ v: [String: Double]) -> some View {
        let hm = PhoneFormat.hm, partial = v["sleepExertionCoverage"].map { $0 < 0.8 } ?? false
        return VStack(alignment: .leading, spacing: 4) {
            PhoneCardHeader(title: "Next sleep target", symbol: "target", tint: StrandPalette.lavender, trailing: hm(target))
                .padding(.bottom, 4)
            PhoneRow("Baseline", v["sleepBaselineMin"].map(hm))
            PhoneRow("For exertion", v["sleepExertionMin"].map { (partial ? "≥ +" : "+") + hm($0) })
            PhoneRow("Catch-up", v["sleepCatchUpMin"].map { "+" + hm($0) })
            PhoneRow("Sleep debt", v["sleepDebtMin"].map(hm))
            PhoneRow("Debt after", v["sleepDebtAfterTargetMin"].map(hm))
            if let n = v["sleepDebtCoveredNights"] {
                Text("\(Int(n)) of 7 nights tracked").font(.caption).foregroundStyle(StrandPalette.textTertiary)
            }
        }
        .phoneCard()
    }
}

struct PhoneStrainPage: View {
    var body: some View {
        PhoneDayPage(title: "Strain", tint: StrandPalette.sleepAwake) { s, _ in
            let v = s.values, score = v["strain"]
            PhoneHero(value: score.map(PhoneFormat.one), unit: "of 21", fraction: (score ?? 0) / 21,
                      word: score.map(PhoneFormat.strainWord) ?? "No score",
                      sentence: score == nil ? "Not enough heart rate was recorded."
                          : "How hard your heart worked\(s.day == PhoneDays.today ? " so far today" : " this day").",
                      tint: score.map { StrandPalette.strainColor($0) } ?? StrandPalette.scoreMissing)
            PhoneTiles {
                PhoneTile(label: "Active time", value: v["activeMin"].map(PhoneFormat.hm), note: "zone 2 and above")
                PhoneTile(label: "Energy", value: v["kcal"].map { Int($0).formatted() }, unit: "kcal", note: "estimated")
                PhoneTile(label: "Average heart rate", value: v["avgHr"].map(PhoneFormat.whole), unit: "bpm")
                PhoneTile(label: "Max heart rate", value: v["maxHr"].map(PhoneFormat.whole), unit: "bpm")
            }
            activities(s)
            zones(v)
        }
    }

    private func activities(_ s: DailySummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PhoneCardHeader(title: "Activities", symbol: "figure.run", tint: StrandPalette.sleepAwake)
            if let ws = s.workouts, !ws.isEmpty {
                ForEach(Array(ws.enumerated()), id: \.offset) { i, w in
                    if i > 0 { Divider() }
                    PhoneWorkoutRow(workout: w)
                }
            } else {
                Text(s.workouts == nil ? "Activity details appear after your Mac sends them." : "No activities this day.")
                    .font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
            }
        }
        .phoneCard()
    }

    private func zones(_ v: [String: Double]) -> some View {
        let most = max(1, (1...5).compactMap { v["zone\($0)Min"] }.max() ?? 1)
        return VStack(alignment: .leading, spacing: 8) {
            PhoneCardHeader(title: "Heart-rate zones", symbol: "heart.fill", tint: StrandPalette.zone5)
            ForEach((1...5).reversed(), id: \.self) { z in
                let m = v["zone\(z)Min"]
                HStack(spacing: 10) {
                    Text("Zone \(z)").foregroundStyle(StrandPalette.textSecondary).frame(minWidth: 52, alignment: .leading)
                    Capsule().fill(StrandPalette.surfaceInset).frame(height: 8)
                        .overlay(alignment: .leading) {
                            Capsule().fill(StrandPalette.hrZoneColor(z)).scaleEffect(x: (m ?? 0) / most, anchor: .leading)
                        }
                        .clipShape(Capsule())
                    Text(m.map(PhoneFormat.hm) ?? "—").fontWeight(.semibold).monospacedDigit()
                        .foregroundStyle(m == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                        .frame(minWidth: 60, alignment: .trailing)
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            }
        }
        .phoneCard()
    }
}

struct PhoneWorkoutRow: View {
    let workout: WorkoutSummary
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(workout.sport.capitalized).font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
                Text([PhoneFormat.time(Double(workout.startTs), utcOffsetMin: workout.utcOffsetMin.map(Double.init)),
                      PhoneFormat.hm(workout.durationMin), workout.avgHr.map { "avg \($0) bpm" }, workout.maxHr.map { "max \($0)" },
                      workout.kcal.map { "\(Int($0)) kcal" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(StrandPalette.textSecondary)
            }
            Spacer(minLength: 8)
            Text(workout.strain.map(PhoneFormat.one) ?? "—").font(.system(.title3, design: .rounded).bold().monospacedDigit())
                .foregroundStyle(workout.strain.map { StrandPalette.scoreInk(StrandPalette.strainColor($0)) } ?? StrandPalette.textTertiary)
                .accessibilityLabel(workout.strain.map { "strain \(PhoneFormat.one($0))" } ?? "no strain")
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// How the night divides into stages; empty when it wasn't staged.
struct PhoneStageBar: View {
    let values: [String: Double]
    var body: some View {
        let parts: [(Double, Color)] = [("deepMin", StrandPalette.sleepDeep), ("lightMin", StrandPalette.sleepLight),
                                        ("remMin", StrandPalette.sleepREM), ("awakeMin", StrandPalette.sleepAwake)]
            .compactMap { key, color in values[key].flatMap { $0 > 0 ? ($0, color) : nil } }
        let total = max(1, parts.reduce(0) { $0 + $1.0 })
        if !parts.isEmpty {
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                        Rectangle().fill(p.1).frame(width: max(2, (g.size.width - 2 * CGFloat(parts.count - 1)) * p.0 / total))
                    }
                }
            }
            .frame(height: 12).clipShape(Capsule())
            .accessibilityHidden(true)
        }
    }
}

/// A night in one card: hours, times and the stage bar.
struct PhoneSleepCard: View {
    let values: [String: Double]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PhoneCardHeader(title: "Sleep", symbol: "bed.double.fill", tint: StrandPalette.sleepLight,
                            trailing: PhoneFormat.night(values), opens: true)
            Text(SleepBrief.sentence(asleep: values["totalSleepMin"], usual: values["sleepNeedMin"], format: PhoneFormat.hm)
                 ?? "No sleep recorded.")
                .font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
            PhoneStageBar(values: values)
        }
        .phoneCard()
        .accessibilityElement(children: .combine)
    }
}
