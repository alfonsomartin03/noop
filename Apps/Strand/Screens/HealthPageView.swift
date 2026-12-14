import SwiftUI
import Charts
import StrandDesign
import StrandAnalytics
import WhoopStore

// Health (issue #14): the Fitness Scale (#115), the Health Monitor (five nightly vitals against personal ranges) and
// Activation (heart-rate activation timeline). Analytics live in `HealthMonitor.swift`; methods and research are
// in docs/HEALTH_MODELS.md. Values are wellness observations, never diagnoses.

struct HealthPageView: View {
    @EnvironmentObject var profile: ProfileStore

    var body: some View {
        ScreenScaffold(title: "Health", subtitle: "Fitness, vital signs and heart-rate activation, from your own data.", spacing: 28) {
            ConnectionStrip()
            FitnessHero(profile: profile)
            VO2MaxCard()
            HealthMonitorSection()
            ActivationSection()
            Text("NOOP describes your measurements against your own history. Personal ranges aren't clinical normal ranges, and nothing here is a diagnosis. If you feel unwell, talk to a clinician.")
                .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Health Monitor

/// Resting HR, HRV, respiratory rate, SpO₂ and skin-temperature change against causal personal ranges. `asOf` nil = today
/// (Health page); a day = that morning as it would have read then (Recovery page): `HealthMonitor` only reads nights on or
/// before it, and a value older than the stale limit is shown as stale, never as normal.
struct HealthMonitorSection: View {
    @EnvironmentObject var repo: Repository
    var asOf: String? = nil
    var title = "Health Monitor"
    @State private var summary: HealthMonitorSummary?
    @State private var detail: HealthMetricReading?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(StrandFont.title2).foregroundStyle(StrandPalette.textPrimary)
                Spacer()
                if let s = summary {
                    Text(s.headline).font(StrandFont.caption).foregroundStyle(s.deviations.isEmpty ? StrandPalette.textSecondary : StrandPalette.statusWarningInk)
                        .multilineTextAlignment(.trailing)
                }
            }
            if let s = summary {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: NoopMetrics.gap)], spacing: NoopMetrics.gap) {
                    ForEach(s.readings, id: \.metric) { r in
                        Button { detail = r } label: { MonitorTile(reading: r) }
                            .buttonStyle(.plain)
                            .accessibilityHint("Opens history and personal range")
                    }
                }
                Text("Each value is compared with your range from up to \(HealthMonitor.lookbackDays) earlier nights (at least \(HealthMonitor.minBaselineDays) needed) from the same source. A reading over \(HealthMonitor.staleAfterDays) days old is shown as stale, not as normal.")
                    .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary).fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .id("health-monitor")
        .task(id: "\(repo.dataVersion)-\(repo.estimates.count)-\(repo.official.count)-\(asOf ?? Repository.dayString(Date()))") {
            let inputs = await repo.healthInputs()
            let day = asOf ?? Repository.dayString(Date())
            let s = await Task.detached(priority: .userInitiated) {
                HealthMonitor.summary(noop: inputs.noop, imported: inputs.imported, today: day)
            }.value
            guard !Task.isCancelled else { return }
            summary = s
        }
        .sheet(item: Binding(get: { detail.map(MetricDetailItem.init) }, set: { detail = $0?.reading })) {
            HealthMetricDetail(reading: $0.reading)
        }
    }
}

struct MetricDetailItem: Identifiable {
    let reading: HealthMetricReading
    var id: String { reading.metric.rawValue }
}

// MARK: - Fitness Scale hero

/// Fitness Scale (#115 on the #114 contract, `FitnessScale` `fitness-scale-v1`). Shows the state, contributors, coverage and
/// data window. No number until the score passes validation against lab-measured VO₂max (docs/FITNESS_SCALE.md).
private struct FitnessHero: View {
    @EnvironmentObject var repo: Repository
    @ObservedObject var profile: ProfileStore
    @State private var result: FitnessScale.Result?
    @State private var loaded = false

    private var taskKey: String {
        let p = profile.fitnessProfile()
        return "\(repo.dataVersion)-\(repo.estimates.count)-\(p.ageYears.map { Int($0) } ?? -1)-\(p.sex ?? "")-"
            + "\(p.heightCm ?? 0)-\(p.weightKg ?? 0)-\(Repository.dayString(Date()))"
    }

    var body: some View {
        FitnessScaleHeroCard(result: result, loaded: loaded)
            .task(id: taskKey) {
                let days = await repo.fitnessScaleDays()
                let p = profile.fitnessProfile(), today = Repository.dayString(Date())
                result = await Task.detached(priority: .userInitiated) {
                    FitnessScale.evaluate(days: days, profile: p, asOfDay: today)
                }.value
                loaded = true
            }
    }
}

/// The hero's content from a result (no data loading), so render checks can draw every state from synthetic input.
struct FitnessScaleHeroCard: View {
    let result: FitnessScale.Result?
    var loaded = true

    var body: some View {
        ZStack(alignment: .topLeading) {
            HealthAmbient()
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 28) { orb(150); details.frame(minWidth: 520, idealWidth: 560, maxWidth: .infinity, alignment: .leading) }
                VStack(alignment: .leading, spacing: 18) { orb(120); details }
            }
            .padding(24)
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        .shadow(color: StrandPalette.shadow, radius: 14, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilitySummary)
    }

    private func orb(_ size: CGFloat) -> some View {
        AgeOrb()
            .frame(width: size, height: size)
            .overlay {
                Circle().fill(Color(red: 0.01, green: 0.20, blue: 0.16).opacity(0.55)).padding(size * 0.2).blur(radius: 6)
                VStack(spacing: 2) {
                    Text("—").font(StrandFont.number(size * 0.29, weight: .bold)).foregroundStyle(.white)
                    Text(stateWord).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, size * 0.18)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            }
            .accessibilityHidden(true)
    }

    private var stateWord: String {
        guard let r = result else { return loaded ? "unavailable" : "loading" }
        switch r.state {
        case .unsupported: return "unsupported"
        case .collecting: return "collecting data"
        case .incomplete: return "incomplete"
        case .stale: return "out of date"
        case .awaitingValidation: return "not validated"
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Fitness Scale").font(StrandFont.title2).foregroundStyle(.white).fixedSize()
                Text("No score yet").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(.white.opacity(0.18)))
            }
            if let r = result {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 18) { facts(r) }
                    VStack(alignment: .leading, spacing: 10) { facts(r) }
                }
                if case .unsupported(let why) = r.state {
                    Text(why).font(StrandFont.caption).foregroundStyle(.white.opacity(0.9))
                } else {
                    contributors(r, role: .accepted, title: "Inputs")
                    contributors(r, role: .candidate, title: "Being evaluated")
                }
            } else if !loaded {
                ProgressView().controlSize(.small).tint(.white)
            }
            Text("Cardiorespiratory fitness from your profile, activity and recovery. A score appears only after it is checked against lab-measured VO₂max; until then NOOP shows what it would use. Model \(FitnessScale.version), inputs \(FitnessScaleInputs.version).")
                .font(StrandFont.footnote).foregroundStyle(.white.opacity(0.72)).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func facts(_ r: FitnessScale.Result) -> some View {
        fact("Data window", "\(Self.short(r.windowStart)) – \(Self.short(r.windowEnd))", "\(FitnessScaleInputs.windowDays) days before today")
        let accepted = r.contributors.filter { $0.role == .accepted }
        fact("Inputs ready", accepted.isEmpty ? "—" : "\(accepted.filter { $0.value != nil }.count) of \(accepted.count)",
             r.missing.isEmpty ? "all accepted inputs" : "\(r.missing.count) missing")
        fact("Newest night", r.newestNight.map(Self.short) ?? "—", r.state == .stale ? "older than \(FitnessScale.staleAfterDays) days" : "nightly values")
    }

    private func contributors(_ r: FitnessScale.Result, role: FitnessScale.Role, title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            ForEach(r.contributors.filter { $0.role == role }, id: \.feature) { c in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: c.value == nil ? "circle.dashed" : "checkmark.circle.fill")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(c.value == nil ? 0.6 : 0.9))
                    Text(FitnessScale.label(c.feature)).font(StrandFont.caption).foregroundStyle(.white.opacity(0.9))
                    Spacer(minLength: 8)
                    Text(FitnessScale.valueText(c) ?? (c.reason ?? "missing"))
                        .font(c.value == nil ? StrandFont.caption : StrandFont.number(13, weight: .semibold))
                        .foregroundStyle(.white.opacity(c.value == nil ? 0.7 : 1))
                    if let n = c.validDays, let need = c.requiredDays, c.value != nil {
                        Text("\(n) \(c.feature == .vigorousMinPerDay ? "days" : "nights")").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.6))
                            .accessibilityLabel("from \(n) days, \(need) needed")
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: 460, alignment: .leading)
    }

    private var accessibilitySummary: String {
        guard let r = result else { return "Fitness Scale: \(stateWord)." }
        let ready = r.contributors.filter { $0.role == .accepted && $0.value != nil }.count
        return "Fitness Scale, no score yet: \(stateWord). \(ready) of \(r.contributors.filter { $0.role == .accepted }.count) inputs ready."
    }

    static func short(_ day: String) -> String {
        guard let d = TrendWindow.date(day) else { return day }
        let f = DateFormatter(); f.locale = .autoupdatingCurrent; f.timeZone = TimeZone(secondsFromGMT: 0); f.setLocalizedDateFormatFromTemplate("MMMd")
        return f.string(from: d)
    }

    private func fact(_ title: String, _ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.75))
            Text(value).font(StrandFont.number(20, weight: .bold)).foregroundStyle(.white)
            Text(caption).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.7))
        }
        .accessibilityElement(children: .combine)
    }
}

/// Deep emerald wash behind the age hero. Fixed colors: it reads the same in light and dark, and white text keeps contrast.
private struct HealthAmbient: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.02, green: 0.30, blue: 0.22), Color(red: 0.01, green: 0.18, blue: 0.16)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(RadialGradient(colors: [Color(red: 0.16, green: 0.75, blue: 0.52).opacity(0.45), .clear],
                                    center: .init(x: 0.15, y: 0.3), startRadius: 10, endRadius: 320))
    }
}

/// Organic orb: overlapping soft blobs that drift slowly. Still under Reduce Motion or when the window is inactive.
private struct AgeOrb: View {
    @Environment(\.controlActiveState) private var active
    var body: some View {
        let still = StrandMotion.reduceMotion || active == .inactive
        TimelineView(.animation(minimumInterval: 1 / 20, paused: still)) { ctx in
            let t = still ? 0 : ctx.date.timeIntervalSinceReferenceDate / 6
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    let phase = t + Double(i) * 2.1
                    Circle()
                        .fill(RadialGradient(colors: [Color(red: 0.45, green: 0.95, blue: 0.72).opacity(0.85), Color(red: 0.05, green: 0.55, blue: 0.40).opacity(0.2)],
                                             center: .center, startRadius: 4, endRadius: 80))
                        .frame(width: 120 + CGFloat(sin(phase) * 8), height: 120 + CGFloat(cos(phase * 0.8) * 8))
                        .offset(x: CGFloat(cos(phase) * 7), y: CGFloat(sin(phase * 1.3) * 7))
                        .blendMode(.plusLighter)
                }
            }
            .blur(radius: 6)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 1).padding(8))
        }
    }
}

// MARK: - Monitor tile

private struct MonitorTile: View {
    let reading: HealthMetricReading

    private var tint: Color {
        switch reading.status {
        case .within: return StrandPalette.statusPositiveInk
        case .above, .below: return StrandPalette.statusWarningInk
        default: return StrandPalette.textTertiary
        }
    }

    var body: some View {
        let m = reading.metric
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(m.title, systemImage: m.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary)
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(StrandPalette.textTertiary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(reading.latest.map { HealthFormat.value($0.value, m) } ?? "—").font(StrandFont.number(28, weight: .bold))
                    .foregroundStyle(reading.latest == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                Text(m.unit).font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
            }
            Label(statusText, systemImage: reading.status.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
            Text(caption).font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary).lineLimit(2)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .strandSurface(cornerRadius: 20)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(m.title): \(reading.latest.map { "\(HealthFormat.value($0.value, m)) \(m.unit)" } ?? "no reading"). \(statusText). \(caption)")
    }

    private var statusText: String { reading.monitorStatus }
    private var caption: String { reading.monitorCaption }
}

extension HealthMetricReading {
    /// HRV reads against the median first (issue #17): near the median is "Typical for you".
    var monitorStatus: String { metric == .hrv ? position?.label ?? status.label : status.label }

    /// Which night and source the reading is, and the range it is judged against.
    var monitorCaption: String {
        let reading = self
        guard let l = reading.latest else {
            // #43: nightly values can exist while the change still waits for its baseline, so say what it waits for.
            return reading.metric == .skinTemp
                ? "Change appears after \(SkinTemperature.reference.minPrior) nights of NOOP skin temperature"
                : "Nothing stored from either source"
        }
        var s = "Night of \(HighlightsContent.long(l.day)) · \(reading.source)"
        if let b = reading.baseline { s += " · range \(HealthFormat.value(b.low, reading.metric))–\(HealthFormat.value(b.high, reading.metric))" }
        return s
    }
}

enum HealthFormat {
    static func value(_ v: Double, _ m: HealthMetric) -> String {
        let s = String(format: "%.\(m.decimals)f", v)
        return m == .skinTemp && v > 0 ? "+" + s : s
    }
}

// MARK: - Metric detail

struct HealthMetricDetail: View {
    let reading: HealthMetricReading
    @Environment(\.dismiss) private var dismiss

    private var shown: [HealthPoint] { Array(reading.history.suffix(90)) }

    var body: some View {
        let m = reading.metric
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(m.title, systemImage: m.symbol).font(StrandFont.title2).foregroundStyle(StrandPalette.textPrimary)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.strandSecondary).keyboardShortcut(.cancelAction)
            }
            Text(m.explanation).font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary).fixedSize(horizontal: false, vertical: true)
            if shown.count >= 2 {
                chart.frame(height: 220)
            } else {
                Text("Not enough nights stored to draw a history yet.").font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
            }
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                row("Latest", reading.latest.map { "\(HealthFormat.value($0.value, m)) \(m.unit) · night of \(HighlightsContent.long($0.day))" } ?? "None")
                row("Status", m == .hrv ? reading.position?.label ?? reading.status.label : reading.status.label)
                row("Source", "\(reading.source) (value and range from this source only)")
                if let b = reading.baseline {
                    row("Personal range", "\(HealthFormat.value(b.low, m))–\(HealthFormat.value(b.high, m)) \(m.unit), median \(HealthFormat.value(b.median, m))")
                    if m == .hrv {
                        let t = PersonalRangePosition.typicalHalfWidth(b, metric: m)
                        row("Typical for you", "\(HealthFormat.value(b.median - t, m))–\(HealthFormat.value(b.median + t, m)) \(m.unit) (median ± 1 robust spread)")
                    }
                    row("Range built from", "\(b.count) nights, \(HighlightsContent.long(b.firstDay)) – \(HighlightsContent.long(b.lastDay))" + (b.outliers > 0 ? " · \(b.outliers) outlier\(b.outliers == 1 ? "" : "s") left out" : ""))
                }
                row("Coverage", coverage)
            }
            Text("The range is your median ± 2 robust spreads from earlier nights (never including the night shown)." + (m == .hrv ? " Within one spread of the median reads as typical for you; between one and two, higher or lower than usual." : "") + " It describes your usual values, not a clinical normal range.")
                .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(minWidth: 620, minHeight: 560)
        .background(StrandPalette.surfaceBase)
    }

    private var coverage: String {
        guard let first = shown.first, let last = shown.last, let a = HighlightCalendar.date(first.day), let b = HighlightCalendar.date(last.day) else { return "No nights" }
        let span = Int((b.timeIntervalSince(a) / 86_400).rounded()) + 1
        return "\(shown.count) of \(span) nights have a value (\(HighlightsContent.long(first.day)) – \(HighlightsContent.long(last.day)))"
    }

    private var chart: some View {
        let m = reading.metric
        let pts = shown.compactMap { p in HighlightCalendar.date(p.day).map { (date: $0, value: p.value) } }
        return Chart {
            if let b = reading.baseline, let f = pts.first?.date, let l = pts.last?.date {
                RectangleMark(xStart: .value("From", f), xEnd: .value("To", l), yStart: .value("Low", b.low), yEnd: .value("High", b.high))
                    .foregroundStyle(StrandPalette.statusPositive.opacity(0.12))
                if m == .hrv {
                    let t = PersonalRangePosition.typicalHalfWidth(b, metric: m)
                    RectangleMark(xStart: .value("From", f), xEnd: .value("To", l), yStart: .value("Typical low", b.median - t), yEnd: .value("Typical high", b.median + t))
                        .foregroundStyle(StrandPalette.statusPositive.opacity(0.14))
                }
                RuleMark(y: .value("Median", b.median)).foregroundStyle(StrandPalette.statusPositive.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            ForEach(pts, id: \.date) { p in
                LineMark(x: .value("Night", p.date), y: .value(m.title, p.value))
                    .foregroundStyle(StrandPalette.accent).interpolationMethod(.monotone)
                PointMark(x: .value("Night", p.date), y: .value(m.title, p.value))
                    .foregroundStyle(StrandPalette.accent).symbolSize(14)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .accessibilityLabel("\(m.title) history, \(pts.count) nights, with your personal range shaded")
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
            Text(value).font(StrandFont.subhead).foregroundStyle(StrandPalette.textPrimary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Activation (heart-rate activation)

private struct ActivationSection: View {
    @EnvironmentObject var repo: Repository
    @EnvironmentObject var profile: ProfileStore
    @State private var dayOffset = 0
    @State private var bins: [HRActivation.Bin] = []
    @State private var resting: (bpm: Double, source: String)?
    @State private var loaded = false
    /// Bounds of the shown local day (23–25 h across DST), so bins sit at their true time of day.
    @State private var dayStart = 0
    @State private var dayLength = 86_400

    private var day: String { HighlightCalendar.addDays(Repository.dayString(Date()), -dayOffset) ?? Repository.dayString(Date()) }

    private static let colors = ActivationPalette.colors

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Activation").font(StrandFont.title2).foregroundStyle(StrandPalette.textPrimary)
                    Text("Heart-rate activation through the day. Not a stress score.").font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Button { dayOffset += 1 } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous day")
                    Text(dayOffset == 0 ? "Today" : HighlightsContent.long(day)).font(.system(size: 13, weight: .semibold)).frame(minWidth: 96)
                    Button { dayOffset = max(0, dayOffset - 1) } label: { Image(systemName: "chevron.right") }
                        .disabled(dayOffset == 0).accessibilityLabel("Next day")
                }
                .buttonStyle(.borderless)
            }
            VStack(alignment: .leading, spacing: 12) {
                if let resting {
                    timeline
                    legend
                    Text("Awake bins are coloured by heart rate's share of your heart-rate reserve above resting (\(Int(resting.bpm.rounded())) bpm, \(resting.source)) up to your max (\(profile.hrMax) bpm): under \(Int(HRActivation.moderateHRR * 100)) % low activation (near resting), \(Int(HRActivation.moderateHRR * 100))–\(Int(HRActivation.highHRR * 100)) % moderate activation, above that high activation. Movement, heat, caffeine and illness raise heart rate too, so this can't tell stress from activity, and NOOP doesn't infer emotions or mental health from it. A numerical stress score stays off until an HRV-based method can be validated on this data.")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary).fixedSize(horizontal: false, vertical: true)
                } else if loaded {
                    StrandNotice(symbol: "heart.slash", title: "Unavailable",
                                 message: "Heart-rate activation needs a resting heart rate from at least one scored night. It appears once NOOP has scored your sleep.",
                                 tint: StrandPalette.textSecondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(NoopMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .strandSurface()
        }
        .task(id: "\(day)-\(repo.dataVersion)") { await load() }
    }

    private var timeline: some View {
        // Same strip, axis and spans as Overview's heart-rate card, redrawn each minute so upcoming time stays honest.
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            let axis = DayTimeAxis(start: dayStart, end: dayStart + dayLength, now: Int(ctx.date.timeIntervalSince1970))
            VStack(alignment: .leading, spacing: 4) {
                ActivationStrip(axis: axis, spans: axis.activationSpans(bins), height: 30)
                DayAxisLabels(axis: axis)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Heart-rate activation timeline for \(dayOffset == 0 ? "today" : HighlightsContent.long(day))")
        .accessibilityValue(totalsText)
    }

    private var totalsText: String {
        let t = HRActivation.totals(bins)
        return HRActivation.Level.allCases.compactMap { l in t[l].map { "\(l.label) \(DayMath.hm(Double($0) / 60))" } }.joined(separator: ", ")
    }

    private var legend: some View {
        let t = HRActivation.totals(bins)
        let total = max(1, bins.reduce(0) { $0 + $1.end - $1.start })
        let covered = total - (t[.noData] ?? 0)
        return VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach([HRActivation.Level.sleep, .low, .moderate, .high, .exercise, .noData], id: \.self) { l in
                    let kind: DayTimeAxis.SpanKind = l == .noData ? .missing : .observed(l)
                    HStack(spacing: 6) {
                        ActivationSwatch(kind: kind, size: 12)
                        Text(l.label).font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                        Text(DayMath.hm(Double(t[l] ?? 0) / 60)).font(StrandFont.captionNumber).foregroundStyle(StrandPalette.textPrimary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(l.label): \(ActivationStyle.meaning(kind)), \(DayMath.hm(Double(t[l] ?? 0) / 60))")
                }
                if dayOffset == 0 {
                    HStack(spacing: 6) {
                        ActivationSwatch(kind: .upcoming, size: 12)
                        Text("Upcoming").font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Upcoming: \(ActivationStyle.meaning(.upcoming))")
                }
            }
            Text("Coverage: \(Int((Double(covered) / Double(total) * 100).rounded())) % of \(dayOffset == 0 ? "the day so far" : "the day") has readings, sleep or a workout. Gaps are shown as no data, never as calm.")
                .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
        }
    }

    private func load() async {
        loaded = false
        defer { loaded = true }
        guard let l = await ActivationLoad.load(repo: repo, maxHR: profile.hrMax, day: day) else { resting = nil; bins = []; return }
        resting = l.resting
        dayStart = l.dayStart
        dayLength = l.dayLength
        bins = l.bins
    }
}
