import StrandDesign
import StrandSync
import SwiftUI
import WhoopStore

enum PhoneTab: String, Hashable { case today, recovery, sleep, strain, history }
enum PhoneSheet: String, Identifiable { case strap, alarms, settings; var id: String { rawValue } }

/// Where the user is: the tab, the day every page shows, and the open sheet.
@MainActor
final class PhoneNav: ObservableObject {
    @Published var tab: PhoneTab = .today
    /// The picked day; nil follows the newest scored day.
    @Published var day: String?
    @Published var sheet: PhoneSheet?

    init() {
        LaunchMode.fixtureTab.flatMap(PhoneTab.init).map { tab = $0 }
        day = LaunchMode.fixtureDay
    }

    func active(_ index: ScoreIndex) -> String { day ?? index.newest ?? PhoneDays.today }

    /// Any day up to today; today itself goes back to following the newest score.
    func pick(_ d: String) { day = d >= PhoneDays.today ? PhoneDays.today : d }

    func step(_ delta: Int, from current: String) {
        ScoreHistory.shift(current, by: delta, calendar: PhoneDays.cal).map(pick)
    }
}

/// The app's five tabs, in the Mac's order. Everything is static daily numbers the Mac sent: no samples, curves or trend
/// charts (owner display rule, docs/sprints/PHONE_MAC_ARCHIVE.md).
struct PhoneRootView: View {
    @StateObject private var nav = PhoneNav()

    var body: some View {
        TabView(selection: $nav.tab) {
            PhoneTodayPage().tabItem { Label("Today", systemImage: "square.grid.2x2.fill") }.tag(PhoneTab.today)
            PhoneRecoveryPage().tabItem { Label("Recovery", systemImage: "heart.fill") }.tag(PhoneTab.recovery)
            PhoneSleepPage().tabItem { Label("Sleep", systemImage: "bed.double.fill") }.tag(PhoneTab.sleep)
            PhoneStrainPage().tabItem { Label("Strain", systemImage: "flame.fill") }.tag(PhoneTab.strain)
            PhoneHistoryPage().tabItem { Label("History", systemImage: "calendar") }.tag(PhoneTab.history)
        }
        .tint(StrandPalette.accentInk)
        .environmentObject(nav)
        .sensoryFeedback(.selection, trigger: nav.day)
        .sheet(item: $nav.sheet) { sheet in
            switch sheet {
            case .strap: PhoneStrapView()
            case .alarms: PhoneAlarmsView()
            case .settings: PhoneSettingsView()
            }
        }
    }
}

/// The frame of the Recovery, Sleep and Strain tabs: title, day stepper, content for the day on screen.
struct PhoneDayPage<Content: View>: View {
    let title: String
    let tint: Color
    @ViewBuilder let content: (DailySummary, ScoreIndex) -> Content
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard

    var body: some View {
        let day = nav.active(board.index)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(title).font(.largeTitle.bold()).foregroundStyle(StrandPalette.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    PhoneDayStepper(day: day)
                }
                if let s = board.index[day] {
                    content(s, board.index)
                    PhoneScoredNote(summary: s)
                } else if board.loaded {
                    PhoneNoScore(day: day, hasAny: !board.index.isEmpty)
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .background(PhoneBackdrop(tint: tint))
    }
}

/// ‹ Yesterday ›: moves every page one day; tapping the name returns to the newest scored day.
struct PhoneDayStepper: View {
    let day: String
    @EnvironmentObject private var nav: PhoneNav

    var body: some View {
        HStack(spacing: 0) {
            arrow("chevron.left", "Previous day") { nav.step(-1, from: day) }
            Button { nav.day = nil } label: {
                Text(PhoneFormat.dayTitle(day)).font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
                    .lineLimit(1).fixedSize()
            }
            .accessibilityLabel(PhoneFormat.dayLong(day)).accessibilityHint("Shows the newest day")
            arrow("chevron.right", "Next day") { nav.step(1, from: day) }.disabled(day >= PhoneDays.today)
                .opacity(day >= PhoneDays.today ? 0.3 : 1)
        }
        .buttonStyle(.plain)
        .background(StrandPalette.surfaceRaised, in: Capsule())
        .overlay(Capsule().strokeBorder(StrandPalette.hairline, lineWidth: 0.5))
    }

    private func arrow(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.footnote.bold()).foregroundStyle(StrandPalette.accentInk)
                .frame(width: 40, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}

struct PhoneScoredNote: View {
    let summary: DailySummary
    var body: some View {
        Text("Scored on your Mac \(PhoneFormat.when(Date(timeIntervalSince1970: TimeInterval(summary.changedAt))))")
            .font(.caption).foregroundStyle(StrandPalette.textTertiary).frame(maxWidth: .infinity)
    }
}

/// Nothing to show for the day, and why.
struct PhoneNoScore: View {
    let day: String
    let hasAny: Bool
    @EnvironmentObject private var sync: PhoneSyncModel
    @EnvironmentObject private var nav: PhoneNav

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if hasAny {
                StrandNotice(symbol: "moon.zzz", title: "No scores for \(PhoneFormat.dayLong(day))",
                             message: "Your Mac hasn't scored this day.")
                Button("Show the newest day") { nav.day = nil }.buttonStyle(.borderedProminent).tint(StrandPalette.accent)
            } else if sync.macs.isEmpty {
                StrandNotice(symbol: "sparkles", title: "No scores yet", message: "Pair with your Mac to see the scores it calculates.")
            } else {
                StrandNotice(symbol: "sparkles", title: "No scores yet",
                             message: "They appear here after your Mac has scored a day. Pull down on Today to sync.")
            }
        }
    }
}
