import XCTest
import GRDB
import WhoopProtocol
@testable import WhoopStore

/// What the iPhone keeps once it scores by itself: release of confirmed raw data, the floor, the inventory check,
/// installed days and baseline nights, and what is shown.
final class PhoneDayStoreTests: XCTestCase {
    private let raw = "my-whoop", id = "my-whoop-noop"
    private let mac = SyncArchiveRef(archiveId: "mac", generation: 5)
    private let day = 86_400
    private let t0 = 1_700_006_400   // 2023-11-15 00:00 UTC

    private func batch(_ store: WhoopStore, _ s: Streams, now: Int, confirm: Bool = true) async throws -> Int64 {
        _ = try await store.insert(s, deviceId: raw)
        let seq = try await store.cutOutboxBatch(deviceId: raw, now: Date(timeIntervalSince1970: TimeInterval(now)))!.sequence
        try await store.setOutboxDigest(sequence: seq, digest: "d\(seq)")
        if confirm { try await store.recordOutboxReceipt(sequence: seq, receiptJSON: "{}", archive: mac) }
        return seq
    }
    private func hr(_ r: Range<Int>) -> [HRSample] { r.map { HRSample(ts: $0, bpm: 60) } }

    // MARK: release

    func testReleaseDeletesOnlyConfirmedOldBatchesAndRaisesTheFloor() async throws {
        let store = try await WhoopStore.inMemory()
        _ = try await batch(store, Streams(hr: hr(t0..<(t0 + 10))), now: t0 + 10)
        let unconfirmed = try await batch(store, Streams(hr: hr((t0 + 100)..<(t0 + 110))), now: t0 + 110, confirm: false)
        _ = try await batch(store, Streams(hr: hr((t0 + 5 * day)..<(t0 + 5 * day + 10))), now: t0 + 5 * day)
        var floor = try await store.rawFloor()
        XCTAssertNil(floor)
        var n = try await store.releaseConfirmedRaw(keepFrom: t0 + 9)
        XCTAssertEqual(n, 0, "the batch still reaches into the kept time")
        n = try await store.releaseConfirmedRaw(keepFrom: t0 + 4 * day)
        XCTAssertEqual(n, 10)
        floor = try await store.rawFloor()
        XCTAssertEqual(floor, t0 + 10)
        let left = try await store.outboxBatch(sequence: unconfirmed).streams.hr.count
        XCTAssertEqual(left, 10, "unconfirmed rows stay, however old")
        n = try await store.releaseConfirmedRaw(keepFrom: t0 + 4 * day)
        XCTAssertEqual(n, 0)
    }

    func testAReceiptFromAnotherArchiveReleasesNothing() async throws {
        let store = try await WhoopStore.inMemory()
        _ = try await batch(store, Streams(hr: hr(t0..<(t0 + 10))), now: t0)
        _ = try await store.reconcileOutbox(archive: SyncArchiveRef(archiveId: "other", generation: 1), receipts: [:])
        let n = try await store.releaseConfirmedRaw(keepFrom: t0 + 9 * day)
        XCTAssertEqual(n, 0)
    }

    func testEventsBatteryAndStepsStayTwoDaysLonger() async throws {
        let store = try await WhoopStore.inMemory()
        var s = Streams(hr: hr(t0..<(t0 + 10)))
        s.events = [WhoopEvent(ts: t0 + 1, kind: "WRIST_OFF", payload: ["event": .int(10)])]
        s.steps = [StepCounterSample(ts: t0 + 2, counter: 5, activity: 0)]
        _ = try await batch(store, s, now: t0 + 10)
        var tail = Streams(hr: hr((t0 + 9 * day)..<(t0 + 9 * day + 5)))   // so none of the old rows is a table's newest
        tail.events = [WhoopEvent(ts: t0 + 9 * day, kind: "WRIST_ON", payload: ["event": .int(9)])]
        tail.steps = [StepCounterSample(ts: t0 + 9 * day, counter: 9, activity: 0)]
        _ = try await batch(store, tail, now: t0 + 9 * day)
        var n = try await store.releaseConfirmedRaw(keepFrom: t0 + day)
        XCTAssertEqual(n, 10)
        var events = try await store.events(deviceId: raw, from: t0, to: t0 + day, limit: 9).count
        XCTAssertEqual(events, 1)
        n = try await store.releaseConfirmedRaw(keepFrom: t0 + 3 * day)
        XCTAssertEqual(n, 2)
        events = try await store.events(deviceId: raw, from: t0, to: t0 + day, limit: 9).count
        XCTAssertEqual(events, 0)
    }

    func testRowidsNeverRestartAndAFutureDatedRowDoesNotHoldABatch() async throws {
        let store = try await WhoopStore.inMemory()
        _ = try await batch(store, Streams(hr: hr(t0..<(t0 + 5)) + [HRSample(ts: t0 + 900 * day, bpm: 60)]), now: t0 + 10)
        let before = try await store.streamMarks()["hrSample"]
        let n = try await store.releaseConfirmedRaw(keepFrom: t0 + 4 * day)
        XCTAssertEqual(n, 5)
        let floor = try await store.rawFloor(), after = try await store.streamMarks()["hrSample"]
        XCTAssertEqual(floor, t0 + 5)
        XCTAssertEqual(after, before)
        _ = try await store.insert(Streams(hr: hr((t0 + 5 * day)..<(t0 + 5 * day + 3))), deviceId: raw)
        let next = try await store.cutOutboxBatch(deviceId: raw)!
        let sent = try await store.outboxBatch(sequence: next.sequence).streams.hr.count
        XCTAssertEqual(sent, 3)
    }

    // MARK: inventory

    func testReconcileRequeuesConfirmsAndFlags() async throws {
        let store = try await WhoopStore.inMemory()
        let gone = try await batch(store, Streams(hr: hr(t0..<(t0 + 5))), now: t0)
        _ = try await store.releaseConfirmedRaw(keepFrom: t0 + day)
        let lost = try await batch(store, Streams(hr: hr((t0 + 2 * day)..<(t0 + 2 * day + 5))), now: t0 + 2 * day)
        let unknown = try await batch(store, Streams(hr: hr((t0 + 3 * day)..<(t0 + 3 * day + 5))), now: t0 + 3 * day, confirm: false)
        let fine = try await batch(store, Streams(hr: hr((t0 + 4 * day)..<(t0 + 4 * day + 5))), now: t0 + 4 * day)
        let stamps = try await store.outboxStamps()
        XCTAssertEqual(stamps.map(\.sequence), [gone, lost, unknown, fine])
        XCTAssertEqual(stamps.map(\.digest), ["d1", "d2", "d3", "d4"])

        // An older generation of the same archive changes nothing.
        var o = try await store.reconcileOutbox(archive: SyncArchiveRef(archiveId: "mac", generation: 4), receipts: [:])
        XCTAssertEqual(o, InventoryOutcome())

        o = try await store.reconcileOutbox(archive: mac, receipts: [unknown: "{}", fine: "{}"])
        XCTAssertEqual([o.requeued, o.alreadyThere, o.newlyPossiblyLost], [1, 1, 1])
        let pending = try await store.pendingOutboxBatches().map(\.sequence)
        XCTAssertEqual(pending, [lost])
        o = try await store.reconcileOutbox(archive: mac, receipts: [unknown: "{}", fine: "{}"])
        XCTAssertEqual(o, InventoryOutcome(), "the same answer again changes nothing")

        // Restored Mac that still holds everything: nothing is resent, and the flag goes.
        let restored = SyncArchiveRef(archiveId: "mac", generation: 9)
        o = try await store.reconcileOutbox(archive: restored, receipts: [gone: "{}", lost: "{}", unknown: "{}", fine: "{}"])
        XCTAssertEqual([o.requeued, o.alreadyThere, o.newlyPossiblyLost], [0, 1, 0])
        let storage = try await store.phoneStorage(), current = try await store.currentSyncArchive()
        XCTAssertEqual(storage.possiblyLost, [])
        XCTAssertEqual(current, restored)
        let n = try await store.releaseConfirmedRaw(keepFrom: t0 + 9 * day)
        XCTAssertGreaterThan(n, 0, "receipts count under the new generation")
    }

    func testReceiptsFromBeforeARestoreCarryTheCurrentIdentity() async throws {
        let store = try await WhoopStore.inMemory()
        for i in 1...2 {
            _ = try await store.ingestSyncBatch(batchId: "b\(i)", sourceId: "phone", sequence: Int64(i), digest: "d", deviceId: raw,
                                                streams: Streams(hr: hr((t0 + i * 10)..<(t0 + i * 10 + 2))))
        }
        let now = try await store.bumpSyncArchiveGeneration()
        let receipts = try await store.syncReceipts(sourceId: "phone")
        XCTAssertEqual(receipts.map(\.sequence), [1, 2])
        XCTAssertEqual(Set(receipts.map(\.generation)), [now.generation])
        let other = try await store.syncReceipts(sourceId: "someone else")
        XCTAssertEqual(other, [])
    }

    // MARK: days

    private func metric(_ day: String, recovery: Double? = 60) -> DailyMetric {
        DailyMetric(day: day, totalSleepMin: 420, efficiency: 90, deepMin: 60, remMin: 90, lightMin: 270, disturbances: 2, restingHr: 50,
                    avgHrv: 60, recovery: recovery, strain: 10, exerciseCount: 0, respRateBpm: 15)
    }
    private func start(_ i: Int) -> Int { t0 + i * day }
    private func key(_ i: Int) -> String { WhoopStore.day("2023-11-15", plus: i) }

    private func archive(_ i: Int, recovery: Double = 60, bpm: UInt8 = 60, recorded: Range<Int> = 0..<1440) -> DayArchive {
        DayArchive(day: key(i), daily: metric(key(i), recovery: recovery),
                   sleep: [CachedSleepSession(startTs: start(i) + 3600, endTs: start(i) + 8 * 3600, efficiency: 90, restingHr: 50, avgHrv: 60,
                                              stagesJSON: "[]", kind: "primary", sessionId: "s\(i)")],
                   series: [MetricPoint(day: key(i), key: "noop.skin_temp_night_c", value: 34)],
                   detail: SummaryDetail(values: ["kcal": 2000], workouts: []),
                   minutes: DayMinutes(start: start(i), bpm: (0..<1440).map { recorded.contains($0) ? bpm : 0 }),
                   rangeStart: start(i), rangeEnd: start(i + 1))
    }

    /// A day as scored here.
    private func scoreHere(_ store: WhoopStore, _ i: Int, recovery: Double, recorded: Range<Int> = 0..<1440, finalized: Bool = true) async throws {
        let state = DayScoreRow(day: key(i), algorithmKey: "v", configKey: "", inputRevision: 1, calibrationKey: "", baselineKey: "",
                                knownSessionsKey: "", rangeStart: start(i), rangeEnd: start(i + 1), finalized: finalized, hasResult: true,
                                scoredAt: start(i) + 7200)
        try await store.writeDerived(DerivedBatch(dailies: [metric(key(i), recovery: recovery)], scoreStates: [state]), deviceId: id,
                                     scope: .replaceDays([key(i)], ranges: [start(i)...(start(i + 1) - 1)]))
        try await store.writeDayExtras(deviceId: id, days: [(key(i), SummaryDetail(values: ["kcal": 1000], workouts: []),
                                                             archive(i, recorded: recorded).minutes)])
    }

    func testInstallRoundTripsAndLeavesOpenDaysAlone() async throws {
        let store = try await WhoopStore.inMemory()
        try await scoreHere(store, 1, recovery: 40)
        try await scoreHere(store, 2, recovery: 40)
        var written = try await store.installDayArchives([archive(0), archive(1), archive(2)], deviceId: id, openDays: [key(2)])
        XCTAssertEqual(written, [key(0), key(1)])
        let back = try await store.dayArchives(deviceId: id, fromDay: key(0), toDay: key(1))
        XCTAssertEqual(back, [archive(0), archive(1)])
        let mine = try await store.dailyMetrics(deviceId: id, from: key(2), to: key(2)).first?.recovery
        XCTAssertEqual(mine, 40)
        // The Mac recorded hours that never reached this phone.
        try await scoreHere(store, 2, recovery: 40, recorded: 600..<1440)
        written = try await store.installDayArchives([archive(2)], deviceId: id, openDays: [key(2)])
        XCTAssertEqual(written, [key(2)])
        // A day the Mac has no result for blanks nothing; baseline inputs never replace a full day.
        written = try await store.installDayArchives([DayArchive(day: key(0)), archive(1).reduced(ledger: false)], deviceId: id, openDays: [])
        XCTAssertEqual(written, [])
    }

    func testBaselineNightsKeepOnlyWhatLaterDaysNeed() async throws {
        let store = try await WhoopStore.inMemory()
        try await store.installDayArchives((0..<20).map { archive($0) }, deviceId: id, openDays: [])
        let nights = try await store.baselineArchives(deviceId: id, before: key(15), limit: 12)
        XCTAssertEqual(nights.map(\.day), (3..<15).map(key))
        XCTAssertNil(nights[0].sleep[0].stagesJSON)
        XCTAssertNotNil(nights.last!.sleep[0].stagesJSON)
        for n in nights {
            XCTAssertEqual(n.daily?.avgHrv, 60)
            XCTAssertEqual(n.daily?.respRateBpm, 15)
            XCTAssertEqual(n.series.count, 1)
            XCTAssertNil(n.daily?.recovery)
            XCTAssertNil(n.detail)
        }
        try await store.pruneDerived(deviceId: id, keepDay: key(15))
        let pruned = try await store.baselineArchives(deviceId: id, before: key(15), limit: 12)
        XCTAssertEqual(pruned, nights, "the same nights whether the Mac sends them or the phone shrinks them")
        let days = try await store.phoneDays(deviceId: id, fromDay: key(0), openDays: [])
        XCTAssertEqual(days.count, 20)
        XCTAssertNil(days[0].minutes)
        XCTAssertEqual(days[0].sleep.count, 1)
        XCTAssertNil(days[0].summary.values["strain"])
        XCTAssertNotNil(days[19].summary.values["strain"])
    }

    func testPruneCapsNightsAndTheCacheKeepsItsPlace() async throws {
        let store = try await WhoopStore.inMemory()
        try await store.installDayArchives((0..<135).map { archive($0) }, deviceId: id, openDays: [])
        func s(_ i: Int, _ rev: Int64) -> DailySummary {
            DailySummary(day: key(i), revision: rev, changedAt: 1, values: ["recovery": 1], coverage: [:], removed: false)
        }
        try await store.cacheSummaries([s(1, 9), s(2, 3), s(130, 4)])
        try await store.pruneDerived(deviceId: id, keepDay: key(125))
        let status = try await store.phoneRawStatus(deviceId: id)
        XCTAssertEqual(status.derivedDays, 10)
        XCTAssertEqual(status.baselineNights, PhoneRetention.baselineNights)
        let cached = try await store.cachedSummaries().map(\.day), revision = try await store.cachedSummaryRevision()
        XCTAssertEqual(cached, [key(130)])
        XCTAssertEqual(revision, 9, "or the Mac would send everything again")
    }

    func testThePhoneWinsWhileOpenAndTheMacOnceSettled() async throws {
        let store = try await WhoopStore.inMemory()
        for i in 0..<3 { try await scoreHere(store, i, recovery: 40) }
        try await store.cacheSummaries([0, 1, 3].map {
            DailySummary(day: key($0), revision: Int64($0 + 1), changedAt: 7, values: ["recovery": 60], coverage: [:], removed: false)
        })
        let days = try await store.phoneDays(deviceId: id, fromDay: key(0), openDays: [key(1), key(2)])
        XCTAssertEqual(days.map(\.origin), [.mac, .phone, .phone, .mac])
        XCTAssertEqual(days.map { $0.summary.values["recovery"] }, [60, 40, 40, 60])
        XCTAssertEqual(days.map(\.summary.revision), [1, 0, 0, 4])
        XCTAssertEqual(days[1].summary.changedAt, start(1) + 7200)
        XCTAssertEqual(days.map(\.open), [false, true, true, false])
    }

    func testParityReportsOnlyRealDifferences() async throws {
        let store = try await WhoopStore.inMemory()
        try await scoreHere(store, 0, recovery: 40)
        try await scoreHere(store, 1, recovery: 40)
        try await scoreHere(store, 2, recovery: 40, finalized: false)   // still running when scored
        let same = try await store.phoneDays(deviceId: id, fromDay: key(0), openDays: Set((0..<3).map(key))).map(\.summary)
        func mac(_ i: Int, _ change: [String: Double]) -> DailySummary {
            DailySummary(day: key(i), revision: Int64(i + 1), changedAt: 1, values: same[i].values.merging(change) { _, b in b }, coverage: [:], removed: false)
        }
        try await store.cacheSummaries([mac(0, ["recovery": 40.6, "newKey": 3]), mac(1, ["recovery": 44]), mac(2, ["recovery": 9])])
        let parity = try await store.scoreParity(deviceId: id, fromDay: key(0))
        XCTAssertEqual(parity.map(\.day), [key(1), key(0)])
        XCTAssertEqual(parity[0].differences, [.init(key: "recovery", phone: 40, mac: 44)])
        XCTAssertEqual(parity[1].differences, [])
    }

    // MARK: imported workouts

    func testReplacingImportedWorkoutsRemovesDeletedOnesInTheRangeOnly() async throws {
        let store = try await WhoopStore.inMemory()
        func w(_ ts: Int, _ sport: String = "Run", source: String = "whoop", strain: Double = 5) -> WorkoutRow {
            WorkoutRow(startTs: ts, endTs: ts + 600, sport: sport, source: source, durationS: 600, energyKcal: nil, avgHr: nil, maxHr: nil,
                       strain: strain, distanceM: nil, zonesJSON: nil, notes: nil)
        }
        try await store.upsertWorkouts([w(t0 - 1), w(t0), w(t0 + 100), w(t0 + day)], deviceId: raw)
        try await store.upsertWorkouts([w(t0, "Activity", source: "noop")], deviceId: id)
        try await store.setWorkoutLabel(WorkoutLabelRow(workoutStartTs: t0, workoutEndTs: t0 + 600, activity: "running", provenance: "x", updatedAt: 1))
        _ = try await store.insert(Streams(hr: hr(t0..<(t0 + 5))), deviceId: raw)

        try await store.replaceImportedWorkouts([w(t0 + 100, strain: 9), w(t0 + 200)], deviceId: raw, from: t0, to: t0 + day)
        let rows = try await store.workouts(deviceId: raw, from: 0, to: Int.max, limit: 99)
        XCTAssertEqual(rows, [w(t0 - 1), w(t0 + 100, strain: 9), w(t0 + 200), w(t0 + day)])
        let detected = try await store.workouts(deviceId: id, from: 0, to: Int.max, limit: 99).count
        let labels = try await store.workoutLabels().count, samples = try await store.storageStats_rowCountsForTest().hr
        XCTAssertEqual([detected, labels, samples], [1, 1, 5])
        // NOOP's own detections are not imports.
        try await store.replaceImportedWorkouts([], deviceId: id, from: 0, to: Int.max)
        let still = try await store.workouts(deviceId: id, from: 0, to: Int.max, limit: 99).count
        XCTAssertEqual(still, 1)
    }

    // MARK: migration

    func testUpgradeFromV25SetsTheFloorAboveDeletedRowsAndLeavesAMacAlone() throws {
        func upgraded(_ setup: (Database) throws -> Void) throws -> Int? {
            let q = try DatabaseQueue(), m = WhoopStore.makeMigrator()
            try m.migrate(q, upTo: "v25")
            try q.write(setup)
            try m.migrate(q)
            return try q.read { try WhoopStore.rawFloor($0) }
        }
        XCTAssertNil(try upgraded { _ in })
        let floor = try upgraded { db in
            func row(_ seq: Int, _ tsHi: Int?, _ deletedAt: Int?) throws {
                try db.execute(sql: """
                    INSERT INTO syncOutbox (sequence, batchId, sourceId, deviceId, createdAt, rangesJSON, tsLo, tsHi, deletedAt)
                    VALUES (?, ?, 's', 'd', 1, '{}', 1, ?, ?)
                    """, arguments: [seq, "b\(seq)", tsHi, deletedAt])
            }
            try row(1, 1000, 5000); try row(2, 3000, 5000); try row(3, 99_999_999, 4000); try row(4, nil, nil)
        }
        XCTAssertEqual(floor, 4001, "a row dated after its own deletion counts as deleted then")
    }
}
