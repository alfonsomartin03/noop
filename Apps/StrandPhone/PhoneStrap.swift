import SwiftUI

/// Everything that controls the strap: the connection, heart-rate broadcast, battery alerts and history download. The
/// strap talks to one device, so with companion mode on the Mac these exist only here.
struct PhoneStrapView: View {
    @EnvironmentObject var collector: PhoneCollector
    @Environment(\.dismiss) private var dismiss
    @AppStorage(BatteryMonitor.lowEnabledKey) private var lowAlert = true
    @AppStorage(BatteryMonitor.fullEnabledKey) private var fullAlert = true
    @State private var confirmConnect = false
    @State private var confirmStop = false

    private var live: LiveState { collector.live }

    var body: some View {
        NavigationStack {
            Form {
                connection
                if collector.active {
                    Section {
                        Toggle("Heart-rate broadcast", isOn: Binding(get: { live.hrBroadcast ?? false },
                                                                    set: { collector.ble?.setHRBroadcast($0) }))
                            .disabled(!live.bonded)
                    } footer: {
                        Text(live.bonded ? "Shares your live heart rate over standard Bluetooth with bike computers, watches and gym equipment. It stays on until you turn it off."
                                         : "Available once the strap is connected.")
                    }
                    Section {
                        Toggle("Battery low", isOn: $lowAlert)
                        Toggle("Fully charged", isOn: $fullAlert)
                    } header: { Text("Battery alerts") }
                    .onChange(of: lowAlert || fullAlert) { _, on in if on { BatteryMonitor.requestAuthorization() } }
                    history
                }
            }
            .navigationTitle("Strap")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var connection: some View {
        Section {
            LabeledContent("Status", value: collector.active ? (live.bonded ? "Connected" : collector.statusLine) : "Not connected to this iPhone")
            if collector.active {
                if let b = live.batteryPct { LabeledContent("Battery", value: "\(Int(b.rounded()))%") }
                if let f = live.deviceInfo?.firmware { LabeledContent("Firmware", value: f) }
                if live.bluetoothDeniedBySystem {
                    Text("Allow Bluetooth in iOS Settings ▸ Apps ▸ NOOP.").font(.footnote)
                }
                if live.pairingStale {
                    Text("The strap no longer recognises this iPhone. In iOS Settings ▸ Bluetooth, tap ⓘ next to your WHOOP and forget it, then look for the strap again.").font(.footnote)
                }
                if !live.connected { Button("Look for the strap again") { collector.ble?.restartPairing() } }
                Button("Stop using this iPhone", role: .destructive) { confirmStop = true }
                    .confirmationDialog("Stop using this iPhone for the strap?", isPresented: $confirmStop, titleVisibility: .visible) {
                        Button("Stop", role: .destructive) { collector.stop() }
                    } message: {
                        Text("Data collection and alarms stop on this iPhone. The strap may still ring for the alarm it already stores.")
                    }
            } else {
                Button("Connect strap") { confirmConnect = true }
                    .confirmationDialog("Connect your strap to this iPhone?", isPresented: $confirmConnect, titleVisibility: .visible) {
                        Button("Connect") { collector.start() }
                    } message: {
                        Text("Turn off or remove the WHOOP app first. If NOOP on your Mac uses the strap, turn on companion mode there too (Settings ▸ Sync & data ▸ iPhone sync). The strap talks to one device at a time.")
                    }
            }
        } footer: {
            if collector.active, !live.connected {
                Text("Keep the strap close. If it isn't found, put it in pairing mode by tapping the top of the strap repeatedly until its lights flash blue, and accept the pairing request.")
            }
        }
    }

    private var history: some View {
        Section {
            if live.historyBusy {
                LabeledContent("Downloading", value: "\(live.syncSavedRows.formatted()) records")
                Button("Stop download") { collector.ble?.cancelWhoop5History() }
            } else {
                Button("Download strap history now") { collector.ble?.pullWhoop5History(automatic: true) }.disabled(!live.bonded)
            }
            if let t = live.lastSyncedAt {
                LabeledContent("Last download", value: PhoneFormat.when(Date(timeIntervalSince1970: t)))
            }
        } header: { Text("History") } footer: {
            Text("NOOP also downloads by itself while the strap is connected.")
        }
    }
}
