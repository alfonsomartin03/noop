import StrandSync
import SwiftUI
import WhoopStore

/// Pairing, storage and the ways to the profile and Diagnostics, out of the way of the scores.
struct PhoneSettingsView: View {
    @EnvironmentObject var sync: PhoneSyncModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink("Profile") { PhoneProfileView() }
                    NavigationLink("Diagnostics") { PhoneDiagnosticsView() }
                } footer: {
                    Text("This iPhone calculates your scores itself, from your strap's data and your profile. Diagnostics shows whether everything works.")
                }
                PhoneStressSettingsSection()
                Section {
                    TextField("Mac address (only if it isn't found)", text: $sync.host)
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
                    Text("On the Mac: Settings ▸ Sync & data ▸ iPhone sync ▸ Receive from iPhone, then Pair iPhone. Both devices must be on the same network; NOOP finds your Mac there by itself. Swipe a paired Mac to forget it. The Mac keeps all your data for good and calculates the same scores.")
                }
                Section {
                    if let st = sync.storage {
                        LabeledContent("NOOP data on this iPhone", value: ByteCountFormatter.string(fromByteCount: Int64(st.databaseBytes), countStyle: .file))
                        LabeledContent("Waiting for your Mac", value: sync.pending.rows == 0 ? "Nothing"
                            : "\(sync.pending.rows.formatted()) records, \(PhoneFormat.waiting(sync.pending) ?? "")")
                        if let t = sync.pending.oldestTs {
                            LabeledContent("Oldest waiting", value: Date(timeIntervalSince1970: TimeInterval(t)).formatted(date: .abbreviated, time: .shortened))
                        }
                        LabeledContent("Confirmed, kept until 10 days old", value: "\(st.waitingToDelete.formatted()) parts")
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
                    Text("This iPhone keeps 10 days of strap data, about 19 MB a day, and its scores. Older data is deleted once your Mac has confirmed it. If the Mac is away, data waits here; it is never deleted unconfirmed.")
                }
                Section("This iPhone") {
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
