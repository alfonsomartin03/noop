import StrandAnalytics
import StrandDesign
import StrandSync
import SwiftUI
import WhoopStore

/// The day at a glance: three scores, last night's vitals against your usual, sleep, activity, then tonight. The strap,
/// alarm and sync parts watch their own objects, so a strap download doesn't redraw the scores.
struct PhoneTodayPage: View {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard

    var body: some View {
        let index = board.index, day = nav.active(index), s = index[day]
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header(day)
                PhoneRingingCard()
                PhoneSyncCard()
                PhoneWeekStrip(activeDay: day, index: index, pick: nav.pick)
                if let s {
                    scores(s)
                    vitals(s, index)
                    Button { nav.tab = .sleep } label: { PhoneSleepCard(values: s.values) }.buttonStyle(PhonePressStyle())
                    Button { nav.tab = .strain } label: { activity(s) }.buttonStyle(PhonePressStyle())
                } else if board.loaded {
                    PhoneNoScore(day: day, hasAny: !index.isEmpty)
                }
                PhoneTonightCard(target: index.newest.flatMap { index[$0]?.values["sleepTargetMin"] })
                if let s { PhoneScoredNote(summary: s) }
                PhoneSyncFooter()
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .background(PhoneBackdrop(tint: s?.values["recovery"].map { StrandPalette.recoveryColor($0) } ?? StrandPalette.accent))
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

    private func scores(_ s: DailySummary) -> some View {
        let v = s.values, rec = v["recovery"], asleep = v["totalSleepMin"], perf = v["sleepPerformance"], strain = v["strain"]
        return HStack(alignment: .top, spacing: 10) {
            ring(.recovery) {
                PhoneScoreRing(title: "Recovery", value: rec.map { "\(PhoneFormat.whole($0))%" }, fraction: (rec ?? 0) / 100,
                               caption: rec.map(PhoneFormat.recoveryWord) ?? "No score",
                               tint: rec.map { StrandPalette.recoveryColor($0) } ?? StrandPalette.scoreMissing)
            }
            ring(.sleep) {
                PhoneScoreRing(title: "Sleep", value: perf.map { "\(PhoneFormat.whole($0))%" }, fraction: (perf ?? 0) / 100,
                               caption: asleep.map(PhoneFormat.hm) ?? "No sleep", tint: StrandPalette.sleepLight)
            }
            ring(.strain) {
                PhoneScoreRing(title: "Strain", value: strain.map(PhoneFormat.one), fraction: (strain ?? 0) / 21,
                               caption: strain.map(PhoneFormat.strainWord) ?? "No score",
                               tint: strain.map { StrandPalette.strainColor($0) } ?? StrandPalette.scoreMissing)
            }
        }
        .phoneCard()
    }

    private func ring<R: View>(_ tab: PhoneTab, @ViewBuilder _ label: () -> R) -> some View {
        Button { nav.tab = tab } label: { label() }.buttonStyle(PhonePressStyle())
    }

    private func vitals(_ s: DailySummary, _ index: ScoreIndex) -> some View {
        Button { nav.tab = .recovery } label: {
            PhoneTiles {
                PhoneVitalTile(vital: .hrv, day: s, index: index)
                PhoneVitalTile(vital: .restingHr, day: s, index: index)
                PhoneVitalTile(vital: .respiration, day: s, index: index)
                PhoneSkinTempTile(day: s)
            }
        }
        .buttonStyle(PhonePressStyle())
        .accessibilityHint("Opens Recovery")
    }

    private func activity(_ s: DailySummary) -> some View {
        let v = s.values
        let facts = [v["activeMin"].map { "\(PhoneFormat.hm($0)) active" }, v["kcal"].map { "\(Int($0).formatted()) kcal" }]
            .compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 8) {
            PhoneCardHeader(title: "Activity", symbol: "figure.run", tint: StrandPalette.sleepAwake,
                            trailing: facts.isEmpty ? nil : facts, opens: true)
            if let ws = s.workouts, !ws.isEmpty {
                ForEach(Array(ws.enumerated()), id: \.offset) { _, w in PhoneWorkoutRow(workout: w) }
            } else {
                Text(s.workouts == nil ? "Activity details appear after your Mac sends them." : "No activities this day.")
                    .font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
            }
        }
        .phoneCard()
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

/// Tonight's sleep target and the next alarm; opens the alarms.
private struct PhoneTonightCard: View {
    let target: Double?
    @EnvironmentObject private var alarms: AlarmController
    @EnvironmentObject private var collector: PhoneCollector
    @EnvironmentObject private var nav: PhoneNav

    var body: some View {
        Button { nav.sheet = .alarms } label: {
            VStack(alignment: .leading, spacing: 12) {
                PhoneCardHeader(title: "Tonight", symbol: "moon.stars.fill", tint: StrandPalette.lavender, opens: true)
                HStack(alignment: .top) {
                    fact(target.map(PhoneFormat.hm) ?? "—", "sleep target")
                    fact(alarms.next.map { $0.deadline.formatted(date: .omitted, time: .shortened) } ?? "Off", alarmNote)
                }
            }
            .phoneCard()
        }
        .buttonStyle(PhonePressStyle())
        .accessibilityHint("Opens Alarms")
    }

    private var alarmNote: String {
        guard let n = alarms.next else { return "no alarm set" }
        return collector.active ? "alarm, \(n.deadline.formatted(.dateTime.weekday(.wide)))" : "won't ring: connect the strap"
    }

    private func fact(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(.title2, design: .rounded).bold().monospacedDigit()).foregroundStyle(StrandPalette.textPrimary)
            Text(label).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private extension PhoneSyncModel {
    /// The sync card shows while there is something to do or know: not paired, syncing, a failed try, data waiting for
    /// the Mac, possibly missing data or a nearly full iPhone.
    var needsAttention: Bool {
        if macs.isEmpty || busy || strapDownloading || syncError != nil || lowOnSpace { return true }
        if let lost = storage?.possiblyLost, !lost.isEmpty { return true }
        return PhoneFormat.waiting(pending) != nil
    }
    /// The bars show while data moves, not while NOOP only looks for a Mac that didn't answer.
    var showsProgress: Bool { !macs.isEmpty && ((busy && !retrying) || strapDownloading) }
    var lowOnSpace: Bool { freeBytes.map { $0 < Self.lowSpaceBytes } ?? false }

    var detail: String {
        if lowOnSpace { return "iPhone almost full: collection is at risk until your Mac takes the data" }
        if macs.isEmpty { return "Pair to get your scores" }
        if let lost = storage?.possiblyLost, !lost.isEmpty { return "Some data may be missing on your Mac — see Settings" }
        var parts: [String] = []
        if syncError != nil { parts.append(retrying || !busy ? "Sync didn't finish; NOOP tries again by itself. Details in Settings" : "Syncing") }
        if let last = lastSync { parts.append("Synced \(PhoneFormat.when(last))") }
        if syncError == nil, pending.rows > 0 { parts.append("New data for your Mac") }
        return parts.isEmpty ? "Pull down or tap Sync" : parts.joined(separator: " · ")
    }
}

private struct PhoneSyncCard: View {
    @EnvironmentObject private var sync: PhoneSyncModel
    @EnvironmentObject private var nav: PhoneNav

    var body: some View {
        if sync.needsAttention {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: sync.syncError != nil && !sync.showsProgress ? "exclamationmark.triangle.fill" : "laptopcomputer")
                        .font(.callout.weight(.semibold)).foregroundStyle(StrandPalette.accentInk).frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sync.macs.first?.name ?? "Not paired with a Mac").font(.subheadline.weight(.semibold))
                            .foregroundStyle(StrandPalette.textPrimary).lineLimit(2)
                        if !sync.showsProgress || sync.lowOnSpace {
                            Text(sync.detail).font(.footnote).foregroundStyle(StrandPalette.textSecondary).lineLimit(3)
                        }
                    }
                    Spacer(minLength: 8)
                    if sync.busy, sync.retrying {
                        ProgressView().accessibilityLabel("Looking for your Mac")
                    } else if !sync.showsProgress {
                        Button(sync.macs.isEmpty ? "Pair" : "Sync") {
                            if sync.macs.isEmpty { nav.sheet = .settings } else { Task { await sync.refresh() } }
                        }
                        .buttonStyle(.borderedProminent).tint(StrandPalette.accent)
                    }
                }
                if sync.showsProgress {
                    PhoneSyncBar(title: "Sending to your Mac", symbol: "arrow.up", fraction: sync.progress.sending)
                    PhoneSyncBar(title: sync.progress.source == .strap ? "Receiving from your strap"
                                    : sync.waitingForScores ? "Receiving scores · your Mac is working them out" : "Receiving scores",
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

/// Paired and idle: one quiet line.
private struct PhoneSyncFooter: View {
    @EnvironmentObject private var sync: PhoneSyncModel
    var body: some View {
        if !sync.needsAttention {
            HStack(spacing: 8) {
                Image(systemName: "laptopcomputer").foregroundStyle(StrandPalette.textTertiary)
                Text([sync.macs.first?.name, sync.lastSync.map { "Synced \(PhoneFormat.when($0))" }].compactMap { $0 }.joined(separator: " · "))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button("Sync") { Task { await sync.refresh() } }.fontWeight(.semibold).foregroundStyle(StrandPalette.accentInk)
                    .frame(minWidth: 44, minHeight: 44)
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
        HStack(spacing: 2) {
            arrow("chevron.left", "Previous week") { shift(-7) }
            ForEach(week, id: \.self) { tile($0, cal: cal, today: today) }
            arrow("chevron.right", "Next week") { shift(7) }.opacity(atEnd ? 0.3 : 1).disabled(atEnd)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { g in
            guard abs(g.translation.width) > 2 * abs(g.translation.height) else { return }
            if g.translation.width > 0 { shift(-7) } else if !atEnd { shift(7) }
        })
    }

    private func shift(_ delta: Int) { ScoreHistory.shift(activeDay, by: delta, calendar: PhoneDays.cal).map(pick) }

    private func arrow(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.caption.bold()).foregroundStyle(StrandPalette.accentInk)
                .frame(width: 24, height: 56).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }

    private func tile(_ day: String, cal: Calendar, today: String) -> some View {
        let date = ScoreHistory.noon(day, calendar: cal), selected = day == activeDay, future = day > today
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
            .opacity(future ? 0.35 : 1)
        }
        .buttonStyle(.plain).disabled(future)
        .accessibilityLabel(date.map { $0.formatted(date: .complete, time: .omitted) } ?? day)
        .accessibilityValue(rec.map { "recovery \(PhoneFormat.whole($0)) percent" } ?? "no score")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
