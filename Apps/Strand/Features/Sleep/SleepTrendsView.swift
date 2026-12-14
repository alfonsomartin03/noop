import SwiftUI
import Charts
import StrandDesign
import StrandAnalytics
import WhoopStore
import Foundation

// MARK: Sleep

/// Sleep over time: how long, how efficiently, and how the stages split.
struct SleepTrendsView: View {
    @EnvironmentObject var repo: Repository
    var range: Binding<TrendRange>? = nil
    var body: some View { SleepTrendsContent(days: repo.days, loaded: repo.loaded, showsDebt: true, shared: range) }
}

struct SleepTrendsContent: View {
    let days: [DailyMetric]
    let loaded: Bool
    /// The sleep-debt graph reads the repository; renders without one leave it out.
    var showsDebt = false
    @State private var localRange: TrendRange
    /// The router's window on the domain page (kept across links and Back); nil = this view's own, for renders.
    var shared: Binding<TrendRange>? = nil
    private var range: TrendRange { shared?.wrappedValue ?? localRange }
    private var rangeBinding: Binding<TrendRange> { shared ?? $localRange }

    /// `initialRange` lets previews and render checks open on any range (the control still changes it).
    init(days: [DailyMetric], loaded: Bool, showsDebt: Bool = false, initialRange: TrendRange = .month, shared: Binding<TrendRange>? = nil) {
        self.days = days; self.loaded = loaded; self.showsDebt = showsDebt
        _localRange = State(initialValue: initialRange)
        self.shared = shared
    }

    private static func hoursText(_ hours: Double) -> String { DayMath.hm(hours * 60) }

    var body: some View {
        ScreenScaffold(title: "Sleep trends") {
            let anchor = days.last.flatMap { TrendWindow.date($0.day) }
            // Plotted in hours, so the chart's axis reads like the durations around it.
            let duration = TrendWindow.series(days, { $0.totalSleepMin.map { $0 / 60 } }, range: range, anchor: anchor)
            if duration.points.isEmpty {
                ComingSoon(what: loaded ? "No nights stored yet. Sleep trends appear after a few nights of wear, or import your WHOOP export in Settings → Sync & data."
                                        : "Loading your history…")
            } else {
                let efficiency = TrendWindow.series(days, { $0.efficiency }, range: range, anchor: anchor)
                let restorative = TrendWindow.series(days, { d in
                    guard let a = d.deepMin, let b = d.remMin else { return nil }
                    return a + b
                }, range: range, anchor: anchor)
                let stages = StageWindow(days: days, range: range, anchor: anchor)

                TrendRangeBar(range: rangeBinding, sparseNote: duration.widened ? duration.caption : nil)
                let change = { (v: @escaping (DailyMetric) -> Double?, s: TrendSeries, unit: String, tol: Double, f: @escaping (Double) -> String) in
                    TrendWindow.change(days, v, series: s, anchor: anchor, unit: unit, tolerance: tol, format: f)
                }
                if showsDebt { SleepDebtTrend(range: range) }
                TrendSummaryRow {
                    TrendStat(label: "Average asleep", value: duration.mean.map(Self.hoursText), caption: "per night",
                              symbol: "bed.double.fill", accent: StrandPalette.sleepLight,
                              change: change({ $0.totalSleepMin.map { $0 / 60 } }, duration, "", 10.0 / 60, Self.hoursText))
                    TrendStat(label: "Efficiency", value: efficiency.mean.map { String(format: "%.0f", $0) }, unit: "%",
                              caption: efficiency.points.isEmpty ? "Not recorded" : "average",
                              symbol: "checkmark.seal.fill", accent: StrandPalette.statusPositive,
                              change: change({ $0.efficiency }, efficiency, "%", 1, { String(format: "%.0f", $0) }))
                    TrendStat(label: "Deep + REM", value: restorative.mean.map(DayMath.hm),
                              caption: restorative.points.isEmpty ? "Not recorded" : "per night",
                              symbol: "moon.stars.fill", accent: StrandPalette.sleepDeep,
                              change: change({ d in d.deepMin.flatMap { a in d.remMin.map { a + $0 } } }, restorative, "", 10, DayMath.hm))
                    TrendStat(label: "Nights", value: "\(duration.points.count)", caption: duration.effective.subtitle,
                              symbol: "calendar", accent: StrandPalette.sleepREM)
                }
                TrendLineCard(title: "Time asleep", unit: "", series: duration, gradient: TrendWindow.gradient(StrandPalette.sleepLight),
                              valueRange: TrendWindow.valueRange(duration.points, fallback: 4...10), format: Self.hoursText, note: "hours")
                TrendCard(title: "Sleep stages", caption: stages.caption, value: stages.totalText, valueLabel: "staged, average",
                          accent: StrandPalette.sleepDeep) {
                    if stages.buckets.count >= 2 {
                        StageChart(window: stages)
                    } else {
                        TrendEmptyChart(count: stages.buckets.count)
                    }
                } footer: {
                    TrendFooter(StageWindow.Stage.allCases.map { s in
                        (s.title, stages.mean(s).map { "\(DayMath.hm($0)) · \(stages.share(s))%" } ?? "—")
                    }, accent: StrandPalette.sleepDeep)
                }
            }
        }
    }
}

/// Stored stage minutes in a window, one bar per night, or per week once nightly bars get too thin to read.
struct StageWindow {
    enum Stage: String, CaseIterable {
        case deep, rem, light
        var title: String { self == .rem ? "REM" : rawValue.capitalized }
        var color: Color {
            switch self {
            case .deep: return StrandPalette.sleepDeep
            case .rem: return StrandPalette.sleepREM
            case .light: return StrandPalette.sleepLight
            }
        }
    }
    struct Bucket: Identifiable {
        let date: Date
        let minutes: [Stage: Double]
        var id: Date { date }
    }
    static let maxNightlyBars = 45

    let nights: [(date: Date, minutes: [Stage: Double])]
    let buckets: [Bucket]
    let weekly: Bool
    let caption: String

    init(days: [DailyMetric], range: TrendRange, anchor: Date?) {
        let all = days.compactMap { d -> (Date, [Stage: Double])? in
            guard let date = TrendWindow.date(d.day), let a = d.deepMin, let b = d.remMin, let c = d.lightMin else { return nil }
            return (date, [.deep: a, .rem: b, .light: c])
        }
        // Resolved through the same widening as every other series.
        let series = TrendWindow.resolve(all.map { TrendPoint(date: $0.0, value: 1) }, range: range, anchor: anchor)
        let included = Set(series.points.map(\.date))
        let kept = all.filter { included.contains($0.0) }
        nights = kept.map { (date: $0.0, minutes: $0.1) }
        weekly = kept.count > Self.maxNightlyBars
        if weekly {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "UTC")!
            cal.firstWeekday = 2
            let grouped = Dictionary(grouping: kept) { cal.dateInterval(of: .weekOfYear, for: $0.0)?.start ?? $0.0 }
            buckets = grouped.keys.sorted().map { week in
                let nights = grouped[week]!
                var out: [Stage: Double] = [:]
                for s in Stage.allCases { out[s] = nights.map { $0.1[s] ?? 0 }.reduce(0, +) / Double(nights.count) }
                return Bucket(date: week, minutes: out)
            }
        } else {
            buckets = kept.map { Bucket(date: $0.0, minutes: $0.1) }
        }
        caption = series.caption + (weekly ? " · weekly averages" : "")
    }

    func mean(_ s: Stage) -> Double? {
        nights.isEmpty ? nil : nights.map { $0.minutes[s] ?? 0 }.reduce(0, +) / Double(nights.count)
    }
    private var total: Double { Stage.allCases.compactMap(mean).reduce(0, +) }
    var totalText: String? { nights.isEmpty ? nil : DayMath.hm(total) }
    func share(_ s: Stage) -> Int { total > 0 ? Int(((mean(s) ?? 0) / total * 100).rounded()) : 0 }
}

private struct StageChart: View {
    let window: StageWindow

    var body: some View {
        Chart {
            ForEach(window.buckets) { b in
                ForEach(StageWindow.Stage.allCases, id: \.self) { s in
                    BarMark(x: .value("Date", b.date, unit: window.weekly ? .weekOfYear : .day),
                            y: .value("Hours", (b.minutes[s] ?? 0) / 60))
                        .foregroundStyle(by: .value("Stage", s.title))
                        .cornerRadius(window.buckets.count > 20 ? 2 : 5, style: .continuous)
                }
            }
        }
        .chartForegroundStyleScale(domain: StageWindow.Stage.allCases.map(\.title), range: StageWindow.Stage.allCases.map(\.color))
        .chartLegend(position: .top, alignment: .leading, spacing: 10)
        // A few nightly bars: one day label each (automatic ticks put colliding "Nov 10 at 12 PM" labels between them).
        .chartXAxis {
            if !window.weekly && window.buckets.count <= 7 { SoftAxis.x(at: window.buckets.map(\.date)) }
            else { SoftAxis.x(count: 4, dates: window.buckets.map(\.date)) }
        }
        // Bars are binned on UTC calendar days: label the axis in UTC too, or a day reads as the evening before.
        .environment(\.timeZone, TimeZone(identifier: "UTC")!)
        .chartYAxis { SoftAxis.y(count: 4) }
        .chartYAxisLabel("hours")
        .accessibilityLabel("Sleep stages over time")
        .accessibilityValue(StageWindow.Stage.allCases.map { "\($0.title) \(window.share($0)) percent" }.joined(separator: ", "))
    }
}
