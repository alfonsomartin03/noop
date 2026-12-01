import SwiftUI
import Foundation
import StrandDesign
import StrandAnalytics
import WhoopStore

// MARK: - SleepView
//
// One night at a glance: its stages, the sleep target and debt, four tiles, the sessions to correct. History lives in
// Trends. A hypnogram comes only from timestamped stage segments; imported totals get a proportional bar.

struct SleepView: View {
    @EnvironmentObject var repo: Repository

    /// Memoized snapshot of every expensive derivation (latest Night with its intervals
    /// resolved once, the six metric series, the trend points, the typical means). Rebuilt
    /// only when the underlying repo data actually changes — NOT on hover/animation/1Hz HR
    /// ticks that merely re-evaluate `body`. `nil` until first build or when there's no night.
    @State private var model: SleepModel?
    /// The repo signature the cached `model` was built from. Cheap to compute every render;
    /// when it differs from the current inputs we rebuild the model.
    @State private var modelKey: SleepInputKey?

    var body: some View {
        // Resolve the memoized model for THIS render. `dataKey` is O(1)-ish (counts + last-row
        // identity), so comparing it every render is cheap. When it matches the cached key we
        // reuse the cached model untouched — the many body re-evaluations from hover/animation/
        // 1Hz HR ticks pay nothing. When it differs (or on first render) we build once, here,
        // synchronously, so the very first frame already shows content (no empty-state flash).
        let key = dataKey
        let resolved: SleepModel? = (key == modelKey) ? model : buildModel()
        ScreenScaffold(title: "Sleep") {
            Group {
                if let resolved {
                    VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                        hero(resolved)
                        SleepPlanRow()
                        metricGrid(resolved)
                        SleepSessionsCard()
                        NextAlarmLink()
                    }
                } else {
                    VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                        SleepPlanRow()
                        emptyState
                    }
                }
            }
            // Persist the freshly-built model so subsequent renders with the same inputs hit
            // the cache. Writing State during body is not allowed, so commit it after layout;
            // `resolved` already drives THIS frame, so there is no flash and no extra rebuild.
            .onChange(of: key) { newKey in
                modelKey = newKey
                model = buildModel()
            }
            .onAppear {
                if modelKey != key {
                    modelKey = key
                    model = resolved
                }
            }
        }
    }

    // MARK: - 1. HERO — stage breakdown

    @ViewBuilder
    private func hero(_ model: SleepModel) -> some View {
        let night = model.night
        let s = night.stages
        // Intervals are reconstructed ONCE in the model build, not on every body pass
        // (Night.intervals is a computed property and was previously evaluated twice here).
        let intervals = model.intervals
        VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            ChartCard(
                title: "\(night.dateLabel) · \(night.onsetText)–\(night.wakeText)",
                subtitle: "\(durationText(night.timeInBed)) in bed · \(efficiencyText(night)) efficiency",
                trailing: durationText(s.asleep),
                height: NoopMetrics.chartHeight,
                chart: {
                    if intervals.count >= 2 {
                        Hypnogram(intervals: intervals,
                                  height: NoopMetrics.chartHeight,
                                  showsStageAxis: true,
                                  nightStart: night.onsetDate, timeZone: night.zone)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            stageBar(s)
                            Text("Stage totals only").font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                        }
                    }
                },
                footer: {
                    ChartFooter([
                        ("REM",   "\(durationText(s.rem)) · \(pct(s.rem, s.total))%"),
                        ("Deep",  "\(durationText(s.deep)) · \(pct(s.deep, s.total))%"),
                        ("Light", "\(durationText(s.light)) · \(pct(s.light, s.total))%"),
                        ("Awake", "\(durationText(s.awake)) · \(pct(s.awake, s.total))%"),
                    ])
                }
            )
        }
    }

    /// Full-width proportional stacked stage bar: stage totals only, no order implied (used whenever no genuine
    /// timestamped stages exist, e.g. imported nights).
    @ViewBuilder
    private func stageBar(_ s: Stages) -> some View {
        let total = max(1, s.total)
        VStack(alignment: .leading, spacing: 10) {
            Spacer(minLength: 0)
            GeometryReader { geo in
                HStack(spacing: 2) {
                    segment(.deep, s.deep, total, geo.size.width)
                    segment(.light, s.light, total, geo.size.width)
                    segment(.rem, s.rem, total, geo.size.width)
                    segment(.awake, s.awake, total, geo.size.width)
                }
            }
            .frame(height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Sleep stage breakdown: deep \(pct(s.deep, s.total)) percent, light \(pct(s.light, s.total)) percent, REM \(pct(s.rem, s.total)) percent, awake \(pct(s.awake, s.total)) percent")
            HStack(spacing: 16) {
                legend(.deep, "Deep")
                legend(.light, "Light")
                legend(.rem, "REM")
                legend(.awake, "Awake")
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func segment(_ stage: SleepStage, _ minutes: Double, _ total: Double, _ width: CGFloat) -> some View {
        let w = CGFloat(minutes / total) * width
        Rectangle()
            .fill(StrandPalette.sleepStageColor(stage))
            .frame(width: max(0, w))
    }

    @ViewBuilder
    private func legend(_ stage: SleepStage, _ label: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(StrandPalette.sleepStageColor(stage))
                .frame(width: 9, height: 9)
            Text(label).font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
        }
    }

    // MARK: - 2. Metric grid (UNIFORM fixed-height StatTiles, each with sparkline)

    @ViewBuilder
    private func metricGrid(_ model: SleepModel) -> some View {
        // Per-tile latest value + history series (for the sparkline) + typical mean.
        // All six series are computed ONCE in the model build (each is a full pass over
        // repo.days/repo.sleeps) — here we only read the memoized results.
        let eff   = model.efficiency
        let cons  = model.consistency
        let rest  = model.restorative
        let resp  = model.respiratory

        VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            EqualRowLayout(minWidth: 168, fallbackColumns: 2, spacing: NoopMetrics.gap) {

                StatTile(
                    label: "Efficiency",
                    value: pctValue(eff.latest),
                    caption: vsTypical(eff.latest, eff.typical, suffix: "%"),
                    accent: StrandPalette.statusPositive)

                StatTile(
                    label: "Consistency",
                    value: pctValue(cons.latest),
                    caption: vsTypical(cons.latest, cons.typical, suffix: "%"),
                    accent: cons.latest.map { StrandPalette.scoreInk(StrandPalette.recoveryColor($0)) } ?? StrandPalette.textPrimary)

                StatTile(
                    label: "Restorative",
                    value: pctValue(rest.latest),
                    caption: vsTypical(rest.latest, rest.typical, suffix: "%"),
                    accent: StrandPalette.sleepREM)

                StatTile(
                    label: "Respiratory",
                    value: rrValue(resp.latest),
                    caption: vsTypical(resp.latest, resp.typical, suffix: " rpm", decimals: 1),
                    accent: StrandPalette.metricPurple)


            }
        }
    }

    // MARK: - Memoization plumbing

    /// A cheap fingerprint of the repo inputs this screen derives from. Recomputed every
    /// render but only contains counts + the identity of the newest/oldest rows, so equality
    /// is fast. When it changes we know `repo.days`/`repo.sleeps` actually changed and the
    /// memoized `model` must be rebuilt; otherwise hover/animation/1Hz HR re-renders are free.
    private var dataKey: SleepInputKey {
        SleepInputKey(
            loaded: repo.loaded,
            daysCount: repo.days.count,
            sleepsCount: repo.sleeps.count,
            firstDay: repo.days.first?.day,
            lastDay: repo.days.last?.day,
            lastDayUpdated: repo.days.last,
            lastSleep: repo.sleeps.last)
    }

    /// Build every expensive derivation exactly once. Called only when `dataKey` changes,
    /// so each full pass over repo.days / repo.sleeps runs once per data change rather than
    /// once per render. Returns nil when there is no usable latest night (renders empty state).
    // Everything is derived once into SleepModel and cached, so hover/animation re-renders don't redo the maths.
    private func buildModel() -> SleepModel? {
        guard let night = latestNight else { return nil }
        return SleepModel(
            night: night,
            intervals: night.intervals,
            efficiency: efficiencySeries,
            consistency: consistencySeries,
            restorative: restorativeSeries,
            respiratory: respiratorySeries)
    }

    // MARK: - Derived model

    /// The most recent night (imported totals or NOOP's own segments), decoded into stage durations.
    private var latestNight: Night? {
        guard let s = repo.sleeps.last,
              let stages = decodeStages(s.stagesJSON),
              stages.total > 0 else { return nil }
        return Night(session: s, stages: stages)
    }

    // MARK: - Per-tile series (latest, typical mean, sparkline history)

    private typealias Metric = (latest: Double?, typical: Double?, series: [Double])

    /// Build a metric from a per-day transform, keeping only finite positive-ish values.
    private func metric(_ transform: (DailyMetric) -> Double?) -> Metric {
        let series = repo.days.compactMap(transform).filter { $0.isFinite }
        return (series.last, mean(series), series)
    }

    private var efficiencySeries: Metric {
        metric { d in
            guard let e = d.efficiency else { return nil }
            return e <= 1.0 ? e * 100 : e
        }
    }

    /// Consistency per day from the rolling bedtime spread of the trailing window up to
    /// each night; lower spread → higher score. Reuses the same SD→score mapping.
    private var consistencySeries: Metric {
        func bedMinutes(_ s: CachedSleepSession) -> Double {
            // Bedtime on the clock of the zone the night was slept in, so a trip does not read as a 6 h swing.
            let z = ZoneTimeline.shared.zone(forSpan: s.startTs, s.endTs)
            let hm = ZoneTimeline.shared.hourMinute(s.startTs, in: z)
            var m = Double(hm.hour * 60 + hm.minute)
            if m < 12 * 60 { m += 24 * 60 }   // wrap evening onsets into one continuous scale
            return m
        }
        let mins = repo.sleeps.map(bedMinutes)
        guard mins.count >= 3 else { return (nil, nil, []) }
        var scores: [Double] = []
        for i in mins.indices {
            let lo = Swift.max(0, i - 13)
            let window = Array(mins[lo...i])
            guard window.count >= 3 else { continue }
            let m = window.reduce(0, +) / Double(window.count)
            let variance = window.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(window.count)
            let sd = variance.squareRoot()
            scores.append(Swift.max(0, Swift.min(100, 100 * (1 - sd / 120))))
        }
        return (scores.last, mean(scores), scores)
    }

    /// Restorative % = (deep + REM) / asleep — the share of the night that does the work.
    private var restorativeSeries: Metric {
        metric { d in
            guard let deep = d.deepMin, let rem = d.remMin,
                  let asleep = d.totalSleepMin, asleep > 0 else { return nil }
            return (deep + rem) / asleep * 100
        }
    }

    private var respiratorySeries: Metric {
        metric { $0.respRateBpm }
    }

    // MARK: - Empty / sparse states

    @ViewBuilder
    private var emptyState: some View {
        if repo.loaded {
            ComingSoon(what: "No nights here yet. Import your WHOOP export in Settings → Data to see every night, your sleep stages and trends straight away..")
        } else {
            ComingSoon(what: "Loading your sleep history…")
        }
    }

    // MARK: - Formatting helpers

    private func pct(_ minutes: Double, _ total: Double) -> Int {
        total > 0 ? Int((minutes / total * 100).rounded()) : 0
    }

    private func pctValue(_ v: Double?) -> String {
        v.map { "\(Int($0.rounded()))%" } ?? "—"
    }

    private func rrValue(_ v: Double?) -> String {
        v.map { String(format: "%.1f", $0) } ?? "—"
    }

    /// "+12% vs typical" / "−0.4 rpm vs typical" — the latest-vs-mean caption every tile carries.
    private func vsTypical(_ latest: Double?, _ typical: Double?, suffix: String, decimals: Int = 0) -> String {
        guard let latest, let typical, typical != 0 else { return "vs typical —" }
        let diff = latest - typical
        let sign = diff >= 0 ? "+" : "−"
        let mag = abs(diff)
        let num = decimals == 0 ? "\(Int(mag.rounded()))" : String(format: "%.\(decimals)f", mag)
        return "\(sign)\(num)\(suffix) vs typical"
    }



    private func efficiencyText(_ night: Night) -> String {
        let e = efficiencyPct(night)
        return e.map { "\(Int($0.rounded()))%" } ?? "—"
    }

    /// Efficiency in percent. Prefer the stored session value, else asleep / time-in-bed.
    private func efficiencyPct(_ night: Night) -> Double? {
        if let stored = night.session.efficiency ?? repo.today?.efficiency {
            return stored <= 1.0 ? stored * 100 : stored
        }
        let bed = night.timeInBed
        guard bed > 0 else { return nil }
        return Swift.min(100, night.stages.asleep / bed * 100)
    }

    private func durationText(_ minutes: Double) -> String {
        let m = Swift.max(0, Int(minutes.rounded()))
        if m < 60 { return "\(m)m" }
        return "\(m / 60)h \(m % 60)m"
    }

    private func mean(_ vals: [Double]) -> Double? {
        guard !vals.isEmpty else { return nil }
        return vals.reduce(0, +) / Double(vals.count)
    }

    // MARK: - Stage decoding

    /// Decode the imported stagesJSON dict of MINUTES {"light","deep","rem","awake"}.
    // Stored stages are JSON of minutes per stage (from an import) - decoded defensively because older rows may lack keys.
    private func decodeStages(_ json: String?) -> Stages? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let segs = obj as? [[String: Any]] {
            // NOOP's own timeline: total minutes per estimated stage (unknown / unstaged segments are not counted).
            var m: [String: Double] = [:]
            for seg in segs {
                guard let a = (seg["start"] as? NSNumber)?.doubleValue, let b = (seg["end"] as? NSNumber)?.doubleValue,
                      let st = seg["stage"] as? String, b > a else { continue }
                m[st == "wake" ? "awake" : st, default: 0] += (b - a) / 60
            }
            let s = Stages(awake: m["awake"] ?? 0, light: m["light"] ?? 0, deep: m["deep"] ?? 0, rem: m["rem"] ?? 0)
            return s.total > 0 ? s : nil
        }
        guard let dict = obj as? [String: Any] else { return nil }
        func val(_ key: String) -> Double {
            if let n = dict[key] as? NSNumber { return n.doubleValue }
            if let d = dict[key] as? Double { return d }
            if let i = dict[key] as? Int { return Double(i) }
            return 0
        }
        let s = Stages(awake: val("awake"), light: val("light"),
                       deep: val("deep"), rem: val("rem"))
        return s.total > 0 ? s : nil
    }

}

// MARK: - Local value types

/// Cheap, Equatable fingerprint of the repo inputs SleepView derives from. Two snapshots are
/// equal iff the data the screen reads is unchanged, so the heavy `SleepModel` rebuild is
/// skipped on the many `body` re-evaluations that don't touch sleep data.
// Fingerprint of the inputs; the cached model is rebuilt only when it changes.
private struct SleepInputKey: Equatable {
    let loaded: Bool
    let daysCount: Int
    let sleepsCount: Int
    let firstDay: String?
    let lastDay: String?
    /// Newest day row (Equatable) — catches in-place edits to the latest day's values.
    let lastDayUpdated: DailyMetric?
    /// Newest sleep session (Equatable) — catches a re-import of the latest night.
    let lastSleep: CachedSleepSession?
}

/// Memoized result of every expensive SleepView derivation. Built once per data change in
/// `buildModel()` and read by the subviews, so full passes over repo.days / repo.sleeps and
/// the Night.intervals reconstruction no longer run on every render.
private struct SleepModel {
    /// (latest, typical mean, full history) per metric — mirrors SleepView.Metric.
    typealias Metric = (latest: Double?, typical: Double?, series: [Double])

    let night: Night
    /// Genuine (timestamped) stage intervals for the hypnogram, or empty — computed once per data change.
    let intervals: [SleepInterval]

    let efficiency: Metric
    let consistency: Metric
    let restorative: Metric
    let respiratory: Metric

}

private struct Stages {
    var awake: Double
    var light: Double
    var deep: Double
    var rem: Double
    /// All stages (includes awake) — total time-in-bed minutes.
    var total: Double { awake + light + deep + rem }
    /// Asleep time = total minus awake.
    var asleep: Double { light + deep + rem }
}

private struct Night {
    let session: CachedSleepSession
    let stages: Stages

    /// Total time in bed in minutes (from reconstructed stages).
    var timeInBed: Double { stages.total }

    /// The wall-clock start of the night (for the Hypnogram's clock labels).
    var onsetDate: Date { Date(timeIntervalSince1970: TimeInterval(session.startTs)) }

    /// Genuine stage segments only (NOOP's timestamped staging). Imported nights hold stage TOTALS, which have no order:
    /// they are drawn as a proportional bar, never as a reconstructed hypnogram.
    var intervals: [SleepInterval] { SleepTimeline.intervals(session: session) ?? [] }

    /// The zone this night was slept in (in force at its midpoint).
    var zone: TimeZone { ZoneTimeline.shared.zone(forSpan: session.startTs, session.endTs) }
    var onsetText: String { Self.timeFmt(zone).string(from: Date(timeIntervalSince1970: TimeInterval(session.startTs))) }
    var wakeText: String { Self.timeFmt(zone).string(from: Date(timeIntervalSince1970: TimeInterval(session.endTs))) }
    var dateLabel: String { Self.dateFmt(zone).string(from: Date(timeIntervalSince1970: TimeInterval(session.startTs))) }

    private static func timeFmt(_ z: TimeZone) -> DateFormatter {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; f.timeZone = z; return f
    }
    private static func dateFmt(_ z: TimeZone) -> DateFormatter {
        let f = DateFormatter(); f.dateFormat = "EEE d MMM"; f.timeZone = z; return f
    }
}

// MARK: - Preview

#if DEBUG
#Preview("Sleep") {
    SleepView()
        .environmentObject(Repository.previewSleep())
        .environmentObject(ProfileStore())
        .environmentObject(LiveState())
        .frame(width: 980, height: 1180)
        .preferredColorScheme(.dark)
}

@MainActor
private extension Repository {
    /// Sample repository populated with imported-style nights for previews.
    static func previewSleep() -> Repository {
        let repo = Repository(deviceId: "preview")
        let cal = Calendar.current
        let now = Date()

        var days: [DailyMetric] = []
        var sleeps: [CachedSleepSession] = []
        let fmt: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            return f
        }()

        for i in (0..<30).reversed() {
            let date = cal.date(byAdding: .day, value: -i, to: now)!
            let jitter = Double((i * 23) % 11) - 5
            let light = 210.0 + jitter
            let deep = 80.0 + jitter * 0.5
            let rem = 95.0 + jitter * 0.7
            let awake = 25.0 + Double((i * 7) % 9)
            let asleep = light + deep + rem
            let stagesJSON = "{\"light\":\(light),\"deep\":\(deep),\"rem\":\(rem),\"awake\":\(awake)}"

            days.append(DailyMetric(
                day: fmt.string(from: date),
                totalSleepMin: asleep,
                efficiency: 88 + jitter * 0.3,
                deepMin: deep, remMin: rem, lightMin: light,
                disturbances: Int(awake / 6), restingHr: 50 + (i % 4),
                avgHrv: 65 - Double(i % 5), recovery: 60 + jitter,
                strain: 10 + Double(i % 6), exerciseCount: i % 2,
                spo2Pct: 96, skinTempDevC: 33.4, respRateBpm: 14.6 + jitter * 0.1))

            var onset = cal.date(bySettingHour: 22, minute: 50 + Int(jitter), second: 0, of: date) ?? date
            onset = cal.date(byAdding: .day, value: -1, to: onset) ?? onset
            let end = onset.addingTimeInterval((asleep + awake) * 60)
            sleeps.append(CachedSleepSession(
                startTs: Int(onset.timeIntervalSince1970),
                endTs: Int(end.timeIntervalSince1970),
                efficiency: 88 + jitter * 0.3,
                restingHr: 50 + (i % 4),
                avgHrv: 65 - Double(i % 5),
                stagesJSON: stagesJSON))
        }

        repo.days = days
        repo.sleeps = sleeps
        repo.loaded = true
        return repo
    }
}
#endif
