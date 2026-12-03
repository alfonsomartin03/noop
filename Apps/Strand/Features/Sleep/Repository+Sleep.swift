import Foundation
import Combine
import WhoopStore
import WhoopProtocol
import StrandAnalytics

extension Repository {
    /// The sleep target set for the night now in progress: the one shown the evening before, so it neither moves with the
    /// night being slept nor depends on whether bedtime was before or after midnight. Nil where the model has no estimate.
    func targetForNight(startingAt start: Int, sessionId: String, age: Int?) -> Double? {
        let wake = recentSleepEpisodes.filter { $0.isMainSleep && $0.sessionId != sessionId && $0.endTs <= start && start - $0.endTs < 36 * 3600 }
            .map(\.endTs).max()
        // Without a tracked previous wake: the date the evening belonged to.
        let eve = Self.dayString(Date(timeIntervalSince1970: TimeInterval(wake ?? start - 12 * 3600)))
        return sleepEstimate(on: eve, age: age)?.upcomingMin
    }

    /// The sleep estimate as of `day`: its debt, and the target for the night that follows.
    func sleepEstimate(on day: String, age: Int?) -> SleepNeed.Estimate? {
        SleepNeed.estimate(endingOn: day, asleepByDay: sleepNeedNights, age: age,
                           historicalExertion: sleepExertion.historicalMinutes, upcomingExertion: sleepExertion.upcomingMinutes(day))
    }

    /// Recommended bedtime and wake time for the coming night (`SleepSchedule`): tonight's sleep target placed against the
    /// usual times of the last 14 days' main sleeps, anchored on an alarm due within 24 h. Under 18 the adult model is not
    /// used; the target is then 9 h (AASM teen range 8–10 h).
    func sleepSchedule(now: Date = Date(), age: Int?, alarmDeadline: Date?) -> SleepSchedule.Recommendation? {
        let nowTs = Int(now.timeIntervalSince1970)
        let zones = ZoneTimeline.shared
        let nights = sleeps
            .filter { $0.isMainSleep && $0.endTs <= nowTs && nowTs - $0.endTs <= SleepSchedule.windowNights * 86_400 && $0.endTs > $0.startTs }
            .sorted { $0.endTs < $1.endTs }
            .map { s -> SleepSchedule.Night in
                let zone = zones.zone(forSpan: s.startTs, s.endTs)
                let bed = zones.hourMinute(s.startTs, in: zone), wake = zones.hourMinute(s.endTs, in: zone)
                return .init(bedMin: bed.hour * 60 + bed.minute, wakeMin: wake.hour * 60 + wake.minute, efficiency: s.efficiency)
            }
        let target = SleepNeed.supportsAge(age)
            ? (sleepEstimate(on: Self.dayString(now), age: age)?.upcomingMin ?? SleepNeed.floorMin)
            : 540
        let alarmWake = alarmDeadline.flatMap { d -> Int? in
            let ts = Int(d.timeIntervalSince1970)
            guard ts > nowTs, ts - nowTs <= 24 * 3600 else { return nil }
            let hm = zones.hourMinute(ts)
            return hm.hour * 60 + hm.minute
        }
        return SleepSchedule.recommend(nights: nights, targetMin: target, alarmWakeMin: alarmWake)
    }
}
