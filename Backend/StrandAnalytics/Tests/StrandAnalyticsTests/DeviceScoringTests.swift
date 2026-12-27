import XCTest
import WhoopProtocol
import WhoopStore
@testable import StrandAnalytics

/// The iPhone scoring by itself: the same numbers as the Mac from 10 days of raw data, and nothing it can no longer
/// compute is ever changed. Days are synthetic (night, quiet day, evening workout), so this checks agreement, not physiology.
final class DeviceScoringTests: XCTestCase {
    private let raw = "strap"
    private var computed: String { raw + "-noop" }
    private let archive = SyncArchiveRef(archiveId: "mac", generation: 1)
    private let profile = ScoringProfile(age: 30, sex: "male", weightKg: 70, heightCm: 175, hrMaxOverride: 190, ageEntered: true)

    private func calendar(_ count: Int) -> (days: [String], now: Int) {
        var c = Calendar.current; c.timeZone = ZoneTimeline.shared.zone(at: 1_774_008_000)
        let now = Int(c.date(from: DateComponents(year: 2026, month: 3, day: 20, hour: 12))!.timeIntervalSince1970)
        var days: [String] = [], cursor = now
        for _ in 0..<count {
            let d = AnalyticsEngine.dayString(cursor)
            days.insert(d, at: 0)
            cursor = ZoneTimeline.shared.dayRange(d)!.from - 1
        }
        return (days, now)
    }

    /// One reading a second asleep (vitals need that much), one per `step` seconds awake. Nights differ a little from day to day so that baselines and scores do too.
    private func streams(_ day: String, until: Int = .max, from: Int = 0, step: Int = 5) -> Streams {
        let r = ZoneTimeline.shared.dayRange(day)!, k = CalendarDay.index(day)! % 5
        var s = Streams()
        for t in max(r.from, from)..<max(r.from, from, min(r.to, until)) {
            let h = Double(t - r.from) / 3600, asleep = h < 7, hard = h >= 18 && h < 19
            guard asleep || t % step == 0 else { continue }
            s.hr.append(HRSample(ts: t, bpm: asleep ? 50 + k : hard ? 150 + k : 72))
            s.gravity.append(GravitySample(ts: t, x: asleep ? 0 : Double((t / step) % 2) * 0.4, y: 0, z: 1))
            s.resp.append(RespSample(ts: t, raw: 1000 + t % 4))
            if asleep {
                s.rr.append(RRInterval(ts: t, rrMs: 1000 + (t % 2) * (40 + 4 * k)))
                s.skinTemp.append(SkinTempSample(ts: t, raw: 3400 + 5 * k, unit: "centi_celsius"))
            }
            if (t - r.from) % 600 == 0 { s.steps.append(StepCounterSample(ts: t, counter: (t - r.from) / 60, activity: 0)) }
        }
        return s
    }

    private func seconds(_ c: (days: [String], now: Int), _ n: Int) -> Int {
        ZoneTimeline.shared.dayRange(c.days[c.days.count - n])!.from - IncrementalScorer.contextBeforeS
    }

    /// One Mac serves every test that only reads it: scoring 20 days takes most of this suite's time.
    private static var shared: Task<WhoopStore, Error>?
    private func mac(_ c: (days: [String], now: Int)) async throws -> WhoopStore {
        XCTAssertEqual(c.days.count, 20)
        let task = Self.shared ?? Task { try await self.scoredMac(c) }
        Self.shared = task
        return try await task.value
    }
    /// The Mac: every day's raw data, scored and detailed.
    private func scoredMac(_ c: (days: [String], now: Int)) async throws -> WhoopStore {
        let store = try await WhoopStore.inMemory()
        for d in c.days { _ = try await store.insert(streams(d, until: c.now), deviceId: raw) }
        try await scoreMac(store, c)
        return store
    }
    private func scoreMac(_ store: WhoopStore, _ c: (days: [String], now: Int), profile p: ScoringProfile? = nil) async throws {
        let p = p ?? profile
        // In batches, so that the kept days are scored with a sleep habit learned from the nights before them.
        while try await IncrementalScorer.run(store: store, request: ScoringRequest(
            rawId: raw, profile: p.body, maxHROverride: p.declaredMaxHR, scoringVersion: DeviceScoring.version, now: c.now,
            maxDays: c.days.count, maxRecomputedDays: 5)).remaining > 0 {}
        try await DeviceScoring.buildDetails(store: store, rawId: raw, days: c.days, profile: p, now: c.now)
    }

    /// A phone holding raw data from the window of its oldest kept day, and the Mac's baseline nights.
    private func phone(_ c: (days: [String], now: Int), from mac: WhoopStore, batches: Bool = false) async throws -> WhoopStore {
        let store = try await WhoopStore.inMemory(), from = seconds(c, 10)
        for d in c.days {
            _ = try await store.insert(streams(d, until: c.now, from: from), deviceId: raw)
            if batches, try await store.cutOutboxBatch(deviceId: raw, maxRowsPerTable: 1_000_000) == nil { continue }
        }
        let nights = try await mac.baselineArchives(deviceId: computed, before: c.days[c.days.count - 10], limit: PhoneRetention.baselineNights)
        try await store.installDayArchives(nights, deviceId: computed, openDays: [])
        return store
    }

    private func full(_ store: WhoopStore, _ days: [String]) async throws -> [DayArchive] {
        try await store.dayArchives(deviceId: computed, fromDay: days.first!, toDay: days.last!)
    }
    private func run(_ store: WhoopStore, _ now: Int, _ p: ScoringProfile? = nil) async throws -> DeviceScoringOutcome {
        try await DeviceScoring.runOnPhone(store: store, rawId: raw, profile: p ?? profile, now: now)
    }

    private func assertSame(_ a: [DayArchive], _ b: [DayArchive], _ note: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.map(\.day), b.map(\.day), note, file: file, line: line)
        for (x, y) in zip(a, b) {
            XCTAssertEqual(x.daily, y.daily, "\(note) daily \(x.day)", file: file, line: line)
            XCTAssertEqual(x.detail, y.detail, "\(note) detail \(x.day)", file: file, line: line)
            XCTAssertEqual(x.sleep, y.sleep, "\(note) sleep \(x.day)", file: file, line: line)
            XCTAssertEqual(x.workouts, y.workouts, "\(note) workouts \(x.day)", file: file, line: line)
            XCTAssertEqual(x.minutes, y.minutes, "\(note) minutes \(x.day)", file: file, line: line)
            XCTAssertEqual(x.loads, y.loads, "\(note) loads \(x.day)", file: file, line: line)
        }
    }

    func testPhoneReproducesTheMacFromTenDaysOfRawDataAndBaselineNights() async throws {
        let c = calendar(20), mac = try await mac(c), phone = try await phone(c, from: mac)
        let out = try await run(phone, c.now), kept = Array(c.days.suffix(10))
        XCTAssertEqual(out.openDays, Set(kept))
        XCTAssertEqual(out.recomputed, kept)
        XCTAssertEqual(out.keepFrom, seconds(c, 10))
        let a = try await full(phone, kept), b = try await full(mac, kept)
        assertSame(a, b)
        // The comparison is worth something: the values that need earlier nights are there.
        XCTAssertNotNil(a[0].daily?.recovery)
        XCTAssertNotNil(a[0].daily?.skinTempDevC)
        let keys = Set(a[0].detail!.values.keys)
        for k in ["sleepDebtMin", "maxHrv", "steps", "kcal", "zone5Min", "awakeZone1Min", "sleepNeedMin"] { XCTAssertTrue(keys.contains(k), k) }
        XCTAssertGreaterThan(a[0].detail!.values["sleepExertionMin"] ?? 0, 0)
        XCTAssertEqual(a[0].minutes?.bpm.count, (a[0].rangeEnd! - a[0].rangeStart!) / 60)
        XCTAssertTrue(keys.isSubset(of: DailySummary.units.keys))

        let again = try await run(phone, c.now)
        XCTAssertEqual(again.recomputed, [], "nothing changed")
    }

    func testAChangedOrDyingRunIsPickedUp() async throws {
        let c = calendar(20), mac = try await mac(c), phone = try await phone(c, from: mac)
        _ = try await run(phone, c.now)
        let kept = Array(c.days.suffix(10)), before = try await full(phone, kept)
        // Stopped between scores and details.
        try await phone.setCursor("score.detailsPending." + computed, 1)
        try await phone.setSummaryDetail(deviceId: computed, day: kept[2], detail: SummaryDetail(values: ["kcal": 1], workouts: []))
        try await phone.setDayMinutes(deviceId: computed, day: kept[3], nil)
        let out = try await run(phone, c.now)
        XCTAssertEqual(out.recomputed, [])
        assertSame(try await full(phone, kept), before)
        // A label changes no score but does change the list.
        let w = before[1].workouts[0]
        try await phone.setWorkoutLabel(WorkoutLabelRow(workoutStartTs: w.startTs, workoutEndTs: w.endTs, activity: "cycling",
                                                        provenance: LabelProvenance.userSelected.rawValue, updatedAt: 1))
        let labelled = try await run(phone, c.now)
        XCTAssertEqual(labelled.recomputed, [])
        let sport = try await full(phone, kept)[1].detail?.workouts.first?.sport
        XCTAssertEqual(sport, "Cycling")

        // Read for the screens, a day shows the label stored now, with no run in between: all a settled day ever gets.
        func shown() async throws -> String? {
            let days = try await phone.phoneDays(deviceId: computed, fromDay: kept[1], openDays: [])
            return try await DeviceScoring.labelled(days, store: phone, rawId: raw).first?.summary.workouts?.first?.sport
        }
        for (pick, name) in [(ActivityType?.some(.rowing), "Rowing"), (.some(.unknown), "Unknown"), (nil, "Unknown")] {
            try await phone.editWorkoutLabel { WorkoutLabels.edit(pick, from: w.startTs, to: w.endTs, in: $0) }
            let now = try await shown()
            XCTAssertEqual(now, name)
        }
        let saved = try await full(phone, kept)[1].detail?.workouts.first?.sport
        XCTAssertEqual(saved, "Cycling")
    }

    /// Everything but the oldest batches confirmed by the Mac and released; then every reason to rescore at once.
    func testSettledDaysSurviveLateDataNewRulesAndProfileChanges() async throws {
        let c = calendar(20), mac = try await mac(c), phone = try await phone(c, from: mac, batches: true)
        _ = try await run(phone, c.now)
        let kept = Array(c.days.suffix(10)), before = try await full(phone, kept)
        for b in try await phone.pendingOutboxBatches() {
            try await phone.recordOutboxReceipt(sequence: b.sequence, receiptJSON: "{}", archive: archive)
        }
        // Three days pass without new data; the raw data of the first days goes.
        let later = c.now + 3 * 86_400
        let outcome = try await run(phone, later)
        let freed = try await phone.releaseConfirmedRaw(keepFrom: outcome.keepFrom)
        XCTAssertGreaterThan(freed, 0)
        let floor = try await phone.rawFloor()!
        XCTAssertLessThanOrEqual(floor, outcome.keepFrom)
        // Same clock as before: the first days are now settled.
        let settled = kept.filter { ZoneTimeline.shared.dayRange($0)!.from - IncrementalScorer.contextBeforeS < floor }
        XCTAssertGreaterThanOrEqual(settled.count, 2)

        var late = Streams()
        let r = ZoneTimeline.shared.dayRange(settled[0])!
        late.hr = (0..<3000).map { HRSample(ts: r.from + 9 * 3600 + 1 + $0 * 5, bpm: 170) }
        _ = try await phone.insert(late, deviceId: raw)
        try await IncrementalScorer.requestFullRescore(store: phone, computedId: computed)
        var other = profile
        other.hrMaxOverride = 175; other.weightKg = 90; other.zoneCutoffs = [90, 110, 130, 150, 170]
        let out = try await run(phone, c.now, other)
        XCTAssertTrue(out.openDays.isDisjoint(with: settled))
        XCTAssertTrue(Set(out.recomputed).isDisjoint(with: settled))
        XCTAssertEqual(Set(out.recomputed), out.openDays, "new rules reach every open day")
        let after = try await full(phone, kept)
        assertSame(Array(after.prefix(settled.count)), Array(before.prefix(settled.count)), "settled")
        XCTAssertNotEqual(after.last?.detail, before.last?.detail)
        try await DeviceScoring.buildDetails(store: phone, rawId: raw, days: settled, profile: other, now: c.now)
        assertSame(Array(try await full(phone, settled)), Array(before.prefix(settled.count)), "details of settled days")
        // The marks passed the late rows.
        let again = try await run(phone, c.now, other)
        XCTAssertEqual(again.recomputed, [])
    }

    func testReleasingRawDataNeverChangesAKeptDay() async throws {
        let c = calendar(20), mac = try await mac(c), phone = try await phone(c, from: mac, batches: true)
        // An earlier start than needed, so there is something to release: two more days of raw data and an off-wrist event.
        let extra = try await WhoopStore.inMemory()
        let from = seconds(c, 10) - 4 * 86_400
        for d in c.days {
            var s = streams(d, until: c.now, from: from)
            if d == c.days[c.days.count - 11] {
                // Taken off early in the evening before the oldest kept day's window, back on inside it.
                s.events = [WhoopEvent(ts: seconds(c, 10) - 3600, kind: "WRIST_OFF", payload: ["event": .int(10)]),
                            WhoopEvent(ts: seconds(c, 10) + 3600, kind: "WRIST_ON", payload: ["event": .int(9)])]
            }
            _ = try await extra.insert(s, deviceId: raw)
            _ = try await extra.cutOutboxBatch(deviceId: raw, maxRowsPerTable: 1_000_000)
        }
        let nights = try await phone.baselineArchives(deviceId: computed, before: c.days[c.days.count - 10], limit: 120)
        try await extra.installDayArchives(nights, deviceId: computed, openDays: [])
        for b in try await extra.pendingOutboxBatches() {
            try await extra.recordOutboxReceipt(sequence: b.sequence, receiptJSON: "{}", archive: archive)
        }
        let out = try await run(extra, c.now), kept = Array(c.days.suffix(10)), before = try await full(extra, kept)
        let freed = try await extra.releaseConfirmedRaw(keepFrom: out.keepFrom)
        XCTAssertGreaterThan(freed, 0)
        try await extra.pruneDerived(deviceId: computed, keepDay: kept[0])
        try await IncrementalScorer.requestFullRescore(store: extra, computedId: computed)
        let again = try await run(extra, c.now)
        XCTAssertEqual(again.recomputed, kept)
        assertSame(try await full(extra, kept), before)
    }

    func testPruningOldNightsKeepsLaterScoresIdentical() async throws {
        // Everything the Mac has, older raw data included.
        let c = calendar(20), mac = try await mac(c), store = try await WhoopStore.inMemory()
        for d in c.days { _ = try await store.insert(streams(d, until: c.now, from: seconds(c, 14)), deviceId: raw) }
        try await store.installDayArchives(try await full(mac, c.days), deviceId: computed, openDays: [])
        let kept = Array(c.days.suffix(10)), before = try await full(store, kept)
        try await store.pruneDerived(deviceId: computed, keepDay: kept[0])
        let status = try await store.phoneRawStatus(deviceId: computed)
        XCTAssertEqual(status.derivedDays, 10)
        XCTAssertEqual(status.baselineNights, 10)
        try await IncrementalScorer.requestFullRescore(store: store, computedId: computed)
        let out = try await run(store, c.now)
        XCTAssertEqual(out.recomputed, kept, "only the kept days, though older raw data is here")
        assertSame(try await full(store, kept), before)
        // Reduced nights stay as inputs, not as days.
        let old = try await full(store, [c.days[0]])[0]
        XCTAssertNotNil(old.daily?.avgHrv)
        XCTAssertNil(old.daily?.strain)
        XCTAssertNil(old.detail)
        XCTAssertEqual(old.sleep.first?.stagesJSON, nil)
        XCTAssertEqual(old.sleep.count, 1)
    }

    func testDroppingTheOldestNightDoesNotRescoreOpenDays() {
        let long = (0..<120).map { 60 + Double($0 % 7) }
        func key(_ v: [Double]) -> String {
            IncrementalScorer.coarseBaselineKey(.init(hrv: Baselines.foldHistory(v, cfg: Baselines.hrvCfg)))
        }
        XCTAssertEqual(key(long), key(Array(long.dropFirst())))
        XCTAssertNotEqual(key(long), key(long + [80]))
    }

    func testAStrapMovedFromTheMacMidDayKeepsTheMacsFullerDay() async throws {
        let c = calendar(20), mac = try await mac(c), today = c.days.last!
        let phone = try await WhoopStore.inMemory()
        let r = ZoneTimeline.shared.dayRange(today)!
        let all = try await full(mac, Array(c.days.suffix(10)))
        try await phone.installDayArchives(all, deviceId: computed, openDays: [])
        _ = try await phone.insert(streams(today, until: c.now, from: r.from + 9 * 3600), deviceId: raw)
        let out = try await run(phone, c.now)
        XCTAssertEqual(out.openDays, [], "the phone has only part of today")
        XCTAssertEqual(out.recomputed, [])
        assertSame(try await full(phone, Array(c.days.suffix(10))), all)
        // Once it has everything the Mac had, it scores the day itself.
        _ = try await phone.insert(streams(c.days[c.days.count - 2]), deviceId: raw)
        _ = try await phone.insert(streams(today, until: r.from + 9 * 3600), deviceId: raw)
        let taken = try await run(phone, c.now)
        XCTAssertTrue(taken.openDays.contains(today))
        XCTAssertTrue(taken.recomputed.contains(today))
        let shown = try await phone.phoneDays(deviceId: computed, fromDay: today, openDays: taken.openDays)
        XCTAssertEqual(shown.map(\.origin), [.phone])
    }

    func testAPhoneAloneScoresWhatItHas() async throws {
        let c = calendar(1), store = try await WhoopStore.inMemory()
        _ = try await store.insert(streams(c.days[0], until: c.now, from: c.now - 3 * 3600), deviceId: raw)
        let out = try await run(store, c.now)
        XCTAssertTrue(out.recomputed.contains(c.days[0]))
        let day = try await store.phoneDays(deviceId: computed, fromDay: c.days[0], openDays: out.openDays)
        XCTAssertEqual(day.count, 1, "days without data are not shown")
        XCTAssertEqual(day.first?.origin, .phone)
        XCTAssertNil(day.first?.summary.values["recovery"], "unknown stays unknown")
        XCTAssertNotNil(day.first?.summary.values["avgHr"])
    }

    /// 40 h at 1 Hz, today rescored after each arrival. Prints the time; the limit only catches a runaway.
    func testTodayRescoresQuickly() async throws {
        let c = calendar(2)
        let path = NSTemporaryDirectory() + UUID().uuidString + ".sqlite"
        defer { for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + s) } }
        let store = try await WhoopStore(path: path)
        let start = c.now - 40 * 3600
        for d in c.days { _ = try await store.insert(streams(d, until: c.now, from: start, step: 1), deviceId: raw) }
        _ = try await run(store, c.now)
        var times: [Double] = []
        for i in 1...5 {
            let now = c.now + i * 60
            _ = try await store.insert(streams(c.days[1], until: now, from: now - 60, step: 1), deviceId: raw)
            let out = try await run(store, now)
            XCTAssertEqual(out.recomputed, [c.days[1]])
            times.append(out.seconds * 1000)
        }
        let idle = try await run(store, c.now + 300).seconds * 1000
        print("[perf] rescore today: \(times.map { Int($0) }) ms, nothing new: \(Int(idle)) ms")
        XCTAssertLessThan(times.min()!, 20_000)
    }
}
