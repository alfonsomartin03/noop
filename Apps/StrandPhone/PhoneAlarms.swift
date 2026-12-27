import StrandAnalytics
import StrandDesign
import StrandSync
import SwiftUI

/// The alarms on their own; Settings pushes `PhoneAlarmsPage`.
struct PhoneAlarmsView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            PhoneAlarmsPage().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// The next alarm and whether it will really ring, then the list. This iPhone rings them (`AlarmController`).
struct PhoneAlarmsPage: View {
    @EnvironmentObject private var alarms: AlarmController
    @EnvironmentObject private var collector: PhoneCollector
    @EnvironmentObject private var sync: PhoneSyncModel
    @State private var editing: AlarmSpec?
    @State private var notices = PhoneNotices.allowed
    @ScaledMetric(relativeTo: .largeTitle) private var clock: CGFloat = 46

    var body: some View {
        List {
            nextSection
            tips
            Section("Your alarms") {
                ForEach(AlarmsTextFormat.listed(alarms.alarms)) { row($0) }
                Button { editing = suggestion } label: { Label("Add alarm", systemImage: "plus").frame(minHeight: 32) }
            }
            Section {
                NavigationLink("How alarms ring") { PhoneAlarmHelp() }
                if !past.isEmpty { NavigationLink("Past alarms") { PhonePastAlarms(items: past) } }
            }
        }
        .navigationTitle("Alarms").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { a in PhoneAlarmEditor(original: a, isNew: !alarms.alarms.contains { $0.id == a.id }) }
        .modifier(PhoneNoticesWatch(state: $notices))
    }

    private var past: [AlarmOccurrenceSummary] {
        Array(AlarmHistory.summarize(alarms.history).filter { $0.anchor <= Date() }.prefix(10))
    }

    private var suggestion: AlarmSpec {
        let covered = alarms.alarms.filter { $0.enabled && !$0.isOverride }.reduce(into: Set<Int>()) { $0.formUnion($1.weekdays) }
        return AlarmSpec(hour: 7, minute: 0, weekdays: AlarmReach.suggestedDays(covered: covered), mode: .smart(windowMin: AlarmSpec.defaultWindowMin))
    }

    // MARK: next

    @ViewBuilder private var nextSection: some View {
        if alarms.isRinging {
            Section { PhoneMainButton("I'm up — stop the alarm") { alarms.dismissPendingFallback() } }.listRowInsets(.init()).listRowBackground(Color.clear)
        }
        if let n = alarms.next {
            let reach = reach(n)
            Section {
                Button { editing = alarms.alarms.first { $0.id == n.alarmId } } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(PhoneAlarmDay.name(n.deadline)).font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textSecondary)
                            Text(n.deadline.formatted(date: .omitted, time: .shortened)).font(.system(size: clock, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(StrandPalette.textPrimary).lineLimit(1).minimumScaleFactor(0.5)
                        }
                        Spacer(minLength: 8)
                        Text("Change").font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.accentInk)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityHint("Changes this alarm")
                reachLine(reach)
                fix(reach)
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    if alarms.canSkipNext(at: ctx.date) {
                        // The evening before, nobody is awake for it yet.
                        Button(n.deadline.timeIntervalSince(ctx.date) < 5 * 3600 ? "I'm awake — skip this one" : "Skip this one") { alarms.skipNextAsAwake() }
                    }
                }
            } header: { Text("Next alarm") } footer: { status }
        } else if !collector.facts.active, !alarms.alarms.isEmpty {
            Section { reachLine(.notHere); fix(.notHere) } footer: { status }
        } else if !alarms.isRinging {
            Section { Text(alarms.alarms.isEmpty ? "No alarms yet" : "No alarm is on").foregroundStyle(.secondary) } footer: { status }
        }
    }

    @ViewBuilder private var status: some View { if let s = alarms.status { Text(s) } }

    private func reach(_ n: AlarmOccurrence) -> AlarmReach {
        var strap = alarms.strapSide(of: n)
        #if DEBUG
        if PhoneDemo.on, collector.facts.ready { strap = .stored }
        #endif
        return AlarmReach(collecting: collector.facts.active, strap: strap, noticesAllowed: notices == .allowed)
    }

    private func reachLine(_ r: AlarmReach) -> some View {
        Label { Text(r.phoneText).foregroundStyle(StrandPalette.textPrimary) } icon: {
            Image(systemName: r.phoneSymbol).foregroundStyle(r.phoneWarns ? StrandPalette.statusWarningInk : r == .phoneOnly(.sending) ? StrandPalette.accentInk : StrandPalette.statusPositiveInk)
        }
        .font(.subheadline)
    }

    /// The way out of a silent alarm.
    @ViewBuilder private func fix(_ r: AlarmReach) -> some View {
        if r == .notHere {
            NavigationLink("Connect strap") { PhoneStrapPage() }.foregroundStyle(StrandPalette.accentInk)
        } else if notices != .allowed {
            PhoneNoticesButton(state: notices)
        }
    }

    /// Advice only while it can still change tonight; a problem with the Mac at any time.
    @ViewBuilder private var tips: some View {
        let near = alarms.next.map { AlarmReach.isNear($0.deadline, now: Date()) } ?? false
        let all = (near ? alarms.warnings(battery: collector.live.battery?.percent, connected: collector.live.connected) : [])
            + [collector.active && sync.macRunsAlarms ? "Your Mac isn't in companion mode, so its own alarms ring too. Turn companion mode on in NOOP on the Mac." : nil,
               sync.alarmShareError].compactMap { $0 }
        if !all.isEmpty {
            Section("Before you sleep") {
                ForEach(all, id: \.self) { t in
                    Label { Text(t) } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(StrandPalette.statusWarningInk) }.font(.footnote)
                }
            }
        }
    }

    // MARK: list

    private func row(_ a: AlarmSpec) -> some View {
        HStack {
            Button { editing = a } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.timeText).font(.system(.title, design: .rounded).weight(.semibold).monospacedDigit())
                        .foregroundStyle(a.enabled ? .primary : .secondary)
                    Text("\(a.isOverride ? "Just \(AlarmsTextFormat.day(a.onlyOn))" : AlarmsTextFormat.days(a.weekdays)) · \(AlarmsTextFormat.mode(a.mode))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint("Changes this alarm")
            Toggle("\(a.timeText) alarm", isOn: Binding(get: { a.enabled }, set: { var b = a; b.enabled = $0; alarms.save(b) })).labelsHidden()
        }
        .swipeActions { Button("Delete", role: .destructive) { alarms.delete(a.id) } }
    }
}

extension AlarmController {
    /// What the strap says about an alarm, never more than NOOP has read back from it.
    func strapSide(of n: AlarmOccurrence) -> AlarmReach.Strap {
        switch states[n.alarmId] {
        case .confirmedOnDevice: .stored
        case .pendingSync: .sending
        case .failed: .refused
        default: .notYet
        }
    }
}

/// Whether an alarm will really ring, in words: for Alarms and for Today.
extension AlarmReach {
    var phoneText: String {
        switch self {
        case .strapAndPhone: "Rings on your strap and this iPhone"
        case .strapOnly: "Rings on your strap. This iPhone stays silent: notifications are off"
        case .phoneOnly(.sending): "Sending to your strap… Until then only this iPhone sounds"
        case .phoneOnly(.refused): "Only this iPhone sounds. The strap didn't take the alarm"
        case .phoneOnly: "Only this iPhone sounds. The alarm isn't on your strap yet"
        case .silent: "Won't ring. It isn't on your strap, and notifications are off"
        case .notHere: "Won't ring. Your strap isn't connected to this iPhone"
        }
    }

    var phoneSymbol: String {
        switch self {
        case .strapAndPhone, .strapOnly: "checkmark.circle.fill"
        case .phoneOnly(.sending): "arrow.triangle.2.circlepath"
        case .phoneOnly(.refused): "exclamationmark.circle.fill"
        case .phoneOnly: "iphone.radiowaves.left.and.right"
        case .silent, .notHere: "exclamationmark.triangle.fill"
        }
    }

    /// Anything less than the strap, except while it is still being sent.
    var phoneWarns: Bool { self != .strapAndPhone && self != .strapOnly && self != .phoneOnly(.sending) }
}

/// "Tomorrow, Monday 28 December".
enum PhoneAlarmDay {
    static func name(_ d: Date) -> String {
        let c = Calendar.current, day = d.formatted(.dateTime.weekday(.wide).day().month(.wide))
        return c.isDateInToday(d) ? "Today, \(day)" : c.isDateInTomorrow(d) ? "Tomorrow, \(day)" : day
    }

    /// For one line in Settings.
    static func short(_ d: Date) -> String {
        let time = d.formatted(date: .omitted, time: .shortened), c = Calendar.current
        return c.isDateInToday(d) ? "Today \(time)" : c.isDateInTomorrow(d) ? "Tomorrow \(time)" : d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}

/// How an alarm rings and what stops it; also under Settings ▸ Help.
struct PhoneAlarmHelp: View {
    var body: some View {
        List {
            tip("applewatch.radiowaves.left.and.right", "On your strap", "Your strap stores the next alarm and rings by itself, also when this iPhone isn't near.")
            tip("hand.tap", "To stop it", "Double-tap the strap, or tap I'm up on this iPhone. Otherwise it buzzes up to three more times, about three minutes apart.")
            tip("iphone.radiowaves.left.and.right", "On this iPhone", "A notification sounds as well. Allow NOOP in your Sleep Focus, or iOS holds it back.")
            tip("sunrise", "Smart wake", "Rings a little earlier, within the minutes you set, when your heart rate looks awake. Otherwise at the latest time.")
            tip("square.stack.3d.up.slash", "Keep NOOP running", "Don't swipe NOOP away in the app switcher: iOS then stops it, along with repeats and smart wake.")
        }
        .navigationTitle("How alarms ring").navigationBarTitleDisplayMode(.inline)
    }

    private func tip(_ symbol: String, _ title: String, _ text: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: symbol).foregroundStyle(StrandPalette.lavenderInk) }
        .padding(.vertical, 4).accessibilityElement(children: .combine)
    }
}

private struct PhonePastAlarms: View {
    let items: [AlarmOccurrenceSummary]
    var body: some View {
        List(items) { s in
            VStack(alignment: .leading, spacing: 2) {
                Text(s.anchor.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                Text([s.status.label, s.followUpBuzzes > 0 ? "\(s.followUpBuzzes) repeat\(s.followUpBuzzes == 1 ? "" : "s")" : nil]
                    .compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .navigationTitle("Past alarms").navigationBarTitleDisplayMode(.inline)
    }
}

private extension AlarmSpec {
    var date: Date { Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date() }
    var timeText: String { date.formatted(date: .omitted, time: .shortened) }
}

private struct PhoneAlarmEditor: View {
    let original: AlarmSpec
    let isNew: Bool
    @EnvironmentObject var alarms: AlarmController
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AlarmSpec
    @State private var time: Date
    @State private var choosing = false

    init(original: AlarmSpec, isNew: Bool) {
        self.original = original
        self.isNew = isNew
        _draft = State(initialValue: original)
        _time = State(initialValue: original.date)
    }

    private var edited: AlarmSpec {
        var a = draft
        let c = Calendar.current.dateComponents([.hour, .minute], from: time)
        a.hour = c.hour ?? a.hour; a.minute = c.minute ?? a.minute
        if !isNew, a != original { a.enabled = true }
        return a
    }

    private var isSmart: Binding<Bool> {
        Binding(get: { draft.mode != .exact }, set: { draft.mode = $0 ? .smart(windowMin: AlarmSpec.defaultWindowMin) : .exact })
    }
    private var window: Binding<Int> {
        Binding(get: { draft.mode.windowMin }, set: { w in
            if case .sleepGoal(let p, _) = draft.mode { draft.mode = .sleepGoal(goalPercent: p, windowMin: w) } else { draft.mode = .smart(windowMin: w) }
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Latest wake time", selection: $time, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel).labelsHidden().frame(maxWidth: .infinity)
                if !draft.isOverride {
                    Section {
                        HStack {
                            ForEach(1...7, id: \.self) { d in
                                let on = draft.weekdays.contains(d)
                                Button(Calendar.current.veryShortWeekdaySymbols[d - 1]) {
                                    if on { draft.weekdays.remove(d) } else { draft.weekdays.insert(d) }
                                }
                                .buttonStyle(.plain).frame(maxWidth: .infinity, minHeight: 44)
                                .lineLimit(1).minimumScaleFactor(0.5).fontWeight(on ? .semibold : .regular)
                                .foregroundStyle(on ? .white : .primary)
                                .background(on ? Color(red: 0, green: 0.42, blue: 0.85) : StrandPalette.surfaceInset, in: Circle())
                                .accessibilityLabel(Calendar.current.weekdaySymbols[d - 1]).accessibilityAddTraits(on ? .isSelected : [])
                            }
                        }
                    } header: { Text("Repeat") } footer: {
                        Text(draft.weekdays.isEmpty ? "No days picked: rings once." : AlarmsTextFormat.days(draft.weekdays))
                    }
                }
                Section {
                    Toggle("Smart wake", isOn: isSmart)
                    if isSmart.wrappedValue {
                        Stepper("Up to \(draft.mode.windowMin) min earlier", value: window, in: AlarmSpec.windowRange, step: 5)
                    }
                } footer: {
                    if !isSmart.wrappedValue {
                        Text("Rings at exactly this time.")
                    } else if case .sleepGoal(let percent, _) = draft.mode {
                        Text("Rings early once you've slept \(percent)% of your sleep need, otherwise at the latest time. This iPhone works that out from your strap's data, so it needs a recent download. Turn smart wake off and on to use heart rate instead.")
                    } else {
                        Text("Rings early when your heart rate stays above its sleeping level for about a minute, otherwise at the latest time. This is an estimate, not a measured sleep stage.")
                    }
                }
                if !isNew {
                    Button("Delete alarm", role: .destructive) { alarms.delete(original.id); dismiss() }
                }
            }
            .navigationTitle(isNew ? "New alarm" : draft.isOverride ? "\(AlarmsTextFormat.day(draft.onlyOn)) only" : "Edit alarm")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if !isNew, edited != original, alarms.offersNextOnly(edited), alarms.nextOnlyOverride(for: edited) != nil { choosing = true }
                        else { alarms.save(edited); dismiss() }
                    }
                }
            }
            .confirmationDialog("Change which alarms?", isPresented: $choosing, titleVisibility: .visible) {
                Button("Every alarm (\(AlarmsTextFormat.days(edited.weekdays)))") { alarms.save(edited); dismiss() }
                Button("Just \(AlarmsTextFormat.day(alarms.nextOnlyOverride(for: edited)?.onlyOn))") { alarms.saveNextOnly(edited); dismiss() }
            }
        }
    }
}
