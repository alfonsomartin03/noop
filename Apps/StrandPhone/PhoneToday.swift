import StrandAnalytics
import StrandDesign
import StrandSync
import SwiftUI
import WhoopStore

/// The day at a glance: the three scores with what explains them, the day's heart rate and tonight. Every number is shown once;
/// the pages behind the scores hold the rest. Health, strap and sync stay quiet lines until something needs attention. The
/// strap, alarm and sync parts watch their own objects, so a strap download doesn't redraw the scores.
struct PhoneTodayPage: View {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let index = board.index, day = nav.active(index), f = nav.facts.facts(day, board, profile)
        // Tonight belongs to now: it leaves when an earlier day was picked.
        let showsTonight = nav.day == nil || day == PhoneDays.today
        let unusual = !f.monitor.deviations.isEmpty
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header(day, offersStrap: !index.isEmpty && !typeSize.phoneStacks)
                PhoneRingingCard()
                PhoneStrapProblemCard()
                PhoneSyncCard()
                if !index.isEmpty { PhoneDayStrip(activeDay: day, index: index, pick: nav.pick) }
                if f.record != nil {
                    PhoneScoreSummary(facts: f, index: index)
                    PhoneStressCard(day: day)
                    if unusual { PhoneHealthCard(monitor: f.monitor) }
                    PhoneHeartRateCard(facts: f, links: (strain: { nav.open(.strain) }, live: { nav.sheet = .live }))
                } else if board.loaded {
                    PhoneNoScore(day: day, hasAny: !index.isEmpty)
                }
                if showsTonight { PhoneTonightCard() }
                VStack(spacing: 0) {
                    if f.record != nil, !unusual {
                        Button { nav.sheet = .health } label: {
                            PhoneQuietLine(symbol: "waveform.path.ecg", text: "Health · \(f.monitor.headline)") {
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.textTertiary)
                            }
                        }
                        .buttonStyle(PhonePressStyle()).accessibilityLabel("Health Monitor, \(f.monitor.headline)").accessibilityHint("Opens Health")
                    }
                    PhoneSyncFooter()
                }
                .padding(.horizontal, 4)
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .background(PhoneBackdrop(tint: f.values["recovery"].map { StrandPalette.recoveryColor($0) } ?? StrandPalette.accent))
        .modifier(PhonePullToSync())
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

/// Values outside the personal range, by name. The numbers are on the page it opens.
private struct PhoneHealthCard: View {
    let monitor: HealthMonitorSummary
    @EnvironmentObject private var nav: PhoneNav

    var body: some View {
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

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(StrandPalette.textTertiary).frame(minWidth: 22).accessibilityHidden(true)
            Text(text).multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            trailing()
        }
        .font(.footnote).foregroundStyle(StrandPalette.textSecondary)
        .frame(minHeight: 44).contentShape(Rectangle())
    }
}

private struct PhonePullToSync: ViewModifier {
    @EnvironmentObject private var sync: PhoneSyncModel
    func body(content: Content) -> some View {
        content.refreshable { if !sync.macs.isEmpty { await sync.refresh() } }
    }
}

private extension PhoneCollector {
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
    var body: some View {
        if alarms.isRinging {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Alarm ringing").font(.headline).foregroundStyle(StrandPalette.textPrimary)
                    Text("Double-tap the strap, or stop it here.").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
                Spacer(minLength: 8)
                Button("I'm up") { alarms.dismissPendingFallback() }.buttonStyle(.borderedProminent).tint(StrandPalette.accent)
            }
            .phoneCard()
        }
    }
}

/// Tonight: the recommended bed and wake times above the next alarm, as on the Mac. The times open Sleep ▸ Tonight.
struct PhoneTonightCard: View {
    /// False on Sleep ▸ Tonight itself.
    var opensSleep = true
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var alarms: AlarmController
    @EnvironmentObject private var collector: PhoneCollector
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore
    @EnvironmentObject private var nav: PhoneNav

    var body: some View {
        // The target set today; nothing is guessed before today is scored.
        let target = board.index[PhoneDays.today]?.values["sleepTargetMin"]
        VStack(alignment: .leading, spacing: 12) {
            PhoneCardHeader(title: "Tonight", symbol: "moon.stars.fill", tint: StrandPalette.lavender)
            TimelineView(.everyMinute) { t in
                if let r = PhoneSleepPlan.tonight(board.index, target: target, age: profile.sleepNeedAge, alarm: alarms.next?.deadline, now: t.date) {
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
            Divider()
            Button { nav.sheet = .alarms } label: { alarmRow }.buttonStyle(PhonePressStyle()).accessibilityHint("Opens Alarms")
        }
        .phoneCard()
    }

    private func schedule(_ r: SleepSchedule.Recommendation) -> some View {
        let row = typeSize.phoneStacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top))
        return VStack(alignment: .leading, spacing: 8) {
            row {
                time("Bed", r.bedMin, "moon.fill")
                time("Wake", r.wakeMin, r.wakeSource == .alarm ? "alarm.fill" : "sunrise.fill")
            }
            Text("\(PhoneFormat.hm(Double(r.inBedMin))) in bed for \(PhoneFormat.hm(r.targetMin)) asleep"
                 + (r.unmetMin > 0 ? " · \(PhoneFormat.hm(Double(r.unmetMin))) short" : ""))
                .font(.footnote).foregroundStyle(StrandPalette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private func time(_ label: String, _ minutes: Int, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(label, systemImage: symbol).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            Text(PhoneFormat.clock(minutes)).font(.title2.bold().monospacedDigit()).foregroundStyle(StrandPalette.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var alarmRow: some View {
        HStack(spacing: 10) {
            Image(systemName: alarms.next == nil ? "alarm" : "alarm.fill").foregroundStyle(StrandPalette.lavenderInk).frame(minWidth: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(alarms.next.map { "Alarm \($0.deadline.formatted(.dateTime.weekday(.abbreviated).hour().minute()))" } ?? "No alarm set")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
                if alarms.next != nil, !collector.active {
                    Text("Won't ring: connect the strap").font(.footnote).foregroundStyle(StrandPalette.statusWarningInk)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.textTertiary)
        }
        .frame(minHeight: 44).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

private extension PhoneSyncModel {
    /// The sync card shows while there is something to do or know: data moving, a failed try, possibly missing data or a
    /// nearly full iPhone. No Mac, or one that is just away, is normal: scores don't need it.
    var needsAttention: Bool {
        if showsProgress || lowOnSpace || (syncError != nil && !macAway) { return true }
        if let lost = storage?.possiblyLost, !lost.isEmpty { return true }
        return false
    }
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

private struct PhoneSyncCard: View {
    @EnvironmentObject private var sync: PhoneSyncModel
    @EnvironmentObject private var nav: PhoneNav
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if sync.needsAttention {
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
                        .buttonStyle(.borderedProminent).tint(StrandPalette.accent)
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
        if !sync.needsAttention {
            PhoneQuietLine(symbol: "laptopcomputer", text: sync.quietLine) {
                Button { if sync.macs.isEmpty { nav.sheet = .settings } else { Task { await sync.refresh() } } } label: {
                    Text(sync.macs.isEmpty ? "Pair" : "Sync").fontWeight(.semibold).foregroundStyle(StrandPalette.accentInk)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(Rectangle())
                }
            }
        }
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
