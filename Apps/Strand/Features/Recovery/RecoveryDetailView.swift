import SwiftUI
import StrandDesign
import StrandAnalytics
import WhoopStore
import WhoopProtocol

/// "▲ 4 vs 30-day avg" style comparison against your own recent baseline.
private func versus(_ value: Double?, _ base: Double?, unit: String, decimals: Int = 0,
                    higherIsBetter: Bool?) -> (String, Color)? {
    guard let value, let base else { return nil }
    let d = value - base
    let tiny = abs(d) < pow(10, -Double(decimals)) / 2
    let text = tiny ? "In line with your 30-day average"
        : String(format: "%@ %.\(decimals)f %@ vs 30-day avg", d > 0 ? "▲" : "▼", abs(d), unit)
    guard let hib = higherIsBetter, !tiny else { return (text, StrandPalette.textSecondary) }
    return (text, (d > 0) == hib ? StrandPalette.statusPositiveInk : StrandPalette.statusWarningInk)
}

// MARK: - Recovery

struct RecoveryDetailView: View {
    @EnvironmentObject var repo: Repository
    let day: DailyMetric?
    let days: [DailyMetric]
    let official: Bool
    /// Opens the night this score was measured on in Sleep (the same day key: a night belongs to the day it ends).
    var openSleep: (() -> Void)? = nil

    @State private var maxHRV: Repository.NightlyMaxHRVResult?
    /// The night `maxHRV` belongs to: a refresh of the same night keeps the shown value until the new one arrives.
    @State private var maxHRVDay: String?
    /// The Health Monitor as this morning would have read it (only nights up to the shown day, stale past the limit):
    /// each vital tile carries its range line and opens the same history sheet as Health.
    @State private var monitor: HealthMonitorSummary?
    @State private var monitorDetail: HealthMetricReading?

    /// The shown HRV with the source it ACTUALLY came from and that source's history (field-level; issue #17 review: a day
    /// with an imported recovery but no imported HRV shows NOOP's HRV and must be judged against NOOP's baseline).
    private var dayKey: String { day?.day ?? "" }
    private var hrvReading: Repository.FieldReading? { repo.fieldReading(day: dayKey) { $0.avgHrv } }
    /// Skin temperature resolved the same way: imported = absolute wrist °C, NOOP = change from baseline. Never mixed.
    private var tempReading: Repository.FieldReading? { repo.fieldReading(day: dayKey) { $0.skinTempDevC } }
    /// Shared personal-baseline rule (`PersonalRangePosition`, same as the Health Monitor); nil while < 14 prior nights.
    private func hrvPosition(_ d: DailyMetric?) -> (PersonalRangePosition, PersonalBaseline)? {
        guard let d, let r = hrvReading else { return nil }
        return PersonalRangePosition.assess(day: d.day, value: r.value, points: r.history, metric: .hrv)
    }
    /// Up to 14 values from one source only, ending at the shown night (no mixed-source sparklines).
    private func spark(_ r: Repository.FieldReading?) -> [Double]? {
        r.map { Array($0.history.filter { $0.day <= dayKey }.map(\.value).suffix(14)) }
    }

    var body: some View {
        let d = day
        let score = d?.recovery
        let tint = score.map { StrandPalette.recoveryColor($0) } ?? StrandPalette.textTertiary
        let key = d?.day ?? ""
        VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            HeroCard {
                ProgressRing(fraction: (score ?? 0) / 100, tint: tint, lineWidth: 16) {
                    VStack(spacing: 0) {
                        Text(score.map { "\(Int($0.rounded()))" } ?? "—")
                            .font(.system(size: 46, weight: .bold).monospacedDigit())
                            .foregroundStyle(score == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                        if score != nil { Text("%").font(.system(size: 13, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary) }
                    }
                }
                .frame(width: 168, height: 168)
                VStack(alignment: .leading, spacing: 8) {
                    Text(score.map { StrandPalette.recoveryState($0).capitalized } ?? "No data")
                        .font(.system(size: 28, weight: .bold)).foregroundStyle(StrandPalette.scoreInk(tint))
                    Text(summary(d)).font(.system(size: 14)).foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(official ? "WHOOP score" : "NOOP estimate · weighs HRV ~60%, resting HR ~20%, sleep ~15%, breathing ~5%")
                        .font(.system(size: 11)).foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            DetailGrid {
                let hrv = hrvCaption(d)
                vital(.hrv, DetailTile(title: "Heart rate variability", value: d?.avgHrv.map { "\(Int($0.rounded()))" }, unit: "ms",
                         caption: hrv.0, captionColor: hrv.1, tint: StrandPalette.metricPurple, spark: spark(hrvReading),
                         details: monitorLines(.hrv)))
                DetailTile(title: "Nightly maximum HRV (NOOP)", value: maxHRVValue, unit: maxHRVValue == nil ? nil : "ms",
                         caption: maxHRVCaption, tint: StrandPalette.metricPurple, details: maxHRVDetails)
                let rhr = versus(d?.restingHr.map(Double.init), DayMath.baseline(days, before: key) { $0.restingHr.map(Double.init) },
                                 unit: "bpm", higherIsBetter: false)
                vital(.restingHR, DetailTile(title: "Resting heart rate", value: d?.restingHr.map(String.init), unit: "bpm",
                         caption: rhr?.0, captionColor: rhr?.1 ?? StrandPalette.textSecondary, tint: StrandPalette.metricRose,
                         spark: DayMath.series(days, upTo: key) { $0.restingHr.map(Double.init) }, details: monitorLines(.restingHR)))
                let resp = versus(d?.respRateBpm, DayMath.baseline(days, before: key) { $0.respRateBpm }, unit: "br/min",
                                  decimals: 1, higherIsBetter: nil)
                vital(.respiratoryRate, DetailTile(title: "Respiratory rate", value: d?.respRateBpm.map { String(format: "%.1f", $0) }, unit: "br/min",
                         caption: resp?.0, tint: StrandPalette.accent,
                         spark: DayMath.series(days, upTo: key) { $0.respRateBpm }, details: monitorLines(.respiratoryRate)))
                vital(.spo2, DetailTile(title: "Blood oxygen", value: d?.spo2Pct.map { String(format: "%.0f", $0) }, unit: "%",
                         caption: d?.spo2Pct == nil ? "Not reported for this night" : "Average during sleep",
                         tint: StrandPalette.metricCyan, spark: DayMath.series(days, upTo: key) { $0.spo2Pct },
                         details: monitorLines(.spo2)))
                // WHOOP's export is absolute wrist °C; NOOP stores a change from baseline. Never show one as the other.
                // The field's own source picks unit style and label; an unresolvable source shows no value rather than a guess.
                let temp = tempReading
                vital(.skinTemp, DetailTile(title: "Skin temperature",
                         value: temp.map { String(format: $0.source == .imported ? "%.1f" : "%+.1f", $0.value) }, unit: temp == nil ? nil : "°C",
                         caption: temp == nil ? (d?.skinTempDevC == nil ? "Not reported for this night" : "Unavailable: source of this value is unknown")
                             : temp!.source == .imported ? "Wrist temperature (WHOOP import)" : "Change from your baseline (NOOP)",
                         tint: StrandPalette.metricAmber, spark: spark(temp), details: monitorLines(.skinTemp)))
                let sleepTile = DetailTile(title: "Sleep", value: d?.totalSleepMin.map { DayMath.hm($0) },
                         caption: d?.efficiency.map { String(format: "%.0f%% efficiency", $0) } ?? "No sleep recorded",
                         tint: StrandPalette.sleepLight, spark: DayMath.series(days, upTo: key) { $0.totalSleepMin },
                         details: openSleep == nil || d?.totalSleepMin == nil ? [] : ["Night detail ›"])
                if let openSleep, d?.totalSleepMin != nil {
                    Button(action: openSleep) { sleepTile.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .help("Open this night in Sleep")
                        .accessibilityHint("Opens this night in Sleep")
                        .id("recovery-sleep-link")
                } else {
                    sleepTile
                }
            }
        }
        // Re-run when the night, the stored data (late sync, rescoring, corrected sleep) or the shown source changes.
        // SwiftUI cancels the superseded task; a cancelled lookup never overwrites the newer result.
        .task(id: Repository.NightlyMaxHRVRequest(day: key, dataVersion: repo.dataVersion, showingImport: official)) {
            if maxHRVDay != key { maxHRV = nil }
            let result: Repository.NightlyMaxHRVResult = key.isEmpty ? .unavailable("No night selected")
                : await repo.nightlyMaxHRV(day: key, showingImport: official)
            guard !Task.isCancelled else { return }
            maxHRV = result
            maxHRVDay = key
        }
        .task(id: "\(repo.dataVersion)-\(repo.estimates.count)-\(repo.official.count)-\(key)") {
            guard !key.isEmpty else { monitor = nil; return }
            let inputs = await repo.healthInputs()
            let s = await Task.detached(priority: .userInitiated) {
                HealthMonitor.summary(noop: inputs.noop, imported: inputs.imported, today: key)
            }.value
            guard !Task.isCancelled else { return }
            monitor = s
        }
        .sheet(item: Binding(get: { monitorDetail.map(MetricDetailItem.init) }, set: { monitorDetail = $0?.reading })) {
            HealthMetricDetail(reading: $0.reading)
        }
    }

    private func reading(_ m: HealthMetric) -> HealthMetricReading? { monitor?.readings.first { $0.metric == m } }

    /// The Health Monitor's verdict for this vital, as of the shown day. HRV's own caption already places the value in the
    /// personal range, so it only adds a line when the monitor can't (stale, building, nothing stored).
    private func monitorLines(_ m: HealthMetric) -> [String] {
        guard let r = reading(m) else { return [] }
        if m == .hrv { return r.status.isUsable ? [] : [r.monitorStatus] }
        return [r.monitorStatus, r.monitorCaption]
    }

    /// A vital tile that opens its history and personal range (the Health Monitor detail) when there is a reading.
    @ViewBuilder private func vital(_ m: HealthMetric, _ tile: DetailTile) -> some View {
        if let r = reading(m) {
            Button { monitorDetail = r } label: { tile.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help("History and personal range")
                .accessibilityHint("Opens history and personal range")
        } else {
            tile
        }
    }

    /// Median-centred reading: within one robust spread of your median is "typical", not "below your norm".
    private func hrvCaption(_ d: DailyMetric?) -> (String?, Color) {
        guard d?.avgHrv != nil else { return (nil, StrandPalette.textSecondary) }
        // A value whose source can't be resolved gets no interpretation (never judged against the wrong baseline).
        guard let r = hrvReading else { return ("No personal-range reading: source of this value is unknown", StrandPalette.textSecondary) }
        let from = r.source == .imported ? "WHOOP import" : "NOOP"
        guard let (pos, b) = hrvPosition(d) else { return ("\(from) · building your personal range (14 earlier nights needed)", StrandPalette.textSecondary) }
        let text = "\(pos.label) · \(from) median \(Int(b.median.rounded())) ms, range \(Int(b.low.rounded()))–\(Int(b.high.rounded()))"
        let color: Color = switch pos {
        case .typical: StrandPalette.statusPositiveInk
        case .higherThanUsual, .lowerThanUsual: StrandPalette.textSecondary
        case .aboveRange, .belowRange: StrandPalette.statusWarningInk
        }
        return (text, color)
    }

    private var maxHRVValue: String? {
        if case .value(let n) = maxHRV { return "\(Int(n.max.rmssd.rounded()))" }
        return nil
    }
    /// Short, always-visible summary: whose data it is and that recovery does not use it.
    private var maxHRVCaption: String {
        switch maxHRV {
        case nil: return "Calculating…"
        case .value?:
            // Always NOOP's own strap data, whichever source the recovery values beside it come from.
            return official ? "NOOP strap data, not the WHOOP import · not used for recovery"
                : "NOOP strap data · not used for recovery"
        case .unavailable?: return "Unavailable for this night"
        }
    }

    /// Eligible-night context, one fact per line so none is cut off at narrow tile widths.
    private var maxHRVDetails: [String] {
        if case .unavailable(let why)? = maxHRV { return [why] }
        guard case .value(let n)? = maxHRV else { return [] }
        let zone = ZoneTimeline.shared.displayZone(forSpan: n.sleepStart, n.sleepEnd)
        let sleep = "\(DayMath.clock(n.sleepStart, in: zone))–\(DayMath.clock(n.sleepEnd, in: zone))" + (n.fragments > 1 ? " in \(n.fragments) parts" : "")
        return MaxHRVCaption.details(windowStart: DayMath.clock(n.max.windowStart, in: zone), sleep: sleep, validWindows: n.max.validWindows)
    }

    private func summary(_ d: DailyMetric?) -> String {
        guard let d, let r = d.recovery else { return "No recovery score for this day yet. Wear the strap overnight or import your WHOOP export." }
        let lead = r >= 67 ? "Your body is well recovered" : r >= 34 ? "Recovery is moderate" : "Recovery is low"
        var tail = ""
        if let (pos, _) = hrvPosition(d) {
            tail = switch pos {
            case .typical: ", with HRV typical for you."
            case .higherThanUsual: ", with HRV within your range and higher than usual."
            case .lowerThanUsual: ", with HRV within your range but lower than usual."
            case .aboveRange: ", with HRV above your usual range."
            case .belowRange: ", with HRV below your usual range."
            }
        } else { tail = "." }
        return lead + tail
    }
}

/// Detail lines for the nightly maximum HRV tile (pure, so the wording is testable).
enum MaxHRVCaption {
    static func details(windowStart: String, sleep: String, validWindows: Int) -> [String] {
        ["Highest 5-min RMSSD at \(windowStart)",
         "Main sleep \(sleep)",
         "\(validWindows) clean \(validWindows == 1 ? "window" : "windows")"]
    }
}
