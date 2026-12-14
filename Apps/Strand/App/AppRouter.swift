import Foundation
import SwiftUI

/// The three score domains, in the order every surface lists them (Today cards, pill, ⌘2–4, iPhone cards).
enum Domain: String, CaseIterable, Identifiable, Hashable {
    case recovery = "Recovery", sleep = "Sleep", strain = "Strain"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .recovery: return "circle.dotted.circle"
        case .sleep: return "bed.double.fill"
        case .strain: return "flame.fill"
        }
    }
}

/// Every full-window place. The pill holds Today and the three domains (⌘1–4), then the cross-domain pages Scores,
/// Health and Highlights (⌘5–7); Settings sits behind the gear (⌘,).
enum Screen: Hashable {
    case today
    case domain(Domain)
    case health, scores, highlights
    case settings

    var title: String {
        switch self {
        case .today: return "Today"
        case .domain(let d): return d.rawValue
        case .health: return "Health"
        case .scores: return "Scores"
        case .highlights: return "Highlights"
        case .settings: return "Settings"
        }
    }

    /// Pages that follow the shared selected day.
    var followsDay: Bool {
        switch self {
        case .today, .domain: return true
        default: return false
        }
    }
}

/// What a domain page shows: one day, its history, (Sleep only) the clock's upcoming night, or (Strain only) every
/// session.
enum DomainMode: String, CaseIterable, Hashable {
    case day = "Day", tonight = "Tonight", trends = "Trends", workouts = "Workouts"
    static func modes(for d: Domain) -> [DomainMode] {
        switch d {
        case .recovery: return [.day, .trends]
        case .sleep: return [.day, .tonight, .trends]
        case .strain: return [.day, .trends, .workouts]
        }
    }
    /// The switch label: Sleep's day view is a night (a night belongs to the day it ends on).
    func label(for d: Domain) -> String { self == .day && d == .sleep ? "Night" : rawValue }
}

/// One stop in the window's history: the place, the day it showed and the section to bring into view on arrival.
struct Location: Equatable {
    var screen: Screen
    /// yyyy-MM-dd; nil follows the newest day with data.
    var day: String?
    var mode: DomainMode = .day
    var anchor: String? = nil
    /// The trend window the page shows; nil = the page's own default. Carried by links between trend views.
    var range: TrendRange? = nil
}

/// Window navigation. Cross-links (`open`) remember where they came from, so Back returns to that page on the day it
/// showed; the pill and ⌘1–4 (`select`) start fresh and carry the selected day along. Nothing here reads data.
@MainActor
final class AppRouter: ObservableObject {
    @Published private(set) var location: Location
    @Published private(set) var history: [Location] = []
    /// The one alarm manager (next alarm, editor, history), shown over whichever page asked for it.
    @Published var alarmsShown = false
    @Published var liveShown = false

    static let historyLimit = 30

    init(_ start: Location = Location(screen: .today, day: nil)) { location = start }

    var day: String? { location.day }
    var canGoBack: Bool { !history.isEmpty }
    var backTitle: String? { history.last?.screen.title }

    /// The day a page shows: the picked one, else the newest with data, else today.
    func activeDay(newest: String?, now: Date = Date()) -> String { location.day ?? newest ?? Repository.dayString(now) }

    /// Picks a day on the current page (week strip, ‹ ›). Not a history step.
    func pick(day: String?) { location.day = day; location.anchor = nil }

    /// Switches Day / Tonight / Trends / Workouts on the current domain page. Not a history step.
    func show(mode: DomainMode) { location.mode = mode; location.anchor = nil }

    /// Changes the trend window on the current page. Not a history step; Back restores the window a page had.
    func show(range: TrendRange) { location.range = range }

    /// Follows a link: the current page is kept for Back. `day` nil keeps the current day.
    func open(_ screen: Screen, day: String? = nil, mode: DomainMode = .day, anchor: String? = nil, range: TrendRange? = nil) {
        alarmsShown = false
        let next = Location(screen: screen, day: day ?? location.day, mode: mode, anchor: anchor, range: range)
        guard next != location else { return }
        history.append(Location(screen: location.screen, day: location.day, mode: location.mode, range: location.range))
        if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
        location = next
    }

    /// The pill, ⌘1–7 and the gear: a fresh start at that place. The selected day carries over.
    func select(_ screen: Screen) {
        alarmsShown = false
        history = []
        guard location.screen != screen || location.mode != .day else { return }
        location = Location(screen: screen, day: location.day)
    }

    /// Back to the page (and day) the last link was followed from.
    func back() {
        guard let prev = history.popLast() else { return }
        location = prev
    }

    func showAlarms() { alarmsShown = true }
    func showLive() { liveShown = true }
}

extension AppRouter {
    /// Fixture launches (`-noop.fixture.tab`, `-noop.fixture.detail`, `-noop.fixture.day`, `-noop.fixture.mode`) pick
    /// the first page for screenshots. Older tab names map to their new homes.
    static func fixtureStart() -> (Location, alarms: Bool, live: Bool) {
        var loc = Location(screen: .today, day: LaunchMode.fixtureDay)
        var alarms = false
        switch LaunchMode.fixtureTab?.lowercased() {
        case "recovery", "vitals": loc.screen = .domain(.recovery)
        case "sleep": loc.screen = .domain(.sleep)
        case "strain", "activity": loc.screen = .domain(.strain)
        case "health": loc.screen = .health
        case "scores", "trends": loc.screen = .scores
        case "highlights": loc.screen = .highlights
        case "settings": loc.screen = .settings
        case "alarms": alarms = true
        default: break
        }
        #if os(macOS)
        if let d = LaunchMode.fixtureDetail { loc.screen = .domain(d) }
        #endif
        if let m = LaunchMode.fixtureMode.flatMap({ DomainMode(rawValue: $0.capitalized) }) { loc.mode = m }
        loc.anchor = LaunchMode.fixtureScrollTo
        // Tonight used to be a section of the Sleep day page; it is now Sleep's own view.
        if loc.anchor == "tonight" { loc.screen = .domain(.sleep); loc.mode = .tonight; loc.anchor = nil }
        return (loc, alarms, LaunchMode.fixtureLiveSheet)
    }
}
