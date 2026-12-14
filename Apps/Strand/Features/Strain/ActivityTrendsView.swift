import SwiftUI
import Charts
import StrandDesign
import StrandAnalytics
import WhoopStore
import Foundation

// MARK: Activity

/// Load and movement over time: day strain, zone time and stored workouts.
struct ActivityTrendsView: View {
    @EnvironmentObject var repo: Repository
    @EnvironmentObject var profile: ProfileStore
    @State private var workouts: [WorkoutRow] = []
    @State private var loads: [DayLoadRecord] = []
    @State private var loaded = false
    var range: Binding<TrendRange>? = nil

    var body: some View {
        ActivityTrendsContent(days: repo.days, workouts: workouts, loads: loads, loaded: loaded && repo.loaded,
                              zoneScheme: profile.zoneScheme, shared: range)
            .task(id: repo.dataVersion) {
                workouts = await repo.workoutRows()
                loads = await repo.dayLoads(from: "0000-00-00", to: "9999-99-99")
                loaded = true
            }
    }
}

struct ActivityTrendsContent: View {
    let days: [DailyMetric]
    let workouts: [WorkoutRow]
    var loads: [DayLoadRecord] = []
    let loaded: Bool
    var zoneScheme: HRZoneScheme = .automatic
    @State private var localRange: TrendRange
    /// The router's window on the domain page (kept across links and Back); nil = this view's own, for renders.
    var shared: Binding<TrendRange>? = nil
    private var range: TrendRange { shared?.wrappedValue ?? localRange }
    private var rangeBinding: Binding<TrendRange> { shared ?? $localRange }

    init(days: [DailyMetric], workouts: [WorkoutRow], loads: [DayLoadRecord] = [], loaded: Bool,
         zoneScheme: HRZoneScheme = .automatic, initialRange: TrendRange = .month, shared: Binding<TrendRange>? = nil) {
        self.days = days; self.workouts = workouts; self.loads = loads; self.loaded = loaded; self.zoneScheme = zoneScheme
        _localRange = State(initialValue: initialRange)
        self.shared = shared
    }

    /// The latest day any activity source reaches.
    private var anchor: Date? {
        let latest = [days.last?.day,
                      workouts.map(\.startTs).max().map(AnalyticsEngine.dayString)].compactMap { $0 }.max()
        return latest.flatMap(TrendWindow.date)
    }

    /// Scored days inside the same window the strain chart shows.
    private func zoneWindow(_ r: TrendRange, anchor: Date?) -> [DayLoadRecord] {
        guard let n = r.days else { return loads }
        guard let anchor else { return [] }
        let cutoff = anchor.addingTimeInterval(-Double(n - 1) * 86_400)
        return loads.filter { TrendWindow.date($0.day).map { $0 >= cutoff && $0 <= anchor } ?? false }
    }

    var body: some View {
        ScreenScaffold(title: "Activity trends") {
            let anchor = self.anchor
            let strain = TrendWindow.series(days, { $0.strain }, range: range, anchor: anchor)
            let sessions = WorkoutWindow(workouts: workouts, range: range, anchor: anchor)

            if strain.points.isEmpty && workouts.isEmpty {
                ComingSoon(what: loaded ? "No activity stored yet. Day strain appears as the strap records, and workouts come with a WHOOP export imported in Settings → Sync & data."
                                        : "Loading your activity…")
            } else {
                TrendRangeBar(range: rangeBinding, sparseNote: strain.widened ? strain.caption : nil)
                summary(strain: strain, sessions: sessions)
                TrendLineCard(title: "Day strain", unit: "", series: strain, gradient: StrandPalette.strainGradient,
                              valueRange: 0...21, format: { String(format: "%.1f", $0) },
                              note: "cardiovascular load, awake time")
                ZoneTotalsCard(totals: ZoneTotals.sum(zoneWindow(strain.effective, anchor: anchor), scheme: zoneScheme),
                               range: strain.effective, custom: zoneScheme.isCustom)
                    .id("zone-totals")
                workoutsCard(sessions)
            }
        }
    }

    private func summary(strain: TrendSeries, sessions: WorkoutWindow) -> some View {
        TrendSummaryRow {
            TrendStat(label: "Average strain", value: strain.mean.map { String(format: "%.1f", $0) }, unit: "/ 21",
                      caption: strain.points.isEmpty ? "Not recorded" : "per day",
                      symbol: "flame.fill", accent: StrandPalette.zone4,
                      change: TrendWindow.change(days, { $0.strain }, series: strain, anchor: anchor, unit: "", tolerance: 0.5,
                                                 format: { String(format: "%.1f", $0) }))
            TrendStat(label: "Workouts", value: "\(sessions.rows.count)", caption: sessions.rows.isEmpty ? "None stored" : sessions.effective.subtitle,
                      symbol: "figure.run", accent: StrandPalette.statusPositive)
            TrendStat(label: "Workout time", value: sessions.rows.isEmpty ? nil : DayMath.hm(sessions.totalMinutes), caption: sessions.topActivity,
                      symbol: "stopwatch.fill", accent: StrandPalette.metricAmber)
        }
    }

    private func workoutsCard(_ sessions: WorkoutWindow) -> some View {
        TrendCard(title: "Workouts per week", caption: sessions.caption,
                  value: sessions.weeks.isEmpty ? nil : String(format: "%.1f", sessions.averagePerWeek), valueLabel: "average, active weeks",
                  accent: StrandPalette.metricAmber) {
            if sessions.weeks.count >= 2 {
                WeeklyWorkoutChart(weeks: sessions.weeks)
            } else {
                TrendEmptyChart(count: sessions.weeks.count, one: "One active week so far", none: "No sessions in this window",
                                needs: "A trend needs at least two weeks.")
            }
        } footer: {
            TrendFooter([("Sessions", "\(sessions.rows.count)"), ("Active weeks", "\(sessions.weeks.count)"),
                         ("Longest", sessions.longestMinutes.map(DayMath.hm) ?? "—")], accent: StrandPalette.metricAmber)
        }
    }
}

/// Time in Zones 1–5 over the window, from NOOP's scored awake heart-rate seconds, as one zone spectrum (the same design
/// as the Strain detail, compact). Zone 0 is left out on purpose, and unrecorded time and sleep are in no zone, so the
/// slices are shares of Zones 1–5 time, never of the whole window.
struct ZoneTotalsCard: View {
    let totals: ZoneTotals
    let range: TrendRange
    var custom = false

    private var caption: String {
        var c = "\(custom ? "Custom zones" : "Zones 1–5") · \(range.subtitle.lowercased()) · \(totals.days) scored day\(totals.days == 1 ? "" : "s")"
        if totals.unavailableDays > 0 { c += " · \(totals.unavailableDays) not in custom zones" }
        return c
    }

    var body: some View {
        TrendCard(title: "Time in heart-rate zones", caption: caption,
                  value: totals.days == 0 ? nil : DayMath.hm(Double(totals.totalS) / 60), valueLabel: "Zones 1–5 total",
                  height: 150, accent: StrandPalette.zone3) {
            if totals.days == 0 {
                TrendEmptyChart(count: 0, none: "No scored days in this window",
                                needs: "Zone time comes from days NOOP scored from the strap's heart rate.")
            } else {
                ZoneSpectrum((1...5).map { ZoneSpectrumSegment(zone: $0, seconds: totals.seconds[$0 - 1]) }, size: .compact)
            }
        } footer: {
            Text("Awake heart-rate time NOOP scored; shares are of Zones 1–5 time. Unrecorded time and sleep are in no zone; Zone 0 isn't shown.")
                .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Stored workouts in a window, by week. Only stored sessions count, so a week with no bar means none is stored.
struct WorkoutWindow {
    struct Week: Identifiable {
        let start: Date
        let count: Int
        var id: Date { start }
    }

    let rows: [WorkoutRow]
    let weeks: [Week]
    let effective: TrendRange
    let caption: String

    init(workouts: [WorkoutRow], range: TrendRange, anchor: Date?) {
        let dated = workouts.compactMap { w in TrendWindow.date(AnalyticsEngine.dayString(w.startTs)).map { (w, $0) } }
            .sorted { $0.1 < $1.1 }
        let series = TrendWindow.resolve(dated.map { TrendPoint(date: $0.1, value: 1) }, range: range, anchor: anchor)
        let first = series.points.first?.date
        let kept = dated.filter { d in first.map { d.1 >= $0 } ?? false }
        rows = kept.map(\.0)
        effective = series.effective
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        cal.firstWeekday = 2
        let grouped = Dictionary(grouping: kept) { cal.dateInterval(of: .weekOfYear, for: $0.1)?.start ?? $0.1 }
        weeks = grouped.keys.sorted().map { Week(start: $0, count: grouped[$0]!.count) }
        let unit = kept.count == 1 ? "session" : "sessions"
        caption = kept.isEmpty ? "No sessions stored" : series.widened ? "\(kept.count) \(unit) · sparse — widened to \(series.effective.name)" : "\(kept.count) \(unit) · \(range.name)"
    }

    private func minutes(_ w: WorkoutRow) -> Double { (w.durationS ?? Double(max(w.endTs - w.startTs, 0))) / 60 }
    var totalMinutes: Double { rows.map(minutes).reduce(0, +) }
    var longestMinutes: Double? { rows.map(minutes).max() }
    var averagePerWeek: Double { weeks.isEmpty ? 0 : Double(rows.count) / Double(weeks.count) }
    /// The most common activity, or a plain count when none is named.
    var topActivity: String {
        let named = rows.map(\.sport).filter { $0 != ActivityType.unknown.displayName }
        guard let top = Dictionary(grouping: named, by: { $0 }).max(by: { ($0.value.count, $1.key) < ($1.value.count, $0.key) })?.key
        else { return rows.isEmpty ? "None stored" : "Activity types not set" }
        return "Mostly \(top)"
    }
}

private struct WeeklyWorkoutChart: View {
    let weeks: [WorkoutWindow.Week]

    var body: some View {
        Chart(weeks) { w in
            BarMark(x: .value("Week", w.start, unit: .weekOfYear), y: .value("Workouts", w.count))
                .foregroundStyle(LinearGradient(colors: [StrandPalette.metricAmber, StrandPalette.metricAmber.opacity(0.55)],
                                                startPoint: .top, endPoint: .bottom))
                .cornerRadius(weeks.count > 20 ? 3 : 8, style: .continuous)
        }
        .chartXAxis {
            if weeks.count <= 6 { SoftAxis.x(at: weeks.map(\.start)) } else { SoftAxis.x(count: 4, dates: weeks.map(\.start)) }
        }
        // Bars are binned on UTC calendar days: label the axis in UTC too, or a day reads as the evening before.
        .environment(\.timeZone, TimeZone(identifier: "UTC")!)
        .chartYAxis { SoftAxis.y(count: 3) }
        .accessibilityLabel("Workouts per week")
    }
}
