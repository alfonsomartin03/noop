import SwiftUI
import AppKit
import os
import Combine
import WhoopProtocol
import StrandSync
import WhoopStore
import StrandAnalytics

/// Root app state: owns the live BLE connection state, the CoreBluetooth engine, the on-device
/// store read model, and the WHOOP-export importer.
@MainActor
final class AppModel: ObservableObject {
    /// Shared device id for both live capture (BLEManager) and imported history.
    // Single-strap app: one fixed id keys everything in the database.
    let deviceId = "my-whoop"
    /// Observable snapshot driven by the BLE engine (connection, HR, battery, log).
    let live: LiveState
    /// CoreBluetooth engine — scans, connects, bonds, streams.
    let ble: BLEManager
    /// Read model over the on-device store (dashboard + detail screens).
    let repo: Repository
    /// User profile (age/sex/body/HR-max) for zones, calories, baselines.
    let profile = ProfileStore()
    /// On-device WHOOP-style recovery/strain/sleep computation from raw strap streams.
    let intelligence: IntelligenceEngine
    /// Low-battery / charging-complete notifications.
    let batteryMonitor = BatteryMonitor()
    /// Wake alarms (host-driven; see AlarmController). History persists in the local store.
    let alarms: AlarmController
    /// Morning / evening check-in preferences (entries live in the store).
    let checkIns = CheckInSettings()
    /// iPhone sync receiver and pairing (#79). Off unless the user turns it on.
    private(set) var sync: MacSyncService!

    /// Import status surfaced to Settings → Sync & data.
    @Published var importing = false
    @Published var importSummary: String?

    /// Smoothed, display-ready live heart rate. Every screen shows this, not the raw per-beat value (which swings with
    /// HRV). Kept off AppModel so ~1 Hz beats don't redraw every view that observes the model.
    let heart: LiveHeartRate
    private var analysisDebounce: Task<Void, Never>?
    private var zoneChangeWork: Task<Void, Never>?
    private var lastDataVersionBump = Date.distantPast
    private var hrCancellables = Set<AnyCancellable>()

    // Wiring order: live state -> BLE engine -> repository -> analytics, then the refresh hooks below.
    init() {
        // Log the system time zone (it follows the device's location) so each night resolves on the clock it was slept on.
        ZoneTimeline.shared.startTracking()
        CheckInReminders.shared.install()
        let live = LiveState()
        self.live = live
        self.heart = LiveHeartRate(following: live)
        self.ble = BLEManager(state: live, deviceId: "my-whoop")
        self.repo = Repository(deviceId: "my-whoop")
        repo.prewarm()   // open the store and read the dashboard rows while the window is built
        self.intelligence = IntelligenceEngine(repo: repo, profile: profile, deviceId: "my-whoop")
        let repoRef = repo
        self.alarms = AlarmController(history: { await repoRef.storeHandle() })
        // Uploads from a paired iPhone land in the same store; they are scored when the phone asks for its scores.
        self.sync = MacSyncService(store: { await repoRef.storeHandle() },
                                   onDataReceived: { [weak self] in self?.phoneDataArrived() })
        // New strap data (offload / stored-data pull) → recompute scores, refresh caches, redraw screens.
        // When new strap data lands: show raw rows immediately, recompute scores, then refresh the UI again.
        ble.onStoredDataChanged = { [weak self] in
            guard let self else { return }
            // A pull saves dozens of chunks per second. Re-scoring 21 days after each one pinned the CPU, so show raw rows
            // at a throttled rate and run the (expensive) scoring once, after the chunks stop arriving.
            let nowT = Date()
            if nowT.timeIntervalSince(self.lastDataVersionBump) > 2 {
                self.lastDataVersionBump = nowT
                self.repo.dataVersion += 1                       // stored HR shows promptly
            }
            self.analysisDebounce?.cancel()
            self.analysisDebounce = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 8_000_000_000)   // quiet period after the last chunk
                guard let self, !Task.isCancelled else { return }
                await self.intelligence.analyzeRecent()          // then scores catch up (refreshes the repo)
                await self.repo.refresh()
                self.repo.dataVersion += 1
                await self.refreshSummaryDetails()
            }
        }
        // Battery readings (0x2A19, GET_BATTERY_LEVEL) feed the notification policy.
        live.onBatteryReading = { [weak self] r in self?.batteryMonitor.ingest(r) }
        if BatteryMonitor.isEnabled(BatteryMonitor.lowEnabledKey) || BatteryMonitor.isEnabled(BatteryMonitor.fullEnabledKey) {
            BatteryMonitor.requestAuthorization()
        }
        // In companion mode the iPhone holds the strap link, so it runs the alarms and this Mac only shows them.
        alarms.onDuty = { !CompanionMode.isOn }
        alarms.attach(live: live, ble: ble)
        // Sleeping-HR baseline for smart wake, with provenance: NOOP's own most recent nightly resting HR, else an
        // imported one (labelled as such). Its age is checked by the policy.
        alarms.baseline = { [weak self] in
            guard let self else { return nil }
            func pick(_ rows: [DailyMetric], _ label: String) -> WakeBaseline? {
                guard let d = rows.last(where: { $0.restingHr != nil }), let hr = d.restingHr,
                      let r = ZoneTimeline.shared.dayRange(d.day) else { return nil }
                return WakeBaseline(bpm: Double(hr), source: "\(label) \(d.day)", asOf: Date(timeIntervalSince1970: TimeInterval(r.from)))
            }
            return pick(self.repo.estimates.values.sorted { $0.day < $1.day }, "noop-resting-hr")
                ?? pick(self.repo.official.values.sorted { $0.day < $1.day }, "imported-resting-hr")
        }
        // Sleep-goal progress: tonight's main session so far (from the latest sync) against the target set for it, with the
        // time the synced data reaches so the policy can reject stale progress.
        alarms.sleepProgress = { [weak self] in
            guard let self else { return nil }
            let now = Int(Date().timeIntervalSince1970)
            let recent = self.repo.recentSleepEpisodes.filter { $0.endTs > now - 3 * 3600 && $0.isMainSleep }
            guard let last = recent.max(by: { $0.endTs < $1.endTs }), let sid = last.sessionId else { return nil }
            let eps = recent.filter { $0.sessionId == sid }
            let asleep = eps.reduce(0.0) { $0 + Double($1.endTs - $1.startTs) * ($1.efficiency ?? 0.9) } / 60
            let start = eps.map(\.startTs).min() ?? last.startTs
            // Profiles without an estimate (under 18) keep the usual-sleep denominator.
            let past = self.repo.days.suffix(14).compactMap(\.totalSleepMin)
            guard let need = self.repo.targetForNight(startingAt: start, sessionId: sid, age: self.profile.sleepNeedAge)
                    ?? SleepNeed.summarize(officialNeed: nil, officialDebt: nil, asleep: asleep, recentAsleep: past)?.needMin else { return nil }
            return SleepGoalProgress(asleepMin: asleep, needMin: need, sessionId: sid, sessionKind: last.kind,
                                     dataThrough: Date(timeIntervalSince1970: TimeInterval(last.endTs)))
        }
        // A finished (or stopped) pull goes straight to processing, shown as its own stage.
        ble.onSyncDownloadFinished = { [weak self] complete in self?.runPostSyncProcessing(downloadComplete: complete) }
        // Each (re)connect measures the strap clock; re-store the next alarm on the strap then, so a deadline set while
        // disconnected (or consumed when it rang) is put back and verified by read-back.
        // `$clock` publishes in willSet: hop to the next main-queue turn so the controller reads the NEW estimate (it
        // used to read the previous one, so after a clock jump the first check kept the old offset). A changed offset
        // is never a duplicate, so a SET_CLOCK read-back re-arms even right after the pull's own measurement.
        live.$clock.compactMap { $0 }
            .removeDuplicates { abs($0.measuredAt - $1.measuredAt) < 60 && abs($0.offset - $1.offset) < 1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.alarms.syncDeviceAlarm() }.store(in: &hrCancellables)

        sync.applyCompanionMode = { [weak self] on in self?.ble.setCompanionMode(on); self?.alarms.dutyChanged() }
        sync.strapConnected = { [weak live] in live?.connected ?? false }
        live.$connected.filter { $0 }.sink { [weak self] _ in self?.sync.strapReached() }.store(in: &hrCancellables)
        // Today, the menu bar, the live sheet and Settings read these through the model.
        Publishers.Merge(sync.$companionMode.removeDuplicates().dropFirst(), sync.$phoneHoldsStrap.removeDuplicates().dropFirst())
            .sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &hrCancellables)
        sync.onScoresWanted = { [weak self] in self?.scorePhoneData() }
        sync.onAlarmHistory = { [weak self] in self?.alarms.loadHistory() }
        sync.takeAlarms = { [weak self] share in
            guard let self, CompanionMode.isOn else { return AlarmShareReply(companion: false, alarms: [], ownsStrapSlot: false) }
            // Read before mirroring: what this Mac had is what a new phone takes over.
            let reply = AlarmShareReply(companion: true, alarms: self.alarms.alarms, ownsStrapSlot: self.alarms.ownsStrapSlot)
            if share.adopted { self.alarms.mirror(share.alarms, ownsStrapSlot: share.ownsStrapSlot) }
            return reply
        }
        sync.takeProfile = { [weak self] theirs in
            guard let self else { return nil }
            // A fixture launch shares the real app's settings: it must not change them.
            if LaunchMode.fixtureStore == nil, self.profile.adopt(theirs) { self.profileAdopted() }
            return self.profile.scoringProfile
        }
        // The wearer (or this Mac) changed time zone. Both are watched: when the iPhone reported the move first, the
        // timeline doesn't change again as this Mac follows, but the Mac's alarms still have to.
        Publishers.Merge(NotificationCenter.default.publisher(for: ZoneTimeline.didChange, object: ZoneTimeline.shared),
                         NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.timeZoneChanged() }.store(in: &hrCancellables)
        // Display zones changed (#113): the phone's zone minutes are rebuilt for every scored day on the next refresh.
        profile.$zoneScheme.removeDuplicates().dropFirst()
            .sink { [weak self] _ in Task { await self?.refreshSummaryDetails() } }.store(in: &hrCancellables)
        sync.onLabels = { [weak self] in self?.repo.dataVersion += 1 }   // no score depends on a label: screens reload
        sync.onPhonePaired = { [weak self] in Task { await self?.refreshSummaryDetails(); await self?.refreshSummaryDetails() } }
        sync.restore()
        if let mode = LaunchMode.fixtureBattery, ["cycle", "charging"].contains(mode) { playFixtureBattery(mode) }
        if LaunchMode.fixtureAlarmHistory { seedFixtureAlarmHistory() }

        // Turn the strap's offloaded raw data into dashboard scores on launch and every 15
        // minutes, so recovery / strain / sleep populate from the strap itself with no import.
        // IntelligenceEngine computes, persists under "my-whoop-noop", and refreshes the dashboard.
        // Background loop: analyse on launch, then every 15 min (same cadence as the strap offload).
        Task { [weak self] in
            guard let self else { return }
            await self.repo.refresh()                          // surface any imported data at once
            try? await Task.sleep(nanoseconds: 6_000_000_000)  // give the first offload a moment
            await self.intelligence.recomputeIfRulesChanged()  // one-time full re-score after a scoring-rule change
            while !Task.isCancelled {
                await self.intelligence.analyzeRecent()
                await self.refreshSummaryDetails()
                try? await Task.sleep(nanoseconds: 900_000_000_000)  // 15 min, matches the offload cadence
            }
        }
    }

    /// Alarms move at once; reminders, scores and the phone's summaries follow once the zone has settled. Only days whose
    /// boundaries moved are re-scored (docs/sprints/TIME_ZONE_CHANGES.md).
    private func timeZoneChanged() {
        ZoneTimeline.shared.refreshFromSystem()
        alarms.timeZoneChanged()
        repo.dataVersion += 1
        zoneChangeWork?.cancel()
        zoneChangeWork = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !Task.isCancelled else { return }
            let done = Set(await self.repo.checkIns(from: Repository.dayString(Date()), to: "9999-12-31").map { "\($0.localDate)|\($0.session)" })
            await CheckInReminders.shared.reschedule(settings: self.checkIns, done: done)
            await self.scoreWhenFree()
            await self.repo.refresh()   // "today" can move even when no score did
            self.repo.dataVersion += 1
            await self.refreshSummaryDetails()
        }
    }

    /// The iPhone sent a newer profile: days still open here are scored again with it.
    private func profileAdopted() {
        Task { @MainActor in
            await scoreWhenFree()
            await repo.refresh()
            repo.dataVersion += 1
            await refreshSummaryDetails()
        }
    }

    /// Score, waiting (bounded) for a run already in progress so that the latest input is included.
    @discardableResult
    private func scoreWhenFree() async -> Bool {
        var ok = await intelligence.analyzeRecent()
        var waited = 0
        while !ok, intelligence.computing, waited < 120, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            waited += 1
            if !intelligence.computing { ok = await intelligence.analyzeRecent() }
        }
        return ok
    }

    private var phoneScoring = false, phoneScoringRetryAt = Date.distantPast
    private var phoneDebounce: Task<Void, Never>?

    /// Show raw rows promptly. The phone asks for scores once it has sent everything (`onScoresWanted`); the timer covers one
    /// that left before asking. It is longer than the pause between two uploads of one strap download.
    private func phoneDataArrived() {
        if Date().timeIntervalSince(lastDataVersionBump) > 2 { lastDataVersionBump = Date(); repo.dataVersion += 1 }
        phoneDebounce?.cancel()
        phoneDebounce = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled else { return }
            self?.scorePhoneData()
        }
    }

    /// Scores everything the phone has sent, uploads that arrive meanwhile included, then tells it the scores are ready. Runs
    /// in its own task: a later upload must not cancel it half way.
    private func scorePhoneData() {
        guard !phoneScoring, sync.scoresPending, Date() >= phoneScoringRetryAt else { return }
        phoneScoring = true
        Task { @MainActor in
            defer { phoneScoring = false }
            while sync.scoresPending {
                let count = sync.uploadCount
                guard await scoreWhenFree() else { phoneScoringRetryAt = Date().addingTimeInterval(30); return }
                await repo.refresh()
                repo.dataVersion += 1
                while refreshingSummaryDetails { try? await Task.sleep(nanoseconds: 200_000_000) }   // one that began before
                guard await refreshSummaryDetails() else { phoneScoringRetryAt = Date().addingTimeInterval(30); return }
                sync.markScored(through: count)
            }
        }
    }

    private static let syncLog = Logger(subsystem: "com.noopapp.noop", category: "sync")

    /// Post-download stage: recompute sleep, recovery and strain from what was saved, then refresh the dashboard.
    /// The UI shows "Processing" until this returns; success is reported only if scoring actually finished.
    private func runPostSyncProcessing(downloadComplete: Bool) {
        analysisDebounce?.cancel()
        live.processingStatus = "Updating sleep, recovery, and activity metrics…"
        let started = Date()
        if LaunchMode.diagnostics { AppModel.syncLog.notice("Processing: started (download \(downloadComplete ? "complete" : "ended early", privacy: .public))") }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.scoreWhenFree()
            await self.repo.refresh()
            self.repo.dataVersion += 1
            self.live.processingStatus = nil
            if LaunchMode.diagnostics { AppModel.syncLog.notice("Processing: \(ok ? "finished" : "FAILED", privacy: .public) in \(Int(Date().timeIntervalSince(started)), privacy: .public) s") }
            if ok {
                if downloadComplete {
                    self.live.syncSession?.processingFinished()
                    self.live.lastSyncOutcome = nil
                }
            } else {
                self.live.lastSyncOutcome = "Data saved, but updating scores failed: \(self.intelligence.note ?? "unknown error")"
            }
        }
    }

    /// Save a sleep correction and re-score the days it touches. The correction is stored as source data, so later
    /// syncs and re-scores keep applying it; automatic labels never override it.
    func correctSleep(_ c: SleepCorrection) {
        Task { @MainActor in
            guard let store = await repo.storeHandle() else { return }
            do { try await store.saveSleepCorrection(SleepCorrections.row(c)) } catch { return }
            await intelligence.analyzeRecent()
            await repo.refresh()
            repo.dataVersion += 1
            await refreshSummaryDetails()
        }
    }

    /// Synthetic alarm history in the fixture copy (see `LaunchMode.fixtureAlarmHistory`): one occurrence per status, at
    /// 06:40 on each of the last four mornings so the timeline can line up with the copy's own sleep estimates.
    private func seedFixtureAlarmHistory() {
        Task { @MainActor [weak self] in
            guard let self, LaunchMode.fixtureStore != nil, let store = await self.repo.storeHandle() else { return }
            let cal = Calendar.current
            var rows: [AlarmEventRow] = []
            let kinds = ["dismissed", "unconfirmed", "macOnly", "failed"]
            for (i, k) in kinds.enumerated() {
                guard let day = cal.date(byAdding: .day, value: -(i + 1), to: cal.startOfDay(for: Date())),
                      let deadline = cal.date(bySettingHour: 7, minute: 0, second: 0, of: day) else { continue }
                let occ = "fixture-\(k)@\(Int(deadline.timeIntervalSince1970))"
                let decided = deadline.addingTimeInterval(-20 * 60).timeIntervalSince1970
                func row(_ kind: String, _ dt: Double, _ p: [String: Any], prov: String = "host", strap: Bool = false) -> AlarmEventRow {
                    AlarmEventRow(occurrenceId: occ, kind: kind, recordedAt: decided + dt, deviceTs: strap ? Int(decided + dt) : nil,
                                  mappedHostTs: strap ? decided + dt : nil, receivedAt: decided + dt, provenance: prov,
                                  dedupeKey: "fixture:\(occ):\(kind):\(dt)", payload: AlarmHistory.payload(p))
                }
                rows.append(row(AlarmHistoryKind.scheduled, -1200, ["alarmId": "fixture", "mode": "Smart wake, 30-min window",
                                                                   "deadline": deadline.timeIntervalSince1970,
                                                                   "windowStart": deadline.timeIntervalSince1970 - 1800,
                                                                   "timeZone": TimeZone.current.identifier, "policyVersion": SmartWakePolicy.current.version]))
                rows.append(row(AlarmHistoryKind.decision, 0, ["trigger": "hrRun", "reason": "Heart rate stayed above your sleeping level for 60 s",
                                                               "evidenceQuality": "3 qualifying windows, 58 samples", "baselineSource": "noop-resting-hr (fixture)",
                                                               "policyVersion": SmartWakePolicy.current.version]))
                rows.append(row(AlarmHistoryKind.notification, 1, ["outcome": "submitted"]))
                switch k {
                case "dismissed":
                    rows.append(row(AlarmHistoryKind.commandRequested, 1, ["command": "run"]))
                    rows.append(row(AlarmHistoryKind.strapEvent, 2, ["event": "HAPTICS_FIRED"], prov: "live", strap: true))
                    rows.append(row(AlarmHistoryKind.dismissal, 18, ["source": "strap"]))
                case "unconfirmed":
                    rows.append(row(AlarmHistoryKind.commandRequested, 1, ["command": "run"]))
                    rows.append(row(AlarmHistoryKind.deliveryOutcome, 32, ["outcome": "unconfirmed", "detail": "The strap accepted the alarm but didn't report vibrating"]))
                case "macOnly":
                    rows.append(row(AlarmHistoryKind.deliveryOutcome, 1, ["outcome": "macOnly", "detail": "Strap not reachable for a buzz"]))
                default:
                    rows.append(row(AlarmHistoryKind.deliveryOutcome, 11, ["outcome": "failed", "detail": "No answer from the strap to the alarm time"]))
                }
            }
            _ = try? await store.appendAlarmEvents(rows)
            self.alarms.loadHistory()
            FileHandle.standardError.write(Data("[fixture] alarm history seeded (\(rows.count) rows)\n".utf8))
        }
    }

    /// Synthetic battery states for visual checks of a fixture launch (see `LaunchMode.fixtureBattery`): 8 s each.
    private func playFixtureBattery(_ mode: String) {
        // Each step: connection, percent, then the strap events that state would come from.
        typealias Step = (connected: Bool, pct: Int, events: [Whoop5EventKind])
        let steps: [Step] = mode == "charging" ? [(true, 62, [.batteryPackConnected, .chargingOn])]
            : [(true, 62, [.batteryPackRemoved]),                       // detached (explicit event)
               (true, 62, [.batteryPackConnected]),             // attached, charging unknown
               (true, 63, [.chargingOn]),                       // confirmed charging
               (true, 100, []),                                 // full
               (false, 100, [])]                                // disconnected: stale, unknown
        Task { @MainActor [weak self] in
            for (i, s) in steps.enumerated() {
                guard let self else { return }
                if s.connected && !self.live.connected { self.live.beginConnection() }
                self.live.connected = s.connected
                if !s.connected { self.live.resetTelemetry() }
                if s.connected {
                    for e in s.events { self.live.applyChargingEvent(e, eventAt: Date()) }
                    self.live.updateBattery(BatteryReading(percent: s.pct, charging: nil, at: Date().timeIntervalSince1970, source: .vendorCommand))
                }
                FileHandle.standardError.write(Data("[fixture] battery step \(i)\n".utf8))
                try? await Task.sleep(nanoseconds: 8_000_000_000)
            }
        }
    }

    func scan() { ble.connect() }
    /// Remember whether NOOP may use Bluetooth (survives relaunch). Allowing while macOS denies NOOP opens the
    /// Privacy pane, since only the system can lift that.
    func setBluetoothAllowed(_ allowed: Bool) {
        ble.setBluetoothAllowed(allowed)
        if allowed, live.bluetoothDeniedBySystem { openBluetoothPrivacySettings() }
    }
    /// Open System Settings ▸ Privacy & Security ▸ Bluetooth.
    func openBluetoothPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
            NSWorkspace.shared.open(url)
        }
    }
    func disconnect() { ble.disconnect() }
    /// Retry pairing from scratch after the strap forgot this Mac (see `LiveState.pairingStale`).
    func restartPairing() { ble.restartPairing() }
    /// Open System Settings ▸ Bluetooth, where the stale WHOOP entry has to be forgotten.
    func openBluetoothSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Enable the realtime stream + mark it wanted so the keep-alive re-arms it (can't lapse).
    func startRealtimeHR(owner: String = "ui") { ble.startRealtime(owner: owner) }
    /// Stop the realtime stream and clear the live reading (HR is still recorded by the strap and offloaded in history).
    func stopRealtimeHR(owner: String = "ui") { ble.stopRealtime(owner: owner) }
    /// Turn the strap's standard heart-rate broadcast on/off (WHOOP 4.0).
    func setHRBroadcast(_ on: Bool) { ble.setHRBroadcast(on) }
    /// Ask the strap for a fresh battery reading and whether its charging pack is on (5.0; ignored on 4.0).
    func getBattery() { ble.send(.getBatteryLevel, payload: [0x00]); ble.refreshChargingState() }

    /// Import a Whoop CSV export (.zip or folder) → on-device store, then refresh the dashboard.
    // security-scoped access is required to read files picked from the file dialog in a sandboxed app.
    func importWhoop(url: URL) {
        importing = true
        importSummary = nil
        Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                guard let store = await repo.storeHandle() else {
                    importSummary = "Couldn't open the local store."; importing = false; return
                }
                let summary = try await WhoopImporter.importExport(url: url, into: store, deviceId: deviceId)
                await repo.refresh()
                await intelligence.analyzeRecent()   // refresh NOOP estimates so they can be compared with the import
                let span: String
                if let a = summary.earliest, let b = summary.latest {
                    let f = DateFormatter(); f.dateFormat = "MMM yyyy"
                    span = " · \(f.string(from: a))–\(f.string(from: b))"
                } else { span = "" }
                importSummary = "Imported \(summary.recordCount) records\(span)"
            } catch {
                importSummary = "Import failed: \(error)"
            }
            importing = false
        }
    }

    // MARK: - iPhone detail (#79/#80)

    private var refreshingSummaryDetails = false
    private var syncedSleepNeedNights: [String: Double]?
    private var syncedSleepExertion: SleepNeed.Exertion?
    private var syncedSleepNeedEligibility: Bool?
    /// Display-zone identity the phone's summaries were last built with.
    static let syncedZoneSchemeKey = "noop.sync.zoneScheme"

    /// Rebuilds the detail numbers and chart minutes a paired iPhone gets: the last 3 days, every rescored one, kept days
    /// without chart minutes, plus up to 30 older scored days without detail. Skipped entirely until an iPhone is paired
    /// (Mac-only users pay nothing). False when something couldn't be saved.
    @discardableResult
    func refreshSummaryDetails() async -> Bool {
        guard !sync.phones.isEmpty, !refreshingSummaryDetails else { return true }
        refreshingSummaryDetails = true
        defer { refreshingSummaryDetails = false }
        guard let store = await repo.storeHandle() else { return false }
        let noopId = deviceId + "-noop"
        let recent = Array(repo.days.suffix(3).map(\.day))
        let rescored = intelligence.takeRecomputedDays()
        let missing = ((try? await store.daysMissingSummaryDetail(deviceId: noopId)) ?? []).suffix(30)
        let kept = Array(repo.estimates.keys.sorted().suffix(PhoneRetention.days))
        let unplotted = (try? await store.daysMissingExtras(deviceId: noopId, days: kept)) ?? kept
        // A display-zone change revises every scored day's zone minutes through the same summary path (#113).
        let scheme = profile.zoneScheme.identity
        let schemeChanged = UserDefaults.standard.string(forKey: Self.syncedZoneSchemeKey) != scheme
        let all = schemeChanged ? Array(repo.estimates.keys) : []
        let inputs = profile.scoringProfile, now = Int(Date().timeIntervalSince1970)
        var failed = false
        let days = Array(Set(recent + missing + unplotted + all).union(rescored)).sorted()
        for i in stride(from: 0, to: days.count, by: 10) {
            do { try await DeviceScoring.buildDetails(store: store, rawId: deviceId, days: Array(days[i..<min(i + 10, days.count)]), profile: inputs, now: now) }
            catch { failed = true }
        }
        if failed { intelligence.putBackRecomputedDays(rescored) }
        if schemeChanged, !failed, profile.zoneScheme.identity == scheme {
            UserDefaults.standard.set(scheme, forKey: Self.syncedZoneSchemeKey)
        }

        let nights = repo.sleepNeedNights
        let exertion = repo.sleepExertion
        let age = profile.sleepNeedAge
        let eligible = SleepNeed.supportsAge(age)
        if syncedSleepNeedNights != nights || syncedSleepExertion != exertion || syncedSleepNeedEligibility != eligible {
            let days = Dictionary(uniqueKeysWithValues: repo.estimates.keys.map { day in
                (day, DeviceScoring.sleepNeedValues(day: day, nights: nights, age: age, exertion: exertion))
            })
            do {
                try await store.refreshSleepNeedDetails(deviceId: noopId, byDay: days)
                syncedSleepNeedNights = nights
                syncedSleepExertion = exertion
                syncedSleepNeedEligibility = eligible
            } catch {
                failed = true   // the next refresh tries again without advancing the snapshot
            }
        }
        return !failed
    }

}
