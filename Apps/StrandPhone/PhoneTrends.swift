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
    /// Recorded days, today's unfinished total included.
    let points: [(day: String, value: Double)]
    let range: ClosedRange<Double>
    /// The last five days against the five before; days in progress are left out.
    let shift: TrendShift?
    /// nil where more is neither better nor worse.
    let higherIsBetter: Bool?
    let format: (Double) -> String
    var id: String { title }
    func text(_ v: Double) -> String { format(v) + (unit.isEmpty ? "" : unit == "%" ? "%" : " \(unit)") }

    /// "Better", "Worse", "Higher", "Lower" or "Steady": never a judgement where a direction has none.
    var word: String {
        switch shift?.direction {
        case nil: return "Not enough days"
        case .steady: return "Steady"
        case .up: return higherIsBetter.map { $0 ? "Better" : "Worse" } ?? "Higher"
        case .down: return higherIsBetter.map { $0 ? "Worse" : "Better" } ?? "Lower"
        }
    }
    var symbol: String {
        switch shift?.direction {
        case nil: return "hourglass"
        case .steady: return "equal"
        case .up: return "arrow.up.right"
        case .down: return "arrow.down.right"
        }
    }
    var ink: Color {
        guard let d = shift?.direction, d != .steady, let better = higherIsBetter else { return StrandPalette.textSecondary }
        return better == (d == .up) ? StrandPalette.statusPositiveInk : StrandPalette.statusWarningInk
    }
}

struct PhoneTrendData {
    let trends: [PhoneTrend]

    init(_ index: ScoreIndex, today: String) {
        let whole = PhoneFormat.whole, one = PhoneFormat.one, hm = PhoneFormat.hm, cal = PhoneDays.cal
        /// `builds`: the number grows through the day, so today's doesn't compare with whole days.
        func trend(_ page: PhoneTrend.Page, _ title: String, _ unit: String, _ tint: Color, fixed: ClosedRange<Double>? = nil, tolerance: Double,
                   better: Bool? = nil, builds: Bool = false, _ format: @escaping (Double) -> String, _ value: (DailySummary) -> Double?) -> PhoneTrend {
            let pts = index.days.compactMap { d in value(d).map { (day: d.day, value: $0) } }
            let lo = pts.map(\.value).min() ?? 0, hi = pts.map(\.value).max() ?? 1, pad = max((hi - lo) * 0.12, 0.5)
            let last = index.newest ?? today, end = builds && last == today ? ScoreHistory.shift(today, by: -1, calendar: cal) ?? last : last
            return PhoneTrend(page: page, title: title, unit: unit, tint: tint, points: pts, range: fixed ?? (lo - pad)...(hi + pad),
                              shift: TrendShift.compare(pts, through: end, tolerance: tolerance, calendar: cal), higherIsBetter: better, format: format)
        }
        trends = [
            trend(.recovery, "Recovery", "%", StrandPalette.recovery078, fixed: 0...100, tolerance: 3, better: true, whole) { $0.values["recovery"] },
            trend(.recovery, "Heart rate variability", "ms", StrandPalette.metricPurple, tolerance: 2, better: true, whole) { $0.values["avgHrv"] },
            trend(.recovery, "Resting heart rate", "bpm", StrandPalette.metricRose, tolerance: 1, better: false, whole) { $0.values["restingHr"] },
            trend(.recovery, "Respiratory rate", "br/min", StrandPalette.metricCyan, tolerance: 0.3, one) { $0.values["respRateBpm"] },
            trend(.sleep, "Time asleep", "", StrandPalette.sleepLight, tolerance: 15, hm) { $0.values["totalSleepMin"] },
            trend(.sleep, "Efficiency", "%", StrandPalette.statusPositive, tolerance: 1, better: true, whole) { $0.values["efficiency"] },
            trend(.sleep, "Deep + REM", "", StrandPalette.sleepDeep, tolerance: 10, hm) { d in d.values["deepMin"].flatMap { a in d.values["remMin"].map { a + $0 } } },
            trend(.strain, "Day strain", "", StrandPalette.strainColor(12), fixed: 0...21, tolerance: 1, builds: true, one) { $0.values["strain"] },
            trend(.strain, "Active time", "", StrandPalette.zone2, tolerance: 10, builds: true, hm) { $0.values["activeMin"] },
            trend(.strain, "Energy burned", "kcal", StrandPalette.metricAmber, tolerance: 100, builds: true, { Int($0.rounded()).formatted() }) { $0.values["kcal"] },
            trend(.strain, "Steps", "", StrandPalette.accent, tolerance: 500, builds: true, { Int($0).formatted() }) { d in d.values["stepsPartial"] == 1 ? nil : d.values["steps"] },
        ]
    }

    /// The three scores, which lead their pages.
    func main(_ page: PhoneTrend.Page) -> PhoneTrend? { trends.first { $0.page == page } }
    func others(_ page: PhoneTrend.Page) -> [PhoneTrend] { Array(trends.filter { $0.page == page }.dropFirst()) }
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

/// Trends over the days this iPhone keeps: whether things get better or worse, then each score day by day. A day opens.
struct PhoneTrendsPage: View {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore
    @State private var page: PhoneTrend.Page = .recovery

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Trends").font(.largeTitle.bold()).foregroundStyle(StrandPalette.textPrimary).accessibilityAddTraits(.isHeader)
                    Text("The last \(PhoneRetention.days) days").font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
                }
                if board.index.isEmpty {
                    if board.loaded { PhoneNoScore(day: PhoneDays.today, hasAny: false) }
                } else {
                    let data = nav.facts.trends(board, profile)
                    PhoneTrendVerdict(data: data)
                    Picker("Trends for", selection: $page) { ForEach(PhoneTrend.Page.allCases, id: \.self) { Text($0.rawValue) } }
                        .pickerStyle(.segmented).padding(.top, 8)
                    if let main = data.main(page) { PhoneDayBars(trend: main, end: board.index.newest ?? PhoneDays.today) { open($0) } }
                    let others = data.others(page)
                    PhoneMore(title: "More \(page.rawValue.lowercased()) trends", holds: others.map(\.title).formatted(.list(type: .and)).sentenceCased) {
                        ForEach(others) { PhoneTrendCard(trend: $0) }
                    }
                    .id(page)
                    if page == .strain { PhoneWorkoutsView() }
                    PhoneDayList(index: board.index).padding(.top, 8)
                    Text("Longer trends and your full history are in NOOP on your Mac.").font(.caption).foregroundStyle(StrandPalette.textTertiary)
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .background(PhoneBackdrop(tint: StrandPalette.accent))
        .onAppear(perform: showWorkouts).onChange(of: nav.workouts) { showWorkouts() }
    }

    /// Strain links here for the workouts of all days.
    private func showWorkouts() {
        guard nav.workouts else { return }
        page = .strain; nav.workouts = false
    }

    /// That day's page of the score on screen; Back leads to its overview.
    private func open(_ day: String) {
        nav.pick(day); nav.path = []
        nav.open(page == .recovery ? .recovery : page == .sleep ? .sleep : .strain)
    }
}

/// "Am I getting better or worse?" in a sentence, from recovery, with the other two scores beside it.
private struct PhoneTrendVerdict: View {
    let data: PhoneTrendData
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let half = TrendShift.halfDays
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(headline).font(.title2.bold()).foregroundStyle(StrandPalette.textPrimary)
                Text(data.trends.contains { $0.shift != nil } ? "Your last \(half) days against the \(half) before. A small or uneven change counts as steady."
                     : "Needs at least \(TrendShift.minimumDays) recorded days in each half of the last \(2 * half).")
                    .font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
            VStack(spacing: 0) {
                ForEach(PhoneTrend.Page.allCases, id: \.self) { p in
                    if let t = data.main(p) { Divider(); row(p, t) }
                }
            }
        }
        .phoneCard()
    }

    private var headline: String {
        switch data.main(.recovery)?.shift?.direction {
        case .up: return "Your recovery is getting better"
        case .down: return "Your recovery is getting worse"
        case .steady: return "Your recovery is holding steady"
        case nil: return "Too early to see a trend"
        }
    }

    private func row(_ page: PhoneTrend.Page, _ t: PhoneTrend) -> some View {
        let stacks = typeSize.phoneStacks
        let layout = stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(page.rawValue).foregroundStyle(StrandPalette.textSecondary)
            if !stacks { Spacer(minLength: 8) }
            if let s = t.shift {
                Text("\(t.text(s.earlier)) → \(t.text(s.recent))").monospacedDigit().foregroundStyle(StrandPalette.textPrimary)
                    .accessibilityLabel("from \(t.text(s.earlier)) to \(t.text(s.recent))")
            }
            Label(t.word, systemImage: t.symbol).fontWeight(.semibold).foregroundStyle(t.ink).labelStyle(PhoneTightLabel())
                .frame(minWidth: stacks || t.shift == nil ? nil : 78, alignment: stacks ? .leading : .trailing)
        }
        .font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10).accessibilityElement(children: .combine)
    }
}

private struct PhoneTightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon.font(.caption.weight(.bold)); configuration.title }
    }
}

/// A score as one bar per day, with the average of each half as a line. A tap opens the day; a day without a value keeps its place.
private struct PhoneDayBars: View {
    let trend: PhoneTrend
    let end: String
    let open: (String) -> Void
    private static let height: CGFloat = 150

    var body: some View {
        let half = TrendShift.halfDays, days = ScoreHistory.lastDays(2 * half, through: end, calendar: PhoneDays.cal), today = PhoneDays.today
        let values = Dictionary(trend.points.map { ($0.day, $0.value) }, uniquingKeysWith: { $1 })
        let top = trend.page == .sleep ? max(trend.range.upperBound, 60) : trend.range.upperBound
        // Strain grows until the day ends; a night is over.
        let building = trend.page == .strain && values[today] != nil && days.last == today
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(trend.page.rawValue) by day").font(.headline).foregroundStyle(StrandPalette.textPrimary).accessibilityAddTraits(.isHeader)
                Text("Tap a day to open it").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(days, id: \.self) { d in
                    Button { open(d) } label: { column(d, values[d], top, building && d == today) }.buttonStyle(PhonePressStyle())
                        .accessibilityLabel(PhoneFormat.dayLong(d))
                        .accessibilityValue(values[d].map { trend.text($0) + (building && d == today ? " so far" : "") } ?? "no value")
                        .accessibilityHint("Opens this day")
                }
            }
            .overlay(alignment: .top) { averages(top).frame(height: Self.height).allowsHitTesting(false) }
            if trend.shift != nil {
                Text("Dashed: the average of each half" + (building ? ". Today is still being counted and left out of it." : "."))
                    .font(.caption).foregroundStyle(StrandPalette.textTertiary)
            }
        }
        .phoneCard(padding: 14)
    }

    private func column(_ day: String, _ value: Double?, _ top: Double, _ building: Bool) -> some View {
        let date = ScoreHistory.noon(day, calendar: PhoneDays.cal)
        return VStack(spacing: 6) {
            ZStack(alignment: .bottom) {
                Color.clear
                if let value {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(tint(value).opacity(building ? 0.4 : 1))
                        .frame(height: max(3, Self.height * min(1, value / top)))
                } else {
                    Text("—").font(.caption).foregroundStyle(StrandPalette.textTertiary)
                }
            }
            .frame(height: Self.height).padding(.horizontal, 5)
            VStack(spacing: 0) {
                Text(date?.formatted(.dateTime.weekday(.narrow)) ?? "").foregroundStyle(StrandPalette.textTertiary)
                Text(date?.formatted(.dateTime.day()) ?? "").fontWeight(.semibold).foregroundStyle(StrandPalette.textSecondary)
            }
            .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7).dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
        .frame(maxWidth: .infinity).contentShape(Rectangle())
    }

    private func tint(_ v: Double) -> Color {
        switch trend.page {
        case .recovery: return StrandPalette.recoveryColor(v)
        case .sleep: return trend.tint
        case .strain: return StrandPalette.strainColor(v)
        }
    }

    /// Each half's average across its own days. With today left out, the halves end a day earlier.
    @ViewBuilder private func averages(_ top: Double) -> some View {
        if let s = trend.shift {
            let back = trend.page == .strain && end == PhoneDays.today ? 1 : 0
            Canvas { ctx, size in
                let w = size.width / CGFloat(2 * TrendShift.halfDays), mid = CGFloat(TrendShift.halfDays - back) * w
                for (v, from, to) in [(s.earlier, 0, mid), (s.recent, mid, size.width - CGFloat(back) * w)] {
                    let y = size.height * (1 - min(1, v / top))
                    var p = Path(); p.move(to: CGPoint(x: from + 3, y: y)); p.addLine(to: CGPoint(x: to - 3, y: y))
                    ctx.stroke(p, with: .color(StrandPalette.textPrimary), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 5]))
                }
            }
            .accessibilityHidden(true)
        }
    }
}

private struct PhoneTrendCard: View {
    let trend: PhoneTrend
    var body: some View {
        let t = trend
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(t.title).font(.headline).foregroundStyle(StrandPalette.textPrimary)
                HStack(spacing: 8) {
                    if let s = t.shift {
                        Text("\(t.text(s.earlier)) → \(t.text(s.recent))").monospacedDigit().foregroundStyle(StrandPalette.textPrimary)
                            .accessibilityLabel("from \(t.text(s.earlier)) to \(t.text(s.recent))")
                    }
                    Label(t.word, systemImage: t.symbol).fontWeight(.semibold).foregroundStyle(t.ink).labelStyle(PhoneTightLabel())
                }
                .font(.subheadline)
            }
            .accessibilityElement(children: .combine)
            if t.points.count >= 2 {
                PhoneTrendLine(points: t.points.map { ($0.day, $0.value) }, tint: t.tint, range: t.range, format: t.text)
            } else {
                Text(t.points.isEmpty ? "Not recorded in these days" : "One day so far. A trend needs at least two.")
                    .font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
        }
        .phoneCard()
    }
}
