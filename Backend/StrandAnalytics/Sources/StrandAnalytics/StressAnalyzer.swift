import Foundation
import WhoopProtocol
import WhoopStore

// StressAnalyzer.swift — raised body arousal while the wearer is awake and still (docs/STRESS.md).
//
// Five-minute windows on the clock's grid, so two devices with the same data get the same windows. A window counts only
// when the wearer was still, awake, not just back from walking or a workout, and the beats were clean; every other window
// says why it is missing and never becomes a number. Heart rate and lnRMSSD are compared with the wearer's own measured
// windows of EARLIER days. High arousal is not proof of psychological stress: excitement, illness, alcohol or heat can
// look the same. Every constant is a NOOP choice, not a validated cutoff.

public enum StressAnalyzer {
    public static let version = "stress-v1"
    /// Bump with any change to what `windows` stores: stored windows are then measured again.
    static let storageVersion = 1

    public static let windowS = 300
    /// Share of the window's seconds that must hold a heart rate, and a motion reading (as for nightly vitals).
    static let minCoverage = SleepVitalsCalculator.minHRCoverage
    /// Highest mean second-to-second gravity change (g). Above it the wrist sensor loses most beats.
    static let maxMotion = 0.05
    static let maxSteps = 10
    /// More steps than this in the `settleS` before a window: the heart is still settling.
    static let maxStepsBefore = 50, settleS = 600
    static let afterOffWristS = 300, afterSleepS = 1800, afterWorkoutS = 7200
    /// Beats' summed length over elapsed time; more means duplicated beats.
    static let maxBeatExcess = 1.15

    public static let baselineDays = 14, minBaselineDays = 5, minWindowsPerDay = 6, minBaselineWindows = 60
    static let floorHR = 3.0, floorLnRMSSD = 0.15

    public enum State: String, Sendable {
        case measured, moving, settling, offWrist, noData, poorBeats
    }
    public enum Context: String, Sendable { case sleep, workout }

    public enum Level: Int, Comparable, Sendable, CaseIterable {
        case calm, usual, raised, high
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
        public init(z: Double) { self = z < -0.5 ? .calm : z < 0.75 ? .usual : z < StressAlert.minZ ? .raised : .high }
    }

    /// Why a window has no level.
    public enum Gap: Equatable, Sendable { case moving, asleep, workout, offWrist, noData, unclear, noBaseline }

    public struct Reading: Equatable, Sendable {
        public let start: Int
        public let day: String
        /// Robust deviations from the wearer's own baseline; both nil unless measured with a baseline.
        public let zHR: Double?
        /// Positive = HRV below usual.
        public let zHRV: Double?
        public let gap: Gap?
        public var end: Int { start + StressAnalyzer.windowS }
        public var z: Double? { zHR.flatMap { a in zHRV.map { (a + $0) / 2 } } }
        public var level: Level? { z.map(Level.init(z:)) }
        public init(start: Int, day: String, zHR: Double? = nil, zHRV: Double? = nil, gap: Gap? = nil) {
            self.start = start; self.day = day; self.zHR = zHR; self.zHRV = zHRV; self.gap = gap
        }
    }

    public struct Baseline: Equatable, Sendable {
        let hr: Double, hrSpread: Double, lnRMSSD: Double, lnRMSSDSpread: Double
    }

    public struct Progress: Equatable, Sendable {
        /// Earlier days with enough measured windows, and their windows.
        public let days: Int, windows: Int
        public var ready: Bool { days >= minBaselineDays && windows >= minBaselineWindows }
        public init(days: Int, windows: Int) { self.days = days; self.windows = windows }
    }

    public struct Day: Equatable, Sendable {
        public let day: String
        public let readings: [Reading]
        public let progress: Progress
        public init(day: String, readings: [Reading], progress: Progress) { self.day = day; self.readings = readings; self.progress = progress }
        /// Most of the day's measured time runs above the wearer's usual: said on the card, never an alert.
        public var runsHigh: Bool {
            let z = readings.compactMap(\.z)
            return z.count >= minWindowsPerDay && median(z) >= 0.75
        }
    }

    // MARK: windows

    /// Windows in [from, to), which must lie on the grid and hold only complete data. Streams may be in any order and reach
    /// further back (steps should start `settleS` or more earlier); nothing after `to` is read.
    public static func windows(from: Int, to: Int, hr: [HRSample], rr: [RRInterval], gravity: [GravitySample],
                               steps: [StepCounterSample], offWrist: [WristWear.OffInterval]) -> [StressWindowRow] {
        guard to > from else { return [] }
        let hr = bin(HRQuality.clean(hr), from, to, \.ts), rr = bin(rr, from, to, \.ts)
        let motion = bin(WorkoutDetector.activitySeries(gravity), from, to, \.ts)
        let walk = Walk(steps.filter { $0.ts < to })
        return stride(from: from, to: to, by: windowS).enumerated().map { i, start in
            let end = start + windowS
            func gap(_ s: State) -> StressWindowRow { StressWindowRow(start: start, state: s.rawValue) }
            if offWrist.contains(where: { $0.start < end && start < $0.end + afterOffWristS }) { return gap(.offWrist) }
            let need = Double(windowS) * minCoverage
            guard Double(hr[i].count) >= need, Double(motion[i].count) >= need else { return gap(.noData) }
            let mean = motion[i].reduce(0) { $0 + $1.intensity } / Double(motion[i].count)
            if mean > maxMotion || walk.steps(start, end) > maxSteps || walk.active(start, end) { return gap(.moving) }
            if walk.steps(start - settleS, start) > maxStepsBefore { return gap(.settling) }
            let bpm = hr[i].reduce(0.0) { $0 + Double($1.bpm) } / Double(hr[i].count)
            let v = HRVAnalyzer.analyzeTimed(rr[i])
            let expected = bpm * Double(windowS) / 60, total = rr[i].reduce(0.0) { $0 + Double($1.rrMs) } / 1000
            guard let rmssd = v.rmssd, rmssd > 0, Double(rr[i].count) >= SleepVitalsCalculator.minBeatCoverage * expected,
                  v.nClean >= SleepVitalsCalculator.minCleanBeats, Double(v.nClean) >= SleepVitalsCalculator.minCleanShare * Double(v.nInput),
                  total <= maxBeatExcess * Double(windowS) else { return gap(.poorBeats) }
            return StressWindowRow(start: start, state: State.measured.rawValue, hr: bpm, lnRMSSD: log(rmssd))
        }
    }

    /// The same windows with sleep and workouts marked: during them, 30 min after sleep and 2 h after a workout.
    public static func applying(sleep: [(start: Int, end: Int)], workouts: [(start: Int, end: Int)], to rows: [StressWindowRow]) -> [StressWindowRow] {
        rows.map { r in
            func hit(_ s: (start: Int, end: Int), _ after: Int) -> Bool { s.start < r.start + windowS && r.start < s.end + after }
            var r = r
            r.context = sleep.contains { hit($0, afterSleepS) } ? Context.sleep.rawValue
                : workouts.contains { hit($0, afterWorkoutS) } ? Context.workout.rawValue : nil
            return r
        }
    }

    // MARK: scores

    /// Each of `days` against the measured windows of the `baselineDays` calendar days before it. Nothing from the day
    /// itself or later is read for its baseline.
    public static func score(days: [String], rows: [StressWindowRow], dayOf: (Int) -> String) -> [Day] {
        let byDay = Dictionary(grouping: rows.sorted { $0.start < $1.start }, by: { dayOf($0.start) })
        let usable = byDay.mapValues { $0.filter(isUsable) }.filter { $0.value.count >= minWindowsPerDay }
        return days.map { day in
            let earlier = CalendarDay.index(day).map { d in
                usable.filter { k, _ in CalendarDay.index(k).map { (1...baselineDays).contains(d - $0) } ?? false }
            } ?? [:]
            let past = earlier.values.flatMap { $0 }
            let progress = Progress(days: earlier.count, windows: past.count)
            let base = progress.ready ? baseline(past) : nil
            return Day(day: day, readings: (byDay[day] ?? []).map { reading($0, day, base) }, progress: progress)
        }
    }

    static func isUsable(_ r: StressWindowRow) -> Bool {
        r.state == State.measured.rawValue && r.context == nil && r.hr != nil && r.lnRMSSD != nil
    }

    static func baseline(_ rows: [StressWindowRow]) -> Baseline? {
        let hr = rows.compactMap(\.hr), rv = rows.compactMap(\.lnRMSSD)
        guard !hr.isEmpty, !rv.isEmpty else { return nil }
        func spread(_ v: [Double], _ m: Double, _ floor: Double) -> Double { max(floor, 1.4826 * median(v.map { abs($0 - m) })) }
        let a = median(hr), b = median(rv)
        return Baseline(hr: a, hrSpread: spread(hr, a, floorHR), lnRMSSD: b, lnRMSSDSpread: spread(rv, b, floorLnRMSSD))
    }

    private static func reading(_ r: StressWindowRow, _ day: String, _ base: Baseline?) -> Reading {
        func gap(_ g: Gap) -> Reading { Reading(start: r.start, day: day, gap: g) }
        switch r.context {
        case Context.sleep.rawValue?: return gap(.asleep)
        case .some: return gap(.workout)
        case nil: break
        }
        switch State(rawValue: r.state) {
        case .measured?:
            guard let hr = r.hr, let rv = r.lnRMSSD else { return gap(.noData) }
            guard let base else { return gap(.noBaseline) }
            return Reading(start: r.start, day: day, zHR: (hr - base.hr) / base.hrSpread, zHRV: (base.lnRMSSD - rv) / base.lnRMSSDSpread)
        case .moving?, .settling?: return gap(.moving)
        case .offWrist?: return gap(.offWrist)
        case .poorBeats?: return gap(.unclear)
        case .noData?, nil: return gap(.noData)
        }
    }

    static func median(_ v: [Double]) -> Double { HRVAnalyzer.median(v) }

    /// Rows of [from, to) by window, in time order; equal seconds keep their order.
    private static func bin<T>(_ rows: [T], _ from: Int, _ to: Int, _ ts: (T) -> Int) -> [[T]] {
        var out = [[T]](repeating: [], count: (to - from + windowS - 1) / windowS)
        for r in rows where ts(r) >= from && ts(r) < to { out[(ts(r) - from) / windowS].append(r) }
        return out
    }

    /// Steps and walking or running time from the strap's change points. A strap without a step counter has none: then
    /// motion alone decides.
    private struct Walk {
        private var gains: [(ts: Int, steps: Int)] = []
        private var spans: [(start: Int, end: Int)] = []
        /// A code is not carried further than this without a new point.
        private static let holdS = 3600

        init(_ steps: [StepCounterSample]) {
            let s = steps.sorted { $0.ts < $1.ts }
            for (a, b) in zip(s, s.dropFirst()) {
                if b.counter > a.counter { gains.append((b.ts, b.counter - a.counter)) }
                if a.activity == 1 || a.activity == 2 { spans.append((a.ts, min(b.ts, a.ts + Self.holdS))) }
            }
            if let l = s.last, l.activity == 1 || l.activity == 2 { spans.append((l.ts, l.ts + Self.holdS)) }
        }
        func steps(_ a: Int, _ b: Int) -> Int { gains.reduce(0) { $1.ts >= a && $1.ts < b ? $0 + $1.steps : $0 } }
        func active(_ a: Int, _ b: Int) -> Bool { spans.contains { $0.start < b && a < $0.end } }
    }
}

// MARK: - the alert

/// Whether raised arousal deserves a notification now. Pure: the caller stores when it alerted.
public enum StressAlert {
    public static let minZ = 1.25, minZHR = 1.0, minZHRV = 0.5
    /// Sustained: of the last `span` windows at least `minHigh` are high and at most one measured one isn't.
    static let span = 4, minHigh = 3
    /// An episode stands this far above the day's earlier median, which needs this many earlier windows.
    static let minRise = 0.5, minEarlier = 6
    static let freshS = 1200, cooldownS = 7200, maxPerDay = 2
    static let beforeBedMin = 60, afterWakeMin = 30

    /// The wearer's usual times, minutes after local midnight.
    public struct Quiet: Equatable, Sendable {
        public let bedMin: Int, wakeMin: Int
        public init(bedMin: Int, wakeMin: Int) { self.bedMin = bedMin; self.wakeMin = wakeMin }
        /// From an hour before the usual bedtime until half an hour after the usual wake time.
        func contains(_ minute: Int) -> Bool {
            let from = bedMin - beforeBedMin
            return SleepSchedule.normalize(minute - from) < SleepSchedule.normalize(wakeMin + afterWakeMin - from)
        }
    }

    public enum Decision: Equatable, Sendable {
        /// Start of the newest high window.
        case alert(window: Int)
        case none(Reason)
    }
    public enum Reason: String, Equatable, Sendable {
        case off, noSchedule, quietTime, cooldown, dailyLimit, nothingRecent, notSustained, tooFewEarlier, wholeDayHigh
    }

    /// - Parameters:
    ///   - readings: today's and yesterday's, any order.
    ///   - alerted: unix seconds of earlier alerts.
    ///   - quiet: nil until the usual times are known; then nothing is sent, as night can't be told from day.
    public static func decide(readings: [StressAnalyzer.Reading], now: Int, enabled: Bool, quiet: Quiet?, alerted: [Int],
                              minuteOfDay: (Int) -> Int, dayOf: (Int) -> String) -> Decision {
        guard enabled else { return .none(.off) }
        guard let quiet else { return .none(.noSchedule) }
        if quiet.contains(minuteOfDay(now)) { return .none(.quietTime) }
        // A clock set back leaves alerts just ahead of now: they count too.
        if alerted.contains(where: { abs(now - $0) < cooldownS }) { return .none(.cooldown) }
        let today = dayOf(now)
        if alerted.filter({ dayOf($0) == today }).count >= maxPerDay { return .none(.dailyLimit) }

        let measured = readings.filter { $0.z != nil && $0.end <= now }.sorted { $0.start < $1.start }
        // The newest measured window decides: one that has already come down needs no alert.
        guard let last = measured.last, now - last.end <= freshS else { return .none(.nothingRecent) }
        let from = last.start - (span - 1) * StressAnalyzer.windowS
        let recent = measured.filter { $0.start >= from }, high = recent.filter(isHigh)
        guard isHigh(last), high.count >= minHigh, recent.count - high.count <= 1 else { return .none(.notSustained) }
        let earlier = measured.filter { $0.day == last.day && $0.start < from }.compactMap(\.z)
        // Without enough of today to compare with, an episode can't be told from a day that runs high throughout.
        guard earlier.count >= minEarlier else { return .none(.tooFewEarlier) }
        guard StressAnalyzer.median(high.compactMap(\.z)) >= StressAnalyzer.median(earlier) + minRise else { return .none(.wholeDayHigh) }
        return .alert(window: last.start)
    }

    static func isHigh(_ r: StressAnalyzer.Reading) -> Bool {
        guard let z = r.z, let a = r.zHR, let b = r.zHRV else { return false }
        return z >= minZ && a >= minZHR && b >= minZHRV
    }
}

// MARK: - reading and writing the store

/// One pass on the device that has the raw data: measures new windows, marks sleep and workouts, scores the kept days.
public enum DeviceStress {
    public struct Result: Sendable {
        /// Oldest first, ending today.
        public var days: [StressAnalyzer.Day] = []
        public var quiet: StressAlert.Quiet?
        public init(days: [StressAnalyzer.Day] = [], quiet: StressAlert.Quiet? = nil) { self.days = days; self.quiet = quiet }
    }
    static let chunkS = 6 * 3600
    /// Measured again each time: beats and motion of the newest minutes can arrive in different downloads.
    static let overlapS = 3600
    /// Days shown plus the baseline of the oldest one.
    static let keepDays = PhoneRetention.days + StressAnalyzer.baselineDays + 1

    public static func run(store: WhoopStore, rawId: String, now: Int) async throws -> Result {
        let w = StressAnalyzer.windowS, zones = ZoneTimeline.shared
        var measuredFrom = now
        let cursor = "stress.\(StressAnalyzer.storageVersion).through.\(rawId)"
        if let span = try await store.stressInputSpan(deviceId: rawId, now: now) {
            let through = try await store.cursor(cursor)
            let to = (span.last + 1) / w * w   // the last second closes a window
            // Data can end before the cursor (another strap clock, restored data): start from where it ends now.
            var at = through.map { (min($0, to) - overlapS) / w * w } ?? (span.first + w - 1) / w * w
            at = max(at, (span.first + w - 1) / w * w)
            measuredFrom = at
            while at < to {
                try Task.checkCancellation()
                let end = min(at + chunkS, to)
                let rows = try await measure(store, rawId, at, end)
                try await store.replaceStressWindows(rows, deviceId: rawId, from: at, to: end, keepFrom: now - (keepDays + 1) * 86_400,
                                                     cursor: (cursor, end))
                at = end
            }
        }

        var days: [String] = [], t = now
        for _ in 0..<PhoneRetention.days {
            let d = zones.dayString(t)
            guard let r = zones.dayRange(d) else { break }
            days.insert(d, at: 0); t = r.from - 1
        }
        guard let first = days.first.flatMap({ zones.dayRange($0)?.from }) else { return Result() }
        // Sleep and workouts of older days shrink or go: their windows keep the marks they got when they were measured.
        let markFrom = min(first, measuredFrom)
        var rows = try await store.stressWindows(deviceId: rawId, from: now - (keepDays + 1) * 86_400, to: now + 1)
        let sleep = try await store.sleepSessions(deviceId: rawId + "-noop", from: now - 40 * 86_400, to: now + 86_400, limit: 4000)
        var workouts: [WorkoutRow] = []
        for id in [rawId, rawId + "-noop"] {
            workouts += try await store.workouts(deviceId: id, from: markFrom - 2 * 86_400, to: now + 1, limit: 5000)
        }
        let split = rows.firstIndex { $0.start >= markFrom } ?? rows.count
        let marked = StressAnalyzer.applying(sleep: sleep.map { ($0.startTs, $0.endTs) }, workouts: workouts.map { ($0.startTs, $0.endTs) },
                                             to: Array(rows[split...]))
        try await store.updateStressWindows(zip(rows[split...], marked).filter { $0 != $1 }.map(\.1), deviceId: rawId)
        rows.replaceSubrange(split..., with: marked)
        return Result(days: StressAnalyzer.score(days: days, rows: rows, dayOf: zones.dayString), quiet: quiet(sleep, now: now))
    }

    private static func measure(_ store: WhoopStore, _ id: String, _ from: Int, _ to: Int) async throws -> [StressWindowRow] {
        let lead = 5, limit = 200_000
        let hr = try await store.hrSamples(deviceId: id, from: from, to: to, limit: limit)
        let rr = try await store.rrIntervals(deviceId: id, from: from, to: to, limit: limit)
        let gravity = try await store.gravitySamples(deviceId: id, from: from - lead, to: to, limit: limit)
        let steps = try await store.stepCounterSamples(deviceId: id, from: from - 3600, to: to)
        let events = try await store.events(deviceId: id, from: from - 2 * 86_400, to: to, limit: limit)
        return StressAnalyzer.windows(from: from, to: to, hr: hr, rr: rr, gravity: gravity, steps: steps,
                                      offWrist: WristWear.offIntervals(events, until: to))
    }

    /// The usual bed and wake times of the last 14 days' main sleeps; nil with fewer than five.
    static func quiet(_ sleep: [CachedSleepSession], now: Int) -> StressAlert.Quiet? {
        let zones = ZoneTimeline.shared
        let mains = Dictionary(grouping: sleep.filter(\.isMainSleep), by: { $0.sessionId ?? "\($0.startTs)" }).values
            .compactMap { s -> (start: Int, end: Int)? in
                guard let a = s.map(\.startTs).min(), let b = s.map(\.endTs).max(), b <= now else { return nil }
                return (a, b)
            }
            .filter { now - $0.end <= SleepSchedule.windowNights * 86_400 }.sorted { $0.end < $1.end }
        let nights = mains.map { s -> SleepSchedule.Night in
            let zone = zones.displayZone(forSpan: s.start, s.end)
            let b = zones.hourMinute(s.start, in: zone), w = zones.hourMinute(s.end, in: zone)
            return .init(bedMin: b.hour * 60 + b.minute, wakeMin: w.hour * 60 + w.minute)
        }
        // Only the usual times are used, so the target doesn't matter.
        guard let r = SleepSchedule.recommend(nights: nights, targetMin: 480), let bed = r.usualBedMin, let wake = r.usualWakeMin else { return nil }
        return .init(bedMin: bed, wakeMin: wake)
    }
}
