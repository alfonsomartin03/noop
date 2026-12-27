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
    let profile = ProfileStore()
    private(set) lazy var scoring = PhoneScoringModel(profile: profile, board: sync.board, openStore: { [sync] in try await sync.openStore() })
    private(set) lazy var stress = PhoneStressModel(openStore: { [sync] in try await sync.openStore() })
    private(set) lazy var alarms = AlarmController(history: { [sync] in try? await sync.openStore() })
    private let batteryMonitor = BatteryMonitor()
    private let wifi = WiFiWatcher()
    private var cancellables = Set<AnyCancellable>()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // iOS starts the app without a screen when the strap reports after NOOP was ended.
        let forStrap = options?[.bluetoothCentrals] != nil
        PhoneDiagnostics.shared.noteLaunch(background: forStrap, forStrap: forStrap)
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(
            identifier: AlarmController.wakeCategory,
            actions: [UNNotificationAction(identifier: "up", title: "I'm up")], intentIdentifiers: [])])

        // Strap data is scored here and goes to the Mac while it downloads and once more at the end.
        collector.onDataSaved = { [sync, scoring] in sync.loadSoon(); sync.autoSync(.dataSaved); scoring.request(.dataSaved) }
        collector.onDownloadFinished = { [weak self] in
            guard let self else { return }
            self.logDownload()
            self.scoring.request(.downloadFinished)
            self.sync.autoSync(.downloadFinished)
        }
        // Body stress needs the sleep and workouts the run before it found.
        scoring.afterRun = { [stress, collector] in await stress.update(onDuty: collector.active) }
        collector.wantsPromptHistory = { [stress] in stress.alertsOn }
        sync.reloadScores = { [scoring] in await scoring.reloadBoard() }
        sync.keepFrom = { [scoring] in scoring.keepFrom }
        sync.exchangeScoring = { [weak self] client, store in try await self?.exchangeScoring(client, store) }
        sync.board.saveActivity = { [weak self] type, workout in await self?.saveActivity(type, workout) ?? false }
        watchProfile()
        watchStrap()
        collector.live.$historyBusy.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [sync] in sync.strapDownloading = $0 }.store(in: &cancellables)
        collector.live.$syncSession.compactMap { $0?.fraction }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [sync] in sync.strapProgress($0) }.store(in: &cancellables)
        collector.live.onBatteryReading = { [batteryMonitor, sync] in batteryMonitor.ingest($0); sync.autoSync(.strapWoke) }
        sync.askStrap = { [collector] in collector.ble?.requestSync(.foreground) }

        alarms.onDuty = { [collector] in collector.active }
        alarms.keepsAwakeOnStream = true
        // Sleeping heart rate for smart wake: the resting HR of the latest scored night. Both closures only read what the
        // last scoring left in memory: an alarm never waits for a run.
        alarms.baseline = { [sync] in
            guard let d = sync.board.baseline.days.last(where: { $0.values["restingHr"] != nil }), let hr = d.values["restingHr"],
                  let night = ScoreHistory.noon(d.day) else { return nil }
            return WakeBaseline(bpm: hr, source: "noop-resting-hr \(d.day)", asOf: night)
        }
        alarms.sleepProgress = { [scoring, profile] in
            scoring.sleepGoal.progress(now: Int(Date().timeIntervalSince1970), age: profile.sleepNeedAge)
        }
        // Each connection measures the strap clock: put the next alarm back on the strap then (as on the Mac).
        collector.live.$clock.compactMap { $0 }
            .removeDuplicates { abs($0.measuredAt - $1.measuredAt) < 60 && abs($0.offset - $1.offset) < 1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.alarms.syncDeviceAlarm() }.store(in: &cancellables)
        // Alarms move at once; days whose boundaries moved are scored again when the zone has settled.
        let zoneChanged = Publishers.Merge(NotificationCenter.default.publisher(for: ZoneTimeline.didChange, object: ZoneTimeline.shared),
                                           NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: DispatchQueue.main).share()
        zoneChanged.sink { [weak self] _ in
            ZoneTimeline.shared.refreshFromSystem()
            self?.alarms.timeZoneChanged()
        }.store(in: &cancellables)
        zoneChanged.debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [scoring] _ in scoring.request(.zoneChanged) }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)
            .sink { [scoring] _ in scoring.request(.dayChanged) }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [collector] _ in collector.setOnScreen(false) }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [collector] _ in collector.setOnScreen(true) }.store(in: &cancellables)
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
            if on, !PhoneSetup.isRunning { BatteryMonitor.requestAuthorization() }
            self.sync.autoSync(.changed)   // the Mac's alarms move here now, or the Mac learns that the strap is free
        }.store(in: &cancellables)
        sync.shareAlarms = { [weak self] client, store, mac in try await self?.shareAlarms(client, store, mac) }
        attachAlarms()
        Task { await sync.load() }
        // Relaunched for the strap: iOS gives seconds, so keep to the background schedule.
        scoring.request(forStrap ? .dataSaved : .opened)
        if !PhoneOffline.on { wifi.start { [sync] in sync.autoSync(.joinedWiFi) } }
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
        scoring.request(.opened)
        sync.autoSync(.opened)
    }

    // MARK: profile and the Mac's scoring inputs

    /// The profile as last scored or exchanged, to tell the user's edits from the Mac's.
    private var knownProfile: ScoringProfile?

    /// A stepper changes a value many times: act once it rests.
    private func watchProfile() {
        knownProfile = profile.scoringProfile
        profile.objectWillChange.debounce(for: .seconds(1.5), scheduler: DispatchQueue.main).sink { [weak self] _ in
            guard let self else { return }
            let p = self.profile.scoringProfile
            guard p != self.knownProfile else { return }
            self.knownProfile = p
            PhoneDiagnostics.shared.log(.app, .info, "profile changed on this iPhone")
            self.scoring.request(.profileChanged)
            self.sync.autoSync(.changed)
        }.store(in: &cancellables)
    }

    /// Classifies a workout. No score depends on it: the pages only read the names again.
    private func saveActivity(_ type: ActivityType, _ w: WorkoutSummary) async -> Bool {
        var saved = true
        do {
            try await sync.openStore().editWorkoutLabel { WorkoutLabels.edit(type, from: w.startTs, to: w.endTs, in: $0) }
            sync.autoSync(.changed)
        } catch {
            PhoneDiagnostics.shared.log(.storage, .error, "activity type not saved: \(error.localizedDescription)")
            saved = false
        }
        await scoring.reloadBoard()
        return saved
    }

    /// What the last exchange brought that isn't a day: when it changes, days here are scored again.
    private struct MacInputs: Equatable {
        let corrections: [SleepCorrectionRow], labels: [WorkoutLabelRow], workouts: [WorkoutRow]
    }
    private var macInputs: MacInputs?

    /// Trades profile, corrections, days and baseline nights with the Mac, and scores again if that changes anything here.
    private func exchangeScoring(_ client: PhoneSyncClient, _ store: WhoopStore) async throws {
        let request = try await ScoringHandoff.request(store: store, profile: profile.scoringProfile)
        let reply = try await client.exchangeScoring(request)
        // An edit made here during the exchange is newer than the reply and stays.
        let edited = profile.scoringProfile != knownProfile
        let adopted = profile.adopt(reply.profile)
        if adopted, !edited { knownProfile = profile.scoringProfile }
        let days = try await ScoringHandoff.install(reply, to: request, into: store, openDays: scoring.openDays)
        scoring.noteMacAlgorithm(reply.algorithmKey)
        let inputs = MacInputs(corrections: reply.corrections, labels: reply.labels, workouts: reply.knownWorkouts)
        let changed = adopted || !days.isEmpty || reply.baseline != nil || inputs != macInputs
        macInputs = inputs
        guard changed else { return }
        PhoneDiagnostics.shared.log(.sync, .info, "from the Mac: \(days.count) days, "
            + (reply.baseline.map { "\($0.count) baseline nights" } ?? "baseline nights unchanged")
            + ", \(reply.corrections.count) sleep corrections" + (adopted ? ", newer profile" : ""))
        await scoring.reloadBoard()
        scoring.request(.handoff)
    }

    // MARK: the journal

    private func watchStrap() {
        let live = collector.live
        live.$connected.dropFirst().removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] on in
            guard let self else { return }
            if on { PhoneDiagnostics.shared.log(.strap, .info, "strap connected"); return }
            let why = !self.collector.active ? "stopped by the user"
                : live.bluetoothDeniedBySystem ? "Bluetooth isn't allowed for NOOP"
                : live.pairingStale ? "the pairing needs a reset" : "link lost"
            PhoneDiagnostics.shared.log(.strap, live.bluetoothDeniedBySystem || live.pairingStale ? .warning : .info, "strap disconnected: \(why)")
        }.store(in: &cancellables)
        live.$historyBusy.dropFirst().removeDuplicates().filter { $0 }
            .sink { _ in PhoneDiagnostics.shared.log(.strap, .info, "strap download started") }.store(in: &cancellables)
        live.$pairingStale.dropFirst().removeDuplicates().filter { $0 }
            .sink { _ in PhoneDiagnostics.shared.log(.strap, .warning, "the strap no longer accepts this iPhone's pairing") }.store(in: &cancellables)
        live.$strapNeedsReboot.dropFirst().removeDuplicates().filter { $0 }
            .sink { _ in PhoneDiagnostics.shared.log(.strap, .warning, "the strap reports new data but hands over none") }.store(in: &cancellables)
        // What alarms did since this launch; older events load from storage.
        var seen = Date().timeIntervalSince1970
        let kinds = [AlarmHistoryKind.decision: "wake time reached", AlarmHistoryKind.commandFailed: "the strap refused the alarm",
                     AlarmHistoryKind.commandTimedOut: "the strap didn't answer", AlarmHistoryKind.dismissal: "alarm stopped"]
        alarms.$history.dropFirst().receive(on: DispatchQueue.main).sink { rows in
            for e in rows.filter({ $0.recordedAt > seen }).sorted(by: { $0.recordedAt < $1.recordedAt }) {
                if e.kind == AlarmHistoryKind.deliveryOutcome {
                    let json = (try? JSONSerialization.jsonObject(with: Data((e.payload ?? "").utf8))) as? [String: Any]
                    let outcome = json?["outcome"] as? String ?? "unknown"
                    PhoneDiagnostics.shared.log(.alarm, ["failed", "missed", "unconfirmed"].contains(outcome) ? .warning : .info, "alarm delivery: \(outcome)")
                } else if let text = kinds[e.kind] {
                    PhoneDiagnostics.shared.log(.alarm, .info, text)
                }
            }
            seen = max(seen, rows.map(\.recordedAt).max() ?? seen)
        }.store(in: &cancellables)
    }

    private func logDownload() {
        let live = collector.live
        if let trouble = live.lastSyncOutcome {
            PhoneDiagnostics.shared.log(.strap, .warning, "strap download ended after \(live.syncSavedRows) records: \(trouble)")
        } else {
            PhoneDiagnostics.shared.log(.strap, .info, "strap download finished: \(live.syncSavedRows) records")
        }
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
            try await client.shareAlarms(AlarmShare(adopted: adopted, alarms: alarms.alarms, ownsStrapSlot: alarms.ownsStrapSlot, history: history,
                                                      collecting: collector.active))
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
        guard !PhoneOffline.on else { return }   // would remove the real alarms' notices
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
            if id.hasPrefix(PhoneStressModel.noticePrefix) { self.stress.openBreathing = true; return }
            guard let key = AlarmController.key(ofNotification: id) else { return }
            self.alarms.dismiss(key: key)
            center.removePendingNotificationRequests(withIdentifiers: AlarmController.notificationIds(for: key))
        }
    }
}
