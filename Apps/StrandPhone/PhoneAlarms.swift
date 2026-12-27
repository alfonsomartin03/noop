import StrandAnalytics
import StrandDesign
import SwiftUI
import UserNotifications

/// The alarm manager: next alarm, the schedule and what past alarms did. This iPhone rings them (`AlarmController`).
struct PhoneAlarmsView: View {
    @EnvironmentObject var alarms: AlarmController
    @EnvironmentObject var collector: PhoneCollector
    @EnvironmentObject var sync: PhoneSyncModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var editing: AlarmSpec?
    @State private var notificationsOff = false

    private var warnings: [String] {
        var w = alarms.warnings(battery: collector.live.battery?.percent, connected: collector.live.connected)
        if notificationsOff { w.append("Notifications are off for NOOP, so this iPhone can't sound. Turn them on in iOS Settings ▸ Notifications ▸ NOOP.") }
        if collector.active, sync.macRunsAlarms { w.append("Your Mac isn't in companion mode, so its own alarms ring too. Turn companion mode on in NOOP on the Mac.") }
        if let e = sync.alarmShareError { w.append(e) }
        return w
    }

    var body: some View {
        NavigationStack {
            List {
                if !collector.active {
                    Section {
                        Label("Alarms ring only while your strap is connected to this iPhone. Connect it from the Strap screen.",
                              systemImage: "applewatch.slash")
                    }
                }
                if collector.active { nextSection }
                if !warnings.isEmpty {
                    Section("Before you sleep") {
                        ForEach(warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote) }
                    }
                }
                Section {
                    if alarms.alarms.isEmpty { Text("No alarms yet").foregroundStyle(.secondary) }
                    ForEach(AlarmsTextFormat.listed(alarms.alarms)) { row($0) }
                } header: {
                    Text("Your alarms")
                } footer: {
                    Text("Your strap stores the next alarm and rings by itself. Double-tap it to stop; otherwise it buzzes up to three more times, about three minutes apart. This iPhone also sounds a notification. Allow NOOP in your Sleep Focus, and don't swipe NOOP away in the app switcher: iOS then stops it, along with repeats and smart wake.")
                }
                historySection
            }
            .navigationTitle("Alarms")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        editing = AlarmSpec(hour: 7, minute: 0, weekdays: [2, 3, 4, 5, 6], mode: .smart(windowMin: AlarmSpec.defaultWindowMin))
                    } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add alarm")
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sheet(item: $editing) { a in PhoneAlarmEditor(original: a, isNew: !alarms.alarms.contains { $0.id == a.id }) }
            .task(id: scenePhase) {
                notificationsOff = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
            }
        }
    }

    @ViewBuilder private var nextSection: some View {
        Section("Next") {
            if alarms.isRinging {
                Button("I'm up — stop the alarm") { alarms.dismissPendingFallback() }.fontWeight(.semibold)
            }
            if let n = alarms.next {
                VStack(alignment: .leading, spacing: 4) {
                    Text(n.deadline.formatted(date: .omitted, time: .shortened)).font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                    Text(n.deadline.formatted(.dateTime.weekday(.wide).day().month(.wide))).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                delivery(n)
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    if alarms.canSkipNext(at: ctx.date) {
                        Button("I'm awake — skip this one") { alarms.skipNextAsAwake() }
                    }
                }
            } else if !alarms.isRinging {
                Text("Nothing scheduled").foregroundStyle(.secondary)
            }
            if let s = alarms.status { Text(s).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    /// Where the next ring comes from, as far as NOOP has verified.
    private func delivery(_ n: AlarmOccurrence) -> some View {
        let (symbol, text): (String, String) = switch alarms.states[n.alarmId] {
        case .confirmedOnDevice: ("checkmark.circle.fill", "Stored on your strap")
        case .pendingSync: ("arrow.triangle.2.circlepath", "Sending to your strap…")
        case .failed: ("exclamationmark.circle", "The strap didn't take it. Notification only")
        default: ("iphone", "Not on your strap yet. Notification only")
        }
        return Label(text, systemImage: symbol).font(.subheadline)
            .foregroundStyle(alarms.states[n.alarmId] == .confirmedOnDevice ? StrandPalette.statusPositiveInk : .secondary)
    }

    private func row(_ a: AlarmSpec) -> some View {
        HStack {
            Button { editing = a } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.timeText).font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(a.enabled ? .primary : .secondary)
                    Text("\(a.isOverride ? "Just \(AlarmsTextFormat.day(a.onlyOn))" : AlarmsTextFormat.days(a.weekdays)) · \(AlarmsTextFormat.mode(a.mode))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Toggle("\(a.timeText) alarm", isOn: Binding(get: { a.enabled }, set: { var b = a; b.enabled = $0; alarms.save(b) })).labelsHidden()
        }
        .swipeActions { Button("Delete", role: .destructive) { alarms.delete(a.id) } }
    }

    @ViewBuilder private var historySection: some View {
        let items = AlarmHistory.summarize(alarms.history).filter { $0.anchor <= Date() }.prefix(10)
        if !items.isEmpty {
            Section("History") {
                ForEach(items) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.anchor.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                        Text([s.status.label, s.followUpBuzzes > 0 ? "\(s.followUpBuzzes) repeat\(s.followUpBuzzes == 1 ? "" : "s")" : nil]
                            .compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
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
                                .buttonStyle(.plain).frame(maxWidth: .infinity, minHeight: 40)
                                .foregroundStyle(on ? .white : .primary)
                                .background(on ? StrandPalette.accent : StrandPalette.surfaceInset, in: Circle())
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
                    if case .sleepGoal(let percent, _) = draft.mode {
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
