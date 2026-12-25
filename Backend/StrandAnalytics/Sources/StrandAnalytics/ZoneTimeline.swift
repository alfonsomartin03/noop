import Foundation

// ZoneTimeline.swift — which time zone the wearer was in at any instant.
//
// Strap data is stored as UTC unix seconds. "When did I fall asleep", "which day does this night belong to" and
// bedtime consistency are all questions about the WEARER'S wall clock, which depends on where they were. The Mac's
// time zone follows its location when "Set time zone automatically" is on, so we log every change of the system
// zone with a timestamp and resolve each past night in the zone that was in force when it happened. Formatters
// built once at launch (or `TimeZone.current`, which is cached until the process restarts) would show every night
// in whatever zone the app launched in.
//
// Days (docs/sprints/TIME_ZONE_CHANGES.md): a day starts the first time the wearer's clock reaches its date and lasts
// until the next one starts. Days are therefore back to back across any zone change, so no second is counted twice or
// lost: flying east shortens the travel day, flying west lengthens it, and a date skipped at the date line has no range.

public struct ZoneEntry: Codable, Equatable, Sendable {
    /// First unix second at which `id` applies.
    public let since: Int
    /// IANA identifier, e.g. "America/New_York".
    public let id: String
    /// Which other device saw the change (a paired iPhone); nil = this one.
    public let origin: String?
    public init(since: Int, id: String, origin: String? = nil) { self.since = since; self.id = id; self.origin = origin }
}

public final class ZoneTimeline: @unchecked Sendable {

    /// App-wide timeline, persisted in UserDefaults.
    public static let shared = ZoneTimeline(defaultsKey: "noop.zoneTimeline")

    /// The iPhone's own log, sent to the Mac. It scores nothing, so it states only what it saw: its first entry is
    /// dated when the zone was first seen, not stretched over earlier history the Mac knows better.
    public static let companion = ZoneTimeline(defaultsKey: "noop.phoneZoneTimeline", coversEarlierHistory: false)

    /// Posted (on any thread) after a change that can move a day or a clock time.
    public static let didChange = Notification.Name("noop.zoneTimelineDidChange")

    /// A zone left for the previous one again within this time was a wrong guess or a quick look, not a trip.
    static let briefStayS = 3600

    private let lock = NSLock()
    /// Every device's changes, by time.
    private var entries: [ZoneEntry]
    /// Zones in force, one after the other: `entries` without repeats. The first covers all earlier time.
    private var stretches: [ZoneEntry] = []
    private let defaultsKey: String?
    private let coversEarlierHistory: Bool
    private var zoneCache: [String: TimeZone] = [:]
    private var observer: NSObjectProtocol?

    /// - Parameter defaultsKey: UserDefaults key to persist under; nil keeps the timeline in memory (tests).
    /// - Parameter coversEarlierHistory: the first zone recorded stands in for all time before it.
    public init(entries: [ZoneEntry] = [], defaultsKey: String? = nil, coversEarlierHistory: Bool = true) {
        self.defaultsKey = defaultsKey
        self.coversEarlierHistory = coversEarlierHistory
        if entries.isEmpty, let key = defaultsKey,
           let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([ZoneEntry].self, from: data) {
            self.entries = saved.sorted { $0.since < $1.since }
        } else {
            self.entries = entries.sorted { $0.since < $1.since }
        }
        stretches = Self.stretches(self.entries)
    }

    private static func stretches(_ entries: [ZoneEntry]) -> [ZoneEntry] {
        var out: [ZoneEntry] = []
        for e in entries {
            if out.last?.since == e.since { out.removeLast() }   // in force for no time at all
            if out.last?.id != e.id { out.append(e) }
        }
        return out
    }

    // MARK: - Recording

    /// Log `zone` as in force on this device from `ts` on. No-op when it is the zone this device last saw, so a Mac left
    /// at home never overrides changes its iPhone reported.
    public func record(_ zone: TimeZone, at ts: Int = Int(Date().timeIntervalSince1970)) {
        update { entries in
            let own = entries.filter { $0.origin == nil }
            guard let last = own.last else {
                // The first sighting stands in for all earlier history (we cannot know better).
                entries.append(ZoneEntry(since: coversEarlierHistory ? 0 : ts, id: zone.identifier))
                return
            }
            if last.id == zone.identifier { return }
            if own.count > 1, own[own.count - 2].id == zone.identifier, ts - last.since < Self.briefStayS {
                entries.removeAll { $0 == last }
                return
            }
            // Never rewrite the past: a change is only ever appended at or after this device's newest entry.
            entries.append(ZoneEntry(since: max(ts, last.since), id: zone.identifier))
        }
    }

    /// Take over the zone log of the iPhone `origin`. It replaces what that phone reported for the same period; earlier
    /// reports stay (a reinstalled phone starts a new log). Unknown zones and times in the future are ignored.
    public func merge(_ reported: [(since: Int, id: String)], origin: String, now: Int = Int(Date().timeIntervalSince1970)) {
        let valid = reported.filter { $0.since > 0 && $0.since <= now + 600 && TimeZone(identifier: $0.id) != nil }
            .sorted { $0.since < $1.since }
        guard let first = valid.first else { return }
        update { entries in
            entries.removeAll { $0.origin == origin && $0.since >= first.since }
            entries += valid.map { ZoneEntry(since: $0.since, id: $0.id, origin: origin) }
        }
    }

    /// The iPhone `origin` stops reporting: keep its past, and follow this device's own zone from now on.
    public func stopFollowing(origin: String, now: Int = Int(Date().timeIntervalSince1970)) {
        update { entries in
            guard entries.last?.origin == origin, let own = entries.last(where: { $0.origin == nil }) else { return }
            entries.append(ZoneEntry(since: max(now, entries.last!.since), id: own.id))
        }
    }

    /// Edit the log, save it, and announce it if any resolved zone changed.
    private func update(_ edit: (inout [ZoneEntry]) -> Void) {
        lock.lock()
        var next = entries
        edit(&next)
        guard next != entries else { lock.unlock(); return }
        // Stable: entries of the same second keep the order they were added in.
        entries = next.enumerated().sorted { ($0.element.since, $0.offset) < ($1.element.since, $1.offset) }.map(\.element)
        let before = stretches
        stretches = Self.stretches(entries)
        let moved = !before.isEmpty && stretches != before
        persistLocked()
        lock.unlock()
        if moved { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }

    /// Re-read the system zone (it is cached per process) and log it if it changed.
    public func refreshFromSystem() {
        NSTimeZone.resetSystemTimeZone()
        record(TimeZone.current)
    }

    /// Log the system zone now and keep logging whenever macOS changes it (travel, DST rule updates, manual change).
    public func startTracking() {
        refreshFromSystem()
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange, object: nil, queue: nil
        ) { [weak self] _ in self?.refreshFromSystem() }
    }

    private func persistLocked() {
        guard let key = defaultsKey, let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    /// Tests: swap the log in memory only, nothing saved or announced. Returns the previous log.
    @discardableResult
    func replaceForTesting(_ log: [ZoneEntry]) -> [ZoneEntry] {
        lock.lock(); defer { lock.unlock() }
        let old = entries
        entries = log
        stretches = Self.stretches(log)
        return old
    }

    public var snapshot: [ZoneEntry] { lock.lock(); defer { lock.unlock() }; return entries }

    // MARK: - Resolving

    private func timeZoneLocked(_ id: String) -> TimeZone {
        if let z = zoneCache[id] { return z }
        let z = TimeZone(identifier: id) ?? .autoupdatingCurrent
        zoneCache[id] = z
        return z
    }

    /// The zone the wearer was in at `ts`. Before any history exists this is the live system zone.
    public func zone(at ts: Int) -> TimeZone {
        lock.lock(); defer { lock.unlock() }
        return stretchesLocked().last { $0.from <= ts }!.zone
    }

    /// Zones in force, one after the other, the first from the beginning of time. Never empty.
    private func stretchesLocked() -> [(from: Int, zone: TimeZone)] {
        guard !stretches.isEmpty else { return [(Int.min, .autoupdatingCurrent)] }
        return stretches.enumerated().map { ($0.offset == 0 ? Int.min : $0.element.since, timeZoneLocked($0.element.id)) }
    }

    /// The zone for a whole span (a night): the one in force at its midpoint, so a bedtime and a wake time
    /// of the same night are always shown on one consistent clock.
    public func zone(forSpan start: Int, _ end: Int) -> TimeZone { zone(at: start + (end - start) / 2) }

    /// The one clock everything on the wearer's day containing `ts` is SHOWN on: the last one they were on that day. After a
    /// move the whole current day, the sleep and workouts before it included, reads in the new local time, while earlier
    /// days keep theirs. Display only: habits and labels are judged with `zone(at:)`, on the clock that was in force.
    public func displayZone(at ts: Int) -> TimeZone { zone(at: (dayRange(dayString(ts))?.to ?? ts + 1) - 1) }

    /// The display clock for a night or any other span: that of the day it ends on, so both ends read on one clock.
    public func displayZone(forSpan start: Int, _ end: Int) -> TimeZone { displayZone(at: max(start, end)) }

    private func calendar(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }

    // MARK: - Days

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c
    }()
    /// Furthest two wall clocks on Earth can be apart (UTC−12 … UTC+14).
    private static let widestZoneGapS = 26 * 3600

    /// Days since 1970-01-01 of the date a clock in `zone` shows at `ts`.
    private static func date(_ ts: Int, _ zone: TimeZone) -> Int {
        let local = ts + zone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(ts)))
        return local >= 0 ? local / 86_400 : (local - 86_399) / 86_400
    }

    /// First second of day `n` (days since 1970) on a clock in `zone`.
    private func midnight(_ n: Int, _ zone: TimeZone) -> Int {
        var c = Self.utc.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(n * 86_400)))
        c.hour = 12
        let cal = calendar(zone)
        guard let noon = cal.date(from: c) else { return n * 86_400 }
        return Int(cal.startOfDay(for: noon).timeIntervalSince1970)
    }

    /// When the wearer's clock first reached day `n`.
    private func dayStart(_ n: Int, _ s: [(from: Int, zone: TimeZone)]) -> Int {
        for i in s.indices {
            let end = i + 1 < s.count ? s[i + 1].from : Int.max
            if end <= n * 86_400 - Self.widestZoneGapS { continue }   // left long before the date began anywhere
            let m = midnight(n, s[i].zone)
            if m < end { return max(m, s[i].from) }
        }
        return n * 86_400   // unreachable: the last stretch has no end
    }

    /// The wearer's day (yyyy-MM-dd) at `ts`: the latest date their clock has reached. Flying west can turn the clock back
    /// past midnight; the day that already started then simply continues.
    public func dayString(_ ts: Int) -> String {
        lock.lock()
        let s = stretchesLocked()
        lock.unlock()
        var i = s.lastIndex { $0.from <= ts }!
        var day = Self.date(ts, s[i].zone)
        while i > 0, ts - s[i].from < Self.widestZoneGapS {
            day = max(day, Self.date(s[i].from - 1, s[i - 1].zone))
            i -= 1
        }
        let c = Self.utc.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(day * 86_400)))
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// The wearer's zone changes strictly inside [from, to).
    public func changes(from: Int, to: Int) -> [Int] {
        lock.lock(); defer { lock.unlock() }
        return stretches.dropFirst().map(\.since).filter { $0 > from && $0 < to }
    }

    /// Hour (0–23) and minute of `ts` on the wearer's wall clock, in `zone` (default: the zone in force at `ts`).
    public func hourMinute(_ ts: Int, in zone: TimeZone? = nil) -> (hour: Int, minute: Int) {
        let z = zone ?? self.zone(at: ts)
        let c = calendar(z).dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(ts)))
        return (c.hour ?? 0, c.minute ?? 0)
    }

    /// "7:42 AM" style clock text in `zone` (default: the day's display zone), honouring the user's 12/24 h locale.
    public func clock(_ ts: Int, in zone: TimeZone? = nil) -> String {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.timeZone = zone ?? displayZone(at: ts)
        f.dateStyle = .none; f.timeStyle = .short
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    /// Minute (0..<1440) of `ts` on the wearer's wall clock then.
    public func minuteOfDay(_ ts: Int) -> Int { let c = hourMinute(ts); return c.hour * 60 + c.minute }

    /// Unix-second span [start, next day's start) of a yyyy-MM-dd day: exactly the seconds `dayString` gives that day.
    /// 23/25 h on DST days, shorter or longer on travel days, nil for a date skipped by crossing the date line.
    public func dayRange(_ day: String) -> (from: Int, to: Int)? {
        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, let d = Self.utc.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) else { return nil }
        let n = Int(d.timeIntervalSince1970) / 86_400
        lock.lock()
        let s = stretchesLocked()
        lock.unlock()
        let from = dayStart(n, s), to = dayStart(n + 1, s)
        return from < to ? (from, to) : nil
    }
}
