import Foundation
import StrandAnalytics
import WhoopStore

/// Tonight's main sleep so far against its target, from the sleep this iPhone scored: the same reads and rules as the Mac's
/// (`Repository.readRows`, `Repository.targetForNight`, `AppModel`). `SmartWakePolicy` rejects it when it is too old.
struct PhoneSleepGoal {
    private var episodes: [CachedSleepSession] = []
    private var nights: [String: Double] = [:]
    private var exertion = SleepNeed.Exertion()
    /// Minutes asleep of the last 14 days, for wearers the sleep model has no estimate for.
    private var past: [Double] = []

    static func read(_ store: WhoopStore, rawId: String, computedId: String, now: Int) async -> PhoneSleepGoal {
        let known = min(now, (try? await store.latestHRSampleTs(deviceId: rawId)) ?? 0)
        let sleep = (try? await store.sleepSessions(deviceId: computedId, from: 0, to: now + 86_400, limit: 4000)) ?? []
        let workouts = (try? await store.workouts(deviceId: computedId, from: 0, to: now, limit: 5000)) ?? []
        let loads = ((try? await store.loadRecords(deviceId: computedId, from: "0000-00-00", to: "9999-99-99")) ?? [])
            .compactMap(SessionLoadRecord.init(row:))
        let days = (try? await store.dailyMetrics(deviceId: computedId, from: "0000-00-00", to: "9999-99-99")) ?? []
        var g = PhoneSleepGoal()
        g.episodes = sleep.filter { $0.endTs >= now - 3 * 86_400 }
        g.nights = SleepNeed.observedSleep(episodes: sleep, knownThrough: known, dayForTimestamp: AnalyticsEngine.dayString)
        g.exertion = SleepNeed.exertion(episodes: sleep, workouts: workouts, loads: loads, through: known,
                                        dayForTimestamp: AnalyticsEngine.dayString,
                                        dayStart: { ZoneTimeline.shared.dayRange($0)?.from })
        g.past = days.sorted { $0.day < $1.day }.suffix(14).compactMap(\.totalSleepMin)
        return g
    }

    func progress(now: Int, age: Int?) -> SleepGoalProgress? {
        let recent = episodes.filter { $0.endTs > now - 3 * 3600 && $0.isMainSleep }
        guard let last = recent.max(by: { $0.endTs < $1.endTs }), let id = last.sessionId else { return nil }
        let tonight = recent.filter { $0.sessionId == id }
        let asleep = tonight.reduce(0.0) { $0 + Double($1.endTs - $1.startTs) * ($1.efficiency ?? 0.9) } / 60
        let start = tonight.map(\.startTs).min() ?? last.startTs
        guard let need = target(startingAt: start, sessionId: id, age: age)
                ?? SleepNeed.summarize(officialNeed: nil, officialDebt: nil, asleep: asleep, recentAsleep: past)?.needMin else { return nil }
        return SleepGoalProgress(asleepMin: asleep, needMin: need, sessionId: id, sessionKind: last.kind,
                                 dataThrough: Date(timeIntervalSince1970: TimeInterval(last.endTs)))
    }

    /// The target shown the evening before, so it doesn't move with the night being slept.
    private func target(startingAt start: Int, sessionId: String, age: Int?) -> Double? {
        let wake = episodes.filter { $0.isMainSleep && $0.sessionId != sessionId && $0.endTs <= start && start - $0.endTs < 36 * 3600 }
            .map(\.endTs).max()
        let eve = AnalyticsEngine.dayString(wake ?? start - 12 * 3600)
        return SleepNeed.estimate(endingOn: eve, asleepByDay: nights, age: age, historicalExertion: exertion.historicalMinutes,
                                  upcomingExertion: exertion.upcomingMinutes(eve))?.upcomingMin
    }
}
