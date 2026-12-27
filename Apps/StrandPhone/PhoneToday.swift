import StrandAnalytics
import StrandDesign
import StrandSync
import SwiftUI
import WhoopStore

/// The day at a glance: the three score rings, then the details in the Mac's order, the day's heart rate, health and tonight. The
/// strap, alarm and sync parts watch their own objects, so a strap download doesn't redraw the scores.
struct PhoneTodayPage: View {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore

    var body: some View {
        let index = board.index, day = nav.active(index), f = nav.facts.facts(day, board, profile)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header(day)
                PhoneRingingCard()
                PhoneSyncCard()
                PhoneWeekStrip(activeDay: day, index: index, pick: nav.pick)
                if let r = f.record {
                    rings(f)
                    recovery(f); sleep(f); strain(f)
                    PhoneHeartRateCard(facts: f, usualResting: board.baseline.usual("restingHr", before: day)) { nav.sheet = .live }
                    health(f)
                    PhoneTonightCard()
                    PhoneScoredNote(record: r)
                } else {
                    if board.loaded { PhoneNoScore(day: day, hasAny: !index.isEmpty) }
                    PhoneTonightCard()
                }
                PhoneSyncFooter()
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .background(PhoneBackdrop(tint: f.values["recovery"].map { StrandPalette.recoveryColor($0) } ?? StrandPalette.accent))
        .modifier(PhonePullToSync())
    }

    private func header(_ day: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text(PhoneFormat.dayHeading(day)).font(.largeTitle.bold()).foregroundStyle(StrandPalette.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                Text(PhoneFormat.daySubheading(day))
                    .font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
            }
            Spacer(minLength: 4)
            PhoneStrapChip { nav.sheet = .strap }
            Button { nav.sheet = .settings } label: {
                Image(systemName: "gearshape.fill").font(.callout.weight(.semibold)).foregroundStyle(StrandPalette.textSecondary)
                    .frame(width: 44, height: 44).background(StrandPalette.surfaceRaised, in: Circle())
            }
            .accessibilityLabel("Settings")
        }
    }

    /// The quick summary: each ring opens its tab.
    private func rings(_ f: PhoneDayFacts) -> some View {
        let v = f.values, rec = v["recovery"], asleep = v["totalSleepMin"], share = f.sleepGoal(board.index).share, strain = v["strain"]
        return HStack(alignment: .top, spacing: 10) {
            ring(.recovery, .init(title: "Recovery", value: rec.map { "\(PhoneFormat.whole($0))%" }, fraction: (rec ?? 0) / 100,
                                  caption: rec.map(PhoneFormat.recoveryWord) ?? "No score",
                                  tint: rec.map { StrandPalette.recoveryColor($0) } ?? StrandPalette.scoreMissing))
            ring(.sleep, .init(title: "Sleep", value: share.map { "\(PhoneFormat.whole($0 * 100))%" }, fraction: share ?? 0,
                               caption: asleep.map(PhoneFormat.hm) ?? "No sleep", tint: StrandPalette.sleepLight))
            ring(.strain, .init(title: "Strain", value: strain.map(PhoneFormat.one), fraction: (strain ?? 0) / 21,
                                caption: strain.map(PhoneFormat.strainWord) ?? "No score",
                                tint: strain.map { StrandPalette.strainColor($0) } ?? StrandPalette.scoreMissing))
        }
        .phoneCard()
    }

    private func ring(_ tab: PhoneTab, _ ring: PhoneScoreRing) -> some View {
        Button { nav.tab = tab } label: { ring }.buttonStyle(PhonePressStyle()).accessibilityHint("Opens \(ring.title)")
    }

    /// The numbers behind a ring; the card opens the same tab.
    private func details(_ tab: PhoneTab, _ title: String, _ symbol: String, tint: Color, _ chips: [PhoneChip]) -> some View {
        Button { nav.tab = tab } label: {
            VStack(alignment: .leading, spacing: 12) {
                PhoneCardHeader(title: title, symbol: symbol, tint: tint, opens: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { ForEach(chips, id: \.label) { $0 } }
                    VStack(spacing: 8) { ForEach(chips, id: \.label) { $0 } }
                }
            }
            .phoneCard().accessibilityElement(children: .combine)
        }
        .buttonStyle(PhonePressStyle()).accessibilityHint("Opens \(title)")
    }

    private func recovery(_ f: PhoneDayFacts) -> some View {
        let v = f.values
        return details(.recovery, "Recovery", "heart.fill", tint: v["recovery"].map { StrandPalette.recoveryColor($0) } ?? StrandPalette.scoreMissing,
                       [.init(label: "HRV", value: v["avgHrv"].map { "\(PhoneFormat.whole($0)) ms" }, tint: StrandPalette.metricPurple),
                        .init(label: "Resting", value: v["restingHr"].map { "\(PhoneFormat.whole($0)) bpm" }, tint: StrandPalette.metricRose)])
    }

    private func strain(_ f: PhoneDayFacts) -> some View {
        let v = f.values
        return details(.strain, "Strain", "flame.fill", tint: v["strain"].map { StrandPalette.strainColor($0) } ?? StrandPalette.scoreMissing,
                       [.init(label: "Active", value: v["activeMin"].map(PhoneFormat.hm), tint: StrandPalette.zone2),
                        .init(label: "Energy", value: v["kcal"].map { "\(Int($0.rounded()).formatted()) kcal" }, tint: StrandPalette.metricAmber)])
    }

    private func sleep(_ f: PhoneDayFacts) -> some View {
        let v = f.values, asleep = v["totalSleepMin"], restorative = v["deepMin"].flatMap { d in v["remMin"].map { d + $0 } }
        return Button { nav.tab = .sleep } label: {
            VStack(alignment: .leading, spacing: 12) {
                PhoneCardHeader(title: "Sleep", symbol: "bed.double.fill", tint: StrandPalette.sleepLight, trailing: PhoneFormat.night(v), opens: true)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(asleep.map(PhoneFormat.hm) ?? "No data").font(.title.bold().monospacedDigit())
                        .foregroundStyle(asleep == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                    if asleep != nil { Text("asleep").font(.subheadline).foregroundStyle(StrandPalette.textSecondary) }
                }
                if let n = f.night, !n.stages.isEmpty {
                    Hypnogram(intervals: n.stages, height: 84, showsStageAxis: false, showsHover: false).accessibilityHidden(true)
                } else if asleep != nil {
                    SleepStageBar(deep: v["deepMin"], rem: v["remMin"], light: v["lightMin"], awake: v["awakeMin"])
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { chips(v, restorative) }
                    VStack(spacing: 8) { chips(v, restorative) }
                }
            }
            .phoneCard().accessibilityElement(children: .combine)
        }
        .buttonStyle(PhonePressStyle()).accessibilityHint("Opens Sleep")
    }

    @ViewBuilder private func chips(_ v: [String: Double], _ restorative: Double?) -> some View {
        PhoneChip(label: "Efficiency", value: v["efficiency"].map { "\(PhoneFormat.whole($0))%" }, tint: StrandPalette.statusPositive)
        PhoneChip(label: "Restorative", value: restorative.map(PhoneFormat.hm), tint: StrandPalette.sleepDeep)
    }

    private func health(_ f: PhoneDayFacts) -> some View {
        Button { nav.sheet = .health } label: {
            VStack(alignment: .leading, spacing: 6) {
                PhoneCardHeader(title: "Health Monitor", symbol: "waveform.path.ecg.rectangle.fill", tint: StrandPalette.statusPositive, opens: true)
                Text(f.monitor.headline).font(.subheadline)
                    .foregroundStyle(f.monitor.deviations.isEmpty ? StrandPalette.textSecondary : StrandPalette.statusWarningInk)
            }
            .phoneCard().accessibilityElement(children: .combine)
        }
        .buttonStyle(PhonePressStyle()).accessibilityHint("Opens Health")
    }
}

private struct PhonePullToSync: ViewModifier {
    @EnvironmentObject private var sync: PhoneSyncModel
    func body(content: Content) -> some View {
        content.refreshable { if !sync.macs.isEmpty { await sync.refresh() } }
    }
}

/// The strap's connection and battery in a small button.
private struct PhoneStrapChip: View {
    @EnvironmentObject private var collector: PhoneCollector
    let open: () -> Void

    var body: some View {
        let on = collector.live.connected, battery = on ? collector.live.batteryPct : nil
        Button(action: open) {
            HStack(spacing: 5) {
                Image(systemName: on ? "applewatch.radiowaves.left.and.right" : "applewatch.slash")
                    .foregroundStyle(on ? StrandPalette.statusPositiveInk : StrandPalette.textSecondary)
                if let battery { Text("\(Int(battery.rounded()))%").monospacedDigit().foregroundStyle(StrandPalette.textPrimary) }
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12).frame(minWidth: 44, minHeight: 44)
            .background(StrandPalette.surfaceRaised, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Strap").accessibilityValue(collector.statusLine)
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
                    Button { nav.tonight = true; nav.tab = .sleep } label: { schedule(r) }.buttonStyle(PhonePressStyle())
                        .accessibilityHint("Opens Sleep at Tonight")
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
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
            Image(systemName: alarms.next == nil ? "alarm" : "alarm.fill").foregroundStyle(StrandPalette.lavenderInk).frame(width: 26)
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
        .frame(minHeight: 36).contentShape(Rectangle()).accessibilityElement(children: .combine)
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

    var body: some View {
        if sync.needsAttention {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: !sync.showsProgress ? "exclamationmark.triangle.fill" : sync.macs.isEmpty ? "iphone" : "laptopcomputer")
                        .font(.callout.weight(.semibold)).foregroundStyle(StrandPalette.accentInk).frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sync.macs.first?.name ?? "This iPhone").font(.subheadline.weight(.semibold))
                            .foregroundStyle(StrandPalette.textPrimary).lineLimit(2)
                        if !sync.showsProgress || sync.lowOnSpace {
                            Text(sync.detail).font(.footnote).foregroundStyle(StrandPalette.textSecondary).lineLimit(3)
                        }
                    }
                    Spacer(minLength: 8)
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
            HStack(spacing: 8) {
                Image(systemName: "laptopcomputer").foregroundStyle(StrandPalette.textTertiary)
                Text(sync.quietLine).lineLimit(2)
                Spacer(minLength: 8)
                Button(sync.macs.isEmpty ? "Pair" : "Sync") {
                    if sync.macs.isEmpty { nav.sheet = .settings } else { Task { await sync.refresh() } }
                }
                .fontWeight(.semibold).foregroundStyle(StrandPalette.accentInk).frame(minWidth: 44, minHeight: 44)
            }
            .font(.footnote).foregroundStyle(StrandPalette.textSecondary)
        }
    }
}

/// Monday to Sunday with each day's recovery color. Swipe or use the arrows for other weeks.
struct PhoneWeekStrip: View {
    let activeDay: String
    let index: ScoreIndex
    let pick: (String) -> Void

    var body: some View {
        let cal = PhoneDays.cal, today = PhoneDays.today
        let week = ScoreHistory.week(containing: activeDay, calendar: cal), atEnd = (week.last ?? "") >= today
        let oldest = index.oldest ?? today, atStart = (week.first ?? "") <= oldest
        HStack(spacing: 2) {
            arrow("chevron.left", "Previous week") { shift(-7) }.opacity(atStart ? 0.3 : 1).disabled(atStart)
            ForEach(week, id: \.self) { tile($0, cal: cal, off: $0 > today || $0 < oldest) }
            arrow("chevron.right", "Next week") { shift(7) }.opacity(atEnd ? 0.3 : 1).disabled(atEnd)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { g in
            guard abs(g.translation.width) > 2 * abs(g.translation.height) else { return }
            if g.translation.width > 0 { if !atStart { shift(-7) } } else if !atEnd { shift(7) }
        })
    }

    /// The same weekday in the other week, or the nearest day this iPhone has.
    private func shift(_ delta: Int) {
        guard let day = ScoreHistory.shift(activeDay, by: delta, calendar: PhoneDays.cal) else { return }
        pick(max(min(day, PhoneDays.today), index.oldest ?? day))
    }

    private func arrow(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.caption.bold()).foregroundStyle(StrandPalette.accentInk)
                .frame(width: 24, height: 56).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }

    private func tile(_ day: String, cal: Calendar, off: Bool) -> some View {
        let date = ScoreHistory.noon(day, calendar: cal), selected = day == activeDay
        let rec = index[day]?.values["recovery"]
        return Button { pick(day) } label: {
            VStack(spacing: 4) {
                Text(date.map { cal.veryShortWeekdaySymbols[cal.component(.weekday, from: $0) - 1] } ?? "")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(selected ? Color.white : StrandPalette.textTertiary)
                Text(date.map { "\(cal.component(.day, from: $0))" } ?? "")
                    .font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(selected ? Color.white : StrandPalette.textPrimary)
                Circle().fill(rec.map { StrandPalette.recoveryColor($0) } ?? (index[day] != nil ? StrandPalette.textTertiary : .clear))
                    .frame(width: 6, height: 6)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .background(selected ? Color(red: 0, green: 0.42, blue: 0.85) : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
            .opacity(off ? 0.35 : 1)
        }
        .buttonStyle(.plain).disabled(off)
        .accessibilityLabel(date.map { $0.formatted(date: .complete, time: .omitted) } ?? day)
        .accessibilityValue(rec.map { "recovery \(PhoneFormat.whole($0)) percent" } ?? "no score")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
