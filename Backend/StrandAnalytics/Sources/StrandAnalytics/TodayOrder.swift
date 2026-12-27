import Foundation

// TodayOrder.swift — which part of the day it is for this wearer, and in what order Today shows its sections.
//
// Pure: the caller supplies the clock and the state, and decides when to ask again. The part of the day follows the
// wearer's own usual times (SleepSchedule), an alarm for this night and the night actually slept, never fixed clock hours.
// Only until those are known do the `fallback…` times stand in. Everything is counted in minutes since the last bedtime
// on the wall clock, so midnight, daytime sleepers and time-zone changes need no special case: after a trip the usual
// times apply on the new clock, as they do for the recommended bedtime. On the night clocks change, a border can be an
// hour off.
//
// Every constant is a NOOP choice about layout. None is a finding about sleep.

public enum TodayOrder {
    /// The morning starts this long before the alarm or usual wake time: whoever is up then is up for the day.
    public static let morningLeadMin = 60
    /// … and lasts this long after waking, while last night is still the news.
    public static let morningAfterMin = 180
    /// The evening starts this long before the recommended bedtime: early enough to still change an alarm or go to bed on time.
    public static let eveningLeadMin = 180
    /// Used until enough nights are known, and without an alarm: 23:00 to 07:00.
    public static let fallbackBedMin = 23 * 60, fallbackWakeMin = 7 * 60
    /// Time in bed assumed before an alarm while no bedtime is known.
    static let fallbackInBedMin = 480
    /// An alarm belongs to the night when it rings from this long after bedtime …
    static let earliestAlarmMin = 180
    /// … up to this long after the usual wake time. Others (a nap, a reminder) don't move the morning.
    static let latestAlarmMin = 240
    /// In the morning an alarm this close is still ahead; at other times only one within the hour matters now.
    static let alarmAheadMin = 240, alarmSoonMin = 60
    /// The alarm card stays up this long after an alarm was stopped or skipped, so it doesn't move away under the finger.
    static let alarmHandledMin = 60
    /// A main sleep shorter than this, or one that ended longer before the wake time than `earlyWakeMin`, is a night that
    /// isn't over, not a morning.
    static let shortestNightMin = 180, earlyWakeMin = 180
    /// How long after its end a workout without a type is asked about. Later it waits in the day's activity.
    public static let workoutAskMin = 240
    /// A recommended bedtime further than this from the usual one was built on an alarm that isn't for the night.
    static let plausibleBedShiftMin = 180

    public enum Moment: String, Sendable, CaseIterable { case morning, day, evening, night, past }

    public enum Section: String, Sendable, CaseIterable {
        /// A ringing alarm; a strap link that needs the wearer.
        case ringing, strap
        case scores
        /// Tonight's times and the alarm.
        case alarm
        /// The night just slept, in one line.
        case sleep
        /// "What was this workout?"
        case workout
        case health, stress, heartRate, activity
        /// The Mac and data transfers.
        case sync
    }

    public struct Input: Equatable, Sendable {
        public var now: Date
        public var timeZone: TimeZone
        /// The shown day is today (or the newest day, when none was picked).
        public var isNow = true
        /// The shown day has a record; without one there is nothing but the reason why.
        public var hasScores = true
        /// Usual times, minutes after local midnight; nil until enough nights are known.
        public var usualBedMin: Int?, usualWakeMin: Int?
        public var recommendedBedMin: Int?
        public var nextAlarm: Date?
        public var ringing = false
        /// When an alarm was last stopped or skipped.
        public var alarmHandledAt: Date?
        /// The newest main sleep the phone has scored.
        public var sleepStart: Date?, sleepEnd: Date?
        public var strapNeedsHelp = false
        public var stressHigh = false
        public var healthUnusual = false
        /// When the newest workout without a type ended.
        public var untypedWorkoutEnd: Date?
        /// The shown day has workouts to list.
        public var hasActivity = false
        /// Space, a failed sync or missing data; not a sync that is simply running.
        public var syncNeedsHelp = false

        public init(now: Date, timeZone: TimeZone) { self.now = now; self.timeZone = timeZone }
    }

    public struct Arrangement: Equatable, Sendable {
        public let moment: Moment
        public let sections: [Section]
        /// The alarm stands directly under the scores.
        public var alarmLeads: Bool {
            guard let a = sections.firstIndex(of: .alarm), let s = sections.firstIndex(of: .scores) else { return false }
            return a == s + 1
        }
    }

    public static func arrange(_ i: Input) -> Arrangement {
        // These two matter on every page: an alarm must be stoppable, and without the strap nothing new arrives.
        let urgent: [Section?] = [i.ringing ? .ringing : nil, i.strapNeedsHelp ? .strap : nil]
        guard i.isNow else {
            let day: [Section?] = i.hasScores ? [.scores, .health, .stress, .heartRate, i.hasActivity ? .activity : nil] : [.scores]
            return Arrangement(moment: .past, sections: (urgent + day).compactMap { $0 })
        }
        let c = clock(i), alarm = c.alarmLeads
        var s = urgent + [.scores, alarm ? .alarm : nil]
        if i.hasScores {
            s += [i.stressHigh ? .stress : nil,
                  c.moment == .morning && c.awake ? .sleep : nil,
                  asksAboutWorkout(i) ? .workout : nil,
                  i.healthUnusual ? .health : nil,
                  i.stressHigh ? nil : .stress]
        }
        s.append(i.syncNeedsHelp ? .sync : nil)
        if i.hasScores { s += [.heartRate, i.hasActivity ? .activity : nil] }
        s += [alarm ? nil : .alarm, i.hasScores && !i.healthUnusual ? .health : nil, i.syncNeedsHelp ? nil : .sync]
        return Arrangement(moment: c.moment, sections: s.compactMap { $0 })
    }

    static func asksAboutWorkout(_ i: Input) -> Bool {
        minutesSince(i.untypedWorkoutEnd, i.now).map { $0 < workoutAskMin } ?? false
    }

    // MARK: the part of the day

    private static func clock(_ i: Input) -> (moment: Moment, awake: Bool, alarmLeads: Bool) {
        let (bed, length) = night(i), sinceBed = SleepSchedule.forward(from: bed, to: minuteOfDay(i.now, i.timeZone))
        let handled = minutesSince(i.alarmHandledAt, i.now)

        var moment: Moment
        if sinceBed < length - morningLeadMin { moment = .night }
        else if sinceBed < length + morningAfterMin { moment = .morning }
        else if sinceBed >= 1440 - eveningLeadMin { moment = .evening }
        else { moment = .day }
        var awake = sinceBed >= length

        // The night actually slept says more than the usual times.
        if let start = i.sleepStart, let end = i.sleepEnd, let since = minutesSince(end, i.now),
           end.timeIntervalSince(start) >= Double(shortestNightMin * 60) {
            let endedAt = sinceBed - since   // minutes after the last bedtime; negative = before it
            let nightGoesOn = endedAt >= 0 && endedAt < length - earlyWakeMin
            if !nightGoesOn {
                if since < morningAfterMin { moment = .morning; awake = true }
                else if endedAt >= 0, moment == .morning || moment == .night { moment = .day }   // up for hours already
            }
        }
        // So does a stopped alarm of this night, also before the night has reached the phone.
        if let handled, handled < morningAfterMin {
            let at = sinceBed - handled
            if at >= earliestAlarmMin, at <= length + latestAlarmMin { moment = .morning; awake = true }
        }

        let ahead = i.nextAlarm.map { Int($0.timeIntervalSince(i.now) / 60) }.flatMap { $0 >= 0 ? $0 : nil }
        let near = ahead.map { $0 <= (moment == .morning ? alarmAheadMin : alarmSoonMin) } ?? false
        let leads = moment == .evening || moment == .night || near || i.ringing || handled.map { $0 < alarmHandledMin } ?? false
        return (moment, awake, leads)
    }

    /// Bedtime (minute of the day) and the minutes from it to waking.
    private static func night(_ i: Input) -> (bed: Int, length: Int) {
        let alarm = i.nextAlarm.flatMap { a -> Int? in
            let ahead = a.timeIntervalSince(i.now)
            return ahead >= 0 && ahead <= 86_400 ? minuteOfDay(a, i.timeZone) : nil
        }
        guard let usualBed = i.usualBedMin, let usualWake = i.usualWakeMin else {
            // An alarm is the only hint about a new wearer's nights.
            if let alarm {
                let bed = i.recommendedBedMin ?? SleepSchedule.normalize(alarm - fallbackInBedMin)
                let length = SleepSchedule.forward(from: bed, to: alarm)
                if length >= earliestAlarmMin { return (bed, length) }
            }
            return (fallbackBedMin, SleepSchedule.forward(from: fallbackBedMin, to: fallbackWakeMin))
        }
        var bed = usualBed
        if let r = i.recommendedBedMin,
           min(SleepSchedule.forward(from: r, to: usualBed), SleepSchedule.forward(from: usualBed, to: r)) <= plausibleBedShiftMin { bed = r }
        let usual = SleepSchedule.forward(from: bed, to: usualWake)
        if let alarm {
            let length = SleepSchedule.forward(from: bed, to: alarm)
            if length >= earliestAlarmMin, length <= usual + latestAlarmMin { return (bed, length) }
        }
        return (bed, usual)
    }

    /// Whole minutes since `d`; nil for a time that hasn't come.
    private static func minutesSince(_ d: Date?, _ now: Date) -> Int? {
        d.map { now.timeIntervalSince($0) }.flatMap { $0 >= 0 ? Int($0 / 60) : nil }
    }

    private static func minuteOfDay(_ d: Date, _ zone: TimeZone) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let c = cal.dateComponents([.hour, .minute], from: d)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
}
