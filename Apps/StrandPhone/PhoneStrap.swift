import CoreBluetooth
import StrandDesign
import StrandSync
import SwiftUI

/// The strap link at this moment, for the Strap page, its line in Settings, Alarms and the first run.
struct PhoneStrapFacts {
    var active = false, connected = false, bonded = false, denied = false, pairingLost = false, stuck = false, downloading = false
    /// This iPhone had a strap before.
    var known = false
    var battery: Double?, charging = false, lastDownload: Date?
    /// 0…1 of the strap's history while it downloads.
    var downloaded = 0.0

    var ready: Bool { active && connected && bonded }

    func situation(bluetoothOn: Bool? = nil) -> StrapSituation {
        .init(active: active, denied: denied, bluetoothOn: bluetoothOn, pairingLost: pairingLost, connected: connected, bonded: bonded,
              known: known, stuck: stuck, battery: battery, charging: charging)
    }
}

extension PhoneCollector {
    var facts: PhoneStrapFacts {
        #if DEBUG
        if PhoneDemo.on { return PhoneStrapFacts.demo }
        #endif
        return PhoneStrapFacts(active: active, connected: live.connected, bonded: live.bonded, denied: live.bluetoothDeniedBySystem,
                               pairingLost: live.pairingStale, stuck: live.strapNeedsReboot, downloading: live.historyBusy,
                               known: live.deviceInfo != nil || live.lastSyncedAt != nil,
                               battery: live.batteryPct, charging: live.connected && live.charging.charging(now: Date()) == .yes,
                               lastDownload: live.lastSyncedAt.map { Date(timeIntervalSince1970: $0) },
                               downloaded: live.syncSession?.fraction ?? 0)
    }
}

#if DEBUG
private extension PhoneStrapFacts {
    /// `-noop.demo.strap ready|low|charging|downloading|away|finding|pairing|denied|lost|stuck`; without it no strap is set up.
    static var demo: PhoneStrapFacts {
        let kind = UserDefaults.standard.string(forKey: "noop.demo.strap") ?? ""
        guard !kind.isEmpty else { return .init() }
        var f = PhoneStrapFacts(active: true, connected: true, bonded: true, known: true, battery: 78, lastDownload: Date().addingTimeInterval(-600))
        switch kind {
        case "low": f.battery = 9
        case "charging": f.charging = true
        case "downloading": f.downloading = true; f.downloaded = 0.6
        case "away": f.connected = false
        case "finding": f.connected = false; f.known = false; f.battery = nil; f.lastDownload = nil
        case "pairing": f.bonded = false
        case "denied": f.connected = false; f.denied = true
        case "lost": f.connected = false; f.pairingLost = true
        case "stuck": f.stuck = true
        default: break
        }
        return f
    }
}
#endif

/// The connected strap as a small watch: a solid green one with a bolt charges, an amber one is nearly empty, and a
/// ring runs around it only while its history downloads. The ring's space is always there, so nothing moves.
struct PhoneStrapGlyph: View {
    let facts: PhoneStrapFacts
    let size: CGFloat

    var body: some View {
        let low = !facts.charging && (facts.battery ?? 100) <= StrapSituation.lowBatteryPercent
        let tint = facts.charging ? StrandPalette.statusPositiveInk : low ? StrandPalette.statusWarningInk : StrandPalette.textPrimary
        ZStack {
            if facts.downloading {
                let line = max(2, size * 0.13)
                Circle().stroke(StrandPalette.textTertiary.opacity(0.25), lineWidth: line)
                // A sliver from the start, so the ring is seen to begin.
                Circle().trim(from: 0, to: max(0.04, min(1, facts.downloaded)))
                    .stroke(StrandPalette.accent, style: StrokeStyle(lineWidth: line, lineCap: .round)).rotationEffect(.degrees(-90))
                    .animation(StrandMotion.respecting(.easeOut(duration: 0.3)), value: facts.downloaded)
            }
            Image(systemName: "applewatch").font(.system(size: size, weight: .semibold))
                .symbolRenderingMode(.palette).foregroundStyle(tint, facts.charging ? tint : tint.opacity(0.15))
            if facts.charging {
                Image(systemName: "bolt.fill").font(.system(size: size * 0.55, weight: .black)).foregroundStyle(StrandPalette.surfaceRaised)
            }
        }
        .frame(width: size * 1.9, height: size * 1.9)
        .animation(StrandMotion.respecting(.easeOut(duration: 0.25)), value: facts.downloading)
        .accessibilityHidden(true)
    }
}

/// What the strap link is doing, and the one thing to do about it.
struct PhoneStrapStatus: View {
    /// The first run explains the strap a step earlier and has its own Connect button.
    var inSetup = false
    @EnvironmentObject private var collector: PhoneCollector
    @StateObject private var bluetooth = BluetoothProbe()
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .title2) private var icon: CGFloat = 34

    var body: some View {
        let f = collector.facts, s = f.situation(bluetoothOn: bluetooth.on)
        // Asked only when allowed already, so this never brings up the permission question.
        let asks = !f.connected && f.active && CBCentralManager.authorization == .allowedAlways
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if s == .ready {
                        PhoneStrapGlyph(facts: f, size: icon)
                            .padding(.leading, f.downloading ? 0 : -icon * 0.5)   // without the ring, the watch lines up with the text
                    } else {
                        Image(systemName: symbol(s)).font(.system(size: icon, weight: .semibold)).foregroundStyle(tint(s))
                    }
                    if s == .finding || s == .pairing { Spacer(); ProgressView() }
                }
                .accessibilityHidden(true)
                Text(title(s, f)).font(.title2.bold()).foregroundStyle(StrandPalette.textPrimary)
                Text(message(s, f)).font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            steps(s)
            action(s)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: asks) { if asks { bluetooth.check() } }
    }

    @ViewBuilder private func action(_ s: StrapSituation) -> some View {
        switch s {
        case .notSetUp:
            if !inSetup { PhoneMainButton("Connect strap") { collector.start() } }
        case .bluetoothDenied:
            PhoneMainButton("Open iOS Settings") { URL(string: UIApplication.openSettingsURLString).map { openURL($0) } }
        case .pairingLost:
            PhoneMainButton("Look for the strap again") { collector.ble?.restartPairing() }
        case .finding, .away:
            Button("Look for the strap again") { collector.ble?.restartPairing() }.buttonStyle(.borderless).frame(minHeight: 44)
        case .stuck:
            if !inSetup { NavigationLink("Open Diagnostics") { PhoneDiagnosticsView() }.frame(minHeight: 44) }
        case .bluetoothOff, .pairing, .lowBattery, .ready:
            EmptyView()
        }
    }

    @ViewBuilder private func steps(_ s: StrapSituation) -> some View {
        switch s {
        case .notSetUp where !inSetup:
            PhoneSteps(["Turn off or remove the WHOOP app. The strap talks to one device at a time.",
                        "If NOOP on your Mac uses the strap, turn on companion mode there: Settings ▸ Sync & data ▸ iPhone sync.",
                        "Keep the strap close and connect."])
        case .pairingLost:
            PhoneSteps(["Open iOS Settings ▸ Bluetooth.", "Tap ⓘ next to your WHOOP and forget it.", "Come back and look for the strap again."])
        case .finding:
            PhoneSteps(["Keep the strap close to this iPhone.", "Tap the top of the strap repeatedly until its lights flash blue.",
                        "Accept the pairing request on this iPhone."])
        default: EmptyView()
        }
    }

    private func symbol(_ s: StrapSituation) -> String {
        switch s {
        case .ready: "applewatch"
        case .lowBattery: "battery.25percent"
        case .bluetoothDenied, .bluetoothOff, .pairingLost, .stuck: "exclamationmark.triangle.fill"
        case .finding, .pairing: "dot.radiowaves.left.and.right"
        case .notSetUp, .away: "applewatch.slash"
        }
    }

    private func tint(_ s: StrapSituation) -> Color {
        s == .ready ? StrandPalette.statusPositiveInk : s.needsUser ? StrandPalette.statusWarningInk
            : s == .notSetUp || s == .away ? StrandPalette.textSecondary : StrandPalette.accentInk
    }

    private func title(_ s: StrapSituation, _ f: PhoneStrapFacts) -> String {
        switch s {
        case .notSetUp: inSetup ? "Connect your strap" : "Not connected to this iPhone"
        case .bluetoothDenied: "Bluetooth isn't allowed"
        case .bluetoothOff: "Bluetooth is off"
        case .pairingLost: "The pairing needs a reset"
        case .finding: "Looking for your strap…"
        case .away: "Out of reach"
        case .pairing: "Pairing…"
        case .stuck: "No new data"
        case .lowBattery: "Charge your strap"
        case .ready: f.downloading ? "Connected, downloading…" : f.charging ? "Charging" : "Connected"
        }
    }

    private func message(_ s: StrapSituation, _ f: PhoneStrapFacts) -> String {
        let last = f.lastDownload.map { " Last download: \(PhoneFormat.when($0))." } ?? ""
        switch s {
        case .notSetUp: return inSetup ? "Put the strap on or keep it close. iOS then asks whether NOOP may use Bluetooth; the strap needs it."
            : "NOOP needs the strap for your scores and to ring your alarms."
        case .bluetoothDenied: return "NOOP can't reach your strap without it. Turn on Bluetooth for NOOP in iOS Settings."
        case .bluetoothOff: return "Turn it on in Control Center. NOOP then connects by itself."
        case .pairingLost: return "The strap no longer recognises this iPhone, so no new data arrives. Nothing recorded so far is lost."
        case .finding: return "This can take a minute. If nothing happens:"
        case .away: return "NOOP connects by itself once the strap is near.\(last) If it stays like this, check that the WHOOP app or your Mac isn't using it."
        case .pairing: return "Accept the pairing request on this iPhone if it asks."
        case .stuck: return "The strap has newer records but doesn't hand them over. In Diagnostics, tap Restart strap link. If that doesn't help, restart the strap itself."
        case .lowBattery: return "\(PhoneFormat.whole(f.battery ?? 0))% left. An empty strap records nothing and can't ring your alarm."
        case .ready: return (f.battery.map { "Battery \(PhoneFormat.whole($0))%." } ?? "") + last
        }
    }
}

/// Numbered steps, for the few things that happen outside NOOP.
struct PhoneSteps: View {
    let steps: [String]
    init(_ steps: [String]) { self.steps = steps }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(i + 1)").font(.subheadline.bold().monospacedDigit()).foregroundStyle(StrandPalette.accentInk)
                    Text(s).font(.subheadline).foregroundStyle(StrandPalette.textPrimary).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// The one thing to do on a page: full width.
struct PhoneMainButton: View {
    let title: String
    var busy = false
    let action: () -> Void
    init(_ title: String, busy: Bool = false, action: @escaping () -> Void) { self.title = title; self.busy = busy; self.action = action }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView() }
                Text(title).fontWeight(.semibold).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 50).padding(.horizontal, 12)
            // White needs a darker blue than the accent.
            .background(Color(red: 0, green: 0.42, blue: 0.85), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PhonePressStyle())
        .modifier(PhoneDimmedWhenDisabled())
    }
}

private struct PhoneDimmedWhenDisabled: ViewModifier {
    @Environment(\.isEnabled) private var on
    func body(content: Content) -> some View { content.opacity(on ? 1 : 0.4) }
}

/// The strap page on its own; Settings, Alarms and Live push `PhoneStrapPage`.
struct PhoneStrapView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            PhoneStrapPage().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// Everything that controls the strap: its state with what to do now, then downloads, broadcast and details. The strap talks
/// to one device, so with companion mode on the Mac these exist only here.
struct PhoneStrapPage: View {
    @EnvironmentObject private var collector: PhoneCollector
    @State private var confirmStop = false

    private var live: LiveState { collector.live }

    var body: some View {
        let f = collector.facts
        Form {
            Section { PhoneStrapStatus().padding(.vertical, 6) }
            if f.active {
                Section {
                    if f.downloading {
                        LabeledContent("Downloading", value: "\(live.syncSavedRows.formatted()) records")
                        Button("Stop download") { collector.ble?.cancelWhoop5History() }
                    } else {
                        Button("Download now") { collector.ble?.pullWhoop5History(automatic: true) }.disabled(!f.ready)
                    }
                    if let d = f.lastDownload { LabeledContent("Last download", value: PhoneFormat.when(d)) }
                } header: { Text("Data") } footer: {
                    Text("NOOP downloads by itself while the strap is connected.")
                }
                Section {
                    Toggle("Heart-rate broadcast", isOn: Binding(get: { live.hrBroadcast ?? false }, set: { collector.ble?.setHRBroadcast($0) }))
                        .disabled(!f.ready)
                } footer: {
                    Text(f.ready ? "Shares your live heart rate with bike computers, watches and gym equipment. It stays on until you turn it off."
                                 : "Available once the strap is connected.")
                }
                Section {
                    if let b = f.battery { LabeledContent("Battery", value: "\(PhoneFormat.whole(b))%\(f.charging ? ", charging" : "")") }
                    if let v = live.deviceInfo?.firmware { LabeledContent("Firmware", value: v) }
                    NavigationLink("Battery alerts") { PhoneNotificationsPage() }
                    Button("Stop using this iPhone", role: .destructive) { confirmStop = true }
                        .confirmationDialog("Stop using this iPhone for the strap?", isPresented: $confirmStop, titleVisibility: .visible) {
                            Button("Stop", role: .destructive) { collector.stop() }
                        } message: {
                            Text("Data collection and alarms stop on this iPhone. The strap may still ring for the alarm it already stores.")
                        }
                }
            }
        }
        .navigationTitle("Strap").navigationBarTitleDisplayMode(.inline)
    }
}
