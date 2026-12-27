import SwiftUI
import Charts

// MARK: - Trend Chart (§9.4 Trends)
//
// A line/area chart whose line is gradient-stroked by value — reusable for
// recovery / HRV / RHR / strain trends. The gradient defaults to the recovery
// scale (so a recovery-over-time line travels indigo → mint by daily score), but
// any gradient + value-range can be supplied for HRV/RHR/etc.

/// One point on a trend line.
public struct TrendPoint: Identifiable, Sendable {
    public let id = UUID()
    public var date: Date
    public var value: Double

    public init(date: Date, value: Double) {
        self.date = date
        self.value = value
    }
}

public struct TrendChart: View {

    /// `.standard` draws every point; `.soft` is the rounder, Health-app look: a thick monotone
    /// line with no overshoot, a fuller fade beneath it, one glowing bubble on the latest point,
    /// dashed whisper-light grid lines and rounded axis labels.
    public enum Style: Sendable { case standard, soft }

    public var points: [TrendPoint]
    /// The gradient the line/area is stroked with (defaults to the recovery scale).
    public var gradient: Gradient
    /// The value range mapped onto the gradient (0 → bottom color, max → top color).
    public var valueRange: ClosedRange<Double>
    /// Whether to draw the soft area fill below the line.
    public var showsArea: Bool
    public var height: CGFloat
    /// Whether hovering reveals a crosshair + tooltip for the nearest point.
    public var showsHover: Bool
    /// Formats a point's value for the tooltip's bold line (default: rounded int).
    public var valueFormat: (Double) -> String
    /// Formats a point's date for the tooltip's secondary line.
    public var dateFormat: (Date) -> String
    public var style: Style
    /// Points further apart than this start a new line segment, so missing days stay missing instead of being bridged
    /// by an interpolated line (nil = always connect, for continuous series).
    public var maxGap: TimeInterval?

    public init(
        points: [TrendPoint],
        gradient: Gradient = StrandPalette.recoveryGradient,
        valueRange: ClosedRange<Double> = 0...100,
        showsArea: Bool = true,
        height: CGFloat = 220,
        showsHover: Bool = true,
        valueFormat: @escaping (Double) -> String = { String(Int($0.rounded())) },
        dateFormat: @escaping (Date) -> String = { TrendChart.defaultDateString($0) },
        style: Style = .standard,
        maxGap: TimeInterval? = nil
    ) {
        self.points = points.sorted { $0.date < $1.date }
        self.gradient = gradient
        self.valueRange = valueRange
        self.showsArea = showsArea
        self.height = height
        self.showsHover = showsHover
        self.valueFormat = valueFormat
        self.dateFormat = dateFormat
        self.style = style
        self.maxGap = maxGap
        self.runs = Self.runs(self.points, maxGap: maxGap)
    }

    /// Run index per point (same order as `points`): consecutive points closer than `maxGap` share a run.
    private let runs: [Int]

    /// Splits a date-sorted series wherever the step exceeds `maxGap`.
    public static func runs(_ points: [TrendPoint], maxGap: TimeInterval?) -> [Int] {
        var out: [Int] = []
        var run = 0
        for (i, p) in points.enumerated() {
            if i > 0, let g = maxGap, p.date.timeIntervalSince(points[i - 1].date) > g { run += 1 }
            out.append(run)
        }
        return out
    }
    /// Runs with enough points to fill under: a 2-point run's fill reads as a vertical stripe, so with gap breaks
    /// only runs of ≥ 3 points are filled (lines and dots still show every reading).
    private var areaRuns: Set<Int> {
        guard maxGap != nil else { return Set(runs) }
        return Set(Dictionary(grouping: runs, by: { $0 }).filter { $0.value.count >= 3 }.keys)
    }
    /// Points that have no neighbour in their run: drawn as dots, since a line needs two.
    private var isolated: [TrendPoint] {
        points.indices.filter { i in
            (i == 0 || runs[i - 1] != runs[i]) && (i == points.count - 1 || runs[i + 1] != runs[i])
        }.map { points[$0] }
    }

    /// The x-position the cursor is hovering, in chart-local coordinates.
    @State private var hoverX: CGFloat? = nil

    private static let sharedDateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE d MMM"; return f
    }()

    /// Default tooltip date format ("EEE d MMM"), exposed so it can seed the
    /// `dateFormat` default argument.
    public static func defaultDateString(_ date: Date) -> String {
        sharedDateFormatter.string(from: date)
    }

    /// The point nearest a given chart-local x, using the proxy to map back.
    // Hover support: finds the data point closest to the cursor's x position.
    private func nearestPoint(toX x: CGFloat, proxy: ChartProxy, plot: CGRect) -> TrendPoint? {
        guard !points.isEmpty else { return nil }
        // Map the cursor x (relative to the plot area) back to a Date.
        let relX = x - plot.minX
        guard let date: Date = proxy.value(atX: relX) else { return nil }
        // Find the TrendPoint whose date is closest.
        return points.min(by: {
            abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
        })
    }

    // Map data values onto the unit interval for gradient stops.
    private func unit(_ value: Double) -> Double {
        let lo = valueRange.lowerBound, hi = valueRange.upperBound
        guard hi > lo else { return 0 }
        return min(max((value - lo) / (hi - lo), 0), 1)
    }

    // A vertical gradient keyed to the value axis so the stroke color tracks value.
    private var valueGradient: LinearGradient {
        LinearGradient(gradient: gradient, startPoint: .bottom, endPoint: .top)
    }

    private var soft: Bool { style == .soft }
    private var interpolation: InterpolationMethod { soft ? .monotone : .catmullRom }
    private var axisFont: Font { soft ? .system(size: 11, weight: .medium, design: .rounded) : StrandFont.footnote }
    private var gridStroke: StrokeStyle { soft ? StrokeStyle(lineWidth: 0.6, dash: [2, 4]) : StrokeStyle(lineWidth: 0.5) }

    public var body: some View {
        Chart {
            if showsArea {
                ForEach(Array(points.enumerated()).filter { areaRuns.contains(runs[$0.offset]) }, id: \.element.id) { i, p in
                    // From the bottom of the value domain, not zero: a zero baseline under a 20–70 domain drew the
                    // fill below the plot, behind the date labels.
                    AreaMark(
                        x: .value("Date", p.date),
                        yStart: .value("Base", valueRange.lowerBound),
                        yEnd: .value("Value", p.value),
                        series: .value("Run", runs[i])
                    )
                    .interpolationMethod(interpolation)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [
                                StrandPalette.sample(stops: gradient.toStops(), at: unit(averageValue)).opacity(soft ? 0.34 : 0.28),
                                StrandPalette.sample(stops: gradient.toStops(), at: unit(averageValue)).opacity(soft ? 0.08 : 0),
                                Color.clear
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                }
            }
            ForEach(Array(points.enumerated()), id: \.element.id) { i, p in
                LineMark(
                    x: .value("Date", p.date),
                    y: .value("Value", p.value),
                    series: .value("Run", runs[i])
                )
                .interpolationMethod(interpolation)
                .lineStyle(StrokeStyle(lineWidth: soft ? 3.5 : 2.5, lineCap: .round, lineJoin: .round))
                .foregroundStyle(valueGradient)
            }
            if soft {
                // A reading with no neighbour within `maxGap` has no line through it: show it as a dot.
                ForEach(isolated) { p in
                    PointMark(x: .value("Date", p.date), y: .value("Value", p.value))
                        .symbolSize(22).foregroundStyle(StrandPalette.sample(stops: gradient.toStops(), at: unit(p.value)))
                }
                // One bubble on the latest reading: a soft halo with a white-rimmed dot inside.
                if let last = points.last {
                    let color = StrandPalette.sample(stops: gradient.toStops(), at: unit(last.value))
                    PointMark(x: .value("Date", last.date), y: .value("Value", last.value))
                        .symbolSize(260).foregroundStyle(color.opacity(0.18))
                    PointMark(x: .value("Date", last.date), y: .value("Value", last.value))
                        .symbolSize(70).foregroundStyle(Color.white)
                    PointMark(x: .value("Date", last.date), y: .value("Value", last.value))
                        .symbolSize(36).foregroundStyle(color)
                }
            } else {
                ForEach(points) { p in
                    PointMark(
                        x: .value("Date", p.date),
                        y: .value("Value", p.value)
                    )
                    .symbolSize(18)
                    .foregroundStyle(StrandPalette.sample(stops: gradient.toStops(), at: unit(p.value)))
                }
            }
        }
        .chartYScale(domain: valueRange)
        // Marks outside the value domain (out-of-range points, catmull-rom overshoot) would otherwise
        // draw past the plot area and across the page. Inset, then clip to the plot frame.
        .chartPlotStyle { $0.padding(.vertical, soft ? 10 : 5).padding(.horizontal, soft ? 10 : 6).clipped() }
        .chartXAxis {
            if let ticks = Self.dayTicks(points) {
                // A few daily readings: one tick per day. Automatic ticks subdivide a 1–5 day span into hours, which a
                // daily series doesn't have (and the hour labels collide).
                AxisMarks(preset: .aligned, values: ticks) { v in
                    AxisGridLine(stroke: gridStroke).foregroundStyle(StrandPalette.hairline.opacity(soft ? 0.6 : 0.4))
                    AxisValueLabel { if let d = v.as(Date.self) { Text(Self.dayAxisLabel(d)) } }
                        .foregroundStyle(StrandPalette.textTertiary).font(axisFont)
                }
            } else if Self.spansYears(points) {
                // Many months of daily data: "Dec '25", not the automatic "Dec 2025", whose labels ran into each other
                // in the narrow three-up cards.
                AxisMarks(preset: .aligned, values: .automatic(desiredCount: 4)) { v in
                    AxisGridLine(stroke: gridStroke).foregroundStyle(StrandPalette.hairline.opacity(soft ? 0.6 : 0.4))
                    AxisValueLabel { if let d = v.as(Date.self) { Text(Self.monthYearAxisLabel(d)) } }
                        .foregroundStyle(StrandPalette.textTertiary).font(axisFont)
                }
            } else {
                // Aligned, so the first and last dates stay inside the plot instead of truncating at its edge.
                AxisMarks(preset: .aligned, values: .automatic(desiredCount: 5)) { _ in
                    AxisGridLine(stroke: gridStroke).foregroundStyle(StrandPalette.hairline.opacity(soft ? 0.6 : 0.4))
                    AxisValueLabel().foregroundStyle(StrandPalette.textTertiary)
                        .font(axisFont)
                }
            }
        }
        // Daily series are keyed by UTC midnights: lay out and label the axis in UTC so a day never shows as the
        // evening before (west of UTC) or the next morning.
        .environment(\.timeZone, Self.isDailyUTC(points) ? Self.utc : TimeZone.current)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine(stroke: gridStroke).foregroundStyle(StrandPalette.hairline.opacity(soft ? 0.6 : 0.4))
                AxisValueLabel().foregroundStyle(StrandPalette.textTertiary)
                    .font(axisFont)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                let plot = geo[proxy.plotAreaFrame]
                ZStack(alignment: .topLeading) {
                    if showsHover,
                       let hx = hoverX,
                       let p = nearestPoint(toX: hx, proxy: proxy, plot: plot),
                       let px = proxy.position(forX: p.date),
                       let py = proxy.position(forY: p.value) {
                        let cx = px + plot.minX
                        let cy = py + plot.minY
                        let color = StrandPalette.sample(stops: gradient.toStops(), at: unit(p.value))

                        // Vertical crosshair at the nearest x.
                        CrosshairRule(x: cx, height: geo.size.height)

                        // Highlighted dot on the line.
                        HighlightDot(color: color)
                            .position(x: cx, y: cy)

                        // Tooltip near the point, kept in bounds.
                        PositionedTooltip(
                            anchor: CGPoint(x: cx, y: cy),
                            container: geo.size,
                            tooltip: ChartTooltip(
                                value: valueFormat(p.value),
                                label: Self.isDailyUTC(points) ? Self.tooltipLabel(p.date, daily: true) : dateFormat(p.date),
                                accent: color
                            )
                        )
                    }
                }
                .animation(StrandMotion.fade, value: hoverX)
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    guard showsHover else { return }
                    switch phase {
                    case .active(let location): hoverX = location.x
                    case .ended: hoverX = nil
                    }
                }
                .modifier(TouchScrub(enabled: showsHover) { hoverX = $0?.x })
            }
        }
        .frame(height: height)
    }

    // MARK: Daily (UTC-midnight) series

    static let utc = TimeZone(identifier: "UTC")!

    /// True when every point sits on a UTC midnight — how Trends keys one value per calendar day.
    public static func isDailyUTC(_ points: [TrendPoint]) -> Bool {
        !points.isEmpty && points.allSatisfy { $0.date.timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400) == 0 }
    }

    /// One tick per plotted day when a daily series spans at most `maxDays` days; nil = let the chart choose.
    public static func dayTicks(_ points: [TrendPoint], maxDays: Int = 5) -> [Date]? {
        guard isDailyUTC(points), let first = points.map(\.date).min(), let last = points.map(\.date).max() else { return nil }
        let span = Int(last.timeIntervalSince(first) / 86_400)
        guard span < maxDays else { return nil }
        return (0...span).map { first.addingTimeInterval(Double($0) * 86_400) }
    }

    /// A daily series long enough that the automatic axis labels carry a year (about ten months and up).
    public static func spansYears(_ points: [TrendPoint]) -> Bool {
        guard isDailyUTC(points), let first = points.map(\.date).min(), let last = points.map(\.date).max() else { return false }
        return last.timeIntervalSince(first) >= 300 * 86_400
    }
    private static let monthYearFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "MMM ''yy"; f.timeZone = utc; return f
    }()
    public static func monthYearAxisLabel(_ date: Date) -> String { monthYearFormatter.string(from: date) }

    private static let dayAxisFormatter: DateFormatter = {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("MMM d"); f.timeZone = utc; return f
    }()
    private static let dailyTooltipFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE d MMM"; f.timeZone = utc; return f
    }()
    public static func dayAxisLabel(_ date: Date) -> String { dayAxisFormatter.string(from: date) }
    /// Tooltip date for a point of this series: the stored calendar day for daily series, local time otherwise.
    public static func tooltipLabel(_ date: Date, daily: Bool) -> String {
        (daily ? dailyTooltipFormatter : sharedDateFormatter).string(from: date)
    }

    private var averageValue: Double {
        guard !points.isEmpty else { return valueRange.lowerBound }
        return points.map(\.value).reduce(0, +) / Double(points.count)
    }
}

// MARK: - Gradient → stops bridge

// Bridges SwiftUI Gradient to explicit stops so the line can be coloured by value.
extension Gradient {
    /// Reconstruct ordered stops from a Gradient. SwiftUI does not expose `.stops`
    /// directly on all paths, so we use the public `stops` mirror when present.
    func toStops() -> [Gradient.Stop] {
        // `Gradient.stops` is public on macOS 13+; expose for our sampler.
        self.stops
    }
}

#if DEBUG
private func sampleTrend(days: Int, base: Double, swing: Double) -> [TrendPoint] {
    let cal = Calendar.current
    let today = Date()
    return (0..<days).map { i in
        let date = cal.date(byAdding: .day, value: -(days - 1 - i), to: today)!
        let v = base + swing * sin(Double(i) / 3.0) + Double((i * 17) % 9) - 4
        return TrendPoint(date: date, value: max(0, v))
    }
}

#Preview("TrendChart — recovery") {
    VStack(alignment: .leading, spacing: 12) {
        Text("Recovery — 30 days").strandOverline()
        Text("Hover the line: crosshair + dot + date/value tooltip.")
            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
        TrendChart(points: sampleTrend(days: 30, base: 62, swing: 22))
    }
    .padding(28)
    .frame(width: 720, height: 340)
    .background(StrandPalette.surfaceBase)
    .preferredColorScheme(.dark)
}

#Preview("TrendChart — HRV") {
    VStack(alignment: .leading, spacing: 12) {
        Text("HRV (ms) — 30 days").strandOverline()
        Text("Hover to read each day's HRV in ms.")
            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
        TrendChart(
            points: sampleTrend(days: 30, base: 58, swing: 14),
            gradient: StrandPalette.recoveryGradient,
            valueRange: 20...100,
            showsArea: true,
            valueFormat: { "\(Int($0.rounded())) ms" }
        )
    }
    .padding(28)
    .frame(width: 720, height: 340)
    .background(StrandPalette.surfaceBase)
    .preferredColorScheme(.dark)
}
#endif
