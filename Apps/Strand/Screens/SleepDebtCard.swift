import SwiftUI
import Charts
import StrandDesign
import StrandAnalytics

// Sleep debt in two sizes: a tappable card (Sleep, Alarms) and the backlog graph (Trends ▸ Sleep). Both show the values
// `SleepNeed.debtHistory` gives for each day.

/// Change in debt, as an arrow and a duration. Up (more debt) is the state to notice.
struct SleepDebtChange: View {
    let minutes: Double
    let reference: String

    private var same: Bool { abs(minutes) < 1 }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: same ? "equal" : minutes > 0 ? "arrow.up" : "arrow.down").imageScale(.small)
                .foregroundStyle(same ? StrandPalette.textTertiary : minutes > 0 ? StrandPalette.statusWarningInk : StrandPalette.statusPositiveInk)
            if !same { Text(DayMath.hm(abs(minutes))).foregroundStyle(StrandPalette.textPrimary) }
            Text(reference).foregroundStyle(StrandPalette.textSecondary)
        }
        .font(StrandFont.captionNumber)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(same ? "Unchanged \(reference)" : "\(DayMath.hm(abs(minutes))) \(minutes > 0 ? "more" : "less") \(reference)")
    }
}

/// Debt, change and a small trend. Opens the graph in Trends.
struct SleepDebtCard: View {
    @EnvironmentObject var repo: Repository
    @EnvironmentObject var profile: ProfileStore
    @Environment(\.navigate) private var navigate
    var day: String? = nil

    static let trendDays = 14

    var body: some View {
        if let day {
            card(day)
        } else {
            TimelineView(.periodic(from: .now, by: 60)) { context in card(Repository.dayString(context.date)) }
        }
    }

    private func card(_ day: String) -> some View {
        let points = SleepNeed.debtHistory(endingOn: day, days: Self.trendDays, asleepByDay: repo.sleepNeedNights,
                                           age: profile.sleepNeedAge, historicalExertion: repo.sleepExertion.historicalMinutes)
        let debt = points.last?.debtMin
        // The latest unbroken run: a day without an estimate is never drawn as a value.
        let trend = Array(points.reversed().prefix { $0.debtMin != nil }.reversed().compactMap(\.debtMin))
        return Button {
            Self.showTrends()
            navigate(.trends)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Sleep debt").font(StrandFont.headline).foregroundStyle(StrandPalette.textPrimary)
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(StrandPalette.textTertiary)
                }
                Text(debt.map(SleepDebtGraph.debtText) ?? "—")
                    .font(StrandFont.number(34, weight: .bold))
                    .foregroundStyle(debt == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                if let c = SleepDebtGraph.change(points, days: 7) {
                    SleepDebtChange(minutes: c, reference: "vs last week")
                } else if debt == nil, let p = points.last {
                    Text("\(p.coveredNights) of \(SleepNeed.minimumCoveredNights) nights").font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                }
                Spacer(minLength: 0)
                if trend.count > 1 {
                    SleepDebtSpark(values: trend).frame(height: 44).accessibilityHidden(true)
                }
            }
            .padding(NoopMetrics.cardPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .strandSurface(cornerRadius: NoopMetrics.cardRadius)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens Trends")
    }

    /// Makes Trends open on Sleep ▸ Trends, where the graph is.
    static func showTrends(_ defaults: UserDefaults = .standard) {
        defaults.set(TrendsHub.Seg.sleep.rawValue, forKey: "noop.trends.segment")
        defaults.set(false, forKey: "noop.trends.sleep.detail")
    }
}

private struct SleepDebtSpark: View {
    let values: [Double]
    var body: some View {
        Chart(Array(values.enumerated()), id: \.offset) { i, v in
            AreaMark(x: .value("Day", i), y: .value("Debt", v))
                .interpolationMethod(.monotone)
                .foregroundStyle(StrandPalette.sleepNeedCatchUp.opacity(0.16))
            LineMark(x: .value("Day", i), y: .value("Debt", v))
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .foregroundStyle(StrandPalette.sleepNeedCatchUp)
        }
        .chartXAxis(.hidden).chartYAxis(.hidden)
        .chartXScale(domain: 0...max(1, values.count - 1))
        .chartYScale(domain: 0...max(60, (values.max() ?? 0) * 1.08))
    }
}

/// Trends ▸ Sleep: the debt backlog over the page's range.
struct SleepDebtTrend: View {
    @EnvironmentObject var repo: Repository
    @EnvironmentObject var profile: ProfileStore
    let range: TrendRange

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let day = Repository.dayString(context.date)
            let first = repo.sleepNeedNights.keys.min().flatMap(TrendWindow.date) ?? .distantFuture
            let stored = TrendWindow.date(day).map { Int($0.timeIntervalSince(first) / 86_400) + 1 } ?? 0
            // Never shorter than a fortnight, never past the first tracked night.
            let count = max(14, min(stored, range.days ?? stored))
            SleepDebtGraph(points: SleepNeed.debtHistory(endingOn: day, days: count, asleepByDay: repo.sleepNeedNights,
                                                         age: profile.sleepNeedAge,
                                                         historicalExertion: repo.sleepExertion.historicalMinutes))
        }
    }
}

/// Pure view over `SleepNeed.debtHistory`, oldest first. Hovering shows that day in place of today.
struct SleepDebtGraph: View {
    let points: [SleepNeed.DebtPoint]
    @State private var hovered: String?

    private struct Item: Identifiable {
        let point: SleepNeed.DebtPoint
        let date: Date
        /// Consecutive days with a debt share a run, so the line breaks over days without one.
        let run: Int
        var id: String { point.day }
    }

    private var items: [Item] {
        var run = 0
        return points.compactMap { p in
            guard let date = TrendWindow.date(p.day) else { return nil }
            if p.debtMin == nil { run += 1 }
            return Item(point: p, date: date, run: run)
        }
    }

    private static let color = StrandPalette.sleepNeedCatchUp

    var body: some View {
        let items = items
        let picked = items.first { $0.id == hovered }
        let shown = picked?.point ?? points.last
        NoopCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Sleep debt").font(StrandFont.headline).foregroundStyle(StrandPalette.textPrimary)
                    Spacer()
                    Text(picked.map { Self.dayFormat.string(from: $0.date) } ?? "Today")
                        .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(shown?.debtMin.map(Self.debtText) ?? "—")
                        .font(StrandFont.number(34, weight: .bold))
                        .foregroundStyle(shown?.debtMin == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                    if let picked {
                        Text(Self.night(picked.point)).font(StrandFont.captionNumber).foregroundStyle(StrandPalette.textSecondary)
                    } else if let c = Self.change(points, days: 7) {
                        SleepDebtChange(minutes: c, reference: "vs last week")
                    }
                }
                if items.contains(where: { $0.point.debtMin != nil }) { chart(items) }
            }
        }
    }

    static func debtText(_ minutes: Double) -> String { minutes.rounded() < 1 ? "None" : DayMath.hm(minutes) }

    /// Debt on the last day minus `days` earlier; nil unless both are known.
    static func change(_ points: [SleepNeed.DebtPoint], days: Int) -> Double? {
        guard points.count > days, let now = points.last?.debtMin, let then = points[points.count - 1 - days].debtMin else { return nil }
        return now - then
    }

    /// "6h 10m / 7h 30m": that night against its need.
    static func night(_ p: SleepNeed.DebtPoint) -> String {
        p.night.asleepMin.map { "\(DayMath.hm($0)) / \(DayMath.hm(p.night.needMin))" } ?? "No sleep tracked"
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter(); f.timeZone = TimeZone(identifier: "UTC"); f.setLocalizedDateFormatFromTemplate(format); return f
    }
    private static let dayFormat = formatter("EEEMMMd")
    private static let axisFormat = formatter("MMMd")

    private func ticks(_ items: [Item]) -> [Date] {
        let step = max(1, Int((Double(items.count) / 6).rounded(.up)))
        return items.reversed().enumerated().filter { $0.offset % step == 0 }.map(\.element.date)
    }

    /// Whole-hour ticks from 0 covering `top`, at most four steps.
    static func hourTicks(_ top: Double) -> [Double] {
        let step = [60.0, 120, 180, 240, 360, 480, 720].first { top / $0 <= 4 } ?? 960
        return Array(stride(from: 0, through: max(step, (top / step).rounded(.up) * step), by: step))
    }

    private func chart(_ items: [Item]) -> some View {
        let shown = items.filter { $0.point.debtMin != nil }
        let y = Self.hourTicks(shown.compactMap(\.point.debtMin).max() ?? 0)
        let runs = Dictionary(grouping: shown, by: \.run)
        let half: TimeInterval = 43_200
        let domain = (items.first?.date ?? .distantPast).addingTimeInterval(-half)...(items.last?.date ?? .distantFuture).addingTimeInterval(half)
        return Chart {
            ForEach(shown) { i in
                AreaMark(x: .value("Day", i.date), y: .value("Debt", i.point.debtMin ?? 0), series: .value("Run", i.run))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(LinearGradient(colors: [Self.color.opacity(0.32), Self.color.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Day", i.date), y: .value("Debt", i.point.debtMin ?? 0), series: .value("Run", i.run))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(Self.color)
            }
            ForEach(shown.filter { runs[$0.run]?.count == 1 }) { i in
                PointMark(x: .value("Day", i.date), y: .value("Debt", i.point.debtMin ?? 0)).symbolSize(40).foregroundStyle(Self.color)
            }
            if let h = items.first(where: { $0.id == hovered }) {
                RuleMark(x: .value("Day", h.date)).lineStyle(StrokeStyle(lineWidth: 1)).foregroundStyle(StrandPalette.hairlineStrong)
            }
            if let i = items.first(where: { $0.id == hovered }) ?? shown.last, let v = i.point.debtMin {
                PointMark(x: .value("Day", i.date), y: .value("Debt", v)).symbolSize(120).foregroundStyle(StrandPalette.surfaceRaised)
                PointMark(x: .value("Day", i.date), y: .value("Debt", v)).symbolSize(64).foregroundStyle(Self.color)
            }
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: 0...(y.last ?? 60))
        .chartXAxis {
            AxisMarks(values: ticks(items)) { v in
                AxisValueLabel(anchor: .top) { if let d = v.as(Date.self) { Text(Self.axisFormat.string(from: d)) } }
                    .foregroundStyle(StrandPalette.textTertiary).font(StrandFont.footnote)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: y) { v in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(StrandPalette.hairline)
                AxisValueLabel { if let m = v.as(Double.self) { Text("\(Int(m / 60))h") } }
                    .foregroundStyle(StrandPalette.textTertiary).font(StrandFont.footnote)
            }
        }
        .chartOverlay { hoverLayer($0, items) }
        .frame(height: 200)
        .accessibilityElement()
        .accessibilityLabel("Sleep debt")
        .accessibilityValue(Self.spoken(points))
    }

    /// Debt change across the shown days, in words.
    static func spoken(_ points: [SleepNeed.DebtPoint]) -> String {
        let known = points.compactMap(\.debtMin)
        guard let first = known.first, let last = known.last, let top = known.max() else { return "No estimate" }
        return "From \(debtText(first)) to \(debtText(last)), highest \(debtText(top)), \(known.count) of \(points.count) days with an estimate"
    }

    private func hoverLayer(_ proxy: ChartProxy, _ items: [Item]) -> some View {
        GeometryReader { geo in
            Rectangle().fill(.clear).contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let at):
                        guard let d: Date = proxy.value(atX: at.x - geo[proxy.plotAreaFrame].minX) else { return }
                        hovered = items.min { abs($0.date.timeIntervalSince(d)) < abs($1.date.timeIntervalSince(d)) }?.id
                    case .ended: hovered = nil
                    }
                }
        }
    }
}
