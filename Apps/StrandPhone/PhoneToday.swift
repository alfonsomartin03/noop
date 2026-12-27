import StrandAnalytics
import StrandDesign
import StrandSync
import SwiftUI
import UserNotifications
import WhoopStore

/// The day from top to bottom: how am I, what matters now, what happened, what's next. `TodayOrder` picks the order from the
/// wearer's own times and state; the scores always lead. Every number is shown once; the pages behind the cards hold the
/// rest. The strap, alarm, stress and sync parts watch their own objects, so a strap download doesn't redraw the scores.
struct PhoneTodayPage: View {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore
    @Environment(\.dynamicTypeSize) private var typeSize
    /// nil only until the watcher first answers, before anything is on screen.
    @State private var order: TodayOrder.Arrangement?
    @State private var hold = PhoneScrollHold()
    @State private var notSaved = false

    var body: some View {
        let index = board.index, day = nav.active(index), f = nav.facts.facts(day, board, profile)
        let isNow = nav.isNow(day)
        let untyped = isNow ? PhoneUntypedWorkout.newest(board) : nil
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header(day, offersStrap: !index.isEmpty && !typeSize.phoneStacks)
                if !index.isEmpty { PhoneDayStrip(activeDay: day, index: index, pick: nav.pick) }
                if let order {
                    ForEach(order.sections, id: \.self) { section($0, order, f, untyped) }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            .background(alignment: .top) { PhoneTodayWatcher(facts: known(f, isNow, untyped), arrange: arrange) }
        }
        .holdsOrder(hold)
        .background(PhoneBackdrop(tint: f.values["recovery"].map { StrandPalette.recoveryColor($0) } ?? StrandPalette.accent))
        .modifier(PhonePullToSync())
        .alert("Activity type not saved", isPresented: $notSaved) {} message: { Text("NOOP couldn't write to this iPhone's storage. Try again.") }
    }

    private func known(_ f: PhoneDayFacts, _ isNow: Bool, _ untyped: PhoneUntypedWorkout?) -> PhoneTodayFacts {
        let last = board.index.days.last { $0.values["sleepEndTs"] != nil }?.values
        func date(_ key: String) -> Date? { last?[key].map { Date(timeIntervalSince1970: $0) } }
        // A workout that is being asked about isn't listed a second time.
        let listed = f.workouts.contains { $0.startTs != untyped?.workout.startTs || !(untyped?.asks ?? false) }
        return PhoneTodayFacts(day: f.day, isNow: isNow, hasScores: f.record != nil, healthUnusual: !f.monitor.deviations.isEmpty,
                               hasActivity: listed, sleepStart: date("sleepStartTs"), sleepEnd: date("sleepEndTs"),
                               untypedWorkoutEnd: untyped.map { Date(timeIntervalSince1970: TimeInterval($0.workout.endTs)) })
    }

    private func arrange(_ new: TodayOrder.Arrangement, animated: Bool, urgent: Bool) {
        guard new != order else { hold.waiting = nil; return }
        let apply = {
            if animated, order != nil { withAnimation(StrandMotion.respecting(StrandMotion.gentle)) { order = new } } else { order = new }
        }
        if hold.scrolling, !urgent, order != nil { hold.waiting = apply } else { hold.waiting = nil; apply() }
    }

    @ViewBuilder private func section(_ s: TodayOrder.Section, _ order: TodayOrder.Arrangement, _ f: PhoneDayFacts,
                                      _ untyped: PhoneUntypedWorkout?) -> some View {
        switch s {
        case .ringing: PhoneRingingCard()
        case .strap: PhoneStrapProblemCard()
        case .scores:
            if f.record != nil { PhoneScoreSummary(facts: f, index: board.index) }
            else if board.loaded { PhoneNoScore(day: f.day, hasAny: !board.index.isEmpty) }
        case .alarm: PhoneTonightCard(morning: order.moment == .morning && order.alarmLeads, night: order.moment == .night)
        case .sleep: PhoneNightLine(facts: nav.facts.facts(PhoneDays.today, board, profile))
        case .workout: if let untyped { PhoneWorkoutPrompt(untyped: untyped, notSaved: $notSaved) }
        case .health: PhoneHealthCard(monitor: f.monitor)
        case .stress: PhoneStressCard(day: f.day)
        case .heartRate: PhoneHeartRateCard(facts: f, links: (strain: { nav.open(.strain) }, live: { nav.sheet = .live }))
        case .activity: PhoneWorkoutList(facts: f, title: f.day == PhoneDays.today ? "Today's workouts" : "Workouts")
        case .sync: PhoneSyncStatus()
        }
    }

    private func header(_ day: String, offersStrap: Bool) -> some View {
        let date = Text(PhoneFormat.daySubheading(day)).font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(PhoneFormat.dayHeading(day)).font(.largeTitle.bold()).foregroundStyle(StrandPalette.textPrimary)
                        .lineLimit(1).minimumScaleFactor(0.6).accessibilityAddTraits(.isHeader)
                    if !typeSize.phoneStacks { date }
                }
                Spacer(minLength: 4)
                buttons(offersStrap).dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            if typeSize.phoneStacks { date }
        }
    }

    private func buttons(_ offersStrap: Bool) -> some View {
        HStack(spacing: 10) {
            PhoneStrapChip(offersConnect: offersStrap) { nav.sheet = .strap }
            Button { nav.sheet = .settings } label: {
                Image(systemName: "gearshape.fill").font(.callout.weight(.semibold)).foregroundStyle(StrandPalette.textSecondary)
                    .frame(width: 44, height: 44).background(StrandPalette.surfaceRaised, in: Circle())
            }
            .accessibilityLabel("Settings")
        }
    }
}

/// Recovery, Sleep and Strain in one card; each opens its page.
private struct PhoneScoreSummary: View {
    let facts: PhoneDayFacts
    let index: ScoreIndex
    @EnvironmentObject private var nav: PhoneNav
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let v = facts.values, whole = PhoneFormat.whole
        let rec = v["recovery"], asleep = v["totalSleepMin"], goal = facts.sleepGoal(index), strain = v["strain"]
        let layout = typeSize.phoneStacks ? AnyLayout(VStackLayout(spacing: 20)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        layout {
            ring(.recovery, .init(title: "Recovery", value: rec.map { "\(whole($0))%" }, fraction: (rec ?? 0) / 100,
                                  caption: rec.map(PhoneFormat.recoveryWord) ?? "No score",
                                  tint: rec.map { StrandPalette.recoveryColor($0) } ?? StrandPalette.scoreMissing,
                                  facts: [.init(label: "HRV", value: v["avgHrv"].map { "\(whole($0)) ms" }, spoken: "Heart rate variability"),
                                          .init(label: "Resting", value: v["restingHr"].map { "\(whole($0)) bpm" }, spoken: "Resting heart rate")]))
            ring(.sleep, .init(title: "Sleep", value: goal.share.map { "\(whole($0 * 100))%" }, fraction: goal.share ?? 0,
                               caption: asleep == nil ? "No sleep" : goal.share == nil ? "No target yet" : goal.isTarget ? "Of your target" : "Of your usual",
                               tint: StrandPalette.sleepLight,
                               facts: [.init(label: "Asleep", value: asleep.map(PhoneFormat.hm)),
                                       .init(label: "Efficiency", value: v["efficiency"].map { "\(whole($0))%" })]))
            ring(.strain, .init(title: "Strain", value: strain.map(PhoneFormat.one), fraction: (strain ?? 0) / 21,
                                caption: strain.map(PhoneFormat.strainWord) ?? "No score",
                                tint: strain.map { StrandPalette.strainColor($0) } ?? StrandPalette.scoreMissing,
                                facts: [.init(label: "Active", value: v["activeMin"].map(PhoneFormat.hm), spoken: "Active time"),
                                        .init(label: "Energy", value: v["kcal"].map { "\(Int($0.rounded()).formatted()) kcal" })]))
        }
        .phoneCard()
    }

    private func ring(_ page: PhonePage, _ ring: PhoneScoreRing) -> some View {
        Button { nav.open(page) } label: { ring }.buttonStyle(PhonePressStyle()).accessibilityHint("Opens \(ring.title)")
    }
}

/// Values outside the personal range, by name; a quiet line while there are none. The numbers are on the page it opens.
private struct PhoneHealthCard: View {
    let monitor: HealthMonitorSummary
    @EnvironmentObject private var nav: PhoneNav

    var body: some View {
        if monitor.deviations.isEmpty { quiet } else { card }
    }

    private var quiet: some View {
        Button { nav.sheet = .health } label: {
            PhoneQuietLine(symbol: "waveform.path.ecg", text: "Health · \(monitor.headline)") {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.textTertiary)
            }
        }
        .buttonStyle(PhonePressStyle()).accessibilityLabel("Health Monitor, \(monitor.headline)").accessibilityHint("Opens Health")
    }

    private var card: some View {
        Button { nav.sheet = .health } label: {
            VStack(alignment: .leading, spacing: 8) {
                PhoneCardHeader(title: "Health Monitor", symbol: "exclamationmark.triangle.fill", tint: StrandPalette.statusWarning, opens: true)
                ForEach(monitor.deviations) { r in
                    Label("\(r.metric.title): \(r.phoneStatus.lowercased())", systemImage: r.status.symbol)
                        .font(.subheadline).foregroundStyle(StrandPalette.statusWarningInk)
                }
                Text(monitor.headline).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
            .phoneCard().accessibilityElement(children: .combine)
        }
        .buttonStyle(PhonePressStyle()).accessibilityHint("Opens Health")
    }
}

/// A status line with nothing to do about it, at the end of the page.
private struct PhoneQuietLine<Trailing: View>: View {
    let symbol: String, text: String
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(StrandPalette.textTertiary).frame(minWidth: 22).accessibilityHidden(true)
            Text(text).multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            trailing()
        }
        .font(.footnote).foregroundStyle(StrandPalette.textSecondary)
        .frame(minHeight: 44).contentShape(Rectangle())
        .padding(.horizontal, 4).padding(.vertical, typeSize.phoneStacks ? 0 : -6)   // two of them stand closer than cards
    }
}

private struct PhonePullToSync: ViewModifier {
    @EnvironmentObject private var sync: PhoneSyncModel
    func body(content: Content) -> some View {
        content.refreshable { if !sync.macs.isEmpty { await sync.refresh() } }
    }
}

extension PhoneCollector {
    /// The link can't come back by itself; just being out of reach is normal.
    var needsHelp: Bool { active && (live.bluetoothDeniedBySystem || live.pairingStale) }
}

/// The strap's connection and battery in a small button.
private struct PhoneStrapChip: View {
    @EnvironmentObject private var collector: PhoneCollector
    /// Says "Connect" while no strap is set up; false where the page already has that button.
    let offersConnect: Bool
    let open: () -> Void

    var body: some View {
        let on = collector.live.connected, battery = on ? collector.live.batteryPct : nil
        Button(action: open) {
            HStack(spacing: 5) {
                Image(systemName: on ? "applewatch.radiowaves.left.and.right" : "applewatch.slash")
                    .foregroundStyle(on ? StrandPalette.statusPositiveInk : collector.needsHelp ? StrandPalette.statusWarningInk : StrandPalette.textSecondary)
                if let battery {
                    Text("\(Int(battery.rounded()))%").monospacedDigit().foregroundStyle(StrandPalette.textPrimary)
                } else if offersConnect, !collector.active {
                    Text("Connect").foregroundStyle(StrandPalette.accentInk)
                }
            }
            .font(.footnote.weight(.semibold)).lineLimit(1).fixedSize()
            .padding(.horizontal, 12).frame(minWidth: 44, minHeight: 44)
            .background(StrandPalette.surfaceRaised, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Strap").accessibilityValue(collector.statusLine)
    }
}

/// Only while the strap link needs the wearer; Strap says what to do.
private struct PhoneStrapProblemCard: View {
    @EnvironmentObject private var collector: PhoneCollector
    @EnvironmentObject private var nav: PhoneNav

    var body: some View {
        if collector.needsHelp {
            Button { nav.sheet = .strap } label: {
                VStack(alignment: .leading, spacing: 6) {
                    PhoneCardHeader(title: "Strap", symbol: "applewatch.slash", tint: StrandPalette.statusWarning, opens: true)
                    Text("\(collector.statusLine). New data isn't arriving.").font(.subheadline).foregroundStyle(StrandPalette.statusWarningInk)
                }
                .phoneCard().accessibilityElement(children: .combine)
            }
            .buttonStyle(PhonePressStyle()).accessibilityHint("Opens Strap")
        }
    }
}

private struct PhoneRingingCard: View {
    @EnvironmentObject private var alarms: AlarmController
    @EnvironmentObject private var collector: PhoneCollector
    var body: some View {
        if PhoneAlarmGlance(alarms, collector).ringing {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Alarm ringing").font(.headline).foregroundStyle(StrandPalette.textPrimary)
                    Text("Double-tap the strap, or stop it here.").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
                Spacer(minLength: 8)
                Button("I'm up") { alarms.dismissPendingFallback() }.buttonStyle(.borderedProminent).controlSize(.large).tint(StrandPalette.accent)
            }
            .phoneCard()
        }
    }
}

/// Tonight: the recommended bed and wake times above the next alarm, as on the Mac. The times open Sleep ▸ Tonight.
/// In the morning, while an alarm is ahead or was just stopped, only the alarm.
struct PhoneTonightCard: View {
    /// False on Sleep ▸ Tonight itself.
    var opensSleep = true
    var morning = false
    /// Past the bedtime: the time left counts, not the plan.
    var night = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var alarms: AlarmController
    @EnvironmentObject private var collector: PhoneCollector
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore
    @EnvironmentObject private var nav: PhoneNav
    /// Without the strap's own alarm, this iPhone's notification is all there is.
    @State private var notificationsOff = false

    var body: some View {
        let glance = PhoneAlarmGlance(alarms, collector)
        VStack(alignment: .leading, spacing: 12) {
            if !morning {
                PhoneCardHeader(title: "Tonight", symbol: "moon.stars.fill", tint: StrandPalette.lavender)
                TimelineView(.everyMinute) { _ in times(glance.next) }
                Divider()
            }
            Button { nav.sheet = .alarms } label: { alarmRow(glance) }.buttonStyle(PhonePressStyle()).accessibilityHint("Opens Alarms")
            if morning, glance.canSkip, !glance.ringing, let next = glance.next, isAhead(next) {
                Button { alarms.skipNextAsAwake() } label: { Text("I'm up, skip this alarm").frame(maxWidth: .infinity, minHeight: 30) }
                    .buttonStyle(.bordered).tint(StrandPalette.accentInk)
            }
        }
        .phoneCard()
        .task(id: phase) {
            guard !PhoneOffline.on else { return }
            notificationsOff = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
        }
    }

    /// This morning's alarm, not the one of another day.
    private func isAhead(_ d: Date) -> Bool { d.timeIntervalSince(PhoneClock.now) < 4 * 3600 }

    @ViewBuilder private func times(_ alarm: Date?) -> some View {
        let now = PhoneClock.now, target = PhoneSleepPlan.target(board.index, now: now)
        if let r = PhoneSleepPlan.tonight(board.index, target: target, age: profile.sleepNeedAge, alarm: alarm, now: now) {
            if opensSleep {
                Button { nav.open(.sleep, second: true) } label: { schedule(r) }.buttonStyle(PhonePressStyle())
                    .accessibilityHint("Opens Sleep at Tonight")
            } else {
                schedule(r)
            }
        } else {
            Text("Bed and wake times appear after a few nights of sleep.").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
        }
    }

    private func schedule(_ r: SleepSchedule.Recommendation) -> some View {
        let row = typeSize.phoneStacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top))
        return VStack(alignment: .leading, spacing: 8) {
            row {
                time("Bed", r.bedMin, "moon.fill")
                time("Wake", r.wakeMin, r.wakeSource == .alarm ? "alarm.fill" : "sunrise.fill")
            }
            Text(summary(r)).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private func summary(_ r: SleepSchedule.Recommendation) -> String {
        if night {
            let c = PhoneDays.cal.dateComponents([.hour, .minute], from: PhoneClock.now)
            let left = ((r.wakeMin - (c.hour ?? 0) * 60 - (c.minute ?? 0)) % 1440 + 1440) % 1440
            if left < r.inBedMin { return "\(PhoneFormat.hm(Double(left))) left until you wake" }
        }
        return "\(PhoneFormat.hm(Double(r.inBedMin))) in bed for \(PhoneFormat.hm(r.targetMin)) asleep"
            + (r.unmetMin > 0 ? " · \(PhoneFormat.hm(Double(r.unmetMin))) short" : "")
    }

    private func time(_ label: String, _ minutes: Int, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(label, systemImage: symbol).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            Text(PhoneFormat.clock(minutes)).font(.title2.bold().monospacedDigit()).foregroundStyle(StrandPalette.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func alarmRow(_ g: PhoneAlarmGlance) -> some View {
        let w = words(g)
        return HStack(spacing: 10) {
            Image(systemName: g.next == nil ? "alarm" : "alarm.fill").foregroundStyle(StrandPalette.lavenderInk).frame(minWidth: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(w.title).font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
                if let d = w.detail { Text(d).font(.footnote).foregroundStyle(w.warns ? StrandPalette.statusWarningInk : StrandPalette.textSecondary) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            if g.next == nil { Text("Set").font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.accentInk) }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.textTertiary)
        }
        .frame(minHeight: 44).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    /// Whether an alarm is set and will ring, never more than NOOP has verified.
    private func words(_ g: PhoneAlarmGlance) -> (title: String, detail: String?, warns: Bool) {
        let now = PhoneClock.now
        func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
        func day(_ d: Date) -> String { d.formatted(.dateTime.weekday(.abbreviated).hour().minute()) }
        if morning, let done = g.handledAt, now.timeIntervalSince(done) < 3600, !(g.next.map(isAhead) ?? false) {
            return ("Alarm off at \(clock(done))", g.next.map { "Next: \(day($0))" } ?? "No other alarm set", false)
        }
        guard let next = g.next else { return ("No alarm set", nil, false) }
        // The next one belongs to a later night: say so before it is counted on.
        if next.timeIntervalSince(now) > 86_400 { return ("No alarm in the next 24 hours", "Next: \(day(next))", false) }
        let title = "Alarm \(morning ? clock(next) : day(next))"
        switch g.delivery {
        case .strap: return (title, "Set on your strap", false)
        case .noStrap: return (title, "Won't ring: connect the strap", true)
        case .phoneOnly:
            return notificationsOff ? (title, "Won't ring: not on your strap, and notifications are off", true)
                : (title, "Not on your strap yet: only this iPhone sounds", true)
        }
    }
}

extension PhoneSyncModel {
    /// Something to do or know: a failed try, possibly missing data or a nearly full iPhone. It moves up on Today. No Mac,
    /// or one that is just away, is normal: scores don't need it.
    var needsHelp: Bool { lowOnSpace || (syncError != nil && !macAway) || !(storage?.possiblyLost.isEmpty ?? true) }
}

private extension PhoneSyncModel {
    /// The bars show while data moves, not while NOOP only looks for a Mac that didn't answer.
    var showsProgress: Bool { strapDownloading || (!macs.isEmpty && busy && !retrying && !macAway) }
    var lowOnSpace: Bool { freeBytes.map { $0 < Self.lowSpaceBytes } ?? false }

    var detail: String {
        if lowOnSpace {
            return macs.isEmpty ? "iPhone almost full: free up space or pair your Mac, or new strap data can't be saved"
                                : "iPhone almost full: collection is at risk until your Mac takes the data"
        }
        if let lost = storage?.possiblyLost, !lost.isEmpty { return "Some data may be missing on your Mac. See Settings" }
        if syncError != nil { return "Sync didn't finish; NOOP tries again by itself. Details in Diagnostics" }
        return lastSync.map { "Synced \(PhoneFormat.when($0))" } ?? "Pull down or tap Sync"
    }

    var quietLine: String {
        guard let mac = macs.first else { return "Not paired with a Mac" }
        if macAway { return "\(mac.name) is away · your data waits here" }
        return [mac.name, lastSync.map { "Synced \(PhoneFormat.when($0))" }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The end of the page: one quiet line, or a card while data moves or something is wrong.
private struct PhoneSyncStatus: View {
    @EnvironmentObject private var sync: PhoneSyncModel
    var body: some View {
        if sync.needsHelp || sync.showsProgress { PhoneSyncCard() } else { PhoneSyncFooter() }
    }
}

private struct PhoneSyncCard: View {
    @EnvironmentObject private var sync: PhoneSyncModel
    @EnvironmentObject private var nav: PhoneNav
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let row = typeSize.phoneStacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        VStack(alignment: .leading, spacing: 12) {
            row {
                Image(systemName: !sync.showsProgress ? "exclamationmark.triangle.fill" : sync.macs.isEmpty ? "iphone" : "laptopcomputer")
                    .font(.callout.weight(.semibold)).foregroundStyle(StrandPalette.accentInk).frame(minWidth: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(sync.macs.first?.name ?? "This iPhone").font(.subheadline.weight(.semibold))
                        .foregroundStyle(StrandPalette.textPrimary).lineLimit(2)
                    if !sync.showsProgress || sync.lowOnSpace {
                        Text(sync.detail).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
                    }
                }
                if !typeSize.phoneStacks { Spacer(minLength: 8) }
                if sync.busy, sync.retrying {
                    ProgressView().accessibilityLabel("Looking for your Mac")
                } else if !sync.showsProgress {
                    Button(sync.macs.isEmpty ? "Pair" : sync.syncError != nil ? "Details" : "Sync") {
                        if sync.macs.isEmpty { nav.sheet = .settings } else if sync.syncError != nil { nav.sheet = .diagnostics }
                        else { Task { await sync.refresh() } }
                    }
                    .buttonStyle(.bordered).tint(StrandPalette.accentInk)
                }
            }
            if sync.showsProgress {
                if !sync.macs.isEmpty, !sync.macAway { PhoneSyncBar(title: "Sending to your Mac", symbol: "arrow.up", fraction: sync.progress.sending) }
                PhoneSyncBar(title: sync.progress.source == .strap ? "Receiving from your strap" : "Receiving from your Mac",
                             symbol: "arrow.down", fraction: sync.progress.receiving)
            }
        }
        .phoneCard(padding: 14)
    }
}

/// One direction of a sync: a label over a plain bar.
private struct PhoneSyncBar: View {
    let title: String, symbol: String, fraction: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(StrandPalette.textTertiary.opacity(0.25))
                    Capsule().fill(StrandPalette.accent).frame(width: g.size.width * fraction)
                }
            }
            .frame(height: 6)
            .animation(.easeOut(duration: 0.3), value: fraction)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(Int(fraction * 100)) percent")
    }
}

/// Nothing to do: one quiet line about the Mac.
private struct PhoneSyncFooter: View {
    @EnvironmentObject private var sync: PhoneSyncModel
    @EnvironmentObject private var nav: PhoneNav
    var body: some View {
        PhoneQuietLine(symbol: "laptopcomputer", text: sync.quietLine) {
            Button { if sync.macs.isEmpty { nav.sheet = .settings } else { Task { await sync.refresh() } } } label: {
                Text(sync.macs.isEmpty ? "Pair" : "Sync").fontWeight(.semibold).foregroundStyle(StrandPalette.accentInk)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(Rectangle())
            }
        }
    }
}

/// Last night in one line, in the morning: when it was and how it compares. The numbers are in the Sleep ring above.
private struct PhoneNightLine: View {
    let facts: PhoneDayFacts
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard

    var body: some View {
        if let n = facts.night {
            Button { nav.pick(facts.day); nav.open(.sleep) } label: {
                PhoneCompactRow(symbol: "bed.double.fill", tint: StrandPalette.sleepLight, title: "Your night",
                                value: "\(n.clock(n.fellAsleep)) to \(n.clock(n.wokeUp))", detail: compared)
                    .phoneCard(padding: 12)
            }
            .buttonStyle(PhonePressStyle()).accessibilityHint("Opens Sleep")
        } else {
            PhoneNightWait()
        }
    }

    private var compared: String? {
        let goal = facts.sleepGoal(board.index)
        guard let asleep = facts.values["totalSleepMin"], let minutes = goal.minutes else { return nil }
        let name = goal.isTarget ? "your target" : "your usual", gap = minutes - asleep
        return gap >= 10 ? "\(PhoneFormat.hm(gap)) short of \(name)" : gap <= -10 ? "\(PhoneFormat.hm(-gap)) more than \(name)" : "Right on \(name)"
    }
}

/// Awake, but the night hasn't reached the phone: say why instead of leaving a hole.
private struct PhoneNightWait: View {
    @EnvironmentObject private var collector: PhoneCollector
    var body: some View {
        PhoneCompactRow(symbol: "bed.double.fill", tint: StrandPalette.sleepLight, title: "Your night",
                        value: collector.live.historyBusy ? "Downloading from your strap" : "Not here yet",
                        detail: collector.live.historyBusy ? "Your scores follow in a moment"
                            : collector.live.connected ? "It appears once your strap has handed it over" : "It appears once your strap is in reach", opens: false)
            .phoneCard(padding: 12)
    }
}

/// The newest workout nobody has named.
struct PhoneUntypedWorkout {
    let day: String
    let workout: WorkoutSummary
    /// Recent enough for Today to ask about it.
    var asks: Bool {
        let since = PhoneClock.now.timeIntervalSince1970 - Double(workout.endTs)
        return since >= 0 && since < Double(TodayOrder.workoutAskMin * 60)
    }

    /// Among today's and yesterday's: a workout can end after midnight.
    @MainActor static func newest(_ board: PhoneScoreboard) -> PhoneUntypedWorkout? {
        let today = PhoneDays.today, since = ScoreHistory.shift(today, by: -1, calendar: PhoneDays.cal) ?? today
        return board.index.days.filter { $0.day >= since }
            .flatMap { d in (d.workouts ?? []).map { PhoneUntypedWorkout(day: d.day, workout: $0) } }
            .filter { ActivityType(shownAs: $0.workout.sport) == .unknown }.max { $0.workout.endTs < $1.workout.endTs }
    }

    /// The wearer's own most frequent types first, then common ones.
    @MainActor static func suggestions(_ board: PhoneScoreboard) -> [ActivityType] {
        let named = board.index.days.flatMap { $0.workouts ?? [] }.map { ActivityType(shownAs: $0.sport) }.filter { $0 != .unknown && $0 != .other }
        let counts = Dictionary(grouping: named) { $0 }.mapValues(\.count)
        let own = ActivityType.allCases.filter { counts[$0] != nil }.sorted { counts[$0]! > counts[$1]! }
        return Array((own + [.running, .strength, .cycling].filter { !own.contains($0) }).prefix(3))
    }
}

/// "What was this workout?", answered with one tap. All types are behind More.
private struct PhoneWorkoutPrompt: View {
    let untyped: PhoneUntypedWorkout
    /// Lives on the page: this card is gone by the time saving can fail.
    @Binding var notSaved: Bool
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var more = false

    var body: some View {
        let w = untyped.workout
        let layout = typeSize.phoneStacks ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                PhoneCardHeader(title: "What was this workout?", symbol: "figure.run", tint: StrandPalette.metricAmber)
                Text("\(PhoneFormat.time(Double(w.startTs), utcOffsetMin: w.utcOffsetMin.map(Double.init))) · \(PhoneFormat.hm(w.durationMin))")
                    .font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
            .accessibilityElement(children: .combine)
            layout {
                ForEach(PhoneUntypedWorkout.suggestions(board), id: \.self) { t in
                    choice(t.displayName, t.symbol) {
                        Task { notSaved = !(await board.setActivity(t, for: w, day: untyped.day)) }
                    }
                }
                choice("More", "ellipsis") { more = true }
            }
        }
        .phoneCard()
        .sheet(isPresented: $more) { PhoneWorkoutPage(workout: w, facts: nav.facts.facts(untyped.day, board, profile)) }
    }

    private func choice(_ name: String, _ symbol: String, _ pick: @escaping () -> Void) -> some View {
        let layout = typeSize.phoneStacks ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 5))
        return Button(action: pick) {
            layout {
                Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(StrandPalette.accentInk).frame(height: 22)
                Text(name).font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 4).frame(maxWidth: .infinity, minHeight: 60)
            .background(StrandPalette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PhonePressStyle())
    }
}

/// The days this iPhone keeps, each with its recovery color. Opens at the shown day; swipe for the others.
private struct PhoneDayStrip: View {
    let activeDay: String
    let index: ScoreIndex
    let pick: (String) -> Void
    @ScaledMetric(relativeTo: .body) private var scaledWidth: CGFloat = 46

    var body: some View {
        let cal = PhoneDays.cal, today = PhoneDays.today, oldest = index.oldest ?? today
        let days = ScoreHistory.lastDays(PhoneRetention.days, through: today, calendar: cal).filter { $0 >= oldest }
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) { ForEach(days, id: \.self) { tile($0, cal: cal).id($0) } }.padding(.horizontal, 16)
            }
            .padding(.horizontal, -16)   // days leave at the screen's edge, not at the page's margin
            .onAppear { proxy.scrollTo(activeDay, anchor: .center) }
            .onChange(of: activeDay) { _, d in withAnimation(StrandMotion.respecting(StrandMotion.gentle)) { proxy.scrollTo(d, anchor: .center) } }
        }
    }

    private func tile(_ day: String, cal: Calendar) -> some View {
        let date = ScoreHistory.noon(day, calendar: cal), selected = day == activeDay
        let rec = index[day]?.values["recovery"]
        return Button { pick(day) } label: {
            VStack(spacing: 4) {
                Text(date.map { cal.shortWeekdaySymbols[cal.component(.weekday, from: $0) - 1] } ?? "")
                    .font(.caption2.weight(.semibold)).foregroundStyle(selected ? Color.white : StrandPalette.textSecondary)
                Text(date.map { "\(cal.component(.day, from: $0))" } ?? "")
                    .font(.system(.body, design: .rounded).bold().monospacedDigit())
                    .foregroundStyle(selected ? Color.white : StrandPalette.textPrimary)
                Circle().fill(rec.map { StrandPalette.recoveryColor($0) } ?? (index[day] != nil ? StrandPalette.textTertiary : .clear))
                    .frame(width: 6, height: 6)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(width: max(46, scaledWidth)).padding(.vertical, 8)
            .background(selected ? Color(red: 0, green: 0.42, blue: 0.85) : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date.map { $0.formatted(date: .complete, time: .omitted) } ?? day)
        .accessibilityValue(rec.map { "recovery \(PhoneFormat.whole($0)) percent" } ?? "no score")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
