import StrandDesign
import StrandSync
import SwiftUI
import UserNotifications
import WhoopStore

/// The pages behind Settings.
enum PhoneSettingsPage: String, Hashable { case strap, alarms, profile, mac, notifications, help }

/// What people come for, one line each with how it stands, so a problem shows without opening it. Each line watches only its
/// own object. `opening` starts on one of the pages, with Back to the list.
struct PhoneSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var path: [PhoneSettingsPage]

    init(opening page: PhoneSettingsPage? = nil) {
        var first = page
        #if DEBUG
        if PhoneDemo.on, first == nil { first = UserDefaults.standard.string(forKey: "noop.demo.settings").flatMap(PhoneSettingsPage.init) }
        #endif
        _path = State(initialValue: first.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section { StrapLine(); AlarmsLine(); ProfileLine() }
                Section { MacLine(); NotificationsLine() }
                Section { HelpLine() }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationDestination(for: PhoneSettingsPage.self) { page in
                switch page {
                case .strap: PhoneStrapPage()
                case .alarms: PhoneAlarmsPage()
                case .profile: PhoneProfileView()
                case .mac: PhoneMacPage()
                case .notifications: PhoneNotificationsPage()
                case .help: PhoneHelpPage()
                }
            }
        }
        .modifier(PhonePairingCode())
    }
}

// MARK: - lines

/// A page's name and how it stands; a problem has a symbol and a color.
private struct SettingsLine: View {
    let page: PhoneSettingsPage, title: String, symbol: String, tint: Color
    let status: String
    var warns = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.phoneStacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        NavigationLink(value: page) {
            Label {
                layout {
                    Text(title)
                    if !typeSize.phoneStacks { Spacer(minLength: 8) }
                    if !status.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if warns { Image(systemName: "exclamationmark.triangle.fill").font(.footnote).accessibilityLabel("Needs attention") }
                            Text(status).multilineTextAlignment(typeSize.phoneStacks ? .leading : .trailing)
                        }
                        .font(.subheadline).foregroundStyle(warns ? StrandPalette.statusWarningInk : StrandPalette.textSecondary)
                    }
                }
            } icon: { Image(systemName: symbol).foregroundStyle(StrandPalette.ink(tint)) }
            .frame(minHeight: 34)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct StrapLine: View {
    @EnvironmentObject private var collector: PhoneCollector
    var body: some View {
        let f = collector.facts, s = f.situation()
        let battery = f.battery.map { " · \(PhoneFormat.whole($0))%" } ?? ""
        let text = switch s {
        case .notSetUp: "Not connected"
        case .bluetoothDenied: "Bluetooth not allowed"
        case .bluetoothOff: "Bluetooth is off"
        case .pairingLost: "Pairing needs a reset"
        case .finding: "Looking for it…"
        case .away: "Out of reach"
        case .pairing: "Pairing…"
        case .stuck: "No new data"
        case .lowBattery: "Charge it\(battery)"
        case .ready: "\(f.charging ? "Charging" : "Connected")\(battery)"
        }
        SettingsLine(page: .strap, title: "Strap", symbol: "applewatch", tint: StrandPalette.accent, status: text, warns: s.needsUser)
    }
}

private struct AlarmsLine: View {
    @EnvironmentObject private var alarms: AlarmController
    @EnvironmentObject private var collector: PhoneCollector
    var body: some View {
        let on = alarms.alarms.contains(where: \.enabled), mute = on && !collector.facts.active
        SettingsLine(page: .alarms, title: "Alarms", symbol: "alarm", tint: StrandPalette.lavender,
                     status: alarms.isRinging ? "Ringing" : mute ? "Won't ring" : alarms.next.map { PhoneAlarmDay.short($0.deadline) } ?? "None on", warns: mute)
    }
}

private struct ProfileLine: View {
    @EnvironmentObject private var profile: ProfileStore
    var body: some View {
        let missing = profile.phoneMissing
        SettingsLine(page: .profile, title: "Profile", symbol: "person", tint: StrandPalette.metricRose,
                     status: missing.isEmpty ? "Complete" : missing.count > 2 ? "\(missing.count) to add" : "Add \(missing.joined(separator: " and "))", warns: !missing.isEmpty)
    }
}

private struct MacLine: View {
    @EnvironmentObject private var sync: PhoneSyncModel
    @EnvironmentObject private var collector: PhoneCollector
    var body: some View {
        let (text, warns): (String, Bool) =
            sync.macs.isEmpty ? ("Not paired", false)
            : sync.syncError != nil && !sync.macAway ? ("Sync didn't finish", true)
            : sync.storage?.possiblyLost.isEmpty == false ? ("Data may be missing", true)
            : collector.active && sync.macRunsAlarms ? ("Its alarms ring too", true)
            : sync.busy && !sync.macAway ? ("Syncing…", false)
            : sync.macAway ? ("Away", false)
            : (sync.lastSync.map { "Synced \(PhoneFormat.when($0))" } ?? "Paired", false)
        SettingsLine(page: .mac, title: "Your Mac", symbol: "laptopcomputer", tint: StrandPalette.accent, status: text, warns: warns)
    }
}

private struct NotificationsLine: View {
    @EnvironmentObject private var alarms: AlarmController
    @EnvironmentObject private var stress: PhoneStressModel
    @State private var notices = PhoneNotices.allowed
    var body: some View {
        // Only a problem while something wants to notify.
        let needed = alarms.alarms.contains(where: \.enabled) || stress.alertsOn
        SettingsLine(page: .notifications, title: "Notifications", symbol: "bell", tint: StrandPalette.metricAmber,
                     status: notices == .allowed ? "On" : notices == .denied ? "Off" : "Not allowed yet", warns: notices != .allowed && needed)
            .modifier(PhoneNoticesWatch(state: $notices))
    }
}

private extension PhoneSyncModel {
    var lowSpace: Bool { freeBytes.map { $0 < Self.lowSpaceBytes } ?? false }
}

private struct HelpLine: View {
    @EnvironmentObject private var sync: PhoneSyncModel
    var body: some View {
        let full = sync.lowSpace
        SettingsLine(page: .help, title: "Help", symbol: "questionmark.circle", tint: StrandPalette.accent, status: full ? "iPhone almost full" : "", warns: full)
    }
}

// MARK: - notifications

/// Whether iOS lets NOOP show notifications.
enum PhoneNotices {
    case allowed, denied, notAsked

    fileprivate static let answered = Notification.Name("noop.notices.answered")

    @MainActor static func ask() async {
        guard !PhoneOffline.on else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        NotificationCenter.default.post(name: answered, object: nil)
    }
}

/// Reads the system's answer now, after NOOP asked for it and whenever NOOP becomes active again. The question itself makes
/// it inactive, and the answer can take a moment to be stored, so it is read twice then.
struct PhoneNoticesWatch: ViewModifier {
    @Binding var state: PhoneNotices
    @State private var turn = 0

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in turn += 1 }
            .onReceive(NotificationCenter.default.publisher(for: PhoneNotices.answered).receive(on: DispatchQueue.main)) { _ in turn += 1 }
            .task(id: turn) {
                await read()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if !Task.isCancelled { await read() }
            }
    }

    private func read() async {
        #if DEBUG
        if PhoneDemo.on {
            switch UserDefaults.standard.string(forKey: "noop.demo.notices") { case "denied": state = .denied; case "ask": state = .notAsked; default: state = .allowed }
            return
        }
        #endif
        let new: PhoneNotices = switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .denied: .denied
        case .notDetermined: .notAsked
        default: .allowed
        }
        if new != state { state = new }
    }
}

/// Asks once; after a "Don't Allow" only iOS Settings can change it.
struct PhoneNoticesButton: View {
    let state: PhoneNotices
    @Environment(\.openURL) private var openURL
    var body: some View {
        Button(state == .notAsked ? "Allow notifications" : "Turn on in iOS Settings") { Self.act(state, openURL) }
    }

    static func act(_ state: PhoneNotices, _ openURL: OpenURLAction) {
        if state == .notAsked {
            Task { await PhoneNotices.ask() }
        } else {
            URL(string: UIApplication.openNotificationSettingsURLString).map { openURL($0) }
        }
    }
}

struct PhoneNotificationsPage: View {
    @AppStorage(BatteryMonitor.lowEnabledKey) private var lowAlert = true
    @AppStorage(BatteryMonitor.fullEnabledKey) private var fullAlert = true
    @State private var notices = PhoneNotices.allowed

    var body: some View {
        Form {
            if notices != .allowed {
                Section {
                    Label { Text(notices == .denied ? "Notifications are off for NOOP" : "NOOP may not notify you yet").fontWeight(.semibold) } icon: {
                        Image(systemName: "bell.slash.fill").foregroundStyle(StrandPalette.statusWarningInk)
                    }
                    PhoneNoticesButton(state: notices)
                } footer: { Text("Until then this iPhone makes no sound for an alarm, and the alerts below don't arrive.") }
            }
            Section {
                Toggle("Battery low", isOn: $lowAlert)
                Toggle("Fully charged", isOn: $fullAlert)
            } header: { Text("Strap battery") }
            .onChange(of: lowAlert || fullAlert) { _, on in if on, !PhoneOffline.on { BatteryMonitor.requestAuthorization() } }
            PhoneStressSettingsSection()
        }
        .navigationTitle("Notifications").navigationBarTitleDisplayMode(.inline)
        .modifier(PhoneNoticesWatch(state: $notices))
    }
}

// MARK: - the Mac

/// "Do both screens show this code?" for every page that can pair. Attach once per screen: two would fight over it.
struct PhonePairingCode: ViewModifier {
    @EnvironmentObject private var sync: PhoneSyncModel
    func body(content: Content) -> some View {
        content.alert("Pair with this Mac?", isPresented: Binding(get: { sync.pairingCode != nil }, set: { if !$0 { sync.answer(false) } })) {
            Button("Codes match") { sync.answer(true) }
            Button("Don't match", role: .cancel) { sync.answer(false) }
        } message: {
            Text("Check that your Mac shows \(sync.pairingCode ?? "").")
        }
    }
}

/// What to do on the Mac before pairing.
struct PhoneMacSteps: View {
    var body: some View {
        PhoneSteps(["On your Mac, open NOOP and go to Settings ▸ Sync & data ▸ iPhone sync.", "Turn on Receive from iPhone, then click Pair iPhone.",
                    "With both on the same network, tap Pair with Mac here."])
    }
}

struct PhoneMacPage: View {
    @EnvironmentObject private var sync: PhoneSyncModel
    @EnvironmentObject private var collector: PhoneCollector
    @State private var forgetting: TrustedPeer?

    var body: some View {
        Form {
            if sync.macs.isEmpty { unpaired } else { paired }
            if let spans = sync.storage?.possiblyLost, !spans.isEmpty {
                Section {
                    ForEach(Array(spans.enumerated()), id: \.offset) { _, s in Text("\(stamp(s.lowerBound)) – \(stamp(s.upperBound))") }
                } header: { Text("May be missing on your Mac") } footer: {
                    Text("This iPhone had already deleted these times when the Mac's archive was restored or replaced. If you have a newer backup of it, restore that.")
                }
            }
        }
        .navigationTitle("Your Mac").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Forget \(forgetting?.name ?? "this Mac")?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                            titleVisibility: .visible, presenting: forgetting) { mac in
            Button("Forget", role: .destructive) { sync.forget(mac) }
        } message: { _ in
            Text("Syncing stops until you pair again. Your data and scores stay on both devices.")
        }
    }

    @ViewBuilder private var unpaired: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                Text("Keep all your data").font(.title2.bold())
                Text("This iPhone keeps the last 10 days. A paired Mac keeps everything and shows your full history. Your scores work without it.")
                    .font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
                PhoneMacSteps()
                PhoneMainButton("Pair with Mac", busy: sync.busy) { Task { await sync.pair() } }.disabled(sync.busy)
            }
            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
        }
        if let m = sync.notice {
            Section {
                Text(m).font(.subheadline)
                NavigationLink("Enter the Mac's address") { PhoneMacAddressPage() }
            }
        }
    }

    @ViewBuilder private var paired: some View {
        Section {
            ForEach(sync.macs, id: \.publicKey) { mac in
                Label { Text(mac.name).font(.headline) } icon: { Image(systemName: "laptopcomputer").foregroundStyle(StrandPalette.accentInk) }
            }
            LabeledContent("Last sync", value: sync.lastSync.map { PhoneFormat.when($0) } ?? "Not yet")
            LabeledContent("Waiting to be sent", value: sync.pending.rows == 0 ? "Nothing" : PhoneFormat.waiting(sync.pending) ?? "\(sync.pending.rows.formatted()) records")
            Button { Task { await sync.refresh() } } label: {
                HStack { Text("Sync now"); if sync.busy { Spacer(); ProgressView() } }
            }
            .disabled(sync.busy)
        } footer: {
            Text(sync.notice ?? "Your iPhone syncs by itself when NOOP is open on your Mac and both are on the same network.")
        }
        if collector.active, sync.macRunsAlarms {
            Section { warning("Your Mac runs its own alarms too, so they ring twice. Turn on companion mode in NOOP on the Mac: Settings ▸ Sync & data ▸ iPhone sync.") }
        }
        if let e = sync.alarmShareError { Section { warning(e) } }
        Section {
            ForEach(sync.macs, id: \.publicKey) { mac in
                Button(sync.macs.count == 1 ? "Forget this Mac" : "Forget \(mac.name)", role: .destructive) { forgetting = mac }
            }
        }
    }

    private func warning(_ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(StrandPalette.statusWarningInk) }.font(.subheadline)
    }

    private func stamp(_ t: Int) -> String { Date(timeIntervalSince1970: TimeInterval(t)).formatted(date: .abbreviated, time: .shortened) }
}

/// Only for a network where the Mac isn't found by itself.
private struct PhoneMacAddressPage: View {
    @EnvironmentObject private var sync: PhoneSyncModel

    var body: some View {
        Form {
            Section {
                LabeledContent("Address") {
                    TextField("Found by itself", text: $sync.host).multilineTextAlignment(.trailing)
                        .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
                }
                LabeledContent("Port") {
                    TextField("Port", value: $sync.port, format: .number.grouping(.never)).multilineTextAlignment(.trailing).keyboardType(.numberPad)
                }
            } footer: { Text("NOOP finds your Mac on the network by itself. Enter its address only if that doesn't work.") }
            if sync.macs.isEmpty {
                Section {
                    Button("Pair with Mac") { Task { await sync.pair() } }.disabled(sync.busy)
                } footer: { sync.notice.map { Text($0) } }
            } else {
                Section {
                    ForEach(sync.macs, id: \.publicKey) { LabeledContent($0.name, value: DeviceIdentity.fingerprint($0.publicKey)) }
                } header: { Text("Key") } footer: { Text("Identifies the paired Mac. NOOP sends your data to no other.") }
            }
        }
        .navigationTitle("Mac address").navigationBarTitleDisplayMode(.inline)
        .modifier(PhoneKeyboardDone())
    }
}

/// Number pads have no return key.
struct PhoneKeyboardDone: ViewModifier {
    func body(content: Content) -> some View {
        content.scrollDismissesKeyboard(.interactively).toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }.fontWeight(.semibold)
            }
        }
    }
}

// MARK: - help

struct PhoneHelpPage: View {
    @EnvironmentObject private var sync: PhoneSyncModel

    var body: some View {
        let full = sync.lowSpace
        Form {
            Section {
                NavigationLink { PhoneDiagnosticsView() } label: { Label("Check that everything works", systemImage: "stethoscope") }
                NavigationLink { PhoneAlarmHelp() } label: { Label("How alarms ring", systemImage: "alarm") }
                NavigationLink { PhoneStrapHelp() } label: { Label("If the strap won't connect", systemImage: "applewatch.slash") }
            } footer: { Text("Diagnostics finds what is wrong and says what to do. You can share its report.") }
            Section {
                NavigationLink { PhoneStoragePage() } label: {
                    LabeledContent("Storage") {
                        Text(full ? "iPhone almost full" : sync.storage.map { ByteCountFormatter.string(fromByteCount: Int64($0.databaseBytes), countStyle: .file) } ?? "")
                            .foregroundStyle(full ? StrandPalette.statusWarningInk : .secondary)
                    }
                }
                NavigationLink("Mac address") { PhoneMacAddressPage() }
            } header: { Text("Advanced") }
            Section { LabeledContent("Version", value: PhoneFormat.version) }
        }
        .navigationTitle("Help").navigationBarTitleDisplayMode(.inline)
    }
}

private struct PhoneStrapHelp: View {
    var body: some View {
        Form {
            Section { PhoneSteps(["Charge the strap and keep it close to this iPhone.", "Turn off or remove the WHOOP app: the strap talks to one device at a time.",
                                  "If NOOP on your Mac uses the strap, turn on companion mode there: Settings ▸ Sync & data ▸ iPhone sync.",
                                  "Tap the top of the strap repeatedly until its lights flash blue, and accept the pairing request."]).padding(.vertical, 6) }
            Section {
                PhoneSteps(["Open iOS Settings ▸ Bluetooth, tap ⓘ next to your WHOOP and forget it.", "On the Strap page, look for the strap again."]).padding(.vertical, 6)
            } header: { Text("If it still won't") }
            Section { NavigationLink("Strap") { PhoneStrapPage() } }
        }
        .navigationTitle("Strap won't connect").navigationBarTitleDisplayMode(.inline)
    }
}

private struct PhoneStoragePage: View {
    @EnvironmentObject private var sync: PhoneSyncModel

    var body: some View {
        Form {
            Section {
                if let st = sync.storage { LabeledContent("NOOP data", value: ByteCountFormatter.string(fromByteCount: Int64(st.databaseBytes), countStyle: .file)) }
                if let free = sync.freeBytes {
                    LabeledContent("Free on this iPhone", value: ByteCountFormatter.string(fromByteCount: free, countStyle: .file))
                        .foregroundStyle(sync.lowSpace ? StrandPalette.statusWarningInk : .primary)
                }
            } footer: {
                Text((sync.lowSpace ? "Free some space in iOS Settings ▸ General ▸ iPhone Storage, or new strap data can't be saved. " : "")
                     + "This iPhone keeps 10 days of strap data, about 19 MB a day, and its scores. Older data is deleted once your Mac has confirmed it, never before.")
            }
            if let st = sync.storage {
                Section("For your Mac") {
                    LabeledContent("Waiting", value: sync.pending.rows == 0 ? "Nothing" : "\(sync.pending.rows.formatted()) records, \(PhoneFormat.waiting(sync.pending) ?? "")")
                    if let t = sync.pending.oldestTs { LabeledContent("Oldest waiting", value: stamp(t)) }
                    LabeledContent("Confirmed, kept until 10 days old", value: "\(st.waitingToDelete.formatted()) parts")
                    if let last = st.lastReceiptAt { LabeledContent("Last confirmed", value: stamp(last)) }
                }
            }
        }
        .navigationTitle("Storage").navigationBarTitleDisplayMode(.inline)
    }

    private func stamp(_ t: Int) -> String { Date(timeIntervalSince1970: TimeInterval(t)).formatted(date: .abbreviated, time: .shortened) }
}
