import SwiftUI
import Charts
import StrandDesign
import StrandAnalytics
import WhoopStore
import Foundation

// MARK: Vitals

/// Body signals over time. The live heart-rate view stays one switch away.
struct VitalsTrendsView: View {
    @EnvironmentObject var repo: Repository
    var range: Binding<TrendRange>? = nil
    var body: some View {
        VitalsTrendsContent(days: repo.days, loaded: repo.loaded,
                            importedDays: Array(repo.official.values), noopDays: Array(repo.estimates.values), shared: range)
    }
}

struct VitalsTrendsContent: View {
    let days: [DailyMetric]
    let loaded: Bool
    /// Skin temperature is two different quantities: WHOOP's export is absolute wrist °C, NOOP stores a change from
    /// baseline. The merged `days` field mixes them, so each source gets its own card and series.
    var importedDays: [DailyMetric] = []
    var noopDays: [DailyMetric] = []
    @State private var localRange: TrendRange
    /// The router's window on the domain page (kept across links and Back); nil = this view's own, for renders.
    var shared: Binding<TrendRange>? = nil
    private var range: TrendRange { shared?.wrappedValue ?? localRange }
    private var rangeBinding: Binding<TrendRange> { shared ?? $localRange }

    init(days: [DailyMetric], loaded: Bool, importedDays: [DailyMetric] = [], noopDays: [DailyMetric] = [],
         initialRange: TrendRange = .month, shared: Binding<TrendRange>? = nil) {
        self.days = days; self.loaded = loaded; self.importedDays = importedDays; self.noopDays = noopDays
        _localRange = State(initialValue: initialRange)
        self.shared = shared
    }

    private func series(_ value: (DailyMetric) -> Double?) -> TrendSeries {
        TrendWindow.series(days, value, range: range, anchor: days.last.flatMap { TrendWindow.date($0.day) })
    }

    var body: some View {
        ScreenScaffold(title: "Vitals trends") {
            let rhr = series { $0.restingHr.map(Double.init) }, hrv = series { $0.avgHrv }
            let resp = series { $0.respRateBpm }, spo2 = series { $0.spo2Pct }, temp = TrendWindow.series(importedDays.sorted { $0.day < $1.day }, { $0.skinTempDevC }, range: range,
                                                                       anchor: days.last.flatMap { TrendWindow.date($0.day) })
            let tempChange = TrendWindow.series(noopDays.sorted { $0.day < $1.day }, { $0.skinTempDevC }, range: range,
                                                anchor: days.last.flatMap { TrendWindow.date($0.day) })
            let oneDecimal: (Double) -> String = { String(format: "%.1f", $0) }

            if [rhr, hrv, resp, spo2, temp, tempChange].allSatisfy(\.points.isEmpty) {
                ComingSoon(what: loaded ? "No vitals stored yet. They appear after a night of wear, or import your WHOOP export in Settings → Sync & data."
                                        : "Loading your history…")
            } else {
                let lead = [rhr, hrv].first { !$0.points.isEmpty } ?? resp
                TrendRangeBar(range: rangeBinding, sparseNote: lead.widened ? lead.caption : nil)
                let anchor = days.last.flatMap { TrendWindow.date($0.day) }
                let whole: (Double) -> String = { "\(Int($0.rounded()))" }
                let change = { (v: @escaping (DailyMetric) -> Double?, s: TrendSeries, unit: String, tol: Double, f: @escaping (Double) -> String) in
                    TrendWindow.change(days, v, series: s, anchor: anchor, unit: unit, tolerance: tol, format: f)
                }
                TrendSummaryRow {
                    TrendStat(label: "Resting HR", value: rhr.mean.map { "\(Int($0.rounded()))" }, unit: "bpm", caption: rhr.points.isEmpty ? "Not recorded" : "average",
                              symbol: "heart.fill", accent: StrandPalette.metricRose,
                              change: change({ $0.restingHr.map(Double.init) }, rhr, "bpm", 1, whole))
                    TrendStat(label: "HRV", value: hrv.mean.map { "\(Int($0.rounded()))" }, unit: "ms", caption: hrv.points.isEmpty ? "Not recorded" : "average",
                              symbol: "waveform.path.ecg", accent: StrandPalette.metricPurple,
                              change: change({ $0.avgHrv }, hrv, "ms", 2, whole))
                    TrendStat(label: "Respiration", value: resp.mean.map(oneDecimal), unit: "rpm", caption: resp.points.isEmpty ? "Not recorded" : "average",
                              symbol: "lungs.fill", accent: StrandPalette.metricCyan,
                              change: change({ $0.respRateBpm }, resp, "rpm", 0.3, oneDecimal))
                    TrendStat(label: "Blood oxygen", value: spo2.mean.map(oneDecimal), unit: "%", caption: spo2.points.isEmpty ? "Not recorded" : "average",
                              symbol: "drop.fill", accent: StrandPalette.accent,
                              change: change({ $0.spo2Pct }, spo2, "%", 0.5, oneDecimal))
                }
                TrendCardGrid {
                    TrendLineCard(title: "Resting heart rate", unit: "bpm", series: rhr, gradient: TrendWindow.gradient(StrandPalette.metricRose),
                                  valueRange: TrendWindow.valueRange(rhr.points, fallback: 40...80))
                    TrendLineCard(title: "Heart rate variability", unit: "ms", series: hrv, gradient: TrendWindow.gradient(StrandPalette.metricPurple),
                                  valueRange: TrendWindow.valueRange(hrv.points, fallback: 20...120))
                    if !resp.points.isEmpty {
                        TrendLineCard(title: "Respiratory rate", unit: "rpm", series: resp, gradient: TrendWindow.gradient(StrandPalette.metricCyan),
                                      valueRange: TrendWindow.valueRange(resp.points, fallback: 10...20), format: oneDecimal,
                                      note: "NOOP values are experimental")
                    }
                    if !spo2.points.isEmpty {
                        TrendLineCard(title: "Blood oxygen", unit: "%", series: spo2, gradient: TrendWindow.gradient(StrandPalette.metricCyan),
                                      valueRange: TrendWindow.valueRange(spo2.points, fallback: 90...100), format: oneDecimal)
                    }
                    if !temp.points.isEmpty {
                        TrendLineCard(title: "Skin temperature", unit: "°C", series: temp, gradient: TrendWindow.gradient(StrandPalette.metricAmber),
                                      valueRange: TrendWindow.valueRange(temp.points, fallback: 30...36), format: oneDecimal,
                                      note: "WHOOP import, wrist °C")
                    }
                    if !tempChange.points.isEmpty {
                        TrendLineCard(title: "Skin temperature change", unit: "°C", series: tempChange, gradient: TrendWindow.gradient(StrandPalette.metricAmber),
                                      valueRange: TrendWindow.valueRange(tempChange.points, fallback: -1...1), format: { String(format: "%+.1f", $0) },
                                      note: "NOOP, vs your baseline")
                    }
                }
            }
        }
    }
}
