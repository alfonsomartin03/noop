import SwiftUI
import StrandDesign
import StrandAnalytics
import WhoopStore

// MARK: - Domain pages
//
// Recovery, Sleep and Strain each own one page: the selected day first (score, then supporting values, then actions),
// its history one switch away. Sleep also owns Tonight, the clock's upcoming night, as its own view so the selected night
// and tonight's plan never share a page. The day is the router's shared selected day, so Today, the three domains and Back all
// agree on it. History views load only when their switch is on: opening Today or a Day view never reads all history.

struct DomainPage: View {
    let domain: Domain
    @EnvironmentObject var router: AppRouter
    @EnvironmentObject var repo: Repository

    private var day: String { router.activeDay(newest: repo.today?.day) }
    private var mode: DomainMode {
        DomainMode.modes(for: domain).contains(router.location.mode) ? router.location.mode : .day
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                switch mode {
                case .day: dayView
                case .tonight: SleepTonightPage()
                case .trends: trendsView
                case .workouts: WorkoutsView()
                }
            }
            .environment(\.screenEmbedded, true)
        }
    }

    // Title, view switch, then (Day only) the date it shows; Tonight names its night itself.
    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 16) {
                Text(domain.rawValue).font(.system(size: 30, weight: .bold)).tracking(-0.4)
                    .foregroundStyle(StrandPalette.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                SegmentedPillControl(DomainMode.modes(for: domain),
                                     selection: Binding(get: { mode }, set: { router.show(mode: $0) }),
                                     title: "\(domain.rawValue) view", controlSize: .small) { $0.label(for: domain) }
                    .fixedSize()
            }
            if mode == .day {
                DayStepper(day: day, newest: repo.today?.day) { router.pick(day: $0) }
            }
        }
        .padding(.horizontal, NoopMetrics.screenPadding).padding(.top, 6).padding(.bottom, 4)
        .frame(maxWidth: NoopMetrics.contentMaxWidth, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var dayView: some View {
        switch domain {
        case .recovery: RecoveryDayPage(day: day)
        case .sleep: SleepDayPage(day: day)
        case .strain: StrainDayPage(day: day)
        }
    }

    /// The trend window lives in the router, so a link from Scores keeps its window and Back restores it.
    private var range: Binding<TrendRange> {
        Binding(get: { router.location.range ?? .month }, set: { router.show(range: $0) })
    }

    @ViewBuilder private var trendsView: some View {
        switch domain {
        case .recovery: VitalsTrendsView(range: range)
        case .sleep: SleepTrendsView(range: range)
        case .strain: ActivityTrendsView(range: range)
        }
    }
}

// MARK: Day pages

private struct RecoveryDayPage: View {
    let day: String
    @EnvironmentObject var router: AppRouter
    @EnvironmentObject var repo: Repository

    var body: some View {
        ScreenScaffold(title: "Recovery", anchor: router.location.anchor) {
            // The vital tiles carry the Health Monitor as that morning would have read it (only nights up to `day`).
            RecoveryDetailView(day: repo.metric(day), days: repo.days, official: repo.isOfficial(day),
                               openSleep: { router.open(.domain(.sleep), day: day) })
        }
    }
}

private struct SleepDayPage: View {
    let day: String
    @EnvironmentObject var router: AppRouter
    @EnvironmentObject var repo: Repository

    var body: some View {
        ScreenScaffold(title: "Sleep", anchor: router.location.anchor) {
            SectionHeader(DayKey.nightName(day), trailing: day == repo.today?.day ? "Last night" : nil)
            SleepDetailView(day: repo.metric(day), days: repo.days)
        }
    }
}

/// Sleep ▸ Tonight: the clock's upcoming night (target, debt, bed and wake times, next alarm) and the recent sessions to
/// correct. Nothing here follows the selected day.
private struct SleepTonightPage: View {
    var body: some View {
        ScreenScaffold(title: "Tonight") {
            TonightSection()
            SleepSessionsCard()
        }
    }
}

private struct StrainDayPage: View {
    let day: String
    @EnvironmentObject var router: AppRouter
    @EnvironmentObject var repo: Repository

    var body: some View {
        ScreenScaffold(title: "Strain", anchor: router.location.anchor) {
            StrainDetailView(day: repo.metric(day), dayKey: day, days: repo.days,
                             openZoneSettings: { router.open(.settings, anchor: "zone-editor") })
        }
    }
}

/// The upcoming night, always dated by the clock (never by the selected day): target and debt, recommended bed and
/// wake times, and the next alarm, which opens the same alarm manager as Today.
struct TonightSection: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                Text(DayKey.tonightTitle(now: ctx.date))
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary)
                    .accessibilityLabel("Tonight, \(DayKey.tonightTitle(now: ctx.date))")
                TonightSleepCard(openSleep: nil)
                SleepPlanRow()
            }
        }
        .id("tonight")
    }
}

// MARK: Day stepper

/// "‹ Tuesday, 1 December ›" with a jump back to the newest day. ⌘← / ⌘→ step a day.
struct DayStepper: View {
    let day: String
    let newest: String?
    let pick: (String?) -> Void

    private var today: String { Repository.dayString(Date()) }

    var body: some View {
        HStack(spacing: 8) {
            step("chevron.left", "Previous day", -1).keyboardShortcut(.leftArrow, modifiers: .command)
            Text(DayKey.long(day))
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary)
                .monospacedDigit()
                .accessibilityLabel("Showing \(DayKey.long(day))")
            step("chevron.right", "Next day", 1)
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(day >= today)
                .opacity(day >= today ? 0.3 : 1)
            if let newest, day != newest {
                Button("Latest") { pick(nil) }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(StrandPalette.accentInk)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(StrandPalette.accentMuted, in: Capsule())
                    .help("Go to the newest day with data")
            }
        }
    }

    private func step(_ symbol: String, _ label: String, _ delta: Int) -> some View {
        Button {
            if let d = DayKey.shift(day, by: delta) { pick(min(d, today)) }
        } label: {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold))
                .foregroundStyle(StrandPalette.accentInk).frame(width: 26, height: 26)
                .background(StrandPalette.surfaceRaised, in: Circle())
                .overlay(Circle().strokeBorder(StrandPalette.hairline, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help("\(label) (⌘\(delta < 0 ? "←" : "→"))")
    }
}

/// Local calendar-day keys (yyyy-MM-dd, the `Repository.dayString` keying) and their labels. A key is a date, not an
/// instant, so it is read and written in UTC: neither DST nor a time-zone change can skip, repeat or relabel one.
enum DayKey {
    static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; c.firstWeekday = 2; return c
    }()
    private static let parser: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = utc.timeZone; f.dateFormat = "yyyy-MM-dd"; return f
    }()

    /// Midnight UTC of the date; only for `utc` calendar arithmetic and labels.
    static func date(_ day: String) -> Date? { parser.date(from: day) }
    static func string(_ date: Date) -> String { parser.string(from: date) }

    static func shift(_ day: String, by n: Int) -> String? {
        date(day).flatMap { utc.date(byAdding: .day, value: n, to: $0) }.map(string)
    }

    /// The seven days (Monday first) of the week containing `day`.
    static func week(containing day: String) -> [String] {
        guard let d = date(day), let start = utc.dateInterval(of: .weekOfYear, for: d)?.start else { return [] }
        return (0..<7).compactMap { utc.date(byAdding: .day, value: $0, to: start) }.map(string)
    }

    /// "Tuesday, 1 December"
    static func long(_ day: String) -> String {
        guard let d = date(day) else { return day }
        return d.formatted(style(.dateTime.weekday(.wide).day().month(.wide), utc.timeZone))
    }

    /// A night belongs to the day it ends on: "Mon 30 Nov → Tue 1 Dec".
    static func nightName(_ day: String) -> String {
        guard let end = date(day), let start = utc.date(byAdding: .day, value: -1, to: end) else { return day }
        return "\(short(start, utc.timeZone)) → \(short(end, utc.timeZone))"
    }

    /// The upcoming night from the wearer's clock: "Thu 3 Dec → Fri 4 Dec".
    static func tonightTitle(now: Date) -> String {
        var cal = utc
        cal.timeZone = ZoneTimeline.shared.zone(at: Int(now.timeIntervalSince1970))
        guard let next = cal.date(byAdding: .day, value: 1, to: now) else { return short(now, cal.timeZone) }
        return "\(short(now, cal.timeZone)) → \(short(next, cal.timeZone))"
    }

    private static func short(_ d: Date, _ zone: TimeZone) -> String {
        d.formatted(style(.dateTime.weekday(.abbreviated).day().month(.abbreviated), zone))
    }

    private static func style(_ s: Date.FormatStyle, _ zone: TimeZone) -> Date.FormatStyle { var s = s; s.timeZone = zone; return s }
}
