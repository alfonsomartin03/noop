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
    var phoneRange: String? { baseline.map { "range \(metric.text($0.low)) to \(metric.text($0.high))" } }
}

extension HealthMetric {
    func text(_ v: Double) -> String {
        let s = String(format: "%.\(decimals)f", v)
        return self == .skinTemp && v > 0 ? "+" + s : s
    }
}

/// Health: the Health Monitor and the day's heart-rate activation, as on the Mac.
struct PhoneHealthView: View {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore
    @Environment(\.dismiss) private var dismiss
    @State private var detail: HealthMetricReading?

    var body: some View {
        let today = nav.facts.facts(PhoneDays.today, board, profile), shown = nav.facts.facts(nav.active(board.index), board, profile)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Health Monitor").font(.title2.bold()).foregroundStyle(StrandPalette.textPrimary).accessibilityAddTraits(.isHeader)
                        Text(today.monitor.headline).font(.subheadline)
                            .foregroundStyle(today.monitor.deviations.isEmpty ? StrandPalette.textSecondary : StrandPalette.statusWarningInk)
                    }
                    ForEach(today.monitor.readings) { r in
                        Button { detail = r } label: { PhoneMonitorRow(reading: r) }.buttonStyle(PhonePressStyle())
                            .accessibilityHint("Opens history and personal range")
                    }
                    Text("Each value is compared with your range from up to \(HealthMonitor.lookbackDays) earlier nights (at least \(HealthMonitor.minBaselineDays) needed). A reading over \(HealthMonitor.staleAfterDays) days old is shown as stale, not as normal.")
                        .font(.caption).foregroundStyle(StrandPalette.textTertiary)
                    PhoneActivationCard(facts: shown)
                    PhoneVO2Card(resting: nav.facts.restingHR(board, profile))
                    Text("The Fitness Scale is in NOOP on your Mac. NOOP describes your measurements against your own history. Personal ranges aren't clinical normal ranges, and nothing here is a diagnosis. If you feel unwell, talk to a clinician.")
                        .font(.caption).foregroundStyle(StrandPalette.textTertiary)
                }
                .padding(16)
            }
            .background(PhoneBackdrop(tint: StrandPalette.recovery078))
            .navigationTitle("Health").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $detail) { PhoneMetricDetail(reading: $0) }
        }
    }
}

private struct PhoneMonitorRow: View {
    let reading: HealthMetricReading
    var body: some View {
        let m = reading.metric
        VStack(alignment: .leading, spacing: 6) {
            PhoneCardHeader(title: m.title, symbol: m.symbol, tint: StrandPalette.textSecondary, opens: true)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(reading.latest.map { m.text($0.value) } ?? "—").font(.title.bold().monospacedDigit())
                    .foregroundStyle(reading.latest == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                if reading.latest != nil { Text(m.unit).font(.footnote).foregroundStyle(StrandPalette.textTertiary) }
            }
            Label(reading.phoneStatus, systemImage: reading.status.symbol).font(.footnote.weight(.semibold)).foregroundStyle(reading.phoneTint)
            Text(reading.latest.map { l in [l.day == PhoneDays.today ? "Last night" : "Night of \(PhoneFormat.dayTitle(l.day))", reading.phoneRange].compactMap { $0 }.joined(separator: " · ") }
                 ?? (m == .skinTemp ? "Change appears after \(SkinTemperature.reference.minPrior) nights" : "Nothing recorded yet"))
                .font(.caption).foregroundStyle(StrandPalette.textTertiary)
        }
        .phoneCard()
        .accessibilityElement(children: .combine)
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
                    if reading.history.count >= 2 { chart.frame(height: 220).phoneCard() }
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

    private var chart: some View {
        let m = reading.metric
        let pts = reading.history.suffix(90).compactMap { p in HighlightCalendar.date(p.day).map { (date: $0, value: p.value) } }
        return Chart {
            if let b = reading.baseline, let f = pts.first?.date, let l = pts.last?.date {
                RectangleMark(xStart: .value("From", f), xEnd: .value("To", l), yStart: .value("Low", b.low), yEnd: .value("High", b.high))
                    .foregroundStyle(StrandPalette.statusPositive.opacity(0.14))
                RuleMark(y: .value("Median", b.median)).foregroundStyle(StrandPalette.statusPositiveInk.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            ForEach(pts, id: \.date) { p in
                PointMark(x: .value("Night", p.date), y: .value(m.title, p.value)).foregroundStyle(StrandPalette.accent).symbolSize(18)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .environment(\.timeZone, TimeZone(identifier: "UTC")!)   // days are UTC labels
        .accessibilityLabel("\(m.title) history, \(pts.count) nights, with your personal range shaded")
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
                PhoneActivationLegend(showsUpcoming: facts.day == PhoneDays.today, totals: HRActivation.totals(bins))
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
