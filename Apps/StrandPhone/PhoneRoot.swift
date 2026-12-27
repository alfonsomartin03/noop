import StrandAnalytics
import StrandDesign
import StrandSync
import SwiftUI
import WhoopStore

enum PhoneTab: String, Hashable { case today, trends }
/// A score's detail page, pushed on Today.
enum PhonePage: String, Hashable { case recovery, sleep, strain }
enum PhoneSheet: String, Identifiable { case strap, alarms, settings, mac, diagnostics, live, health, profile, stress, breathe; var id: String { rawValue } }

/// Where the user is: the tab, the detail page over Today, the day every page shows, and the open sheet.
@MainActor
final class PhoneNav: ObservableObject {
    @Published var tab: PhoneTab = .today
    /// The detail pages over Today, first to last; Back removes the last.
    @Published var path: [PhonePage] = []
    /// The picked day; nil follows the newest scored day.
    @Published var day: String?
    @Published var sheet: PhoneSheet?
    /// Sleep shows the upcoming night instead of the picked day; Strain shows the workout list.
    @Published var tonight = false
    @Published var workouts = false
    /// Prepared days: not published, pages read it while drawing.
    let facts = PhoneFactsCache()

    init() {
        LaunchMode.fixtureTab.map(launch)
        #if DEBUG
        if PhoneDemo.on {
            let d = UserDefaults.standard
            d.string(forKey: "noop.demo.tab").map(launch)
            sheet = d.string(forKey: "noop.demo.sheet").flatMap(PhoneSheet.init)
            tonight = d.bool(forKey: "noop.demo.second"); workouts = tonight
        }
        #endif
        day = LaunchMode.fixtureDay
        #if DEBUG
        let back = UserDefaults.standard.integer(forKey: "noop.demo.back")
        if PhoneDemo.on, back > 0 { day = ScoreHistory.shift(PhoneDays.today, by: -back, calendar: PhoneDays.cal) }
        #endif
    }

    /// A launch argument's page: a tab, or a detail page over Today.
    private func launch(_ name: String) {
        if let t = PhoneTab(rawValue: name) { tab = t } else if let p = PhonePage(rawValue: name) { path = [p] }
    }

    /// Opens a score's page at the shown day, or at its second view (Sleep ▸ Tonight, Strain ▸ Workouts).
    func open(_ page: PhonePage, second: Bool = false) {
        switch page {
        case .recovery: break
        case .sleep: tonight = second
        case .strain: workouts = second
        }
        if path.last != page { path.append(page) }
        tab = .today
    }

    /// Today's overview of one day.
    func openDay(_ d: String) { pick(d); path = []; tab = .today }

    func active(_ index: ScoreIndex) -> String { day ?? index.newest ?? PhoneDays.today }

    /// The shown day stands for now: today, or the newest day while none was picked.
    func isNow(_ shown: String) -> Bool { day == nil || shown == PhoneDays.today }

    /// Any day up to today; today itself goes back to following the newest score.
    func pick(_ d: String) { day = d >= PhoneDays.today ? PhoneDays.today : d }

    /// A new day starts at now: a day picked before it doesn't stay on screen.
    func rollOver() {
        let today = PhoneDays.today
        guard today != lastToday else { return }
        lastToday = today
        if day != nil { day = nil }
    }
    private var lastToday = PhoneDays.today

    func step(_ delta: Int, from current: String) {
        ScoreHistory.shift(current, by: delta, calendar: PhoneDays.cal).map(pick)
    }
}

/// The app's two tabs: Today, with each score's page behind it, and Trends. Scores, curves and trends come from this iPhone's own 10 days
/// (docs/sprints/PHONE_FIRST_SCORING.md).
struct PhoneRootView: View {
    @StateObject private var nav = PhoneNav()

    var body: some View {
        #if DEBUG
        if PhoneDemo.on { PhoneDemoFrame { PhoneSetupGate { tabs } } } else { PhoneSetupGate { tabs } }
        #else
        PhoneSetupGate { tabs }
        #endif
    }

    private var tabs: some View {
        TabView(selection: $nav.tab) {
            NavigationStack(path: $nav.path) {
                PhoneTodayPage()
                    .navigationTitle("Today").toolbar(.hidden, for: .navigationBar)   // the title names Back
                    .navigationDestination(for: PhonePage.self) { page in
                        switch page {
                        case .recovery: PhoneRecoveryPage()
                        case .sleep: PhoneSleepPage()
                        case .strain: PhoneStrainPage()
                        }
                    }
            }
            .tabItem { Label("Today", systemImage: "square.grid.2x2.fill") }.tag(PhoneTab.today)
            PhoneTrendsPage().tabItem { Label("Trends", systemImage: "chart.xyaxis.line") }.tag(PhoneTab.trends)
        }
        .tint(StrandPalette.accentInk)
        .sensoryFeedback(.selection, trigger: nav.day)
        .sheet(item: $nav.sheet) { sheet in
            #if DEBUG
            content(sheet).modifier(PhoneDemoMark())
            #else
            content(sheet)
            #endif
        }
        .modifier(PhoneStressRoute())
        .environmentObject(nav)
    }

    @ViewBuilder private func content(_ sheet: PhoneSheet) -> some View {
        switch sheet {
        case .strap: PhoneStrapView()
        case .alarms: PhoneAlarmsView()
        case .settings: PhoneSettingsView()
        case .mac: PhoneSettingsView(opening: .mac)
        case .diagnostics: PhoneDiagnosticsSheet()
        case .live: PhoneLiveView()
        case .health: PhoneHealthView()
        case .profile: PhoneProfileSheet()
        case .stress: PhoneStressSheet()
        case .breathe: PhoneBreatheView()
        }
    }
}

/// The profile form on its own; Settings pushes the same form.
private struct PhoneProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            PhoneProfileView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// The frame of the Recovery, Sleep and Strain pages: title, day stepper, optional view switch, content for the day.
struct PhoneDayPage<Content: View, Other: View>: View {
    let title: String
    let tint: Color
    /// The page's second view (Tonight, Workouts) and its switch; nil for a page that only shows days.
    var second: (name: String, on: Binding<Bool>)?
    @ViewBuilder let content: (PhoneDayFacts) -> Content
    @ViewBuilder let other: () -> Other
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore

    var body: some View {
        let day = nav.active(board.index), showsOther = second?.on.wrappedValue ?? false
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let second {
                    Picker("\(title) view", selection: second.on) { Text("Day").tag(false); Text(second.name).tag(true) }.pickerStyle(.segmented)
                }
                if showsOther {
                    other()
                } else {
                    let f = nav.facts.facts(day, board, profile)
                    if let r = f.record {
                        content(f)
                        PhoneScoredNote(record: r)
                    } else if board.loaded {
                        PhoneNoScore(day: day, hasAny: !board.index.isEmpty)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .background(PhoneBackdrop(tint: tint))
        .navigationTitle(title).navigationBarTitleDisplayMode(.large)
        .toolbar {
            if !showsOther { ToolbarItem(placement: .topBarTrailing) { PhoneDayStepper(day: day, oldest: board.index.oldest) } }
        }
    }
}

extension PhoneDayPage where Other == EmptyView {
    init(title: String, tint: Color, @ViewBuilder content: @escaping (PhoneDayFacts) -> Content) {
        self.init(title: title, tint: tint, second: nil, content: content, other: { EmptyView() })
    }
}

/// ‹ Yesterday ›: moves every page one day; tapping the name returns to the newest scored day.
struct PhoneDayStepper: View {
    let day: String
    /// The first day this iPhone still has; nothing to step to before it.
    let oldest: String?
    @EnvironmentObject private var nav: PhoneNav

    var body: some View {
        let atStart = oldest.map { day <= $0 } ?? true
        HStack(spacing: 0) {
            arrow("chevron.left", "Previous day") { nav.step(-1, from: day) }.disabled(atStart).opacity(atStart ? 0.3 : 1)
            Button { nav.day = nil } label: {
                Text(PhoneFormat.dayTitle(day)).font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
                    .lineLimit(1).fixedSize().frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(PhoneFormat.dayLong(day)).accessibilityHint("Shows the newest day")
            arrow("chevron.right", "Next day") { nav.step(1, from: day) }.disabled(day >= PhoneDays.today)
                .opacity(day >= PhoneDays.today ? 0.3 : 1)
        }
        .buttonStyle(.plain)
    }

    private func arrow(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.footnote.bold()).foregroundStyle(StrandPalette.accentInk)
                .frame(width: 40, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}

/// Where the day's numbers came from, and that today can still change.
struct PhoneScoredNote: View {
    let record: PhoneDay

    var body: some View {
        let when = PhoneFormat.when(Date(timeIntervalSince1970: TimeInterval(record.summary.changedAt)))
        VStack(spacing: 2) {
            Text(record.origin == .phone ? "Scored on this iPhone · \(when)" : "Scored on your Mac")
            if record.summary.day == PhoneDays.today { Text("Still updating as your strap records") }
        }
        .font(.caption).foregroundStyle(StrandPalette.textTertiary).multilineTextAlignment(.center).frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Nothing to show for the day, and why. Scores come from wearing the strap; no Mac is needed.
struct PhoneNoScore: View {
    let day: String
    let hasAny: Bool
    @EnvironmentObject private var collector: PhoneCollector
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var nav: PhoneNav

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if hasAny {
                if let oldest = board.index.oldest, day < oldest {
                    StrandNotice(symbol: "calendar", title: "\(PhoneFormat.dayLong(day)) isn't on this iPhone",
                                 message: "This iPhone keeps the last 10 days. Your full history is in NOOP on your Mac.")
                } else {
                    StrandNotice(symbol: "moon.zzz", title: "No scores for \(PhoneFormat.dayLong(day))",
                                 message: day == PhoneDays.today ? "They appear once your strap's data for today arrives."
                                                                 : "Your strap recorded nothing NOOP could score.")
                }
                Button("Show the newest day") { nav.day = nil }.buttonStyle(.borderedProminent).tint(StrandPalette.accent)
            } else {
                StrandNotice(symbol: "sparkles", title: "Your scores are building",
                             message: "Live heart rate works right away. Recovery, sleep and strain build over your next few nights of wear.")
                Button(collector.active ? "Show live heart rate" : "Connect strap") { nav.sheet = collector.active ? .live : .strap }
                    .buttonStyle(.borderedProminent).tint(StrandPalette.accent)
            }
        }
    }
}
