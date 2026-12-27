import Charts
import StrandAnalytics
import StrandDesign
import SwiftUI

extension HealthMetricReading: Identifiable {
    public var id: String { metric.rawValue }
    /// HRV reads against the median first: near it is "Typical for you".
    var phoneStatus: String { metric == .hrv ? position?.label ?? status.label : status.label }
    var phoneTint: Color {
        switch status {
        case .within: return StrandPalette.statusPositiveInk
        case .above, .below: return StrandPalette.statusWarningInk
        default: return StrandPalette.textTertiary
        }
    }
    var phoneRange: String? { baseline.map { "Range \(metric.text($0.low)) to \(metric.text($0.high))" } }
}

extension HealthMetric {
    func text(_ v: Double) -> String {
        let s = String(format: "%.\(decimals)f", v)
        return self == .skinTemp && v > 0 ? "+" + s : s
    }
}

/// Health on the shown day, pushed on Today: whether anything is out of its range, the vitals with those first, then the models behind "More".
struct PhoneHealthView: View {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore
    @State private var detail: HealthMetricReading?

    var body: some View {
        let shown = nav.facts.facts(nav.active(board.index), board, profile), all = shown.monitor.readings
        let unusual = shown.monitor.deviations, normal = all.filter { $0.status == .within }, unknown = all.filter { !$0.status.isUsable }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(answer(unusual.count, normal.count)).font(.title2.bold()).foregroundStyle(StrandPalette.textPrimary).accessibilityAddTraits(.isHeader)
                    if all.contains(where: { $0.latest != nil }) {
                        Text(shown.day == PhoneDays.today ? "Last night" : "The night to \(PhoneFormat.dayLong(shown.day))").font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true).padding(.leading, 4)
                group("Outside your range", unusual, shown.day)
                group(normal.count == all.count ? nil : "Within your range", normal, shown.day)
                group("Can't be compared yet", unknown, shown.day)
                Text("Your range comes from up to \(HealthMonitor.lookbackDays) earlier nights and needs at least \(HealthMonitor.minBaselineDays). It isn't a clinical normal range, and nothing here is a diagnosis. If you feel unwell, talk to a clinician.")
                    .font(.caption).foregroundStyle(StrandPalette.textTertiary).padding(.leading, 4)
                PhoneMore(title: "More about your heart", holds: "Activation through the day and a VO₂max estimate") {
                    PhoneActivationCard(facts: shown)
                    PhoneVO2Card(resting: nav.facts.restingHR(board, profile))
                    Text("The Fitness Scale is in NOOP on your Mac.").font(.caption).foregroundStyle(StrandPalette.textTertiary).padding(.leading, 4)
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .background(PhoneBackdrop(tint: StrandPalette.recovery078))
        .navigationTitle("Health").navigationBarTitleDisplayMode(.large)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { PhoneDayStepper(day: shown.day, oldest: board.index.oldest) } }
        .sheet(item: $detail) { PhoneMetricDetail(reading: $0) }
    }

    /// Never an all-clear while a vital is missing: it then speaks only for the ones it has.
    private func answer(_ unusual: Int, _ normal: Int) -> String {
        if unusual > 0 { return unusual == 1 ? "One vital is outside your range" : "\(unusual) vitals are outside your range" }
        if normal == 0 { return "Your personal ranges are still building" }
        return normal == HealthMetric.allCases.count ? "All \(normal) vitals are within your range" : "\(normal) of \(HealthMetric.allCases.count) vitals are within your range"
    }

    @ViewBuilder private func group(_ title: String?, _ readings: [HealthMetricReading], _ day: String) -> some View {
        if !readings.isEmpty {
            PhoneSection(title: title) {
                VStack(spacing: 0) {
                    ForEach(readings) { r in
                        if r.id != readings.first?.id { Divider() }
                        Button { detail = r } label: { PhoneMonitorRow(reading: r, day: day) }.buttonStyle(PhonePressStyle())
                            .accessibilityHint("Opens history and personal range")
                    }
                }
                .phoneCard(padding: 12)
            }
        }
    }
}

private struct PhoneMonitorRow: View {
    let reading: HealthMetricReading
    let day: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let m = reading.metric, stacks = typeSize.phoneStacks
        let layout = stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        HStack(spacing: 12) {
            Image(systemName: reading.status.isUsable ? m.symbol : reading.status.symbol).font(.footnote.weight(.semibold)).foregroundStyle(reading.phoneTint)
                .frame(width: 30, height: 30).background(reading.phoneTint.opacity(0.14), in: Circle()).dynamicTypeSize(...DynamicTypeSize.xxLarge)
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.title).font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
                    Text(note).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                if !stacks { Spacer(minLength: 4) }
                (Text(reading.latest.map { m.text($0.value) } ?? "—").font(.title3.bold().monospacedDigit())
                    .foregroundStyle(reading.latest == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                    + Text(reading.latest == nil ? "" : " \(m == .skinTemp ? "°C" : m == .respiratoryRate ? "br/min" : m.unit)").font(.footnote)
                    .foregroundStyle(StrandPalette.textSecondary)).lineLimit(1).layoutPriority(1)
            }
            if stacks { Spacer(minLength: 0) }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.textTertiary)
        }
        .padding(.vertical, 9).frame(minHeight: 44).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    /// The range, or why there is no comparison; and the night, when the value isn't from the one shown.
    private var note: String {
        let m = reading.metric
        guard let l = reading.latest else {
            return m == .skinTemp ? "The change from your baseline appears after \(SkinTemperature.reference.minPrior) nights" : "Nothing recorded yet"
        }
        let what = reading.status.isUsable ? "\(reading.status.isDeviation || m == .hrv ? reading.phoneStatus + " · " : "")\(reading.phoneRange ?? "")" : reading.phoneStatus
        return l.day == day ? what : "\(what) · night to \(PhoneFormat.dayTitle(l.day))"
    }
}

/// Night by night against the personal range. The newest night is the large dot.
struct PhoneRangeChart: View {
    let reading: HealthMetricReading
    var last = 90

    var body: some View {
        let m = reading.metric
        let pts = reading.history.suffix(last).compactMap { p in HighlightCalendar.date(p.day).map { (date: $0, value: p.value) } }
        Chart {
            if let b = reading.baseline, let f = pts.first?.date, let l = pts.last?.date {
                RectangleMark(xStart: .value("From", f), xEnd: .value("To", l), yStart: .value("Low", b.low), yEnd: .value("High", b.high))
                    .foregroundStyle(StrandPalette.statusPositive.opacity(0.14))
                RuleMark(y: .value("Median", b.median)).foregroundStyle(StrandPalette.statusPositiveInk.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            ForEach(pts, id: \.date) { p in
                PointMark(x: .value("Night", p.date), y: .value(m.title, p.value)).foregroundStyle(StrandPalette.accent)
                    .symbolSize(p.date == pts.last?.date ? 110 : 24)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .environment(\.timeZone, TimeZone(identifier: "UTC")!)   // days are UTC labels
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(m.title), last \(pts.count) nights" + (reading.baseline == nil ? "" : ", with your personal range shaded"))
    }
}

/// A vital's history with the personal range shaded.
struct PhoneMetricDetail: View {
    let reading: HealthMetricReading
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let m = reading.metric
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(m.explanation).font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
                    if reading.history.count >= 2 { PhoneRangeChart(reading: reading).frame(height: 220).phoneCard() }
                    VStack(spacing: 0) {
                        PhoneRow("Latest", reading.latest.map { "\(m.text($0.value)) \(m.unit)" })
                        PhoneRow("Night", reading.latest.map { $0.day == PhoneDays.today ? "Last night" : PhoneFormat.dayTitle($0.day) })
                        PhoneRow("Status", reading.phoneStatus)
                        if let b = reading.baseline {
                            PhoneRow("Personal range", "\(m.text(b.low))–\(m.text(b.high))")
                            PhoneRow("Median", m.text(b.median))
                            if m == .hrv {
                                let t = PersonalRangePosition.typicalHalfWidth(b, metric: m)
                                PhoneRow("Typical for you", "\(m.text(b.median - t))–\(m.text(b.median + t))")
                            }
                            PhoneRow("Range built from", "\(b.count) nights" + (b.outliers > 0 ? ", \(b.outliers) left out" : ""))
                        }
                    }
                    .phoneCard()
                    Text("The range is your median ± 2 robust spreads from earlier nights (never including the night shown). It describes your usual values, not a clinical normal range. This iPhone keeps recent nights; your full history is on your Mac.")
                        .font(.caption).foregroundStyle(StrandPalette.textTertiary)
                }
                .padding(16)
            }
            .background(StrandPalette.surfaceBase)
            .navigationTitle(m.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// Heart-rate activation of the day on screen, with time in each state.
private struct PhoneActivationCard: View {
    let facts: PhoneDayFacts
    @EnvironmentObject private var profile: ProfileStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PhoneCardHeader(title: "Activation", symbol: "waveform.path.ecg", tint: StrandPalette.metricRose, trailing: PhoneFormat.dayTitle(facts.day))
            Text("Heart-rate activation through the day. Not a stress score.").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            if let bins = facts.activation, let rest = facts.resting {
                TimelineView(.everyMinute) { t in
                    let axis = facts.axis(now: t.date)
                    VStack(spacing: 4) {
                        PhoneActivationStrip(axis: axis, spans: axis.activationSpans(bins), height: 30)
                        PhoneAxisLabels(axis: axis)
                    }
                }
                .accessibilityHidden(true)
                PhoneActivationLegend(kinds: PhoneActivation.kinds(today: facts.day == PhoneDays.today), totals: HRActivation.totals(bins))
                Text("Awake time is coloured by how far your heart rate is above resting (\(PhoneFormat.whole(rest.bpm)) bpm) towards your max (\(profile.hrMax) bpm). Movement, heat, caffeine and illness raise heart rate too, so this can't tell stress from activity.")
                    .font(.caption).foregroundStyle(StrandPalette.textTertiary)
            } else {
                Text("Appears after one scored night, once your resting heart rate is known.").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
        }
        .phoneCard()
    }
}

private struct PhoneVO2Card: View {
    let resting: [HealthPoint]
    @EnvironmentObject private var profile: ProfileStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PhoneCardHeader(title: "VO₂max estimate", symbol: "lungs.fill", tint: StrandPalette.accent, trailing: "Experimental")
            switch VO2MaxEstimate.estimate(restingHR: resting, age: profile.sleepNeedAge, enteredMaxHR: profile.hrMaxOverride > 0 ? profile.hrMaxOverride : nil,
                                           today: PhoneDays.today) {
            case .estimate(let e):
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(PhoneFormat.whole(e.vo2)).font(.title.bold().monospacedDigit()).foregroundStyle(StrandPalette.textPrimary)
                    Text("mL/kg/min").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
                Text("From your max (\(PhoneFormat.whole(e.maxHR)) bpm) and resting heart rate (\(PhoneFormat.whole(e.restingHR)) bpm, \(e.nights) nights). Not a lab test: the error can be large.")
                    .font(.caption).foregroundStyle(StrandPalette.textTertiary)
            case .unavailable(let reason, _):
                Text(reason).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
        }
        .phoneCard()
        .accessibilityElement(children: .combine)
    }
}
