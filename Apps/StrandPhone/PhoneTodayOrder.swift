import StrandAnalytics
import StrandDesign
import StrandSync
import SwiftUI
import WhoopStore

// What `TodayOrder` needs to know, and when it is asked. The page draws the answer and watches none of this itself.

/// The clock the "now" cards read; the demo can stand at another time of day.
enum PhoneClock {
    static var now: Date {
        #if DEBUG
        if PhoneDemo.on { return PhoneDemo.now }
        #endif
        return Date()
    }
}

/// The next alarm and whether it will ring, as Today tells it.
struct PhoneAlarmGlance: Equatable {
    var ringing = false
    var next: Date?
    /// What the strap says about it; nil while no strap is connected to this iPhone.
    var delivery: AlarmReach.Strap?
    /// When an alarm was last stopped or skipped.
    var handledAt: Date?
    /// "I'm awake" can end the next alarm before it rings.
    var canSkip = false

    @MainActor init(_ alarms: AlarmController, _ collector: PhoneCollector) {
        #if DEBUG
        if let demo = PhoneDemo.alarm { self = demo; return }
        #endif
        ringing = alarms.isRinging
        next = alarms.next?.deadline
        delivery = collector.active ? alarms.next.map { alarms.strapSide(of: $0) } ?? .notYet : nil
        // Newest first.
        handledAt = alarms.history.first { $0.kind == AlarmHistoryKind.dismissal || $0.kind == AlarmHistoryKind.skipped }
            .map { Date(timeIntervalSince1970: $0.recordedAt) }
        canSkip = collector.active && alarms.canSkipNext()
    }

    init(ringing: Bool = false, next: Date?, delivery: AlarmReach.Strap?, handledAt: Date? = nil, canSkip: Bool = false) {
        self.ringing = ringing; self.next = next; self.delivery = delivery; self.handledAt = handledAt; self.canSkip = canSkip
    }

    /// Whether it will really ring: the same rule and words as on the Alarms page.
    func reach(noticesAllowed: Bool) -> AlarmReach {
        AlarmReach(collecting: delivery != nil, strap: delivery ?? .notYet, noticesAllowed: noticesAllowed)
    }
}

/// What the page itself knows about the shown day; a change asks for a new order.
struct PhoneTodayFacts: Equatable {
    let day: String
    let isNow: Bool, hasScores: Bool, healthUnusual: Bool, hasActivity: Bool
    let sleepStart: Date?, sleepEnd: Date?
    let untypedWorkoutEnd: Date?
}

/// Asks for Today's order when the page appears, NOOP returns to the screen, the day changes or something it depends on
/// changes. Never on a timer or a heartbeat: the parts in here are compared, and an unchanged state asks nothing.
struct PhoneTodayWatcher: View {
    let facts: PhoneTodayFacts
    /// The order, whether to move gently, and whether it can't wait for a scroll to end.
    let arrange: (TodayOrder.Arrangement, _ animated: Bool, _ urgent: Bool) -> Void
    @EnvironmentObject private var alarms: AlarmController
    @EnvironmentObject private var collector: PhoneCollector
    @EnvironmentObject private var stress: PhoneStressModel
    @EnvironmentObject private var sync: PhoneSyncModel
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore
    @EnvironmentObject private var nav: PhoneNav
    @Environment(\.scenePhase) private var phase

    private struct State: Equatable {
        let facts: PhoneTodayFacts
        let ringing: Bool, next: Date?, handledAt: Date?
        let strap: Bool, stressHigh: Bool, sync: Bool
    }

    var body: some View {
        let glance = PhoneAlarmGlance(alarms, collector)
        let state = State(facts: facts, ringing: glance.ringing, next: glance.next, handledAt: glance.handledAt,
                          strap: collector.needsHelp, stressHigh: stress.isHighNow, sync: sync.needsHelp)
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .onAppear { nav.rollOver(); ask(state, animated: false) }
            .onChange(of: state) { old, new in ask(new, animated: true, urgent: old.ringing != new.ringing) }
            .onChange(of: phase) { _, p in if p == .active { nav.rollOver(); ask(state, animated: true) } }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in
                nav.rollOver(); ask(state, animated: true)
            }
    }

    private func ask(_ s: State, animated: Bool, urgent: Bool = false) {
        let now = PhoneClock.now
        var i = TodayOrder.Input(now: now, timeZone: .current)
        i.isNow = s.facts.isNow; i.hasScores = s.facts.hasScores
        // The usual times don't depend on the target; the recommended bedtime does and stays unknown without one.
        let target = PhoneSleepPlan.target(board.index, now: now)
        let plan = PhoneSleepPlan.tonight(board.index, target: target ?? 480, age: profile.sleepNeedAge, alarm: s.next, now: now)
        i.usualBedMin = plan?.usualBedMin; i.usualWakeMin = plan?.usualWakeMin
        i.recommendedBedMin = target == nil ? nil : plan?.bedMin
        i.nextAlarm = s.next; i.ringing = s.ringing; i.alarmHandledAt = s.handledAt
        i.sleepStart = s.facts.sleepStart; i.sleepEnd = s.facts.sleepEnd
        i.strapNeedsHelp = s.strap; i.stressHigh = s.stressHigh; i.healthUnusual = s.facts.healthUnusual
        i.untypedWorkoutEnd = s.facts.untypedWorkoutEnd; i.hasActivity = s.facts.hasActivity
        i.syncNeedsHelp = s.sync
        arrange(TodayOrder.arrange(i), animated, urgent)
    }
}

extension PhoneSleepPlan {
    /// The target of the coming (or current) night. After midnight, before today's own exists, it is still the one set
    /// yesterday evening; a day the strap wasn't worn has none.
    static func target(_ index: ScoreIndex, now: Date) -> Double? {
        let today = PhoneDays.today
        if let t = index[today]?.values["sleepTargetMin"] { return t }
        guard index[today]?.values["totalSleepMin"] == nil,
              let eve = ScoreHistory.shift(today, by: -1, calendar: PhoneDays.cal).flatMap({ index[$0]?.values }),
              let woke = eve["sleepEndTs"], now.timeIntervalSince1970 - woke < 86_400 else { return nil }
        return eve["sleepTargetMin"]
    }
}

/// Keeps a new order back while the page is being scrolled: sections never move under the finger.
final class PhoneScrollHold {
    fileprivate(set) var scrolling = false
    var waiting: (() -> Void)?
    fileprivate func settled() { scrolling = false; waiting?(); waiting = nil }
}

extension View {
    /// Before iOS 18 a scroll can't be observed without a gesture of its own; a new order then applies at once.
    @ViewBuilder func holdsOrder(_ hold: PhoneScrollHold) -> some View {
        if #available(iOS 18, *) {
            onScrollPhaseChange { _, phase in if phase.isScrolling { hold.scrolling = true } else { hold.settled() } }
        } else {
            self
        }
    }
}
