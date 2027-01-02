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
    /// Smoothed live heart rate; its own observable, so only a view that shows it redraws. nil while nothing streams.
    let heart: LiveHeartRate
    /// Views on screen that show it.
    private var viewers = Set<String>()
    private var onScreen = true
    private(set) var ble: BLEManager?
    @Published private(set) var active = false
    private var cancellables = Set<AnyCancellable>()
    /// Called when new strap data was saved, and when a history download finished.
    var onDataSaved: (() -> Void)?
    var onDownloadFinished: (() -> Void)?
    /// Strap history is needed within minutes, in the background too (stress alerts).
    var wantsPromptHistory: (() -> Bool)?

    init() {
        heart = LiveHeartRate(following: live)
        // Relaunch: resume collecting if the user had started it.
        if BluetoothChoice.stored() == .allowed { start() }
        live.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
    }

    func start() {
        guard !PhoneOffline.on else { return }
        if ble == nil {
            let b = BLEManager(state: live, deviceId: "my-whoop")
            b.onStoredDataChanged = { [weak self] in self?.onDataSaved?() }
            b.onSyncDownloadFinished = { [weak self] _ in self?.onDownloadFinished?() }
            b.wantsPromptHistory = { [weak self] in self?.wantsPromptHistory?() ?? false }
            ble = b
        }
        ble?.setBluetoothAllowed(true)
        active = true
        if onScreen { viewers.forEach { ble?.startRealtime(owner: $0) } }
    }

    func stop() {
        ble?.setBluetoothAllowed(false)
        active = false
    }

    // The strap streams only while someone needs it. Each owner lets go of its own hold, so a closing view never ends the
    // stream an alarm's wake window watches.

    func startRealtime(owner: String) {
        guard viewers.insert(owner).inserted, active, onScreen else { return }
        ble?.startRealtime(owner: owner)
    }

    func stopRealtime(owner: String) {
        guard viewers.remove(owner) != nil else { return }
        release(owner)
    }

    /// A view stays open when NOOP leaves the screen; its stream must not.
    func setOnScreen(_ on: Bool) {
        guard on != onScreen else { return }
        onScreen = on
        for v in viewers { if !on { release(v) } else if active { ble?.startRealtime(owner: v) } }
    }

    private func release(_ owner: String) {
        guard let ble, ble.realtimeOwners.contains(owner) else { return }
        ble.stopRealtime(owner: owner)
    }

    var statusLine: String {
        guard active else { return "Not connected to this iPhone" }
        if live.historyBusy {
            let f = facts
            return "Downloading from your strap, \(Int(f.downloaded * 100))%" + (f.charging ? " · charging" : "")
        }
        if live.bluetoothDeniedBySystem { return "Bluetooth isn't allowed for NOOP" }
        if live.pairingStale { return "Pairing needs a reset" }
        if live.connected {
            var parts = [facts.charging ? "Charging" : "Connected"]
            if let b = live.batteryPct { parts.append("battery \(Int(b.rounded()))%") }
            return parts.joined(separator: " · ")
        }
        return "Looking for your strap…"
    }
}
