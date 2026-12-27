import Combine
import StrandAnalytics
import StrandSync
import UIKit
import UserNotifications
import WhoopStore

/// Owns the phone's long-lived parts and connects them. It is the app delegate because iOS also launches NOOP in the
/// background for the strap, without showing any screen: the link and the alarms must exist then too.
@MainActor
final class PhoneServices: NSObject, UIApplicationDelegate, ObservableObject {
    let sync = PhoneSyncModel()
    let collector = PhoneCollector()
    private(set) lazy var alarms = AlarmController(history: { [sync] in try? await sync.openStore() })
    private let batteryMonitor = BatteryMonitor()
    private let wifi = WiFiWatcher()
    private var cancellables = Set<AnyCancellable>()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(
            identifier: AlarmController.wakeCategory,
            actions: [UNNotificationAction(identifier: "up", title: "I'm up")], intentIdentifiers: [])])

        // Strap data goes to the Mac while it downloads and once more at the end.
        collector.onDataSaved = { [sync] in sync.loadSoon(); sync.autoSync(.dataSaved) }
        collector.onDownloadFinished = { [sync] in sync.autoSync(.downloadFinished) }
        collector.live.$historyBusy.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [sync] in sync.strapDownloading = $0 }.store(in: &cancellables)
        collector.live.$syncSession.compactMap { $0?.fraction }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [sync] in sync.strapProgress($0) }.store(in: &cancellables)
        collector.live.onBatteryReading = { [batteryMonitor, sync] in batteryMonitor.ingest($0); sync.autoSync(.strapWoke) }
        sync.askStrap = { [collector] in collector.ble?.requestSync(.foreground) }

        alarms.onDuty = { [collector] in collector.active }
        alarms.keepsAwakeOnStream = true
        // Sleeping heart rate for smart wake: the resting HR of the latest night the Mac scored.
        alarms.baseline = { [sync] in
            guard let d = sync.board.index.days.last(where: { $0.values["restingHr"] != nil }), let hr = d.values["restingHr"],
                  let night = ScoreHistory.noon(d.day) else { return nil }
            return WakeBaseline(bpm: hr, source: "mac-resting-hr \(d.day)", asOf: night)
        }
        // Each connection measures the strap clock: put the next alarm back on the strap then (as on the Mac).
        collector.live.$clock.compactMap { $0 }
            .removeDuplicates { abs($0.measuredAt - $1.measuredAt) < 60 && abs($0.offset - $1.offset) < 1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.alarms.syncDeviceAlarm() }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.alarms.timeZoneChanged() }.store(in: &cancellables)
        // `$…` publishes before the value is set, so look on the next turn.
        alarms.$next.map { _ in () }.merge(with: alarms.$followUpPending.map { _ in () }).receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refreshBackupNotices() }.store(in: &cancellables)
        alarms.$alarms.dropFirst().removeDuplicates().debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [sync] _ in sync.autoSync(.changed) }.store(in: &cancellables)
        collector.$active.dropFirst().removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] on in
            guard let self else { return }
            self.attachAlarms()
            self.alarms.dutyChanged()
            self.refreshBackupNotices()
            if on { BatteryMonitor.requestAuthorization(); self.sync.autoSync(.changed) }   // the Mac's alarms move here now
        }.store(in: &cancellables)
        sync.shareAlarms = { [weak self] client, store, mac in try await self?.shareAlarms(client, store, mac) }
        attachAlarms()
        Task { await sync.load() }
        wifi.start { [sync] in sync.autoSync(.joinedWiFi) }
        return true
    }

    private var attached = false
    private func attachAlarms() {
        guard !attached, let ble = collector.ble else { return }
        attached = true
        alarms.attach(live: collector.live, ble: ble)
    }

    /// NOOP came on screen: bring everything up to date.
    func opened() {
        sync.askStrap?()
        sync.autoSync(.opened)
    }

    // MARK: sharing with the Mac

    private static let adoptedKey = "noop.alarms.adoptedFrom", historyKey = "noop.alarms.historySharedAt"

    /// Send the alarms and their history; the first time, take over the ones the Mac had and send the result.
    private func shareAlarms(_ client: PhoneSyncClient, _ store: WhoopStore, _ mac: TrustedPeer) async throws {
        let d = UserDefaults.standard, id = DeviceIdentity.fingerprint(mac.publicKey)
        var from = Set(d.stringArray(forKey: Self.adoptedKey) ?? [])
        let started = Date().timeIntervalSince1970
        // A day of overlap: rows already there are ignored.
        let rows = try await store.alarmEvents(since: d.double(forKey: Self.historyKey) - 86_400, limit: 1000).map { $0.forSharing() }
        func send(_ adopted: Bool, _ history: [AlarmEventRow]) async throws -> AlarmShareReply {
            try await client.shareAlarms(AlarmShare(adopted: adopted, alarms: alarms.alarms, ownsStrapSlot: alarms.ownsStrapSlot, history: history))
        }
        let reply = try await send(collector.active && from.contains(id), rows)
        d.set(started, forKey: Self.historyKey)
        if !reply.companion {
            from.remove(id)   // the Mac runs its own alarms again; take them over next time
        } else if collector.active, !from.contains(id) {
            alarms.adopt(reply.alarms, ownsStrapSlot: reply.ownsStrapSlot)
            from.insert(id)
            d.set(Array(from), forKey: Self.adoptedKey)
            _ = try await send(true, [])
        }
        d.set(Array(from), forKey: Self.adoptedKey)
        sync.macRunsAlarms = !reply.companion
    }

    // MARK: notifications

    /// Keep the system's scheduled wake notifications in step with the next alarm (see `AlarmController.backupNotices`).
    private func refreshBackupNotices() {
        let center = UNUserNotificationCenter.current()
        Task { @MainActor in
            let pending = await center.pendingNotificationRequests().map(\.identifier)
            // No suspension below: the alarms can't change between reading them and scheduling.
            let next = collector.active ? alarms.next : nil
            let keep = Set([next.map(AlarmController.key), alarms.followUpKey].compactMap { $0 })
            center.removePendingNotificationRequests(withIdentifiers: pending.filter { id in
                AlarmController.key(ofNotification: id).map { !keep.contains($0) } ?? false
            })
            guard let next else { return }
            for n in AlarmController.backupNotices(for: next, now: Date()) {
                let c = UNMutableNotificationContent()
                c.title = "Time to wake up"
                c.body = "Double-tap your strap to stop, or tap here."
                c.sound = .default
                c.interruptionLevel = .timeSensitive
                c.categoryIdentifier = AlarmController.wakeCategory
                let when = UNTimeIntervalNotificationTrigger(timeInterval: max(1, n.at.timeIntervalSinceNow), repeats: false)
                center.add(UNNotificationRequest(identifier: n.id, content: c, trigger: when), withCompletionHandler: nil)
            }
        }
    }
}

extension PhoneServices: UNUserNotificationCenterDelegate {
    /// iOS is silent for the app on screen unless told otherwise.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Opening the wake notification, or its "I'm up", ends that alarm.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        await MainActor.run {
            guard let key = AlarmController.key(ofNotification: id) else { return }
            self.alarms.dismiss(key: key)
            center.removePendingNotificationRequests(withIdentifiers: AlarmController.notificationIds(for: key))
        }
    }
}
