#if os(macOS)
import AppKit
#endif
import Foundation
import Combine
import UserNotifications
import StrandAnalytics
import WhoopProtocol
import WhoopStore

// MARK: - Interfaces (BLE, notifications, history) so the controller runs against doubles in tests

// `AlarmStrapCommand` and `AlarmStrapLink` live in Apps/Strand/BLE/AlarmStrapLink.swift (shared with the iPhone target).

enum AlarmNotificationOutcome: Equatable {
    case submitted(critical: Bool)
    case notAuthorized(String)
    case failed(String)
    /// The occurrence was dismissed or skipped while the request was still being prepared: nothing was shown.
    case withdrawn
    var historyValue: String {
        switch self {
        case .withdrawn: return "withdrawn"
        case .submitted(let c): return c ? "submitted-critical" : "submitted"
        case .notAuthorized(let s): return "not-authorized:\(s)"
        case .failed(let e): return "failed:\(e)"
        }
    }
}

@MainActor
protocol AlarmNotifying {
    /// Post one wake notification under a stable, occurrence-scoped `id`. `stillWanted` is asked again after every
    /// suspension and right before submission; when it says no, nothing is submitted and the outcome is `.withdrawn`.
    func postWake(id: String, title: String, body: String, stillWanted: @MainActor () -> Bool) async -> AlarmNotificationOutcome
    /// Remove these notifications whether still pending or already delivered.
    func withdraw(ids: [String])
}

/// System notifications. Checks authorization first and reports submission errors; critical sound only when the system
/// says critical alerts are enabled for NOOP (they normally are not), otherwise the default sound.
struct SystemAlarmNotifier: AlarmNotifying {
    func postWake(id: String, title: String, body: String, stillWanted: @MainActor () -> Bool) async -> AlarmNotificationOutcome {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard stillWanted() else { return .withdrawn }   // dismissed while the system was answering
        switch settings.authorizationStatus {
        case .authorized, .provisional: break
        case .denied: return .notAuthorized("denied")
        case .notDetermined: return .notAuthorized("not determined")
        default: return .notAuthorized("status \(settings.authorizationStatus.rawValue)")
        }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        let critical = settings.criticalAlertSetting == .enabled
        c.sound = critical ? .defaultCritical : .default
        c.interruptionLevel = .timeSensitive
        c.categoryIdentifier = AlarmController.wakeCategory
        do {
            try await center.add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
            return .submitted(critical: critical)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func withdraw(ids: [String]) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }
}

/// Durable alarm history. WhoopStore conforms (AlarmHistoryStore.swift).
protocol AlarmHistorySink: Sendable {
    func appendAlarmEvents(_ rows: [AlarmEventRow]) async throws -> Int
    func alarmEvents(since: Double, limit: Int) async throws -> [AlarmEventRow]
    func setAlarmAnnotation(_ a: AlarmAnnotationRow) async throws
    func alarmAnnotations() async throws -> [AlarmAnnotationRow]
}
extension WhoopStore: AlarmHistorySink {}

// MARK: - Controller

/// Runs NOOP's wake alarms on the device that holds the strap link: the iPhone while it collects, otherwise this Mac
/// (`onDuty`). The other device shows the same alarms (`mirror`) and never rings or writes to the strap.
///
/// Decision and delivery are separate. The decider (SmartWake.swift) says WHEN; an `AlarmDeliveryTransaction` makes the
/// strap ring and is only "strap reported vibration" when the strap's own events say so. The latest-time fallback is
/// kept until the occurrence is dismissed or its deadline has passed: an early buzz that fails, goes unconfirmed or
/// expires without dismissal re-arms the deadline on the strap's single slot (RUN consumes it) and the Mac notification
/// sounds again at the deadline. Every step is appended to the alarm history (WhoopStore v16).
///
/// The deadline is followed up: after it rings, NOOP checks back every `followUpInterval` and buzzes again (up to
/// `maxFollowUps`, within `followUpHorizon`) until the wearer dismisses it on the strap or taps "I'm awake". When the
/// strap's own stored alarm is expected to ring, a backup buzz goes out if the strap doesn't report ringing. A deadline
/// noticed more than `maxLateRing` late (Mac asleep, NOOP not running) is recorded as missed rather than rung hours late.
/// Mac sleep/wake and live-HR evidence around the window are recorded too, as diagnostics (not proof anyone woke).
///
/// Host-driven: the Mac must be awake and NOOP running for early wakes. During a wake window NOOP holds an idle-sleep
/// assertion and owns the realtime HR stream (released on decision, cancellation, deletion and errors).
@MainActor
final class AlarmController: ObservableObject {
    @Published private(set) var alarms: [AlarmSpec] = []
    @Published private(set) var capabilities = AlarmCapabilities()
    @Published private(set) var states: [String: AlarmState] = [:]
    @Published private(set) var next: AlarmOccurrence?
    /// Plain-language status for the UI.
    @Published private(set) var status: String?
    /// Newest-first alarm history (persisted rows plus any not yet saved).
    @Published private(set) var history: [AlarmEventRow] = []
    @Published private(set) var annotations: [String: String] = [:]
    /// Set when history could not be saved; alarms still ring.
    @Published private(set) var historyWarning: String?
    /// The early wake for `next` already happened and its deadline fallback is still armed (can be dismissed in-app).
    @Published private(set) var fallbackPending = false
    /// The deadline rang and NOOP will buzz again unless dismissed (can be dismissed in-app).
    @Published private(set) var followUpPending = false

    let policy: SmartWakePolicy
    private let defaults: UserDefaults
    private let now: () -> Date
    private let notifier: AlarmNotifying
    private var historySink: () async -> AlarmHistorySink?
    private weak var link: AlarmStrapLink?
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()

    /// Whether this device holds the strap link and so runs the alarms. Set by the app; call `dutyChanged()` after a change.
    var onDuty: () -> Bool = { true }
    /// iPhone only: iOS suspends the app between Bluetooth messages, so the live stream stays on from shortly before an
    /// alarm until it is dismissed. Each reading keeps NOOP running, which is what makes repeats and double taps work.
    var keepsAwakeOnStream = false
    #if os(macOS)
    static let host = "this Mac"
    #else
    static let host = "this iPhone"
    #endif

    private var decider: SmartWakeDecider?
    private var buffer = WakeEvidenceBuffer()
    private var activity: NSObjectProtocol?
    private var holdsRealtime = false
    static let realtimeOwner = AlarmRealtime.owner

    /// Occurrences that are finished (dismissed, or their deadline passed): never scheduled again. Key `alarm.fired`.
    private var completed: Set<String>
    /// Occurrences whose early wake was attempted: never decided early again (survives restart).
    private var earlyAttempted: Set<String>
    private var delivery: AlarmDeliveryTransaction?
    /// Arm of the strap's single slot in flight: SET, then GET read-back, bound to one occurrence.
    /// `setSeq == nil`: a read-only verify (GET only) of a slot NOOP already stored for this occurrence.
    private struct PendingArm { let key: String; let alarmId: String; let target: UInt32; let sentAt: Date; var setSeq: UInt8?; var getSeq: UInt8? }
    private var pendingArm: PendingArm?
    /// The occurrence the strap slot is verified to hold.
    private var armedKey: String?
    /// Strap seconds each recent occurrence was stored for (to attribute STRAP_DRIVEN_ALARM_EXECUTED exactly).
    private var armedTargets: [String: UInt32]
    /// Occurrence whose last read-only verify found a different time on the strap: the next sync writes it (SET).
    private var verifyFailedKey: String?
    /// NOOP itself overwrote or cleared the slot since the deadline was last read back (ring-now SET/RUN, disable):
    /// the deadline is known to be gone, so restore it with SET at once, without a read first.
    private var slotOverwritten = false
    /// A re-measured clock may move the computed strap target by a second or so; within this, the stored time stands
    /// (same tolerance as strap-ring attribution). Beyond it the slot is written again.
    static let rearmToleranceSeconds: Int64 = 2
    /// Do not touch the slot before this (the stored deadline may be ringing right now).
    private var slotHoldUntil: Date?
    /// Last strap-driven ring matched to an occurrence (for dismissal attribution).
    private var lastStrapRing: (key: String, at: Date)?
    /// Rings attributed to an occurrence (Mac time): NOOP's own buzzes and the strap's stored alarm, seen live or in a
    /// history replay. A dismissal replayed after the link came back is matched against these (2026-12-02: the Mac
    /// slept between dark wakes, every double tap arrived only in the next history pull, and the alarm kept ringing).
    private var rings: [(key: String, at: Date)] = []
    /// Last ring-now RUN sent, to attribute a replayed APP_DRIVEN_ALARM_EXECUTED / HAPTICS_FIRED.
    private var lastRunSent: (key: String, at: Date)?
    /// Occurrences whose ring the strap reported ending WITHOUT a user dismissal (expired / error).
    private var undismissed: Set<String> = []
    /// Since when the strap link has been continuously ready (nil while down). A follow-up only re-buzzes blind (link
    /// lost since the ring, so a double tap could not be seen) when the strap reported the ring ended undismissed.
    private var linkUpSince: Date?
    private var pendingRows: [AlarmEventRow] = []
    private var flushing = false

    /// After a deadline: check back, and buzz again unless dismissed. Persisted (`alarm.followUp`) so a relaunch keeps it.
    private struct FollowUp: Codable, Equatable { let key: String; let deadline: Date; var attempts: Int; var nextCheck: Date }
    private var followUp: FollowUp? { didSet { followUpPending = followUp != nil; if followUp == nil, oldValue != nil { releaseRealtime() } } }
    /// An alarm rang and hasn't been dismissed.
    var isRinging: Bool { followUpPending || fallbackPending }
    /// The occurrence being repeated until dismissed (its notifications must stay).
    var followUpKey: String? { followUp?.key }
    /// Last tick time, to tell "NOOP wasn't ticking" (Mac asleep / app not running) in missed or late-deadline records.
    private var lastTickAt: Date?
    private var lastEvidenceSummaryAt: Date?
    private var hostObservers: [NSObjectProtocol] = []

    static let followUpInterval: TimeInterval = 180
    static let maxFollowUps = 3
    static let followUpHorizon: TimeInterval = 20 * 60
    /// The strap's stored alarm should report ringing by then; otherwise a backup buzz goes out.
    static let storedAlarmGrace: TimeInterval = 120
    /// A deadline first seen later than this is recorded as missed, not rung.
    static let maxLateRing: TimeInterval = 30 * 60
    static let evidenceSummaryInterval: TimeInterval = 300

    /// Sleeping-HR baseline for smart wake (with provenance), set by AppModel.
    var baseline: () -> WakeBaseline? = { nil }
    /// Tonight's sleep so far (synced, with freshness), set by AppModel.
    var sleepProgress: () -> SleepGoalProgress? = { nil }

    private static let ownsStrapAlarmKey = "alarm.ownsStrapAlarm"
    private static let alarmsKey = "alarm.specs", capsKey = "alarm.capabilities", firedKey = "alarm.fired"
    private static let earlyKey = "alarm.earlyAttempted", armedTargetsKey = "alarm.armedTargets", followUpKey = "alarm.followUp"

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init, notifier: AlarmNotifying? = nil,
         policy: SmartWakePolicy = .current, history: @escaping () async -> AlarmHistorySink? = { nil }) {
        self.defaults = defaults
        self.now = now
        self.notifier = notifier ?? SystemAlarmNotifier()
        self.policy = policy
        self.historySink = history
        alarms = (defaults.data(forKey: Self.alarmsKey)).flatMap { try? JSONDecoder().decode([AlarmSpec].self, from: $0) } ?? []
        capabilities = (defaults.data(forKey: Self.capsKey)).flatMap { try? JSONDecoder().decode(AlarmCapabilities.self, from: $0) }
            ?? AlarmCapabilities()
        completed = Set(defaults.stringArray(forKey: Self.firedKey) ?? [])
        earlyAttempted = Set(defaults.stringArray(forKey: Self.earlyKey) ?? [])
        armedTargets = (defaults.dictionary(forKey: Self.armedTargetsKey) as? [String: Int] ?? [:]).mapValues { UInt32(clamping: $0) }
        for a in alarms { states[a.id] = a.enabled ? .active : .canceled }
        followUp = defaults.data(forKey: Self.followUpKey).flatMap { try? JSONDecoder().decode(FollowUp.self, from: $0) }
        followUpPending = followUp != nil
        recordMissedFallbacks()
    }

    /// Early wakes whose deadline passed while NOOP wasn't running: the fallback never rang. Recorded, then finished.
    private func recordMissedFallbacks() {
        let t = now()
        for key in earlyAttempted.sorted() {
            guard let unix = key.split(separator: "@").last.flatMap({ Double($0) }), t.timeIntervalSince1970 > unix + 60 else { continue }
            record(AlarmHistoryKind.deliveryOutcome, key, ["outcome": "missed",
                   "detail": "The latest-time alarm passed while NOOP wasn't running"], dedupe: "missed:\(key)")
            earlyAttempted.remove(key)
            completed.insert(key)
        }
        persist()
    }

    /// Capabilities verified live per firmware (docs/reverse-engineering/ALARM_CAPABILITIES.md). Anything else: unverified.
    static func verified(firmware: String?) -> AlarmCapabilities {
        var c = AlarmCapabilities()
        c.firmware = firmware
        if firmware == "50.43.1.0" {
            c.immediateVibration = .confirmed   // H02b/H07: SUCCESSFUL_PLAY + HAPTICS_FIRED, wearer dismissed by double tap
            c.alarmReadback = .confirmed        // H02b: GET returned the stored time
            c.onDeviceAlarm = Self.onDeviceAlarmVerified ? .confirmed : .unverified
        }
        return c
    }
    /// Set to true only once H04 shows a stored alarm firing with nothing connected.
    static let onDeviceAlarmVerified = true   // H04 (2026-11-02): STRAP_DRIVEN_ALARM_EXECUTED at the stored time with nothing connected

    /// Wire to the live strap. Capabilities follow the firmware Device Information reports, including when it is
    /// discovered or changes after attachment (a reconnect to a different firmware).
    func attach(live: LiveState, ble: BLEManager) {
        attach(link: ble)
        live.$deviceInfo.map { $0?.firmware }.removeDuplicates().sink { [weak self] fw in
            guard let self else { return }
            let c = Self.verified(firmware: fw)
            if c != self.capabilities { self.capabilities = c; self.persist(); self.syncDeviceAlarm() }
        }.store(in: &cancellables)
        ble.onAlarmEvent = { [weak self] e, isLive in self?.handle(event: e, live: isLive) }
        ble.onAlarmResponse = { [weak self] r in self?.handle(response: r) }
        ble.onRealtimeHR = { [weak self] o in self?.ingest(o) }
        ble.onLinkDropped = { [weak self] in self?.linkDropped() }
        #if os(macOS)
        // Mac sleep/wake around an alarm explains a late or missed ring (history only).
        let nc = NSWorkspace.shared.notificationCenter
        hostObservers = [
            nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.hostPowerChanged(asleep: true) } },
            nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.hostPowerChanged(asleep: false) } },
        ]
        #else
        // A suspended app's timer only runs once something wakes it: any strap message does, so check the time then.
        live.$lastDataAt.compactMap { $0 }.throttle(for: .seconds(5), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in guard let self else { return }; self.tick(now: self.now()) }.store(in: &cancellables)
        #endif
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in guard let self else { return }; self.tick(now: self.now()) }
        }
    }

    /// Link-only attach (tests).
    func attach(link: AlarmStrapLink) {
        self.link = link
        linkUpSince = link.alarmLinkReady ? now() : nil
        reschedule()
        loadHistory()
    }

    // MARK: which device runs the alarms

    /// The strap link moved to or from this device.
    func dutyChanged() {
        if !onDuty() {
            if var d = delivery { let a = d.cancel(); delivery = nil; apply(a, for: d) }
            pendingArm = nil; armedKey = nil; slotHoldUntil = nil
            if let f = followUp { withdrawNotifications(for: f.key); followUp = nil }
            if let n = next { withdrawNotifications(for: Self.key(n)) }
            persist()
            endWindow()
        }
        for a in alarms where states[a.id] != .canceled { states[a.id] = .active }
        reschedule()
    }

    /// True when NOOP stored the alarm the strap holds, so the device on duty may replace or clear it.
    var ownsStrapSlot: Bool { defaults.bool(forKey: Self.ownsStrapAlarmKey) }

    /// Off duty: show exactly the alarms of the device that runs them. Keeping its list also means the alarms carry on
    /// here if the strap comes back.
    func mirror(_ list: [AlarmSpec], ownsStrapSlot owns: Bool) {
        guard !onDuty() else { return }
        defaults.set(owns, forKey: Self.ownsStrapAlarmKey)
        guard list != alarms else { return }
        alarms = list
        states = Dictionary(list.map { ($0.id, $0.enabled ? .active : .canceled) }, uniquingKeysWith: { a, _ in a })
        persist()
        reschedule()
    }

    /// First contact with the device that ran the alarms before: take over the ones this device doesn't have.
    func adopt(_ list: [AlarmSpec], ownsStrapSlot owns: Bool) {
        if owns { defaults.set(true, forKey: Self.ownsStrapAlarmKey) }
        let new = list.filter { n in
            !alarms.contains { $0.id == n.id || (!n.isOverride && $0.hour == n.hour && $0.minute == n.minute && $0.weekdays == n.weekdays && $0.mode == n.mode) }
        }
        alarms += new
        for a in new { states[a.id] = a.enabled ? .active : .canceled }
        persist()
        reschedule()
        if !new.isEmpty { BatteryMonitor.requestAuthorization() }
    }

    // MARK: editing

    func save(_ a: AlarmSpec) {
        if let i = alarms.firstIndex(where: { $0.id == a.id }) { alarms[i] = a } else { alarms.append(a) }
        // Host-driven alarms are "active" as soon as saved; "confirmed on device" is reserved for a verified strap alarm.
        states[a.id] = a.enabled ? .active : .canceled
        persist()
        cancelInFlight(for: a.id, reason: "edited")
        reschedule()
        BatteryMonitor.requestAuthorization()
    }

    func delete(_ id: String) {
        // A repeating alarm takes its one-day overrides with it.
        let gone = Set([id] + alarms.filter { $0.replaces == id }.map(\.id))
        alarms.removeAll { gone.contains($0.id) }
        for g in gone { states[g] = nil; cancelInFlight(for: g, reason: "deleted") }
        persist()
        reschedule()
    }

    // MARK: just the next alarm

    /// The one-day override already replacing an occurrence of the repeating alarm `alarmId`, if any.
    func override(of alarmId: String) -> AlarmSpec? { alarms.first { $0.replaces == alarmId } }

    /// Whether saving an edit of `edited` can offer "just the next alarm": an existing, switched-on repeating alarm
    /// whose days are unchanged (a day change is a schedule change).
    func offersNextOnly(_ edited: AlarmSpec) -> Bool {
        guard let stored = alarms.first(where: { $0.id == edited.id }), !stored.isOverride, stored.enabled,
              !stored.weekdays.isEmpty, stored.weekdays == edited.weekdays else { return false }
        return true
    }

    /// The day "just the next alarm" changes: the day an existing override already covers, otherwise the day of the
    /// repeating alarm's next unfinished occurrence.
    private func nextOnlyDay(for alarmId: String) -> DateComponents? {
        if let o = override(of: alarmId), let day = o.onlyOn { return day }
        guard let a = alarms.first(where: { $0.id == alarmId }) else { return nil }
        var o = AlarmPlanner.next(a, after: now())
        while let x = o, completed.contains(Self.key(x)) { o = AlarmPlanner.next(a, after: x.deadline) }
        return o.map { AlarmPlanner.day(of: $0.deadline) }
    }

    /// The one-off that "just the next alarm" would save for `edited`, or nil when it can't ring (not offered, or
    /// the new time has already passed on that day).
    func nextOnlyOverride(for edited: AlarmSpec) -> AlarmSpec? {
        guard offersNextOnly(edited), let day = nextOnlyDay(for: edited.id) else { return nil }
        let o = AlarmSpec(id: override(of: edited.id)?.id ?? UUID().uuidString, hour: edited.hour, minute: edited.minute,
                          weekdays: [], mode: edited.mode, enabled: true, replaces: edited.id, onlyOn: day)
        return AlarmPlanner.next(o, after: now()) == nil ? nil : o
    }

    /// Change only the next occurrence of a repeating alarm: that day rings at the edited time and mode instead, and
    /// the schedule stays as it is. Saving again replaces the same day's override. False when it can't ring.
    @discardableResult
    func saveNextOnly(_ edited: AlarmSpec) -> Bool {
        guard let o = nextOnlyOverride(for: edited), let day = o.onlyOn else { return false }
        // The replaced occurrence may already be in its window or have rung early: let go of it.
        if let parent = alarms.first(where: { $0.id == edited.id }), let r = occurrence(of: parent, on: day) {
            earlyAttempted.remove(Self.key(r))
        }
        cancelInFlight(for: edited.id, reason: "replacedForNextAlarm")
        save(o)
        return true
    }

    /// The repeating alarm's occurrence on a calendar day, if it has one.
    private func occurrence(of a: AlarmSpec, on day: DateComponents) -> AlarmOccurrence? {
        guard let start = Calendar.current.date(from: day),
              let o = AlarmPlanner.next(a, after: start.addingTimeInterval(-1)),
              AlarmPlanner.day(of: o.deadline) == day else { return nil }
        return o
    }

    /// The override is finished (rang, missed or its day passed): mark the occurrence it replaced finished too, so the
    /// repeating alarm can't ring later that day, and remove it. A switched-off override replaced nothing.
    private func retireOverride(_ id: String) {
        guard let i = alarms.firstIndex(where: { $0.id == id }), let parentId = alarms[i].replaces else { return }
        if alarms[i].enabled, let day = alarms[i].onlyOn, let parent = alarms.first(where: { $0.id == parentId }),
           let r = occurrence(of: parent, on: day) {
            completed.insert(Self.key(r))
        }
        alarms.remove(at: i)
        states[id] = nil
    }

    /// The wearer is up: finish the current occurrence's pending fallback or deadline follow-up (an in-app dismissal).
    func dismissPendingFallback() {
        if let f = followUp {
            record(AlarmHistoryKind.dismissal, f.key, ["source": "app"])
            if let d = delivery, d.occurrenceId == f.key { var c = d; let a = c.cancel(); delivery = c; apply(a, for: c); delivery = nil }
            followUp = nil
            persist()
            withdrawNotifications(for: f.key)
            return
        }
        guard let o = next, fallbackPending else { return }
        let key = Self.key(o)
        record(AlarmHistoryKind.dismissal, key, ["source": "app"])
        _ = delivery?.cancel(); delivery = nil
        complete(o, key: key)
        withdrawNotifications(for: key)
    }

    // MARK: Mac notifications (occurrence-scoped)

    enum WakeNotice: Equatable { case early, deadline, followUp(Int) }

    /// Stable identifier of one wake notification, so a dismissal can remove it even after a restart.
    static func notificationId(_ key: String, _ n: WakeNotice) -> String {
        switch n {
        case .early: return "noop.alarm.\(key).early"
        case .deadline: return "noop.alarm.\(key).deadline"
        case .followUp(let i): return "noop.alarm.\(key).followup-\(i)"
        }
    }

    static func notificationIds(for key: String) -> [String] {
        [notificationId(key, .early), notificationId(key, .deadline)] + (1...maxFollowUps).map { notificationId(key, .followUp($0)) }
    }

    /// Whether a wake notification for this occurrence should still appear. An early wake is wanted until it is
    /// dismissed or its deadline takes over; a deadline ring or follow-up only while the follow-up is still running.
    private func noticeStillWanted(_ key: String, _ n: WakeNotice) -> Bool {
        switch n {
        case .early: return fallbackPending && next.map(Self.key) == key && !completed.contains(key)
        case .deadline, .followUp: return followUp?.key == key
        }
    }

    /// Submit one wake notification unless the occurrence is dismissed meanwhile. The check runs before the request,
    /// inside the notifier after its suspension, and once more afterwards (a dismissal racing the submission removes
    /// whatever was just shown).
    private func postWake(_ key: String, _ n: WakeNotice, body: String, extra: [String: Any] = [:], noteFailure: Bool = false) {
        let id = Self.notificationId(key, n)
        Task { @MainActor in
            var outcome: AlarmNotificationOutcome = .withdrawn
            if self.noticeStillWanted(key, n) {
                outcome = await self.notifier.postWake(id: id, title: "Time to wake up", body: body,
                                                       stillWanted: { self.noticeStillWanted(key, n) })
                if case .submitted = outcome, !self.noticeStillWanted(key, n) {
                    self.notifier.withdraw(ids: [id])
                    outcome = .withdrawn
                }
            }
            var payload = extra
            payload["outcome"] = outcome.historyValue
            self.record(AlarmHistoryKind.notification, key, payload)
            if noteFailure {
                switch outcome {
                case .submitted, .withdrawn: break
                default: self.status = (self.status ?? "") + " · notification not shown (\(outcome.historyValue))"
                }
            }
        }
    }

    /// The occurrence was dismissed, skipped, edited or deleted: take its notifications off the screen and the queue.
    private func withdrawNotifications(for key: String) {
        notifier.withdraw(ids: Self.notificationIds(for: key))
    }

    /// How far ahead of its latest time an occurrence can be skipped as "already awake".
    static let skipHorizon: TimeInterval = 12 * 3600

    /// True when the next occurrence hasn't rung yet and is close enough to skip ("I'm already up").
    /// Pending fallbacks and follow-ups use `dismissPendingFallback` instead (they already rang once).
    func canSkipNext(at t: Date? = nil) -> Bool {
        let t = t ?? now()
        guard let o = next, followUp == nil, !fallbackPending, !completed.contains(Self.key(o)) else { return false }
        if let d = delivery, d.occurrenceId == Self.key(o), d.isOpen { return false }   // it is ringing right now
        return t < o.deadline && o.deadline.timeIntervalSince(t) <= Self.skipHorizon
    }

    /// The wearer says they are already up: finish the next occurrence before its first ring, without touching the
    /// alarm's schedule. Cancels its strap deadline (re-armed for the following occurrence, or cleared), any Mac ring
    /// and follow-up. Explicit user action only — no heart-rate rise or missing data ever skips an alarm.
    func skipNextAsAwake() {
        if followUp != nil || fallbackPending { dismissPendingFallback(); return }
        guard canSkipNext(), let o = next else { return }
        let key = Self.key(o)
        let t = now()
        let phase = t >= o.windowStart ? "inWindow" : "beforeWindow"
        let strapHeld = armedKey == key || armedTargets[key] != nil || pendingArm?.key == key
        if var d = delivery, d.occurrenceId == key { _ = d.cancel(); delivery = nil }
        if pendingArm?.key == key { pendingArm = nil }
        if armedKey == key { armedKey = nil }
        let canReachStrap = link?.alarmLinkReady ?? false
        if let spec = alarms.first(where: { $0.id == o.alarmId }) {
            record(AlarmHistoryKind.scheduled, key, scheduledPayload(o, spec: spec), dedupe: "scheduled:\(key)")
        }
        record(AlarmHistoryKind.skipped, key, [
            "reason": "alreadyAwake", "source": "app", "phase": phase,
            "minutesBeforeDeadline": Int(o.deadline.timeIntervalSince(t) / 60),
            "strapAlarmStored": strapHeld, "strapReachable": canReachStrap], dedupe: "skipped:\(key)")
        complete(o, key: key)   // persists, reschedules: the strap slot moves to the next occurrence or is cleared
        withdrawNotifications(for: key)
        let time = o.deadline.formatted(date: .omitted, time: .shortened)
        status = "Skipped the \(time) alarm — you're already up"
            + (strapHeld && !canReachStrap ? ". The strap still holds it until it reconnects and may buzz at \(time)." : "")
    }

    /// The wearer's own note on an occurrence ("felt it", …), stored apart from device evidence.
    func annotate(_ occurrenceId: String, label: String) {
        annotations[occurrenceId] = label
        let row = AlarmAnnotationRow(occurrenceId: occurrenceId, label: label, createdAt: now().timeIntervalSince1970)
        Task { @MainActor in
            do { try await self.historySink()?.setAlarmAnnotation(row) }
            catch { self.historyWarning = "Couldn't save your note (\(error.localizedDescription))." }
        }
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(alarms) { defaults.set(d, forKey: Self.alarmsKey) }
        if let d = try? JSONEncoder().encode(capabilities) { defaults.set(d, forKey: Self.capsKey) }
        defaults.set(Array(completed.sorted().suffix(80)), forKey: Self.firedKey)
        defaults.set(Array(earlyAttempted.sorted().suffix(80)), forKey: Self.earlyKey)
        defaults.set(Dictionary(armedTargets.sorted { $0.key < $1.key }.suffix(20).map { ($0.key, Int($0.value)) }, uniquingKeysWith: { a, _ in a }),
                     forKey: Self.armedTargetsKey)
        if let f = followUp, let d = try? JSONEncoder().encode(f) { defaults.set(d, forKey: Self.followUpKey) }
        else { defaults.removeObject(forKey: Self.followUpKey) }
    }

    private func reschedule() {
        // Overrides whose day passed unseen (NOOP not running) never become `next`: retire them here.
        let floor = now().addingTimeInterval(-Self.maxLateRing)
        let stale = alarms.filter { o in
            var on = o; on.enabled = true   // a switched-off override still expires with its day
            return o.isOverride && AlarmPlanner.next(on, after: floor) == nil && next?.alarmId != o.id
        }
        if !stale.isEmpty { stale.forEach { retireOverride($0.id) }; persist() }
        let n = upcoming(after: now())
        if n != next { decider = nil; buffer.reset(); endWindow() }
        next = n
        fallbackPending = n.map { earlyAttempted.contains(Self.key($0)) } ?? false
        // An edit can end a window whose stream was being kept for a dismissal: don't stream all night for it.
        if n.map({ now() < $0.windowStart.addingTimeInterval(-windowLead) }) ?? true { releaseRealtime() }
        syncDeviceAlarm()
    }

    /// The earliest occurrence that is not finished. After an early wake the same deadline is still ahead and still
    /// scheduled (its fallback), but a finished occurrence is skipped so the strap is never re-armed for it.
    private func upcoming(after t: Date) -> AlarmOccurrence? {
        // Days a one-day override replaces, per repeating alarm: the repeating alarm doesn't ring on them.
        var replaced: [String: [DateComponents]] = [:]
        for o in alarms where o.enabled { if let p = o.replaces, let d = o.onlyOn { replaced[p, default: []].append(d) } }
        return alarms.compactMap { a -> AlarmOccurrence? in
            let skipDays = replaced[a.id] ?? []
            // Start from just before the window so an occurrence whose window is open (or whose fallback is pending) is kept.
            var o = AlarmPlanner.next(a, after: t)
            while let x = o, completed.contains(Self.key(x)) || (!skipDays.isEmpty && skipDays.contains(AlarmPlanner.day(of: x.deadline))) {
                o = AlarmPlanner.next(a, after: x.deadline)
            }
            return o
        }.min { $0.deadline < $1.deadline }
    }

    static func key(_ o: AlarmOccurrence) -> String { "\(o.alarmId)@\(Int(o.deadline.timeIntervalSince1970))" }

    // MARK: strap slot (deadline) — only when on-strap firing is verified

    /// Store the next deadline on the strap: SET, then (after SET's answer) GET to read it back. Never claims "on strap"
    /// without the read-back. Never while a delivery is using the slot, or while the stored deadline may be ringing.
    func syncDeviceAlarm() {
        guard onDuty() else { return }
        guard capabilities.onDeviceAlarm == .confirmed, let link, link.alarmLinkReady else { return }
        if let d = delivery, d.isOpen, d.outcome == nil { return }   // a delivery is still using the slot
        if let h = slotHoldUntil, now() < h { return }
        guard let n = next else {
            // Only clear an alarm NOOP itself stored; never touch one set by another app.
            if defaults.bool(forKey: Self.ownsStrapAlarmKey), link.sendAlarmCommand(.disableAll) != nil {
                defaults.set(false, forKey: Self.ownsStrapAlarmKey)
                slotOverwritten = true
                armedKey = nil
                record(AlarmHistoryKind.slot, nil, ["action": "cleared"])
            }
            return
        }
        // Too close to the deadline to arm safely: the Mac fallback covers it.
        guard n.deadline.timeIntervalSince(now()) > 20, let c = link.alarmClock else {
            if link.alarmClock == nil { states[n.alarmId] = .unknown }
            return
        }
        let key = Self.key(n)
        if pendingArm?.key == key { return }
        let target = UInt32(clamping: Int(c.deviceTime(fromHost: n.deadline.timeIntervalSince1970).rounded()))
        // Read before write. This runs on every clock measurement (each connect and each history pull), and used to
        // re-SET the slot each time (~50 strap writes a day, issue #25). If NOOP already stored this occurrence at
        // (about) this strap time, a read-only GET checks the slot; SET only when the strap no longer holds it, the
        // clock estimate moved the target, or the last check found a different time.
        if !slotOverwritten, verifyFailedKey != key, let stored = armedTargets[key],
           abs(Int64(stored) - Int64(target)) <= Self.rearmToleranceSeconds {
            guard let g = link.sendAlarmCommand(.get) else { states[n.alarmId] = .unknown; return }
            pendingArm = PendingArm(key: key, alarmId: n.alarmId, target: stored, sentAt: now(), setSeq: nil, getSeq: g)
            record(AlarmHistoryKind.commandRequested, key, ["command": "get", "purpose": "verify", "seq": Int(g), "strapTime": Int(stored)])
            return
        }
        guard let seq = link.sendAlarmCommand(.set(strapSeconds: target)) else { states[n.alarmId] = .unknown; return }
        defaults.set(true, forKey: Self.ownsStrapAlarmKey)
        armedKey = nil
        armedTargets[key] = target
        pendingArm = PendingArm(key: key, alarmId: n.alarmId, target: target, sentAt: now(), setSeq: seq, getSeq: nil)
        states[n.alarmId] = .pendingSync
        record(AlarmHistoryKind.commandRequested, key, ["command": "set", "purpose": "deadline", "seq": Int(seq), "strapTime": Int(target)])
        persist()
    }

    // MARK: strap answers and events

    func handle(response r: Whoop5CommandResponse) {
        let at = now()
        let answer: AlarmCommandAnswer = !r.isFinal ? .pending
            : r.result == .success ? .success
            : .rejected(Whoop5Alarm.status(r).map { "\($0)" } ?? "\(r.result)")
        let kind: AlarmCommandKind? = switch r.command { case 66: .set; case 67: .get; case 68: .run; case 69: .disable; default: nil }
        guard let kind else { return }

        // The deadline arm (SET → GET), matched by sequence number.
        if var p = pendingArm {
            if kind == .set, r.appSeq == p.setSeq {
                switch answer {
                case .pending: return
                case .success:
                    record(AlarmHistoryKind.commandAcknowledged, p.key, ["command": "set", "seq": Int(r.appSeq)])
                    if let g = link?.sendAlarmCommand(.get) { p.getSeq = g; pendingArm = p }
                    else { pendingArm = nil; states[p.alarmId] = .unknown }
                    return
                case .rejected(let why):
                    record(AlarmHistoryKind.commandFailed, p.key, ["command": "set", "detail": why])
                    pendingArm = nil
                    states[p.alarmId] = .failed
                    status = "The strap refused the alarm (\(why)). It will ring on \(Self.host)."
                    return
                }
            }
            if kind == .get, r.appSeq == p.getSeq, r.isFinal, p.setSeq == nil {
                // Read-only check of a slot NOOP already stored: confirm, or write it again.
                let stored = Whoop5Alarm.storedTime(r)
                let ok = stored == p.target
                record(AlarmHistoryKind.commandAcknowledged, p.key,
                       ["command": "get", "purpose": "verify", "stored": stored.map { Int($0) } ?? 0, "expected": Int(p.target),
                        "matches": ok])
                pendingArm = nil
                // A ring-now (or clear) since the GET went out has replaced what it read: the reply is stale.
                guard next.map(Self.key) == p.key, !slotOverwritten else { return }
                if ok {
                    verifyFailedKey = nil
                    armedKey = p.key
                    states[p.alarmId] = .confirmedOnDevice
                } else {
                    verifyFailedKey = p.key
                    armedKey = nil
                    syncDeviceAlarm()   // the strap no longer holds it: store it again (SET → GET read-back)
                }
                return
            }
            if kind == .get, r.appSeq == p.getSeq, r.isFinal {
                let stored = Whoop5Alarm.storedTime(r)
                let ok = stored == p.target
                if ok { slotOverwritten = false; if verifyFailedKey == p.key { verifyFailedKey = nil } }
                record(ok ? AlarmHistoryKind.commandAcknowledged : AlarmHistoryKind.commandFailed, p.key,
                       ["command": "get", "stored": stored.map { Int($0) } ?? 0, "expected": Int(p.target)])
                pendingArm = nil
                if next.map(Self.key) == p.key {
                    states[p.alarmId] = ok ? .confirmedOnDevice : .failed
                    armedKey = ok ? p.key : nil
                }
                return
            }
        }
        // The delivery transaction (SET → RUN), matched by command and sequence number.
        if var d = delivery {
            let actions = d.handle(command: kind, seq: r.appSeq, answer: answer, at: at)
            delivery = d
            apply(actions, for: d)
        }
    }

    /// Strap alarm / haptics events. Live ones may update the current delivery; history replays only enrich history at
    /// their original time. Anything not attributable stays unmatched.
    func handle(event e: Whoop5Event, live: Bool) {
        let received = now()
        let clock = link?.alarmClock
        let mapped = clock.map { Date(timeIntervalSince1970: $0.hostTime(fromDevice: Double(e.unix) + Double(e.subseconds) / 32768)) }
        let signal: AlarmStrapSignal? = switch e.kind {
        case .appAlarmExecuted: .appAlarmExecuted
        case .strapAlarmExecuted: .strapAlarmExecuted
        case .hapticsFired: .hapticsFired
        case .hapticsTerminated: .hapticsTerminated(reason: e.body.count >= 2 ? Int(e.body[1]) : nil)
        case .doubleTap: .doubleTap
        default: nil
        }
        var occurrence: String?
        var follow: [AlarmDeliveryTransaction.Action] = []
        // Exact attribution of the strap's own alarm firing: its time equals a time NOOP stored (±2 s).
        if e.kind == .strapAlarmExecuted, let k = armedTargets.first(where: { abs(Int($0.value) - e.unix) <= 2 })?.key { occurrence = k }
        if !live, let signal, let t = mapped {
            occurrence = replayed(signal, at: t, strapRing: occurrence) ?? occurrence
        }
        if live, let signal, let t = mapped {
            if var d = delivery, let actions = d.handle(signal: signal, at: t) {
                delivery = d
                occurrence = d.occurrenceId
                follow = actions
            } else if signal == .strapAlarmExecuted, let k = occurrence {
                lastStrapRing = (k, t)
                noteRing(k, at: t)
                // iOS ended NOOP before the deadline and relaunched it for this event: the deadline was never handled
                // here, so take up the repeats now.
                if keepsAwakeOnStream, onDuty(), followUp == nil, !completed.contains(k), next.map(Self.key) != k {
                    completed.insert(k)
                    followUp = FollowUp(key: k, deadline: t, attempts: 0, nextCheck: t.addingTimeInterval(Self.followUpInterval))
                    persist()
                    holdRealtime()
                }
                if next.map(Self.key) == k || completed.contains(k) { slotHoldUntil = nil }
            } else if case .hapticsTerminated(let reason) = signal, let r = lastStrapRing, t.timeIntervalSince(r.at) < 600, t >= r.at {
                occurrence = r.key
                if reason == 2 {
                    dismissedOnStrap(r.key, at: t)
                } else {
                    undismissed.insert(r.key)
                }
                lastStrapRing = nil
            }
            // A double tap means "I'm up" even when the buzz it answers has already ended: no more repeats.
            if signal == .doubleTap, let k = occurrence ?? tapTarget(at: t) {
                occurrence = k
                dismissedOnStrap(k, at: t)
            }
        }
        let row = AlarmEventRow(
            occurrenceId: occurrence, kind: AlarmHistoryKind.strapEvent, recordedAt: received.timeIntervalSince1970,
            deviceTs: e.unix, mappedHostTs: mapped?.timeIntervalSince1970, receivedAt: received.timeIntervalSince1970,
            provenance: live ? AlarmEventRow.Provenance.live : AlarmEventRow.Provenance.history,
            dedupeKey: "strap:\(e.number):\(e.unix):\(e.subseconds)",
            payload: AlarmHistory.payload(["event": e.kind.name, "number": e.number, "matched": occurrence != nil]))
        append(row)
        if let d = delivery { apply(follow.filter { if case .strapSignal = $0 { return false }; return true }, for: d) }
        if live, e.kind == .strapAlarmExecuted {
            status = "The strap's own alarm rang at \((mapped ?? received).formatted(date: .omitted, time: .shortened))"
        }
    }

    /// A strap event replayed in a history pull (the link was down when it happened). It may attribute a ring, or a
    /// user dismissal of a ring NOOP knows about for the same occurrence (within the dismissal window after it): the
    /// wearer double-tapped, so the occurrence is finished even though NOOP only learns it now.
    private func replayed(_ signal: AlarmStrapSignal, at t: Date, strapRing: String?) -> String? {
        switch signal {
        case .strapAlarmExecuted:
            if let k = strapRing { noteRing(k, at: t) }
            return strapRing
        case .appAlarmExecuted, .hapticsFired:
            guard let r = lastRunSent, t >= r.at.addingTimeInterval(-AlarmDeliveryTransaction.matchSlack),
                  t <= r.at.addingTimeInterval(AlarmDeliveryTransaction.hapticsTimeout + AlarmDeliveryTransaction.responseTimeout)
            else { return nil }
            noteRing(r.key, at: t)
            return r.key
        case .doubleTap:
            guard let r = ring(endedBy: t) else { return nil }
            replayedDismissal(r.key, at: t)
            return r.key
        case .hapticsTerminated(let reason):
            guard let r = ring(endedBy: t) else { return nil }
            if reason == 2 { replayedDismissal(r.key, at: t) } else { undismissed.insert(r.key) }
            return r.key
        }
    }

    /// The ring a live double tap answers: the alarm still being repeated, else the last one that rang.
    private func tapTarget(at t: Date) -> String? {
        if let f = followUp, t >= f.deadline.addingTimeInterval(-AlarmDeliveryTransaction.matchSlack) { return f.key }
        return ring(endedBy: t)?.key
    }

    /// The wearer stopped the alarm on the strap, seen live. Ends everything still pending for it, including a deadline
    /// this device had not handled yet (the strap rings by itself, a few seconds before the next check here).
    private func dismissedOnStrap(_ key: String, at t: Date) {
        undismissed.remove(key)
        record(AlarmHistoryKind.dismissal, key, ["source": "strap"], at: t, dedupe: "dismissal:strap:\(key)")
        if var d = delivery, d.occurrenceId == key { let a = d.cancel(); delivery = nil; apply(a, for: d) }
        if followUp?.key == key { followUp = nil; persist() }
        withdrawNotifications(for: key)
        if let o = next, Self.key(o) == key, !completed.contains(key) { complete(o, key: key) }
        status = "Dismissed on the strap at \(t.formatted(date: .omitted, time: .shortened))"
    }

    private func noteRing(_ key: String, at t: Date) {
        rings.removeAll { now().timeIntervalSince($0.at) > 3 * 3600 }
        guard !rings.contains(where: { $0.key == key && abs($0.at.timeIntervalSince(t)) < 5 }) else { return }
        rings.append((key, t))
        rings.sort { $0.at < $1.at }
    }

    /// The latest known ring that an event at `t` can end (from just before it to the dismissal window after it).
    private func ring(endedBy t: Date) -> (key: String, at: Date)? {
        rings.last { t >= $0.at.addingTimeInterval(-AlarmDeliveryTransaction.matchSlack)
            && t.timeIntervalSince($0.at) <= AlarmDeliveryTransaction.dismissalWindow }
    }

    /// A strap dismissal that arrived only in a history replay: finish whatever is still pending for that occurrence
    /// (early-wake fallback, deadline follow-up, an open delivery). Idempotent: a copy of a live dismissal changes nothing.
    private func replayedDismissal(_ key: String, at t: Date) {
        undismissed.remove(key)
        withdrawNotifications(for: key)   // some may be scheduled ahead, even when nothing is pending here any more
        let isNext = next.map(Self.key) == key && !completed.contains(key)
        guard followUp?.key == key || delivery?.occurrenceId == key || isNext else { return }
        record(AlarmHistoryKind.dismissal, key, ["source": "strap", "replayed": true], at: t, dedupe: "dismissal:replay:\(key)")
        if let d = delivery, d.occurrenceId == key { var c = d; let a = c.cancel(); delivery = c; apply(a, for: c); delivery = nil }
        if followUp?.key == key { followUp = nil; persist() }
        if isNext, let o = next { complete(o, key: key) }   // re-arms the strap slot for the following occurrence
        withdrawNotifications(for: key)
        status = "Dismissed on the strap at \(t.formatted(date: .omitted, time: .shortened))"
    }

    func linkDropped() {
        if var d = delivery { let a = d.linkDropped(); delivery = d; apply(a, for: d) }
        if let p = pendingArm {
            record(AlarmHistoryKind.commandFailed, p.key, ["command": p.getSeq == nil ? "set" : "get", "detail": "disconnected"])
            pendingArm = nil
            states[p.alarmId] = .unknown
        }
        // The strap keeps its stored alarm while disconnected (H04): `armedKey` stays, so a late Mac deadline doesn't
        // buzz on top of a strap that already rang by itself. The next connect verifies the slot again.
        linkUpSince = nil
    }

    // MARK: evidence

    func ingest(_ o: HRObservation) {
        guard let n = next, now() >= n.windowStart.addingTimeInterval(-600) else { return }
        buffer.ingest(o, now: now())
    }

    // MARK: notifications scheduled ahead (iPhone)

    static let wakeCategory = "noop.wake"

    /// Notifications to leave with the system for `next`, so the phone sounds even if iOS has ended NOOP. They use the
    /// engine's own identifiers and come a little later: a running NOOP replaces each one as it rings, and a dismissal
    /// withdraws the rest.
    static func backupNotices(for o: AlarmOccurrence, now t: Date) -> [(id: String, at: Date)] {
        let k = key(o)
        return ([(notificationId(k, .deadline), o.deadline.addingTimeInterval(20))]
                + (1...maxFollowUps).map { (notificationId(k, .followUp($0)), o.deadline.addingTimeInterval(Double($0) * followUpInterval + 40)) })
            .filter { $0.1 > t }
    }

    /// The occurrence a wake notification belongs to.
    static func key(ofNotification id: String) -> String? {
        guard id.hasPrefix("noop.alarm."), let dot = id.lastIndex(of: ".") else { return nil }
        let k = String(id[..<dot].dropFirst("noop.alarm.".count))
        return k.contains("@") ? k : nil
    }

    /// The wearer answered the notification of this occurrence: they are up. Works for a deadline not handled here yet.
    func dismiss(key: String) {
        if followUp?.key == key || (fallbackPending && next.map(Self.key) == key) { dismissPendingFallback(); return }
        guard let o = next, Self.key(o) == key, now() >= o.deadline, !completed.contains(key) else { return }
        record(AlarmHistoryKind.dismissal, key, ["source": "app"])
        complete(o, key: key)
        withdrawNotifications(for: key)
    }

    // MARK: running

    /// How long before the window the live stream starts. A suspended iPhone app is only woken by the strap's own
    /// report every 10 minutes, so it needs a little more than that.
    private var windowLead: TimeInterval { keepsAwakeOnStream ? 12 * 60 : 600 }

    private func holdRealtime() {
        guard !holdsRealtime, let link else { return }
        link.acquireRealtime(owner: Self.realtimeOwner)
        holdsRealtime = true
    }

    func tick(now t: Date) {
        if !pendingRows.isEmpty { flush() }   // retry history that couldn't be saved
        if link?.alarmLinkReady == true { if linkUpSince == nil { linkUpSince = t } } else { linkUpSince = nil }
        guard onDuty() else {
            // Only keep "next alarm" current; the other device rings.
            if let o = next, t.timeIntervalSince(o.deadline) > 60 { reschedule() }
            return
        }
        // Timeouts first.
        if var d = delivery { let a = d.tick(now: t); delivery = d; apply(a, for: d) }
        if let p = pendingArm, t.timeIntervalSince(p.sentAt) > AlarmDeliveryTransaction.responseTimeout {
            record(AlarmHistoryKind.commandTimedOut, p.key, ["command": p.getSeq == nil ? "set" : "get"])
            pendingArm = nil
            states[p.alarmId] = .unknown
        }
        // Follow-up first: when a stored alarm's hold ends unreported, the backup buzz takes the slot before re-arming.
        followUpTick(t)
        if keepsAwakeOnStream, followUp != nil { holdRealtime() }   // stay awake to repeat, or to see the double tap
        if let h = slotHoldUntil, t >= h { slotHoldUntil = nil; syncDeviceAlarm() }
        let previousTick = lastTickAt
        lastTickAt = t

        guard let o = next, let spec = alarms.first(where: { $0.id == o.alarmId }) else { endWindow(); return }
        let key = Self.key(o)
        if completed.contains(key) { reschedule(); return }
        // First noticed long after the deadline (Mac asleep, NOOP not running): a missed alarm, not a ring hours late.
        if t.timeIntervalSince(o.deadline) > Self.maxLateRing { missed(o, at: t, previousTick: previousTick); return }
        if t >= o.windowStart.addingTimeInterval(-windowLead) { beginWindow(o, spec: spec); summarizeEvidence(o, now: t) }
        if decider == nil { decider = SmartWakeDecider(occurrence: o, mode: spec.mode, policy: policy) }
        let windows = buffer.windows(from: o.windowStart.addingTimeInterval(-policy.windowSeconds), endingBy: t,
                                     length: policy.windowSeconds, minSamples: policy.minSamplesPerWindow)
        if earlyAttempted.contains(key) {
            // Early wake already happened: only the deadline fallback remains.
            if t >= o.deadline {
                decide(o, spec: spec, record: WakeDecisionRecord(
                    trigger: .deadline, decidedAt: t, policyVersion: policy.version, threshold: nil, score: nil,
                    sustainedSeconds: nil, evidenceFrom: nil, evidenceTo: nil, baselineBPM: nil, baselineSource: nil,
                    baselineAgeHours: nil, evidenceQuality: "fallback", reason: "Latest wake time (fallback after early wake)"), early: false)
            }
            return
        }
        switch decider!.step(now: t, windows: windows, baseline: baseline(), sleepGoal: sleepProgress()) {
        case .wait:
            if t >= o.windowStart, spec.mode != .exact {
                status = "Wake window open — watching heart rate (\(decider!.quality.lowercased())); latest \(o.deadline.formatted(date: .omitted, time: .shortened))"
            }
        case .fireEarly(let rec): decide(o, spec: spec, record: rec, early: true)
        case .fireAtDeadline(let rec): decide(o, spec: spec, record: rec, early: false)
        }
    }

    private func beginWindow(_ o: AlarmOccurrence, spec: AlarmSpec) {
        let key = Self.key(o)
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                            reason: "NOOP wake alarm window")
            record(AlarmHistoryKind.scheduled, key, scheduledPayload(o, spec: spec), dedupe: "scheduled:\(key)")
        }
        if keepsAwakeOnStream || (spec.mode != .exact && !earlyAttempted.contains(key)) { holdRealtime() }
    }

    private func releaseRealtime() {
        guard holdsRealtime else { return }
        if keepsAwakeOnStream, onDuty(), followUp != nil || fallbackPending { return }   // still waiting for a dismissal
        link?.releaseRealtime(owner: Self.realtimeOwner)
        holdsRealtime = false
    }

    private func endWindow() {
        releaseRealtime()
        lastEvidenceSummaryAt = nil
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    /// The decider fired: record why, notify the Mac, and start strap delivery where verified. Not a delivery claim.
    private func decide(_ o: AlarmOccurrence, spec: AlarmSpec, record rec: WakeDecisionRecord, early: Bool) {
        let key = Self.key(o)
        let enc = (try? JSONEncoder().encode(rec)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        record(AlarmHistoryKind.scheduled, key, scheduledPayload(o, spec: spec), dedupe: "scheduled:\(key)")
        record(AlarmHistoryKind.decision, key, enc, dedupe: "decision:\(key):\(early ? "early" : "deadline")")
        if !keepsAwakeOnStream { releaseRealtime() }
        states[o.alarmId] = .triggered
        let time = now().formatted(date: .omitted, time: .shortened)

        // The strap's verified stored alarm rings by itself at the deadline: don't buzz on top of it, and hold the slot
        // until it reports ringing (or two minutes pass) so arming the next alarm can't overwrite it mid-ring.
        let strapRingsItself = !early && armedKey == key
        var requested = false
        if strapRingsItself {
            slotHoldUntil = now().addingTimeInterval(Self.storedAlarmGrace)
            record(AlarmHistoryKind.deliveryOutcome, key, ["outcome": "strapStoredAlarm", "detail": "Stored alarm expected to ring at the deadline"])
        } else {
            requested = ringNow(key: key, early: early)
        }
        let late = now().timeIntervalSince(o.deadline)
        if !early, late > 60 {
            record(AlarmHistoryKind.host, key, ["event": "lateDeadline", "lateSeconds": Int(late),
                   "lastTickAt": lastTickAt?.timeIntervalSince1970 ?? 0])
        }
        if !early {
            // Keep after it until dismissed: a stored alarm that doesn't report ringing gets a backup buzz sooner.
            followUp = FollowUp(key: key, deadline: o.deadline, attempts: 0,
                                nextCheck: now().addingTimeInterval(strapRingsItself ? Self.storedAlarmGrace : Self.followUpInterval))
        }
        if !strapRingsItself, !requested {
            record(AlarmHistoryKind.deliveryOutcome, key, ["outcome": "macOnly", "detail": "Strap not reachable for a buzz"])
        }
        status = "Rang at \(time)\(early ? " (early: \(rec.reason))" : "")"
            + (strapRingsItself ? " — strap alarm" : requested ? " — strap buzz requested" : " — on \(Self.host) only (strap not connected)")

        let body = early ? "\(rec.reason). Your latest wake time is \(o.deadline.formatted(date: .omitted, time: .shortened))."
                         : "It's your wake-up time."
        if early {
            earlyAttempted.insert(key)
            fallbackPending = true
            persist()
            if !requested { syncDeviceAlarm() }   // nothing touched the slot: keep (or restore) the deadline there
        } else {
            complete(o, key: key)
        }
        postWake(key, early ? .early : .deadline, body: body, noteFailure: true)
    }

    /// Start a ring-now delivery (SET now+60 → RUN) where immediate vibration is verified. False when it couldn't go out.
    @discardableResult
    private func ringNow(key: String, early: Bool, purpose: String = "ring-now") -> Bool {
        guard capabilities.immediateVibration == .confirmed, let link, link.alarmLinkReady, let c = link.alarmClock else { return false }
        if var d = delivery { _ = d.cancel(); delivery = nil }
        let strapNow = c.deviceTime(fromHost: now().timeIntervalSince1970)
        let target = UInt32(clamping: Int(strapNow.rounded()) + 60)
        guard let seq = link.sendAlarmCommand(.set(strapSeconds: target)) else { return false }
        delivery = AlarmDeliveryTransaction(occurrenceId: key, early: early, setSeq: seq, setSentAt: now())
        armedKey = nil
        slotOverwritten = true
        record(AlarmHistoryKind.commandRequested, key, ["command": "set", "purpose": purpose, "seq": Int(seq), "strapTime": Int(target)])
        return true
    }

    /// Deadline follow-up: re-buzz until dismissed, within limits. Waits while something is still ringing.
    private func followUpTick(_ t: Date) {
        guard var f = followUp, t >= f.nextCheck else { return }
        if f.attempts >= Self.maxFollowUps || t.timeIntervalSince(f.deadline) > Self.followUpHorizon {
            record(AlarmHistoryKind.followUp, f.key, ["action": "stopped", "attempts": f.attempts,
                   "detail": "No dismissal after \(f.attempts) extra buzz(es)"])
            followUp = nil; persist(); return
        }
        if let d = delivery, d.isOpen,
           d.outcome == nil || (d.step == .strapReported && t.timeIntervalSince(d.hapticsAt ?? d.runSentAt ?? d.setSentAt) < Self.followUpInterval) {
            f.nextCheck = t.addingTimeInterval(30); followUp = f; return   // still delivering or ringing
        }
        if pendingArm != nil { f.nextCheck = t.addingTimeInterval(15); followUp = f; return }   // let the slot arm settle
        if let r = lastStrapRing, r.key == f.key, t.timeIntervalSince(r.at) < Self.followUpInterval {
            f.nextCheck = r.at.addingTimeInterval(Self.followUpInterval); followUp = f; return   // strap's own alarm is ringing
        }
        // Blind: the link was down at some point since the last ring, so a double tap on the strap could not be seen
        // (it arrives with the next history pull). Buzz again only when the strap reported that ring ended undismissed.
        let lastRing = max(f.deadline, rings.last { $0.key == f.key }?.at ?? f.deadline)
        if link?.alarmLinkReady == true, linkUpSince.map({ $0 > lastRing }) ?? true, !undismissed.contains(f.key) {
            record(AlarmHistoryKind.followUp, f.key, ["action": "waiting",
                   "detail": "Strap link lost since it rang: a dismissal on the strap can't be seen yet"], dedupe: "followup-blind:\(f.key)")
            f.nextCheck = t.addingTimeInterval(30); followUp = f; return
        }
        undismissed.remove(f.key)
        f.attempts += 1
        f.nextCheck = t.addingTimeInterval(Self.followUpInterval)
        followUp = f
        persist()
        let storedRang = lastStrapRing?.key == f.key || history.contains {
            $0.occurrenceId == f.key && $0.kind == AlarmHistoryKind.strapEvent
                && AlarmHistory.fields($0.payload)["event"] as? String == "STRAP_DRIVEN_ALARM_EXECUTED"
        }
        let requested = ringNow(key: f.key, early: false, purpose: "follow-up")
        record(AlarmHistoryKind.followUp, f.key, ["action": "buzz", "attempt": f.attempts, "requested": requested,
               "detail": requested ? "Not dismissed yet: buzzing again" : "Not dismissed yet; strap not reachable",
               "storedAlarmReported": storedRang])
        postWake(f.key, .followUp(f.attempts), body: "Your alarm hasn't been dismissed yet.", extra: ["followUp": f.attempts])
    }

    /// The deadline passed unseen: record it as missed (with what NOOP knows about why) and finish the occurrence.
    private func missed(_ o: AlarmOccurrence, at t: Date, previousTick: Date?) {
        let key = Self.key(o)
        let gap = previousTick.map { Int(t.timeIntervalSince($0)) }
        let strapHeld = armedKey == key || armedTargets[key] != nil && states[o.alarmId] == .confirmedOnDevice
        record(AlarmHistoryKind.deliveryOutcome, key, [
            "outcome": "missed",
            "detail": "NOOP first saw this alarm \(Int(t.timeIntervalSince(o.deadline) / 60)) min after its latest time"
                + (gap.map { $0 > 120 ? " (no activity for \($0 / 60) min: asleep or NOOP not running)" : "" } ?? " (NOOP had just started)"),
            "strapAlarmStored": strapHeld], dedupe: "missed:\(key)")
        status = "Missed the \(o.deadline.formatted(date: .omitted, time: .shortened)) alarm"
            + (strapHeld ? " on \(Self.host) — the strap's own alarm was set" : " — NOOP wasn't running on \(Self.host) at the time")
        complete(o, key: key)
    }

    /// This Mac's time zone changed: alarms ring at their wall-clock time, so the next deadline (and the one stored on the
    /// strap) moves. A deadline that is due right now is handled first, under the zone it was set for.
    func timeZoneChanged() {
        if onDuty(), let o = next, now() >= o.deadline { tick(now: now()) }
        reschedule()
    }

    /// Mac sleep/wake, recorded against the next alarm when it is within 12 h (diagnostics only).
    func hostPowerChanged(asleep: Bool) {
        guard onDuty(), let o = next, abs(o.deadline.timeIntervalSince(now())) < 12 * 3600 else { return }
        record(AlarmHistoryKind.host, Self.key(o), ["event": asleep ? "macSleep" : "macWake"])
        if !asleep { tick(now: now()) }
    }

    /// Every few minutes around the window: how much live HR actually arrived (sync history is never live evidence).
    private func summarizeEvidence(_ o: AlarmOccurrence, now t: Date) {
        if let last = lastEvidenceSummaryAt, t.timeIntervalSince(last) < Self.evidenceSummaryInterval { return }
        lastEvidenceSummaryAt = t
        let recent = buffer.samples.filter { t.timeIntervalSince($0.at) <= Self.evidenceSummaryInterval }
        record(AlarmHistoryKind.evidence, Self.key(o), [
            "liveSamples": recent.count,
            "newestAgeSeconds": recent.last.map { Int(t.timeIntervalSince($0.at)) } ?? -1,
            "linkReady": link?.alarmLinkReady ?? false,
            "streamHeld": holdsRealtime,
            "rejected": buffer.rejections.values.reduce(0, +)])
    }

    /// Act on delivery transaction actions: history rows, RUN after SET, and slot reconciliation once settled.
    private func apply(_ actions: [AlarmDeliveryTransaction.Action], for d: AlarmDeliveryTransaction) {
        let key = d.occurrenceId
        for a in actions {
            switch a {
            case .sendRun:
                if let seq = link?.sendAlarmCommand(.run) {
                    delivery?.runSent(seq: seq, at: now())
                    lastRunSent = (key, now())
                    record(AlarmHistoryKind.commandRequested, key, ["command": "run", "seq": Int(seq)])
                } else if var t = delivery {
                    let more = t.linkDropped(); delivery = t; apply(more, for: t)
                }
            case .acknowledged(let k):
                record(AlarmHistoryKind.commandAcknowledged, key, ["command": k.rawValue])
            case .rejected(let k, let why):
                record(AlarmHistoryKind.commandFailed, key, ["command": k.rawValue, "detail": why])
            case .timedOut(let k):
                record(AlarmHistoryKind.commandTimedOut, key, ["command": k.rawValue])
            case .strapSignal:
                break   // the strap event row itself is recorded by handle(event:)
            case .dismissed(let source, let at):
                record(AlarmHistoryKind.dismissal, key, ["source": source], at: at)
                if followUp?.key == key { followUp = nil; persist() }
                if let o = next, Self.key(o) == key, !completed.contains(key) { complete(o, key: key) }
                withdrawNotifications(for: key)
            case .terminated(let reason, let at):
                undismissed.insert(key)
                record(AlarmHistoryKind.deliveryOutcome, key, ["outcome": "terminated", "detail": "Haptics ended (reason \(reason.map(String.init) ?? "?")) without a dismissal"], at: at)
                syncDeviceAlarm()   // not dismissed: put the deadline fallback back on the strap
            case .settled(let outcome):
                switch outcome {
                case .strapReported:
                    noteRing(key, at: d.hapticsAt ?? d.runSentAt ?? d.setSentAt)
                    record(AlarmHistoryKind.deliveryOutcome, key, ["outcome": "strapReported"])
                    status = (status ?? "").replacingOccurrences(of: " — strap buzz requested", with: " — strap reported vibration")
                case .unconfirmed(let why), .failed(let why):
                    let isFail: Bool = { if case .failed = outcome { return true }; return false }()
                    record(AlarmHistoryKind.deliveryOutcome, key, ["outcome": isFail ? "failed" : "unconfirmed", "detail": why])
                    status = (status ?? "") + " · \(why); the latest-time alarm stays set"
                    syncDeviceAlarm()   // RUN may have consumed (or SET overwritten) the slot: restore the deadline
                case .canceled:
                    record(AlarmHistoryKind.deliveryOutcome, key, ["outcome": "canceled"])
                }
            }
        }
        if let t = delivery, !t.isOpen { delivery = nil; syncDeviceAlarm() }
    }

    /// The occurrence is finished: never scheduled again; one-off alarms switch off.
    private func complete(_ o: AlarmOccurrence, key: String) {
        completed.insert(key)
        earlyAttempted.remove(key)
        fallbackPending = false
        endWindow()
        if alarms.first(where: { $0.id == o.alarmId })?.isOverride == true {
            retireOverride(o.alarmId)
        } else if let i = alarms.firstIndex(where: { $0.id == o.alarmId }), alarms[i].weekdays.isEmpty {
            alarms[i].enabled = false
            states[o.alarmId] = .canceled
        } else if states[o.alarmId] != .canceled {
            states[o.alarmId] = .active
        }
        persist()
        reschedule()
    }

    /// An edited / deleted alarm: cancel its delivery and release the stream (history keeps what happened).
    private func cancelInFlight(for alarmId: String, reason: String) {
        if var d = delivery, d.occurrenceId.hasPrefix(alarmId + "@") {
            let a = d.cancel(); delivery = d; apply(a, for: d); delivery = nil
        }
        if let p = pendingArm, p.alarmId == alarmId { pendingArm = nil }
        if let o = next, o.alarmId == alarmId { withdrawNotifications(for: Self.key(o)) }
        if let f = followUp, f.key.hasPrefix(alarmId + "@") { withdrawNotifications(for: f.key) }
        if next?.alarmId == alarmId { endWindow(); decider = nil; buffer.reset() }
    }

    private func scheduledPayload(_ o: AlarmOccurrence, spec: AlarmSpec) -> [String: Any] {
        ["alarmId": spec.id, "hour": spec.hour, "minute": spec.minute, "weekdays": spec.weekdays.sorted(),
         "mode": AlarmsTextFormat.mode(spec.mode), "windowStart": o.windowStart.timeIntervalSince1970,
         "deadline": o.deadline.timeIntervalSince1970, "timeZone": TimeZone.current.identifier, "policyVersion": policy.version]
    }

    // MARK: history persistence

    private func record(_ kind: String, _ occurrence: String?, _ payload: [String: Any], at: Date? = nil, dedupe: String? = nil) {
        let t = now().timeIntervalSince1970
        append(AlarmEventRow(occurrenceId: occurrence, kind: kind, recordedAt: t, mappedHostTs: at?.timeIntervalSince1970,
                             receivedAt: t, provenance: AlarmEventRow.Provenance.host, dedupeKey: dedupe,
                             payload: AlarmHistory.payload(payload)))
    }

    /// Show at once, persist in the background. A failure is surfaced and retried with the next write; it never blocks
    /// or delays delivery.
    private func append(_ row: AlarmEventRow) {
        if let k = row.dedupeKey, history.contains(where: { $0.dedupeKey == k }) || pendingRows.contains(where: { $0.dedupeKey == k }) { return }
        history.insert(row, at: 0)
        if history.count > 1000 { history.removeLast(history.count - 1000) }
        pendingRows.append(row)
        if pendingRows.count > 1000 { pendingRows.removeFirst(pendingRows.count - 1000) }
        flush()
    }

    private func flush() {
        guard !flushing, !pendingRows.isEmpty else { return }
        flushing = true
        let rows = pendingRows
        Task { @MainActor in
            defer { self.flushing = false }
            guard let sink = await self.historySink() else {
                self.historyWarning = "Alarm history isn't being saved (no local store). Alarms still ring."
                return
            }
            do {
                _ = try await sink.appendAlarmEvents(rows)
                self.pendingRows.removeFirst(min(rows.count, self.pendingRows.count))
                self.historyWarning = nil
                if !self.pendingRows.isEmpty { self.flush() }
            } catch {
                self.historyWarning = "Alarm history couldn't be saved (\(error.localizedDescription)). Alarms still ring; NOOP will retry."
            }
        }
    }

    func loadHistory() {
        Task { @MainActor in
            guard let sink = await self.historySink() else { return }
            do {
                let stored = try await sink.alarmEvents(since: self.now().timeIntervalSince1970 - 60 * 86_400, limit: 1000)
                let keys = Set(stored.compactMap(\.dedupeKey))
                let unsaved = self.pendingRows.filter { $0.dedupeKey.map { !keys.contains($0) } ?? true }
                self.history = (unsaved + stored).sorted { $0.recordedAt > $1.recordedAt }
                self.annotations = Dictionary(try await sink.alarmAnnotations().map { ($0.occurrenceId, $0.label) }, uniquingKeysWith: { _, b in b })
            } catch {
                self.historyWarning = "Couldn't read alarm history (\(error.localizedDescription))."
            }
        }
    }

    /// Warnings to show next to an active alarm. Never a reassurance the alarm will work.
    func warnings(battery: Int?, connected: Bool) -> [String] {
        guard onDuty(), alarms.contains(where: \.enabled) else { return [] }
        var w: [String] = []
        if capabilities.onDeviceAlarm != .confirmed {
            #if os(iOS)
            w.append(capabilities.firmware == nil
                ? "Connect your strap so NOOP can store the alarm on it. Until then only a notification sounds."
                : "Alarms aren't verified on this strap's firmware yet. Only a notification sounds on this iPhone: keep a conventional alarm as backup.")
            #else
            w.append(capabilities.immediateVibration == .confirmed
                ? "The strap buzzes when NOOP tells it to, but an alarm stored on the strap is not yet verified to ring by itself. Keep this Mac awake, plugged in, lid open, with NOOP running and the strap connected. Keep a conventional alarm as backup."
                : "The strap can't be made to vibrate on this firmware yet. The alarm sounds on this Mac: keep it awake with NOOP running, and keep a conventional alarm as backup.")
            #endif
        }
        if let b = battery, b < 20 { w.append("Strap battery is \(b)%: charge it before sleeping so smart wake has heart-rate data.") }
        if !connected { w.append("Strap not connected: smart wake can't see your heart rate and will ring at the latest time.") }
        if let h = historyWarning { w.append(h) }
        return w
    }
}

/// Shared alarm wording (history snapshots and the Alarms tab).
enum AlarmsTextFormat {
    static func mode(_ m: AlarmSpec.Mode) -> String {
        switch m {
        case .exact: return "Exact time"
        case .smart(let w): return "Smart wake, \(w)-min window"
        case .sleepGoal(let p, let w): return "Sleep goal \(p)%, \(w)-min window"
        }
    }
    static func days(_ d: Set<Int>) -> String {
        if d.isEmpty { return "Once" }
        if d == [2, 3, 4, 5, 6] { return "Weekdays" }
        if d == [1, 7] { return "Weekends" }
        if d.count == 7 { return "Every day" }
        let names = Calendar.current.shortWeekdaySymbols
        return d.sorted().map { names[$0 - 1] }.joined(separator: " ")
    }
    /// "Tue 16 Dec" for an override's day.
    static func day(_ day: DateComponents?) -> String {
        guard let day, let d = Calendar.current.date(from: day) else { return "once" }
        return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
    /// Each repeating alarm followed by the one-day override replacing its next occurrence.
    static func listed(_ all: [AlarmSpec]) -> [AlarmSpec] {
        let ids = Set(all.map(\.id))
        return all.filter { !$0.isOverride }.flatMap { a in [a] + all.filter { $0.replaces == a.id } }
            + all.filter { $0.isOverride && !ids.contains($0.replaces ?? "") }
    }
}
