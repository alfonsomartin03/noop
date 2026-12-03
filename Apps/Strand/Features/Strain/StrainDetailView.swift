import SwiftUI
import StrandDesign
import StrandAnalytics
import WhoopStore
import WhoopProtocol

// MARK: - Strain

struct StrainDetailView: View {
    @EnvironmentObject var repo: Repository
    @EnvironmentObject var profile: ProfileStore
    let day: DailyMetric?
    let dayKey: String
    let days: [DailyMetric]
    /// Opens Settings at the heart-rate zone editor.
    var openZoneSettings: (() -> Void)? = nil

    @State private var cached: DayHRStats?
    @State private var workouts: [WorkoutRow] = []
    @State private var selectedWorkout: WorkoutSelection?
    @State private var strapSteps: StepCounterSample.Window?
    @State private var activity: ActivityCoverage?
    @State private var load: DayLoadRecord?

    private static let strengthWords = ["strength", "weight", "lift", "functional", "crossfit", "gym", "resistance", "hiit"]

    /// Built once per load (it sorts a day of samples), not per render.
    private var stats: DayHRStats { cached ?? DayHRStats(hr: [], inputs: .init(profile), restingHR: nil) }
    private var zones: HRZoneSet { stats.zoneSet }
    private var strengthSeconds: Double {
        workouts.filter { w in Self.strengthWords.contains { w.sport.lowercased().contains($0) } }
            .reduce(0) { $0 + ($1.durationS ?? Double(max($1.endTs - $1.startTs, 0))) }
    }

    var body: some View {
        let v = day?.strain
        let tint = v.map { StrandPalette.strainColor($0) } ?? StrandPalette.scoreMissing
        VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            HeroCard {
                ProgressRing(fraction: (v ?? 0) / 21, tint: tint, lineWidth: 16) {
                    VStack(spacing: 0) {
                        Text(v.map { String(format: "%.1f", $0) } ?? "—")
                            .font(.system(size: 46, weight: .bold).monospacedDigit())
                            .foregroundStyle(v == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                        Text("of 21").font(.system(size: 13, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary)
                    }
                }
                .frame(width: 168, height: 168)
                VStack(alignment: .leading, spacing: 8) {
                    Text(v.map(word) ?? "No data").font(.system(size: 28, weight: .bold)).foregroundStyle(StrandPalette.scoreInk(tint))
                    Text(v == nil ? "No strain recorded for this day yet."
                                  : "Cardiovascular load from your awake-time heart rate, on a 0–21 scale. A high score means a high load, not a bad day. Muscular work isn't measured.")
                        .font(.system(size: 14)).foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let coverageNote {
                        Text(coverageNote).font(.system(size: 12)).foregroundStyle(StrandPalette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            zoneCard

            DetailGrid {
                let st = stats
                DetailTile(title: "Active time", value: st.isEmpty ? nil : DayMath.hm(awakeActiveMin ?? st.activeMin),
                           caption: st.isEmpty ? "No heart-rate data for this day" : "Zone 2 or higher, from your strap",
                           tint: StrandPalette.statusPositive)
                DetailTile(title: "Energy burned", value: st.kcal.map { "\(Int($0.rounded()))" }, unit: "kcal",
                           caption: st.isEmpty ? nil : "Estimated from heart rate over \(DayMath.hm(st.coveredS / 60)) recorded",
                           tint: StrandPalette.metricAmber)
                DetailTile(title: "Average heart rate", value: st.average.map(String.init), unit: "bpm",
                           caption: st.low.map { "Low \($0.bpm) at \(DayMath.clock($0.ts))" }, tint: StrandPalette.metricRose)
                DetailTile(title: "Peak heart rate", value: st.peak.map { "\($0.bpm)" }, unit: "bpm",
                           caption: st.peak.map { "At \(DayMath.clock($0.ts)) · \(Int((Double($0.bpm) / max(zones.maxHR, 1) * 100).rounded()))% of max" },
                           tint: StrandPalette.statusCritical)
                DetailTile(title: "Workouts", value: "\(workouts.count)",
                           caption: workouts.isEmpty ? "None detected or logged" : DayMath.hm(workouts.reduce(0) { $0 + ($1.durationS ?? 0) } / 60) + " total",
                           tint: StrandPalette.metricAmber)
                if strengthSeconds > 0 {
                    DetailTile(title: "Strength time", value: DayMath.hm(strengthSeconds / 60),
                               caption: "Weights, gym and functional sessions", tint: StrandPalette.metricRose)
                }
                if let a = activity { Self.activityTile(a) }
                if let s = strapSteps { Self.stepsTile(s) }
            }
            .id("strain-tiles")

            if !workouts.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Workouts").font(.system(size: 17, weight: .semibold)).foregroundStyle(StrandPalette.textPrimary)
                    ForEach(Array(workouts.enumerated()), id: \.offset) { _, w in
                        Button { selectedWorkout = WorkoutSelection(row: w) } label: { workoutRow(w).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
        .task(id: "\(dayKey)-\(repo.dataVersion)") { await load() }
        .sheet(item: $selectedWorkout) { WorkoutDetailView(workout: $0.row) }
    }

    static func duration(_ seconds: Int) -> String { DayMath.hm(Double(seconds) / 60) }

    /// Durations as VoiceOver should say them: "11 hours, 50 minutes", never "11h 50m" (read as meters).
    static func spokenDuration(_ seconds: Int) -> String {
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.allowedUnits = [.hour, .minute]
        return f.string(from: TimeInterval((seconds + 30) / 60 * 60)) ?? ""
    }

    /// #83 Walking & running tile; experimental, partial totals shown as "≥" and spoken as "at least".
    static func activityTile(_ a: ActivityCoverage) -> DetailTile {
        let caption = a.caption(duration: duration) + " · experimental"
        return DetailTile(title: "Walking & running", value: a.value(duration: duration), caption: caption,
                          tint: StrandPalette.statusPositive, details: a.details(duration: duration),
                          spoken: [(a.isLowerBound ? "at least " : "") + spokenDuration(a.activeSeconds),
                                   a.caption(duration: spokenDuration) + ", experimental"]
                            + a.details(duration: spokenDuration).map { $0.replacingOccurrences(of: " · ", with: ", ") })
    }

    /// Strap step-counter tile (counter accepted as accurate by the owner 2026-11-27, #84); an incomplete count is "≥" and spoken as "at least".
    static func stepsTile(_ s: StepCounterSample.Window) -> DetailTile {
        let n = s.steps.formatted()
        return DetailTile(title: "Steps", value: (s.isComplete ? "" : "≥ ") + n,
                          caption: "Recorded strap increases",
                          tint: StrandPalette.statusPositive, details: stepDetails(s),
                          spoken: [(s.isComplete ? "" : "at least ") + n + " steps", "Recorded strap increases"]
                            + stepDetails(s, duration: spokenDuration))
    }

    /// Walking/running time over the day's synced seconds (#83), from the same window as the steps tile.
    static func activity(_ w: StepCounterSample.Window?, day: (from: Int, to: Int), now: Date = Date()) -> ActivityCoverage? {
        w.map { ActivityCoverage.compute(window: $0, dayStart: day.from, dayEnd: day.to, now: Int(now.timeIntervalSince1970)) }
    }

    /// What the step count leaves out (walking/running time is its own tile).
    static func stepDetails(_ s: StepCounterSample.Window, duration: (Int) -> String = duration) -> [String] {
        var out: [String] = []
        if !s.hasStartReference { out.append("Counted from the first synced step of the day.") }
        if s.resets > 0 { out.append("Counter reset detected; steps after it are counted from the strap's new count.") }
        if s.unknownSeconds >= 60 {
            out.append("No synced data for \(duration(s.unknownSeconds)); walking and running time there is not counted.")
        }
        out.append("The strap resets this counter on its own (seen right after alarm wake-ups and once after it was taken off) and its accuracy is unverified, so this may be an incomplete daily count.")
        return out
    }

    /// Minutes in Zone 2 or higher while awake, when NOOP scored the day.
    private var awakeActiveMin: Double? {
        displayZoneSeconds.map { Double($0[2...5].reduce(0, +)) / 60 }
    }

    /// The scored awake seconds split into the display zones (#113). Automatic = the stored calibrated split; custom
    /// re-buckets the stored BPM histogram, and is nil for a day scored before histograms (until it is re-scored).
    private var displayZoneSeconds: [Int]? {
        guard let summary = load?.summary, summary.zoneSeconds.count >= 6 else { return nil }
        guard profile.zoneScheme.isCustom else { return summary.zoneSeconds }
        return summary.zoneSeconds(in: zones)
    }

    /// Says how much of the awake day the score covers, or why there is none. Only for a score NOOP computed: imports win.
    private var coverageNote: String? {
        guard let load, let summary = load.summary else { return nil }
        if load.status == .insufficient, day?.strain == nil { return "Too little awake-time heart-rate data to score this day." }
        guard load.strainIndex == day?.strain else { return nil }
        var parts: [String] = []
        if load.status == .partial {
            parts.append("Based on \(DayMath.hm(Double(summary.observedS) / 60)) of awake time recorded. Time not recorded is unknown, not rest.")
        }
        if load.reasons.contains(where: LoadReason.sleepUncertainty.contains) {
            parts.append("Sleep isn't fully classified for this day, so this may change.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private var zoneCard: some View {
        // The same seconds the score was computed from, as a zone spectrum (shared with Activity Trends). Zone 0 is shown
        // for context and carries no load; awake time with no supported reading is its own hatched slice, never a zone.
        let summary = load?.summary
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Awake-time heart-rate zones").font(.system(size: 17, weight: .semibold)).foregroundStyle(StrandPalette.textPrimary)
                Spacer()
                Text(summary == nil ? "Shown once this day is scored"
                     : profile.zoneScheme.isCustom ? "Custom zones" : "Max HR \(Int(zones.maxHR.rounded())) bpm")
                    .font(.system(size: 12)).foregroundStyle(StrandPalette.textTertiary)
                if let openZoneSettings {
                    Button(action: openZoneSettings) { Label("Zone settings", systemImage: "slider.horizontal.3") }
                        .buttonStyle(.strandSecondary)
                        .help("Open Settings ▸ Heart-rate zones")
                        .accessibilityHint("Opens the heart-rate zone editor in Settings")
                }
            }
            if profile.zoneScheme.isCustom {
                // Custom cutoffs re-colour this split only; the score itself keeps the calibrated max-HR bands (#113).
                Text("Display zones only · strain uses max-HR bands")
                    .font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
            }
            if let summary, let split = displayZoneSeconds {
                ZoneSpectrum((0...5).map { z in
                    ZoneSpectrumSegment(zone: z, seconds: split[z],
                                        range: z == 0 ? "<\(Int(zones.zones[0].lower.rounded())) bpm"
                                                      : "\(Int(zones.zones[z - 1].lower.rounded()))–\(Int(zones.zones[z - 1].upper.rounded())) bpm")
                }, gapSeconds: summary.unknownS, gapLabel: "Not recorded")
            } else if summary != nil {
                Text("Not available in custom zones until this day is re-scored.")
                    .font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
            } else {
                Text("Zone time appears after NOOP scores this day from the strap's heart rate.")
                    .font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
            }
        }
        .padding(NoopMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .strandSurface()
        .id("strain-zones")
    }

    private func workoutTint(_ w: WorkoutRow) -> Color {
        w.strain.map { StrandPalette.strainColor($0) } ?? StrandPalette.scoreMissing
    }

    private func workoutRow(_ w: WorkoutRow) -> some View {
        let secs = w.durationS ?? Double(max(w.endTs - w.startTs, 0))
        return HStack(spacing: 14) {
            Image(systemName: "figure.run").font(.system(size: 14, weight: .semibold))
                .foregroundStyle(workoutTint(w)).frame(width: 30, height: 30)
                .background(workoutTint(w).opacity(0.2), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(w.sport).font(.system(size: 14, weight: .semibold)).foregroundStyle(StrandPalette.textPrimary)
                Text("\(DayMath.clock(w.startTs)) · \(DayMath.hm(secs / 60))" + (w.avgHr.map { " · avg \($0) bpm" } ?? ""))
                    .font(.system(size: 12)).foregroundStyle(StrandPalette.textSecondary)
            }
            Spacer()
            if let s = w.strain {
                Text(String(format: "%.1f", s)).font(.system(size: 18, weight: .bold).monospacedDigit())
                    .foregroundStyle(StrandPalette.scoreInk(StrandPalette.strainColor(s)))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .strandSurface(cornerRadius: 16)
    }

    private func word(_ v: Double) -> String {
        switch v {
        case ..<6:  return "Light load"
        case ..<10: return "Moderate load"
        case ..<14: return "Strenuous"
        default:    return "All out"
        }
    }

    private func load() async {
        guard let r = DayMath.range(dayKey) else { return }
        let samples = await repo.hrSamples(from: r.from, to: r.to, limit: 200_000)
        load = await repo.dayLoad(dayKey)
        cached = await DayHRStats.build(hr: samples, profile: profile, restingHR: day?.restingHr, maxHR: load?.calibration.hrMax)
        workouts = await repo.workoutRows().filter { $0.startTs >= r.from && $0.startTs < r.to }.sorted { $0.startTs < $1.startTs }
        strapSteps = await repo.strapSteps(from: r.from, to: r.to)
        activity = Self.activity(strapSteps, day: r)
    }
}
