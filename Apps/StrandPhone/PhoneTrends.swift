import StrandAnalytics
import StrandDesign
import StrandSync
import SwiftUI
import WhoopStore

/// One metric over the kept days, prepared once per data change.
struct PhoneTrend: Identifiable {
    enum Page: String, CaseIterable, Hashable { case recovery = "Recovery", sleep = "Sleep", strain = "Strain" }
    let page: Page
    let title: String, unit: String, tint: Color
    let points: [(day: String, value: Double)]
    let range: ClosedRange<Double>
    let format: (Double) -> String
    var id: String { title }
    var average: Double? { points.isEmpty ? nil : points.reduce(0) { $0 + $1.value } / Double(points.count) }
}

struct PhoneTrendData {
    let trends: [PhoneTrend]

    init(_ index: ScoreIndex) {
        let whole = PhoneFormat.whole, one = PhoneFormat.one, hm = PhoneFormat.hm
        func trend(_ page: PhoneTrend.Page, _ title: String, _ unit: String, _ tint: Color, fixed: ClosedRange<Double>? = nil,
                   _ format: @escaping (Double) -> String, _ value: (DailySummary) -> Double?) -> PhoneTrend {
            let pts = index.days.compactMap { d in value(d).map { (day: d.day, value: $0) } }
            let lo = pts.map(\.value).min() ?? 0, hi = pts.map(\.value).max() ?? 1, pad = max((hi - lo) * 0.12, 0.5)
            return PhoneTrend(page: page, title: title, unit: unit, tint: tint, points: pts, range: fixed ?? (lo - pad)...(hi + pad), format: format)
        }
        trends = [
            trend(.recovery, "Recovery", "%", StrandPalette.recovery078, fixed: 0...100, whole) { $0.values["recovery"] },
            trend(.recovery, "Heart rate variability", "ms", StrandPalette.metricPurple, whole) { $0.values["avgHrv"] },
            trend(.recovery, "Resting heart rate", "bpm", StrandPalette.metricRose, whole) { $0.values["restingHr"] },
            trend(.recovery, "Respiratory rate", "br/min", StrandPalette.metricCyan, one) { $0.values["respRateBpm"] },
            trend(.sleep, "Time asleep", "", StrandPalette.sleepLight, hm) { $0.values["totalSleepMin"] },
            trend(.sleep, "Efficiency", "%", StrandPalette.statusPositive, whole) { $0.values["efficiency"] },
            trend(.sleep, "Deep + REM", "", StrandPalette.sleepDeep, hm) { d in d.values["deepMin"].flatMap { a in d.values["remMin"].map { a + $0 } } },
            trend(.strain, "Day strain", "", StrandPalette.strainColor(12), fixed: 0...21, one) { $0.values["strain"] },
            trend(.strain, "Active time", "", StrandPalette.zone2, hm) { $0.values["activeMin"] },
            trend(.strain, "Energy burned", "kcal", StrandPalette.metricAmber, { Int($0.rounded()).formatted() }) { $0.values["kcal"] },
            trend(.strain, "Steps", "", StrandPalette.accent, { Int($0).formatted() }) { d in d.values["stepsPartial"] == 1 ? nil : d.values["steps"] },
        ]
    }
}

/// A line over days in the shared trend style. A missing day leaves a gap; one value alone isn't a trend yet.
struct PhoneTrendLine: View {
    let points: [(String, Double)]
    let tint: Color
    let range: ClosedRange<Double>
    var height: CGFloat = 130
    let format: (Double) -> String

    var body: some View {
        TrendChart(points: points.compactMap { d, v in HighlightCalendar.date(d).map { TrendPoint(date: $0, value: v) } },
                   gradient: Gradient(colors: [tint.opacity(0.55), tint]), valueRange: range, height: height, valueFormat: format,
                   dateFormat: PhoneTrendDay.label, style: .soft, maxGap: 1.5 * 86_400)
    }
}

/// Chart dates are midnight UTC (`HighlightCalendar`), so their labels are read back in UTC.
enum PhoneTrendDay {
    private static let style: Date.FormatStyle = {
        var f = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated)
        f.timeZone = TimeZone(identifier: "UTC")!
        return f
    }()
    static func label(_ d: Date) -> String { d.formatted(style) }
}

/// Trends over the days this iPhone keeps, then the days themselves.
struct PhoneTrendsPage: View {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore
    @State private var page: PhoneTrend.Page = .recovery

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text("Trends").font(.largeTitle.bold()).foregroundStyle(StrandPalette.textPrimary).accessibilityAddTraits(.isHeader)
                if board.index.isEmpty {
                    if board.loaded { PhoneNoScore(day: PhoneDays.today, hasAny: false) }
                } else {
                    Picker("Trends for", selection: $page) { ForEach(PhoneTrend.Page.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented)
                    ForEach(nav.facts.trends(board, profile).trends.filter { $0.page == page }) { PhoneTrendCard(trend: $0) }
                    PhoneDayList(index: board.index)
                    Text("This iPhone keeps 10 days. Longer trends and your full history are in NOOP on your Mac.")
                        .font(.caption).foregroundStyle(StrandPalette.textTertiary)
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .background(PhoneBackdrop(tint: StrandPalette.accent))
    }
}

private struct PhoneTrendCard: View {
    let trend: PhoneTrend
    var body: some View {
        let t = trend, unit = t.unit.isEmpty ? "" : t.unit == "%" ? "%" : " \(t.unit)"
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(t.title).font(.headline).foregroundStyle(StrandPalette.textPrimary)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(t.average.map { t.format($0) + unit } ?? "—").font(.title3.bold().monospacedDigit())
                        .foregroundStyle(t.average == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                    Text("average of \(t.points.count) day\(t.points.count == 1 ? "" : "s")").font(.caption).foregroundStyle(StrandPalette.textTertiary)
                }
            }
            .accessibilityElement(children: .combine)
            if t.points.count >= 2 {
                PhoneTrendLine(points: t.points.map { ($0.day, $0.value) }, tint: t.tint, range: t.range) { t.format($0) + unit }
            } else {
                Text(t.points.isEmpty ? "Not recorded in these days" : "One day so far. A trend needs at least two.")
                    .font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
        }
        .phoneCard()
    }
}
