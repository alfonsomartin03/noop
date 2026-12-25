import CoreBluetooth
import StrandSync
import SwiftUI
import WhoopStore

/// Pairing, the Mac's address and device checks, out of the way of the scores.
struct PhoneSettingsView: View {
    @EnvironmentObject var sync: PhoneSyncModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var bluetooth = BluetoothProbe()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Mac address or name (e.g. 192.168.1.20)", text: $sync.host)
                        .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Port", value: $sync.port, format: .number.grouping(.never)).keyboardType(.numberPad)
                    if sync.macs.isEmpty {
                        Button("Pair with Mac") { Task { await sync.pair() } }.disabled(sync.busy)
                    }
                    ForEach(sync.macs, id: \.publicKey) { mac in
                        LabeledContent(mac.name, value: "key \(DeviceIdentity.fingerprint(mac.publicKey))")
                            .swipeActions { Button("Forget", role: .destructive) { sync.forget(mac) } }
                    }
                    if let m = sync.notice { Text(m).font(.footnote).foregroundStyle(.secondary) }
                } header: {
                    Text("Your Mac")
                } footer: {
                    Text("On the Mac: Settings ▸ Sync & data ▸ iPhone sync ▸ Receive from iPhone, then Pair iPhone. Both devices must be on the same network. If your Mac's address changes, NOOP finds it by name. Swipe a paired Mac to forget it.")
                }
                Section {
                    if let st = sync.storage {
                        LabeledContent("NOOP data on this iPhone", value: ByteCountFormatter.string(fromByteCount: Int64(st.databaseBytes), countStyle: .file))
                        LabeledContent("Waiting for your Mac", value: sync.pending.rows == 0 ? "Nothing"
                            : "\(sync.pending.rows.formatted()) records, \(PhoneFormat.waiting(sync.pending) ?? "")")
                        if let t = sync.pending.oldestTs {
                            LabeledContent("Oldest waiting", value: Date(timeIntervalSince1970: TimeInterval(t)).formatted(date: .abbreviated, time: .shortened))
                        }
                        LabeledContent("Confirmed, deleted after 2 days", value: "\(st.waitingToDelete)")
                        if let last = st.lastReceiptAt {
                            LabeledContent("Mac last confirmed", value: Date(timeIntervalSince1970: TimeInterval(last)).formatted(date: .abbreviated, time: .shortened))
                        }
                        ForEach(Array(st.possiblyLost.enumerated()), id: \.offset) { _, span in
                            Text("May be missing on your Mac: \(Date(timeIntervalSince1970: TimeInterval(span.lowerBound)).formatted(date: .abbreviated, time: .shortened)) – \(Date(timeIntervalSince1970: TimeInterval(span.upperBound)).formatted(date: .abbreviated, time: .shortened)). This iPhone had already deleted it when the Mac's archive was restored or replaced.")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                    }
                    if let free = sync.freeBytes {
                        LabeledContent("Free space", value: ByteCountFormatter.string(fromByteCount: free, countStyle: .file))
                            .foregroundStyle(free < PhoneSyncModel.lowSpaceBytes ? .orange : .primary)
                    }
                } header: {
                    Text("Storage")
                } footer: {
                    Text("Strap data stays here until your Mac confirms it has it, then is deleted two days later. If the Mac is away, data waits here; it is never deleted unconfirmed.")
                }
                Section("This iPhone") {
                    LabeledContent("Bluetooth", value: bluetooth.state)
                    Button("Check Bluetooth") { bluetooth.check() }
                    LabeledContent("App version", value: PhoneFormat.version)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Pair with this Mac?", isPresented: Binding(get: { sync.pairingCode != nil },
                                                              set: { if !$0 { sync.answer(false) } })) {
                Button("Codes match") { sync.answer(true) }
                Button("Don't match", role: .cancel) { sync.answer(false) }
            } message: {
                Text("Check that your Mac shows \(sync.pairingCode ?? "").")
            }
        }
    }
}

/// Creates a central only when asked, so the permission prompt appears on a tap, never at launch. Never scans.
@MainActor
final class BluetoothProbe: NSObject, ObservableObject, CBCentralManagerDelegate {
    @Published var state = "Not checked"
    private var central: CBCentralManager?

    func check() {
        if central == nil { central = CBCentralManager(delegate: self, queue: nil) } else { update() }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in self.update() }
    }

    private func update() {
        switch central?.state {
        case .poweredOn: state = "Ready"
        case .poweredOff: state = "Off"
        case .unauthorized: state = "Not allowed"
        case .unsupported: state = "Unsupported"
        case .resetting: state = "Resetting"
        default: state = "Unknown"
        }
    }
}
