import SwiftUI
import AppKit
import StrandDesign

/// Where a card can send the user. Most views use `AppRouter` directly; this closure stays for the few small views
/// that only need the live-strap sheet or Settings.
enum NavTarget { case today, settings, live, alarms, sleepTrends, sleepTonight }

private struct NavigateKey: EnvironmentKey {
    static let defaultValue: (NavTarget) -> Void = { _ in }
}
extension EnvironmentValues {
    var navigate: (NavTarget) -> Void {
        get { self[NavigateKey.self] }
        set { self[NavigateKey.self] = newValue }
    }
}

/// The pill's destinations, in order (⌘1–7): the day pages, then the pages that read across your data.
enum NavItem: CaseIterable, Identifiable, Hashable {
    case today, recovery, sleep, strain, scores, health, highlights
    var id: Self { self }
    var screen: Screen {
        switch self {
        case .today: return .today
        case .recovery: return .domain(.recovery)
        case .sleep: return .domain(.sleep)
        case .strain: return .domain(.strain)
        case .scores: return .scores
        case .health: return .health
        case .highlights: return .highlights
        }
    }
    /// The first item of the second group; the pill draws a divider before it.
    var startsGroup: Bool { self == .scores }
    var title: String { screen.title }
    var icon: String {
        switch self {
        case .today: return "square.grid.2x2.fill"
        case .recovery: return Domain.recovery.icon
        case .sleep: return Domain.sleep.icon
        case .strain: return Domain.strain.icon
        case .scores: return "chart.xyaxis.line"
        case .health: return "heart.text.square.fill"
        case .highlights: return "trophy.fill"
        }
    }
}

// Shell: one persistent content area with a top bar (Back, battery, Settings gear) and a floating pill. It observes
// only the router, so ~1 Hz strap updates and repository refreshes never redraw the whole window; each page and the
// battery badge subscribe to what they show. AppModel loads the repository at launch.
struct RootView: View {
    @StateObject private var router: AppRouter

    init() {
        let start = AppRouter.fixtureStart()
        let r = AppRouter(start.0)
        r.alarmsShown = start.alarms
        r.liveShown = start.live
        _router = StateObject(wrappedValue: r)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                TopBar()
                content
                    .id(router.location.screen)
                    .transition(.opacity)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(StrandPalette.surfaceBase.ignoresSafeArea())
            // Reserve room under scrolling content so the pill never covers the last card.
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 84) }
            FloatingNav()
                .padding(.bottom, 18)
        }
        .animation(StrandMotion.respecting(.easeOut(duration: 0.2)), value: router.location.screen)
        .tint(StrandPalette.accentInk)
        .environmentObject(router)
        .environment(\.navigate) { [router] target in
            switch target {
            case .today: router.select(.today)
            case .settings: router.open(.settings)
            case .live: router.showLive()
            case .alarms: router.showAlarms()
            case .sleepTrends: router.open(.domain(.sleep), mode: .trends)
            case .sleepTonight: router.open(.domain(.sleep), mode: .tonight)
            }
        }
        .sheet(isPresented: $router.liveShown) { LiveSheet { router.liveShown = false } }
        .sheet(isPresented: $router.alarmsShown) {
            AlarmsSheet { router.alarmsShown = false }.environmentObject(router)
        }
    }

    @ViewBuilder private var content: some View {
        switch router.location.screen {
        case .today: TodayView()
        case .domain(let d): DomainPage(domain: d)
        case .health: HealthPageView()
        case .scores: TrendsView()
        case .highlights: HighlightsView()
        case .settings: SettingsHub()
        }
    }
}

/// Back on the left (after the window buttons), strap battery and the Settings gear on the right, on every page.
private struct TopBar: View {
    @EnvironmentObject var router: AppRouter

    var body: some View {
        HStack(spacing: 10) {
            if let title = router.backTitle {
                Button { router.back() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
                        Text(title).font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(StrandPalette.accentInk)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(StrandPalette.accentMuted, in: Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("[", modifiers: .command)
                .help("Back to \(title) (⌘[)")
                .accessibilityLabel("Back to \(title)")
                .transition(.opacity)
            }
            Spacer()
            BatteryBadge { router.open(.settings, anchor: "strap") }
            Button { router.location.screen == .settings ? router.back() : router.open(.settings) } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(router.location.screen == .settings ? StrandPalette.accentInk : StrandPalette.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(router.location.screen == .settings ? StrandPalette.accentMuted : StrandPalette.surfaceRaised, in: Circle())
                    .overlay(Circle().strokeBorder(StrandPalette.hairline, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(",", modifiers: .command)
            .help("Settings (⌘,)")
            .accessibilityLabel("Settings")
            .accessibilityAddTraits(router.location.screen == .settings ? .isSelected : [])
        }
        // Clear of the window's close / minimise / zoom buttons (hidden title bar).
        .padding(.leading, 84).padding(.trailing, 20).padding(.top, 10)
        .frame(height: 46)
        .animation(StrandMotion.respecting(.easeOut(duration: 0.15)), value: router.backTitle)
    }
}

/// The alarm manager (next alarm, every alarm and its editor, history) as one sheet, opened from Today and Sleep.
private struct AlarmsSheet: View {
    let close: () -> Void
    var body: some View {
        AlarmsView()
            .frame(minWidth: 760, idealWidth: 860, minHeight: 640, idealHeight: 760)
            .overlay(alignment: .topTrailing) {
                Button("Done", action: close).buttonStyle(.strandSecondary).keyboardShortcut(.cancelAction).padding(16)
            }
    }
}

/// The live strap view as a contextual sheet with a single, obvious way back.
private struct LiveSheet: View {
    let close: () -> Void
    var body: some View {
        LiveView()
            .frame(minWidth: 760, minHeight: 640)
            .overlay(alignment: .topTrailing) {
                Button("Done", action: close).buttonStyle(.strandSecondary).keyboardShortcut(.cancelAction).padding(16)
            }
            .background(DismissOnOutsideClick(action: close))
    }
}

/// Closes a sheet when the user clicks its parent window (anywhere outside the sheet). The click is consumed, so it
/// never also lands on whatever is behind. Clicks in other windows and apps are left alone.
struct DismissOnOutsideClick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> Tracker { Tracker(action: action) }
    func updateNSView(_ view: Tracker, context: Context) { view.action = action }

    final class Tracker: NSView {
        var action: () -> Void
        private var monitor: Any?

        init(action: @escaping () -> Void) {
            self.action = action
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self, let parent = self.window?.sheetParent, event.window === parent else { return event }
                self.action()
                return nil
            }
        }

        private func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { removeMonitor() }
    }
}

/// Compact floating pill: seven icons in two groups (the day pages, then Scores, Health and Highlights), the active one
/// expands to show its name. Settings highlights nothing here; the gear shows it.
private struct FloatingNav: View {
    @EnvironmentObject var router: AppRouter
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(NavItem.allCases.enumerated()), id: \.element) { i, item in
                let on = item.screen == router.location.screen
                if item.startsGroup {
                    Rectangle().fill(StrandPalette.hairline).frame(width: 0.5, height: 20).padding(.horizontal, 4)
                        .accessibilityHidden(true)
                }
                Button { select(item) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item.icon).font(.system(size: 15, weight: .semibold))
                        if on { Text(item.title).font(.system(size: 13, weight: .semibold)).transition(.opacity) }
                    }
                    .foregroundStyle(on ? StrandPalette.accentInk : StrandPalette.textSecondary)
                    .padding(.horizontal, on ? 16 : 14).frame(height: 40)
                    .background {
                        if on { Capsule().fill(StrandPalette.accentMuted).matchedGeometryEffect(id: "active", in: ns) }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(on ? .isSelected : [])
                .help("\(item.title) (⌘\(i + 1))")
            }
        }
        .padding(6)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(StrandPalette.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .animation(StrandMotion.respecting(.spring(response: 0.3, dampingFraction: 0.85)), value: router.location.screen)
    }

    private func select(_ item: NavItem) {
        if item.screen != router.location.screen {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        }
        router.select(item.screen)
    }
}

/// Strap charge at the top of every screen: a battery glyph tinted by level, plus the %. Thresholds, staleness and
/// charging come from `BatteryPresentation`, the same rules as Settings and the menu bar: a stale reading is dimmed and
/// says when it was taken, and the bolt appears only when a verified source reports charging. Its own view so battery
/// updates only re-render this badge.
private struct BatteryBadge: View {
    @EnvironmentObject var live: LiveState
    let open: () -> Void

    var body: some View {
        // Re-evaluated each minute so the badge dims when a reading ages out, not only on the next packet.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let b = BatteryPresentation(live: live, now: context.date)
            Button(action: open) { chip(b) }
                .buttonStyle(.plain)
                .help(b.percent.map { "WHOOP strap battery: \($0)% · \(b.statusText)" } ?? b.statusText)
                .accessibilityLabel(b.accessibilityLabel)
                .accessibilityHint("Opens Settings")
        }
    }

    private func chip(_ b: BatteryPresentation) -> some View {
        HStack(spacing: 6) {
            Image(systemName: b.symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(b.tint)
            Text(b.valueText).font(StrandFont.number(13, weight: .bold))
                .foregroundStyle(b.percent == nil || b.stale ? StrandPalette.textTertiary : StrandPalette.textPrimary)
            if b.needsCharge {
                Text("Charge")
                    .font(StrandFont.number(10, weight: .bold))
                    .foregroundStyle(StrandPalette.statusCriticalInk)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(StrandPalette.statusCritical.opacity(0.14), in: Capsule())
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(StrandPalette.surfaceRaised, in: Capsule())
        .overlay(Capsule().strokeBorder(b.isCharging ? StrandPalette.statusPositive.opacity(0.6) : StrandPalette.hairline,
                                        lineWidth: b.isCharging ? 1 : 0.5))
        .animation(StrandMotion.respecting(StrandMotion.gentle), value: b.charge)
        .animation(StrandMotion.respecting(StrandMotion.gentle), value: b.needsCharge)
    }
}
