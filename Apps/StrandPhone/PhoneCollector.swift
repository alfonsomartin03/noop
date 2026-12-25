import Foundation
import Combine
import WhoopStore

/// The iPhone's strap link (#78): the same BLEManager, Collector and Backfiller as the Mac (persist before ack,
/// undecoded history kept), writing into this phone's store, which is also the sync outbox. It is the only device talking
/// to the strap, so alarms and strap settings go through it. The link stays up in the background; if iOS ends the app,
/// nothing was acknowledged that was not saved. Bluetooth starts only after the user connects the strap here.
@MainActor
final class PhoneCollector: ObservableObject {
    let live = LiveState()
    private(set) var ble: BLEManager?
    @Published private(set) var active = false
    private var cancellables = Set<AnyCancellable>()
    /// Called when new strap data was saved, and when a history download finished.
    var onDataSaved: (() -> Void)?
    var onDownloadFinished: (() -> Void)?

    init() {
        // Relaunch: resume collecting if the user had started it.
        if BluetoothChoice.stored() == .allowed { start() }
        live.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
    }

    func start() {
        if ble == nil {
            let b = BLEManager(state: live, deviceId: "my-whoop")
            b.onStoredDataChanged = { [weak self] in self?.onDataSaved?() }
            b.onSyncDownloadFinished = { [weak self] _ in self?.onDownloadFinished?() }
            ble = b
        }
        ble?.setBluetoothAllowed(true)
        active = true
    }

    func stop() {
        ble?.setBluetoothAllowed(false)
        active = false
    }

    var statusLine: String {
        guard active else { return "Not connected to this iPhone" }
        // Status only: the phone shows no live heart rate or other raw readings (owner rule, 2026-11-27).
        if live.historyBusy { return "Downloading from your strap…" }
        if live.bluetoothDeniedBySystem { return "Bluetooth isn't allowed for NOOP" }
        if live.pairingStale { return "Pairing needs a reset" }
        if live.connected {
            var parts = ["Connected"]
            if let b = live.batteryPct { parts.append("battery \(Int(b.rounded()))%") }
            return parts.joined(separator: " · ")
        }
        return "Looking for your strap…"
    }
}
