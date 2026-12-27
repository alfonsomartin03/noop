import Combine
import StrandAnalytics
import StrandSync
import UIKit
import WhoopStore

/// Scores strap data on this iPhone as it arrives, with the same code as the Mac, and keeps the scoreboard current. A run
/// that iOS suspends continues later; one it ends saved whole days or nothing.
@MainActor
final class PhoneScoringModel: ObservableObject {
    struct Run: Equatable, Codable {
        let at: Date
        let seconds: Double
        let recomputed: [String]
        let reasons: [String: String]
        /// nil = it worked.
        let error: String?
    }
    @Published private(set) var scoring = false
    @Published private(set) var lastRun: Run?
    /// Newest first, at most 20.
    @Published private(set) var runs: [Run] = []
    @Published private(set) var openDays: Set<String> = []
    /// The rules this app scores by, in the form the devices compare.
    @Published private(set) var algorithmKey = ScoringHandoff.algorithmKey
    /// The Mac's, from the last handoff; differs when one app is older.
    @Published private(set) var macAlgorithmKey: String?
    /// Raw rows before this second serve no kept day; nil until a run worked.
    private(set) var keepFrom: Int?
    /// Tonight's sleep so far, for alarms that wait for a sleep goal.
    private(set) var sleepGoal = PhoneSleepGoal()

    nonisolated static let rawId = "my-whoop", computedId = "my-whoop-noop"

    /// What a run depends on; equal inputs need no run.
    private struct Inputs: Equatable {
        let marks: [String: Int]
        let profile: ScoringProfile
        let day: String
        let zone: String
    }
    /// Kept across launches, so the first screen shows the same days as before and iOS's relaunches keep to the schedule.
    private struct Saved: Codable {
        var runs: [Run] = []
        var openDays: Set<String> = []
        var macAlgorithmKey: String?
        var keepFrom: Int?
    }
    private static let savedKey = "noop.scoring.state"

    /// After each run that worked or had nothing new to score, within the same background time.
    var afterRun: (() async -> Void)?

    private let openStore: () async throws -> WhoopStore
    private let profile: ProfileStore
    private let board: PhoneScoreboard
    private var lastInputs: Inputs?
    private var lastEnd: Date?
    private var next: ScoringSchedule.Cause?
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var reloading = false, reloadAgain = false

    init(profile: ProfileStore, board: PhoneScoreboard, openStore: @escaping () async throws -> WhoopStore) {
        self.profile = profile; self.board = board; self.openStore = openStore
        if let d = UserDefaults.standard.data(forKey: Self.savedKey), let s = try? JSONDecoder().decode(Saved.self, from: d) {
            runs = s.runs; lastRun = s.runs.first; lastEnd = s.runs.first?.at
            openDays = s.openDays; macAlgorithmKey = s.macAlgorithmKey; keepFrom = s.keepFrom
        }
    }

    private func save() {
        let s = Saved(runs: runs, openDays: openDays, macAlgorithmKey: macAlgorithmKey, keepFrom: keepFrom)
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: Self.savedKey) }
    }

    /// The user asked (Diagnostics): score again now. Returns when it is done.
    func scoreNow() async {
        request(.user)
        await work?.value
    }

    func noteMacAlgorithm(_ key: String) {
        guard key != macAlgorithmKey else { return }
        macAlgorithmKey = key
        save()
        if key != algorithmKey {
            PhoneDiagnostics.shared.log(.scoring, .warning, "the Mac scores by other rules than this iPhone: one of the two apps is older")
        }
    }

    func request(_ cause: ScoringSchedule.Cause) {
        guard !PhoneOffline.on else { return }
        switch ScoringSchedule.decide(cause, now: Date(), lastEnd: lastEnd, running: scoring,
                                      onScreen: UIApplication.shared.applicationState != .background) {
        case .now: start(cause)
        case .afterThisRun:
            // A run that must happen is not replaced by one that may be skipped.
            if next.map({ !ScoringSchedule.needsRun($0, inputsChanged: false) }) ?? true { next = cause }
        case .later(let date):
            guard timer == nil else { return }
            timer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, date.timeIntervalSinceNow) * 1e9))
                guard !Task.isCancelled, let self else { return }
                self.timer = nil
                self.request(.dataSaved)
            }
        }
    }

    private func start(_ cause: ScoringSchedule.Cause) {
        timer?.cancel(); timer = nil
        scoring = true
        // Low priority: awaited from a more urgent task the scoring would be raised too, which only the user's wait should do.
        work = Task(priority: .utility) { [weak self] in
            var task = UIBackgroundTaskIdentifier.invalid
            func end() {
                if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
                task = .invalid
            }
            // Not cancelled when the time runs out: suspended, the run goes on where it was at the next wake.
            task = UIApplication.shared.beginBackgroundTask(withName: "Scoring") {
                PhoneDiagnostics.shared.log(.scoring, .info, "iOS ended the background time; scoring goes on at the next wake")
                end()
            }
            defer { end() }
            var cause: ScoringSchedule.Cause? = cause
            while let c = cause, let self {
                self.next = nil
                await self.run(c)
                cause = self.next
                if cause == nil { self.scoring = false }
            }
        }
    }

    private func run(_ cause: ScoringSchedule.Cause) async {
        let began = Date()
        do {
            let store = try await openStore()
            profile.syncAgeFromBirthDate()
            let p = profile.scoringProfile, now = Int(began.timeIntervalSince1970)
            ZoneTimeline.shared.refreshFromSystem()
            // Read before the run: rows that arrive during it count as new next time.
            let inputs = Inputs(marks: try await store.streamMarks(), profile: p, day: AnalyticsEngine.dayString(now),
                                zone: ZoneTimeline.shared.zone(at: now).identifier)
            guard ScoringSchedule.needsRun(cause, inputsChanged: inputs != lastInputs) else { await afterRun?(); return }
            func score() async throws -> DeviceScoringOutcome {
                try await Task.detached(priority: .utility) {
                    try await DeviceScoring.runOnPhone(store: store, rawId: Self.rawId, profile: p, now: now)
                }.value
            }
            // A first run or a new scoring rule can take a while: show days as they are finished.
            let show = Task { [weak self] in
                while true {
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                    await self?.reloadBoard()
                }
            }
            defer { show.cancel() }
            let outcome: DeviceScoringOutcome
            // Old raw data was deleted under this run, and it wrote nothing: once more, on what is left.
            do { outcome = try await score() } catch ScoringError.rawReleased { outcome = try await score() }
            lastInputs = inputs
            if openDays != outcome.openDays { openDays = outcome.openDays }
            keepFrom = outcome.keepFrom
            finish(Run(at: Date(), seconds: Date().timeIntervalSince(began), recomputed: outcome.recomputed,
                       reasons: outcome.reasons, error: nil), cause: cause)
            if let keep = Self.keepDay(now: now) {
                do { try await store.pruneDerived(deviceId: Self.computedId, keepDay: keep) }
                catch { PhoneDiagnostics.shared.log(.storage, .error, "old days not cleaned up: \(error.localizedDescription)") }
            }
        } catch {
            finish(Run(at: Date(), seconds: Date().timeIntervalSince(began), recomputed: [], reasons: [:],
                       error: error.localizedDescription), cause: cause)
        }
        await reloadBoard()
        if lastRun?.error == nil { await afterRun?() }
    }

    private func finish(_ r: Run, cause: ScoringSchedule.Cause) {
        lastEnd = r.at
        lastRun = r
        runs = Array(([r] + runs).prefix(20))
        save()
        let time = String(format: "%.1f s", r.seconds)
        if let e = r.error {
            PhoneDiagnostics.shared.log(.scoring, .error, "scoring failed after \(time) (\(cause.rawValue)); it tries again at the next chance: \(e)")
        } else {
            let why = Set(r.reasons.values).sorted().joined(separator: ", ")
            PhoneDiagnostics.shared.log(.scoring, .info, "scored \(r.recomputed.count) days in \(time) (\(cause.rawValue)\(why.isEmpty ? "" : ": \(why)"))"
                + (r.recomputed.isEmpty ? "" : ": \(r.recomputed.joined(separator: " "))"))
        }
    }

    /// The oldest day kept in full.
    nonisolated static func keepDay(now: Int) -> String? {
        ScoreHistory.shift(AnalyticsEngine.dayString(now), by: 1 - PhoneRetention.days)
    }

    // MARK: the scoreboard

    /// Reads the kept days and baseline nights; the board publishes only what changed.
    func reloadBoard() async {
        guard !reloading else { reloadAgain = true; return }
        reloading = true
        defer { reloading = false }
        repeat {
            reloadAgain = false
            do {
                let store = try await openStore(), open = openDays, now = Int(Date().timeIntervalSince1970)
                let shown = try await Task.detached(priority: .userInitiated) { try await Self.read(store, open: open, now: now) }.value
                sleepGoal = shown.goal
                board.show(days: shown.days, baseline: shown.baseline)
            } catch {
                PhoneDiagnostics.shared.log(.storage, .error, "scores could not be read: \(error.localizedDescription)")
                board.readFailed()
            }
        } while reloadAgain
    }

    nonisolated private static func read(_ store: WhoopStore, open: Set<String>,
                                         now: Int) async throws -> (days: [PhoneDay], baseline: ScoreIndex, goal: PhoneSleepGoal) {
        let today = AnalyticsEngine.dayString(now)
        let keep = keepDay(now: now) ?? today
        let first = ScoreHistory.shift(today, by: -(PhoneRetention.days + PhoneRetention.baselineNights)) ?? keep
        let all = try await DeviceScoring.labelled(try await store.phoneDays(deviceId: computedId, fromDay: first, openDays: open),
                                                   store: store, rawId: rawId)
        let goal = await PhoneSleepGoal.read(store, rawId: rawId, computedId: computedId, now: now)
        return (all.filter { $0.summary.day >= keep }, ScoreIndex(all.map { $0.summary.day >= keep ? $0.summary : withSleepTimes($0) }), goal)
    }

    /// Baseline nights carry no detail numbers: add the bed and wake times from their sleep, for the usual times.
    nonisolated private static func withSleepTimes(_ d: PhoneDay) -> DailySummary {
        let s = d.summary, mains = d.sleep.filter(\.isMainSleep)
        guard s.values["sleepStartTs"] == nil, let last = mains.max(by: { $0.endTs < $1.endTs }) else { return s }
        let start = mains.filter { $0.sessionId == last.sessionId }.map(\.startTs).min() ?? last.startTs
        let zone = ZoneTimeline.shared.displayZone(forSpan: start, last.endTs)
        var v = s.values
        v["sleepStartTs"] = Double(start); v["sleepEndTs"] = Double(last.endTs)
        v["sleepUtcOffsetMin"] = Double(zone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(last.endTs))) / 60)
        if v["efficiency"] == nil, let e = last.efficiency { v["efficiency"] = e }
        return DailySummary(day: s.day, revision: s.revision, changedAt: s.changedAt, values: v, coverage: s.coverage,
                            removed: s.removed, workouts: s.workouts)
    }
}
