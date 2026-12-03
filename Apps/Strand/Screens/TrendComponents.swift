import SwiftUI
import Charts
import StrandDesign
import StrandAnalytics
import WhoopStore
import Foundation

// MARK: - Trend sections
//
// The Sleep, Vitals and Activity trends in the Trends hub, plus the pieces the Scores tab shares with them. Everything
// here reads stored values as they are: a metric with no history shows an empty state, never a placeholder series, and
// nothing is recalculated. Windows are relative to the latest stored day (imports may stop long before today), and a window
// with no points widens to the next range, saying so.

/// The shared range control: W(7) / M(30) / 3M(90) / 6M(180) / 1Y(365) / ALL.
enum TrendRange: Int, CaseIterable, Identifiable {
    case week = 7, month = 30, quarter = 90, half = 180, year = 365, all = 0
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .week:    return "W"
        case .month:   return "M"
        case .quarter: return "3M"
        case .half:    return "6M"
        case .year:    return "1Y"
        case .all:     return "ALL"
        }
    }
    /// Trailing-day window, or nil for "all history".
    var days: Int? { self == .all ? nil : rawValue }

    /// This range plus every LARGER range, ascending — the auto-expand search
    /// order when the selected window holds zero points.
    var widening: [TrendRange] {
        let order: [TrendRange] = [.week, .month, .quarter, .half, .year, .all]
        guard let i = order.firstIndex(of: self) else { return [.all] }
        return Array(order[i...])
    }

    /// "week" / "3 months" / "all history".
    var name: String {
        switch self {
        case .week:    return "week"
        case .month:   return "month"
        case .quarter: return "3 months"
        case .half:    return "6 months"
        case .year:    return "year"
        case .all:     return "all history"
        }
    }

    /// "Trailing 90 days" / "All history".
    var subtitle: String { days.map { "Trailing \($0) days" } ?? "All history" }
}

/// One metric inside a range: the points shown, the range they came from, and how to describe that.
struct TrendSeries {
    var points: [TrendPoint]
    var effective: TrendRange
    var widened: Bool
    var caption: String

    var mean: Double? { points.isEmpty ? nil : points.map(\.value).reduce(0, +) / Double(points.count) }
    var low: Double? { points.map(\.value).min() }
    var high: Double? { points.map(\.value).max() }
    var canDraw: Bool { points.count >= 2 }
}

enum TrendWindow {
    // yyyy-MM-dd → Date (en_US_POSIX, UTC).
    private static let dayParser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    static func date(_ day: String) -> Date? { dayParser.date(from: day) }

    /// The local calendar day containing `ts`, keyed like the stored rows (UTC midnight of that yyyy-MM-dd). With no
    /// `zone`, the zone history NOOP scores with (`AnalyticsEngine.dayString`); a fixed zone is for tests (UTC/local
    /// disagreement, DST).
    static func localDay(at ts: Int, in zone: TimeZone? = nil) -> Date? {
        guard let zone else { return date(AnalyticsEngine.dayString(ts)) }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let c = cal.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(ts)))
        guard let y = c.year, let m = c.month, let d = c.day else { return nil }
        return date(String(format: "%04d-%02d-%02d", y, m, d))
    }
    /// Daily series: a missing day (> 1 day between readings, with slack for DST-free UTC day keys) breaks the line.
    static let dailyGap: TimeInterval = 1.5 * 86_400

    /// Points inside `range`, taken RELATIVE TO `anchor` (the latest day), not "now".
    static func points(_ all: [TrendPoint], in range: TrendRange, anchor: Date?) -> [TrendPoint] {
        guard let n = range.days else { return all }
        guard let anchor else { return [] }
        let cutoff = anchor.addingTimeInterval(-Double(n - 1) * 86_400)
        return all.filter { $0.date >= cutoff }
    }

    static func caption(count n: Int, selected: TrendRange, effective: TrendRange) -> String {
        if n == 0 { return "No readings stored" }
        let unit = n == 1 ? "reading" : "readings"
        if effective != selected { return "\(n) \(unit) · sparse — widened to \(effective.name)" }
        return "\(n) \(unit) · \(selected.name)"
    }

    /// The smallest range ≥ `range` whose window holds ≥1 point, else ALL.
    static func resolve(_ all: [TrendPoint], range: TrendRange, anchor: Date?) -> TrendSeries {
        for r in range.widening {
            let pts = points(all, in: r, anchor: anchor)
            if !pts.isEmpty {
                return TrendSeries(points: pts, effective: r, widened: r != range,
                                   caption: caption(count: pts.count, selected: range, effective: r))
            }
        }
        return TrendSeries(points: [], effective: .all, widened: .all != range,
                           caption: caption(count: 0, selected: range, effective: .all))
    }

    /// Stored daily rows as a series.
    static func series(_ days: [DailyMetric], _ value: (DailyMetric) -> Double?, range: TrendRange, anchor: Date?) -> TrendSeries {
        let all = days.compactMap { d -> TrendPoint? in
            guard let v = value(d), let dt = date(d.day) else { return nil }
            return TrendPoint(date: dt, value: v)
        }
        return resolve(all, range: range, anchor: anchor)
    }

    /// The selected window against the equal window before it (`TrendPeriodComparison` holds the rule). Nil for "all
    /// history". Uses the series' effective range, so a widened window compares like with like.
    /// `today` is the in-progress local calendar day as a UTC-midnight key (`localDay(at:)`); nil = from the clock now.
    /// Tests pass it explicitly so results don't depend on when (or west/east of UTC) they run.
    static func change(_ days: [DailyMetric], _ value: (DailyMetric) -> Double?, series: TrendSeries, anchor: Date?,
                       today: Date? = nil, unit: String, tolerance: Double, format: @escaping (Double) -> String) -> TrendChange? {
        let all = days.compactMap { d -> (date: Date, value: Double)? in
            guard let v = value(d), let dt = date(d.day) else { return nil }
            return (dt, v)
        }
        return change(all, range: series.effective, anchor: anchor, today: today, unit: unit, tolerance: tolerance, format: format)
    }

    static func change(_ all: [(date: Date, value: Double)], range: TrendRange, anchor: Date?, today: Date? = nil, unit: String,
                       tolerance: Double, format: @escaping (Double) -> String) -> TrendChange? {
        guard let n = range.days, let anchor,
              let c = TrendPeriodComparison.compare(all, days: n, latest: anchor,
                                                    today: today ?? localDay(at: Int(Date().timeIntervalSince1970)),
                                                    tolerance: tolerance) else { return nil }
        return TrendChange(comparison: c, unit: unit, format: format)
    }

    /// A padded value range for a series so the line isn't flat against the axis.
    static func valueRange(_ pts: [TrendPoint], fallback: ClosedRange<Double>, pad: Double = 0.12) -> ClosedRange<Double> {
        let vals = pts.map(\.value)
        guard let lo = vals.min(), let hi = vals.max() else { return fallback }
        if hi <= lo { return (lo - 1)...(hi + 1) }
        let span = hi - lo
        return (lo - span * pad)...(hi + span * pad)
    }

    /// Single-color gradient (for metric lines that aren't a value ramp).
    static func gradient(_ color: Color) -> Gradient {
        Gradient(stops: [.init(color: color.opacity(0.55), location: 0.0), .init(color: color, location: 1.0)])
    }
}

// MARK: Shared pieces

/// Range pills, the window in words, and a clear note when a window had to widen.
struct TrendRangeBar: View {
    @Binding var range: TrendRange
    /// Set when the leading series widened past the selected range.
    var sparseNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Quiet range filter: sits on the page (hairline + accent wash), one step below the section tabs and the
            // Trends/detail switch, so the three levels never compete. Wraps under the subtitle when narrow.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { control; Spacer(minLength: 12); subtitle }
                VStack(alignment: .leading, spacing: 6) { control; subtitle }
            }
            if let sparseNote {
                Label(sparseNote, systemImage: "calendar.badge.clock")
                    .font(StrandFont.footnote).foregroundStyle(StrandPalette.statusWarningInk)
                    .accessibilityLabel(sparseNote)
            }
        }
    }
}

extension TrendRangeBar {
    private var control: some View {
        SegmentedPillControl(TrendRange.allCases, selection: $range, title: "Time range", appearance: .quiet,
                             spokenLabel: { $0.name.prefix(1).uppercased() + $0.name.dropFirst() }) { $0.label }
            .accessibilityHint("Use the left and right arrow keys to change the range")
    }
    private var subtitle: some View { Text(range.subtitle).strandOverline() }
}

/// One period comparison in words: direction, difference with its unit, and both periods. Neutral: up is not "better".
struct TrendChange {
    let comparison: TrendPeriodComparison
    let unit: String
    let format: (Double) -> String

    private static func span(_ a: Date, _ b: Date) -> String {
        // Day dates are UTC midnights (see `TrendWindow.date`), so format them in UTC.
        var f = Date.FormatStyle(date: .abbreviated, time: .omitted)
        f.timeZone = TimeZone(identifier: "UTC")!
        return "\(a.formatted(f))–\(b.formatted(f))"
    }
    private var unitSuffix: String { unit.isEmpty ? "" : " \(unit)" }

    var symbol: String {
        switch comparison.direction {
        case .up: return "arrow.up.right"
        case .down: return "arrow.down.right"
        case .unchanged: return "equal"
        case .insufficient: return "ellipsis"
        }
    }
    /// Short line for the stat bubble.
    var text: String {
        let prior = "vs prior \(comparison.days) d"
        switch comparison.direction {
        case .up, .down:
            let d = comparison.delta ?? 0
            return "\(d > 0 ? "+" : "−")\(format(abs(d)))\(unitSuffix) \(prior)"
        case .unchanged: return "About the same \(prior)"
        case .insufficient: return "Not enough data to compare"
        }
    }
    /// Both periods spelled out, for the tooltip and VoiceOver.
    var detail: String {
        let cur = "\(Self.span(comparison.currentStart, comparison.currentEnd)) (\(comparison.currentCount) days with data)"
        let prev = "\(Self.span(comparison.previousStart, comparison.previousEnd)) (\(comparison.previousCount) days with data)"
        let means = [comparison.currentMean, comparison.previousMean].map { $0.map { format($0) + unitSuffix } ?? "no data" }
        let head: String = switch comparison.direction {
        case .up: "Up"
        case .down: "Down"
        case .unchanged: "About the same"
        case .insufficient: "Not enough data to compare"
        }
        return "\(head). Average \(means[0]) for \(cur), compared with \(means[1]) for \(prev). Completed days only; missing days are not counted as zero."
    }
}

/// A compact number in a soft, rounded bubble: a tinted icon badge and label, a large rounded value with its unit,
/// one line of context. `accent` washes the bubble and colors the badge; `tint` colors the value itself.
struct TrendStat: View {
    let label: String
    let value: String?
    var unit: String? = nil
    var caption: String? = nil
    var tint: Color = StrandPalette.textPrimary
    var symbol: String? = nil
    var accent: Color = StrandPalette.accent
    /// Against the preceding period; nil for none (e.g. all history).
    var change: TrendChange? = nil

    @State private var hovering = false
    private static let radius: CGFloat = 26

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(StrandPalette.ink(accent))
                        .frame(width: 24, height: 24)
                        .background(accent.opacity(0.18), in: Circle())
                }
                Text(label)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(StrandPalette.textSecondary)
                    .lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(value ?? "—").font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(value == nil ? StrandPalette.textTertiary : tint)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    if let unit, value != nil {
                        Text(unit).font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(StrandPalette.textSecondary)
                    }
                }
                Text(caption ?? " ").font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(StrandPalette.textTertiary).lineLimit(1)
                if let change {
                    Label(change.text, systemImage: change.symbol)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(StrandPalette.textSecondary)   // neutral on purpose: direction is not a verdict
                        .lineLimit(2).minimumScaleFactor(0.85).fixedSize(horizontal: false, vertical: true)
                        .help(change.detail)
                        .accessibilityLabel(change.detail)
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StrandPalette.surfaceRaised, in: shape)
        // Soft wash of the accent from the top-leading corner, like a lit bubble.
        .background(
            shape.fill(RadialGradient(colors: [accent.opacity(0.16), accent.opacity(0.04)],
                                      center: .topLeading, startRadius: 0, endRadius: 220))
                .allowsHitTesting(false),
            alignment: .center
        )
        .overlay(shape.fill(LinearGradient(colors: [Color.white.opacity(0.08), .clear], startPoint: .top, endPoint: .center))
            .allowsHitTesting(false))
        .overlay(shape.strokeBorder(accent.opacity(hovering ? 0.35 : 0.18), lineWidth: 0.75))
        .shadow(color: accent.opacity(hovering ? 0.18 : 0.08), radius: hovering ? 18 : 12, y: hovering ? 8 : 5)
        .scaleEffect(hovering ? 1.02 : 1)
        .animation(StrandMotion.respecting(.spring(response: 0.35, dampingFraction: 0.7)), value: hovering)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }
}

/// The `TrendStat`s at the top of a section: one row sharing the full width, or two columns when that row won't fit.
struct TrendSummaryRow<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        EqualRowLayout(minWidth: 130, fallbackColumns: 2, spacing: NoopMetrics.gap) { content() }
    }
}

/// A chart with a readable title, its window, and the headline number beside it.
struct TrendCard<Chart: View, Footer: View>: View {
    let title: String
    let caption: String
    var value: String? = nil
    var valueLabel: String = "average"
    var height: CGFloat = NoopMetrics.chartHeight
    /// Colors the headline number; text-primary when nil.
    var accent: Color? = nil
    @ViewBuilder var chart: () -> Chart
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        NoopCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.system(size: 17, weight: .semibold, design: .rounded)).foregroundStyle(StrandPalette.textPrimary)
                        Text(caption).font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(StrandPalette.textTertiary)
                    }
                    Spacer(minLength: 12)
                    if let value {
                        VStack(alignment: .trailing, spacing: 0) {
                            Text(value).font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(accent.map(StrandPalette.scoreInk) ?? StrandPalette.textPrimary)
                            Text(valueLabel).font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(StrandPalette.textTertiary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                chart().frame(height: height)
                // In a `TrendCardGrid` row a card is stretched to the tallest card; the spacer keeps footers level.
                Spacer(minLength: 0)
                footer()
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }
}

/// The numbers under a trend chart as soft rounded pills.
struct TrendFooter: View {
    let items: [(String, String)]
    var accent: Color = StrandPalette.accent
    init(_ items: [(String, String)], accent: Color = StrandPalette.accent) { self.items = items; self.accent = accent }

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                VStack(alignment: .leading, spacing: 1) {
                    // Shrinks a little before it truncates ("Active weeks" was cut to "Active wee…" in a 3-up row).
                    Text(it.0).font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(StrandPalette.textTertiary)
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Text(it.1).font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(StrandPalette.textPrimary).lineLimit(2).minimumScaleFactor(0.8)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// What a chart shows when its window can't draw a line.
struct TrendEmptyChart: View {
    var count: Int
    /// What one point of this chart is, and how many a trend needs.
    var one = "One reading so far"
    var none = "No readings in this window"
    var needs = "A trend needs at least two days."
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "chart.line.uptrend.xyaxis").font(.system(size: 18, weight: .semibold))
                .foregroundStyle(StrandPalette.textTertiary)
                .frame(width: 40, height: 40).background(StrandPalette.surfaceRaised, in: Circle())
            Text(count == 1 ? one : none)
                .font(.system(size: 14, weight: .semibold, design: .rounded)).foregroundStyle(StrandPalette.textSecondary)
            Text(needs).font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(StrandPalette.textTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(StrandPalette.surfaceInset, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A line over a series, or the empty state, with its low and high.
struct TrendLineCard: View {
    let title: String
    let unit: String
    let series: TrendSeries
    var gradient: Gradient
    var valueRange: ClosedRange<Double>
    var height: CGFloat = NoopMetrics.chartHeight
    var format: (Double) -> String = { "\(Int($0.rounded()))" }
    var note: String? = nil

    /// The gradient's color at the series average, for the headline and footer.
    private var accent: Color {
        let lo = valueRange.lowerBound, hi = valueRange.upperBound
        let t = hi > lo ? min(max(((series.mean ?? lo) - lo) / (hi - lo), 0), 1) : 1
        return StrandPalette.sample(stops: gradient.stops, at: t)
    }

    var body: some View {
        TrendCard(title: title, caption: note.map { "\(series.caption) · \($0)" } ?? series.caption,
                  value: series.mean.map { unit.isEmpty ? format($0) : "\(format($0)) \(unit)" }, height: height, accent: accent) {
            if series.canDraw {
                TrendChart(points: series.points, gradient: gradient, valueRange: valueRange, showsArea: true, height: height,
                           valueFormat: { unit.isEmpty ? format($0) : "\(format($0)) \(unit)" }, style: .soft,
                           maxGap: TrendWindow.dailyGap)
            } else {
                TrendEmptyChart(count: series.points.count)
            }
        } footer: {
            TrendFooter([("Low", series.low.map(format) ?? "—"), ("High", series.high.map(format) ?? "—"),
                         ("Days", "\(series.points.count)")], accent: accent)
        }
    }
}

/// Trend cards in as many ≥ 320 pt columns as fit, every card in a row as tall as the tallest one. A `LazyVGrid`
/// left cards whose captions wrap (Respiratory rate, Skin temperature change) taller than their neighbours, with
/// footers at different heights (#18 audit).
struct TrendCardGrid<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View { TrendCardGridLayout(minWidth: 320, spacing: NoopMetrics.gap) { content() } }
}

struct TrendCardGridLayout: Layout {
    var minWidth: CGFloat
    var spacing: CGFloat

    func columns(_ width: CGFloat, count: Int) -> Int {
        max(1, min(count, Int((width + spacing) / (minWidth + spacing))))
    }

    private func rows(_ subviews: Subviews, width: CGFloat) -> (cols: Int, cell: CGFloat, heights: [CGFloat]) {
        let cols = columns(width, count: subviews.count)
        let cell = (width - CGFloat(cols - 1) * spacing) / CGFloat(cols)
        let heights = stride(from: 0, to: subviews.count, by: cols).map { start in
            subviews[start..<min(start + cols, subviews.count)]
                .map { $0.sizeThatFits(ProposedViewSize(width: cell, height: nil)).height }.max() ?? 0
        }
        return (cols, cell, heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let width = proposal.width ?? minWidth
        let r = rows(subviews, width: width)
        return CGSize(width: width, height: r.heights.reduce(0, +) + CGFloat(max(0, r.heights.count - 1)) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = rows(subviews, width: bounds.width)
        var y = bounds.minY
        for (row, height) in r.heights.enumerated() {
            for c in 0..<r.cols where row * r.cols + c < subviews.count {
                subviews[row * r.cols + c].place(at: CGPoint(x: bounds.minX + CGFloat(c) * (r.cell + spacing), y: y),
                                                 anchor: .topLeading, proposal: ProposedViewSize(width: r.cell, height: height))
            }
            y += height + spacing
        }
    }
}

/// Axis marks for the bar charts, matching `TrendChart`'s soft style: dashed light grid, rounded labels.
enum SoftAxis {
    private static let font = Font.system(size: 11, weight: .medium, design: .rounded)
    private static let grid = StrokeStyle(lineWidth: 0.6, dash: [2, 4])

    static func x(count: Int) -> some AxisContent {
        AxisMarks(preset: .aligned, values: .automatic(desiredCount: count)) { _ in
            AxisValueLabel().font(font).foregroundStyle(StrandPalette.textTertiary)
        }
    }
    /// Date axis matching `TrendChart`: "MMM 'yy" once the span reaches ~300 days (the automatic labels read
    /// "Dec 2025" here and "Dec '25" on the line charts beside it), else the automatic labels.
    @AxisContentBuilder
    static func x(count: Int, dates: [Date]) -> some AxisContent {
        if let first = dates.min(), let last = dates.max(), last.timeIntervalSince(first) >= 300 * 86_400 {
            AxisMarks(preset: .aligned, values: .automatic(desiredCount: count)) { value in
                AxisValueLabel { Text(value.as(Date.self).map { yearMonth.string(from: $0) } ?? "") }
                    .font(font).foregroundStyle(StrandPalette.textTertiary)
            }
        } else {
            AxisMarks(preset: .aligned, values: .automatic(desiredCount: count)) { _ in
                AxisValueLabel().font(font).foregroundStyle(StrandPalette.textTertiary)
            }
        }
    }
    /// One label per bar (a few weekly bars): automatic ticks labelled the end of the last week, past the range.
    static func x(at dates: [Date]) -> some AxisContent {
        AxisMarks(preset: .aligned, values: dates) { _ in
            AxisValueLabel(format: .dateTime.month(.abbreviated).day()).font(font).foregroundStyle(StrandPalette.textTertiary)
        }
    }
    private static let yearMonth: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "MMM ''yy"
        f.timeZone = TimeZone(identifier: "UTC"); return f
    }()
    static func y(count: Int) -> some AxisContent {
        AxisMarks(values: .automatic(desiredCount: count)) { _ in
            AxisGridLine(stroke: grid).foregroundStyle(StrandPalette.hairline.opacity(0.6))
            AxisValueLabel().font(font).foregroundStyle(StrandPalette.textTertiary)
        }
    }
}

// MARK: Tab switcher

/// Sleep, Vitals and Activity each hold a trend page and the screen they always had. Same control, same place in each.
struct TrendTabSwitcher<Trends: View, Detail: View>: View {
    let storageKey: String
    let detailTitle: String
    @ViewBuilder var trends: () -> Trends
    @ViewBuilder var detail: () -> Detail
    @AppStorage private var showDetail: Bool

    init(storageKey: String, detailTitle: String, @ViewBuilder trends: @escaping () -> Trends, @ViewBuilder detail: @escaping () -> Detail) {
        self.storageKey = storageKey; self.detailTitle = detailTitle; self.trends = trends; self.detail = detail
        _showDetail = AppStorage(wrappedValue: false, storageKey)
    }

    var body: some View {
        VStack(spacing: 0) {
            SegmentedPillControl([false, true], selection: $showDetail, title: "View", controlSize: .small) { $0 ? detailTitle : "Trends" }
            .padding(.horizontal, NoopMetrics.screenPadding).padding(.top, 2).padding(.bottom, 4)
            .frame(maxWidth: NoopMetrics.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            if showDetail { detail() } else { trends() }
        }
    }
}

// MARK: Layouts

/// Children of equal width and equal height: all in one row while each keeps `minWidth`, else `fallbackColumns` to a row.
/// Height follows the tallest child's content, so a card never clips and never pads out with blank space. Decides from
/// the width actually offered: `ViewThatFits` compares ideal widths, which gave up on rows that fit comfortably.
struct EqualRowLayout: Layout {
    var minWidth: CGFloat
    var fallbackColumns: Int
    var spacing: CGFloat

    private func columns(_ width: CGFloat, count: Int) -> Int {
        let oneRow = CGFloat(count) * minWidth + CGFloat(count - 1) * spacing
        return width >= oneRow ? count : max(1, min(fallbackColumns, count))
    }

    private func cellWidth(_ width: CGFloat, columns: Int) -> CGFloat {
        (width - CGFloat(columns - 1) * spacing) / CGFloat(columns)
    }

    /// Height of each row, top to bottom.
    private func rowHeights(_ subviews: Subviews, width: CGFloat, columns: Int) -> [CGFloat] {
        let cell = ProposedViewSize(width: cellWidth(width, columns: columns), height: nil)
        return stride(from: 0, to: subviews.count, by: columns).map { start in
            subviews[start..<min(start + columns, subviews.count)].map { $0.sizeThatFits(cell).height }.max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? CGFloat(subviews.count) * minWidth
        let rows = rowHeights(subviews, width: width, columns: columns(width, count: subviews.count))
        return CGSize(width: width, height: rows.reduce(0, +) + CGFloat(max(0, rows.count - 1)) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cols = columns(bounds.width, count: subviews.count), cell = cellWidth(bounds.width, columns: cols)
        var y = bounds.minY
        for (r, height) in rowHeights(subviews, width: bounds.width, columns: cols).enumerated() {
            for c in 0..<cols where r * cols + c < subviews.count {
                subviews[r * cols + c].place(at: CGPoint(x: bounds.minX + CGFloat(c) * (cell + spacing), y: y), anchor: .topLeading,
                                             proposal: ProposedViewSize(width: cell, height: height))
            }
            y += height + spacing
        }
    }
}

/// Three score cards, aligned side by side while each keeps a readable width, stacked when they can't.
struct ScoreCardRow<First: View, Second: View, Third: View>: View {
    /// Narrowest a card reads well: its 150-point ring and full chip labels, plus card padding.
    private static var minCardWidth: CGFloat { 200 }

    @ViewBuilder var first: () -> First
    @ViewBuilder var second: () -> Second
    @ViewBuilder var third: () -> Third

    var body: some View {
        EqualRowLayout(minWidth: Self.minCardWidth, fallbackColumns: 1, spacing: NoopMetrics.gap) {
            first(); second(); third()
        }
    }
}

/// A fixed-width summary beside a chart that fills the rest and matches its height; stacked when too narrow for both.
/// Heights come from both children's ideal heights, so a chart column with a legend and notes is never squeezed.
struct SummaryChartLayout: Layout {
    private let summaryWidth: CGFloat = 300, minChartWidth: CGFloat = 280, minChartHeight: CGFloat = 180
    private let columnGap: CGFloat = 24, rowGap: CGFloat = 16

    private func sideBySide(_ width: CGFloat) -> Bool { width >= summaryWidth + columnGap + minChartWidth }
    private func chartHeight(_ chart: LayoutSubview, width: CGFloat) -> CGFloat {
        max(minChartHeight, chart.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? summaryWidth + columnGap + minChartWidth
        guard subviews.count == 2 else { return CGSize(width: width, height: 0) }
        let summary = subviews[0], chart = subviews[1]
        if sideBySide(width) {
            let h = summary.sizeThatFits(ProposedViewSize(width: summaryWidth, height: nil)).height
            return CGSize(width: width, height: max(h, chartHeight(chart, width: width - summaryWidth - columnGap)))
        }
        let h = summary.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        return CGSize(width: width, height: h + rowGap + chartHeight(chart, width: width))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let summary = subviews[0], chart = subviews[1]
        if sideBySide(bounds.width) {
            summary.place(at: bounds.origin, proposal: ProposedViewSize(width: summaryWidth, height: bounds.height))
            chart.place(at: CGPoint(x: bounds.minX + summaryWidth + columnGap, y: bounds.minY),
                        proposal: ProposedViewSize(width: bounds.width - summaryWidth - columnGap, height: bounds.height))
        } else {
            let h = summary.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
            summary.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: h))
            chart.place(at: CGPoint(x: bounds.minX, y: bounds.minY + h + rowGap),
                        proposal: ProposedViewSize(width: bounds.width, height: bounds.height - h - rowGap))
        }
    }
}
