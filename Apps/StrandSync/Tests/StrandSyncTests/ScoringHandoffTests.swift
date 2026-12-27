import StrandAnalytics
import XCTest
import WhoopProtocol
@testable import WhoopStore
@testable import StrandSync

/// What the two devices check and share around an upload: the archive's inventory before it, the scoring inputs after it.
final class ScoringHandoffTests: XCTestCase {
    private var mac: WhoopStore!, phone: WhoopStore!
    private let macID = DeviceIdentity(), phoneID = DeviceIdentity()
    private var macTrust = InMemoryTrustStore(), phoneTrust = InMemoryTrustStore()
    private var connections = 0, current: MemoryPipe?

    override func setUp() async throws {
        mac = try await WhoopStore.inMemory(); phone = try await WhoopStore.inMemory()
        macTrust = InMemoryTrustStore(); phoneTrust = InMemoryTrustStore(); connections = 0
        try macTrust.pin(TrustedPeer(publicKey: phoneID.publicKey, name: "Phone", pairedAt: 0))
        try phoneTrust.pin(TrustedPeer(publicKey: macID.publicKey, name: "Mac", pairedAt: 0))
    }

    private func endpoint(_ store: WhoopStore? = nil) -> MacSyncEndpoint {
        MacSyncEndpoint(identity: macID, trust: macTrust, ingestor: MacArchiveIngestor(store: store ?? mac) { _, _ in }, macName: "Mac") { _ in true }
    }

    private func client(_ serve: @escaping (MemoryPipe) async -> Void) -> PhoneSyncClient {
        PhoneSyncClient(identity: phoneID, trust: phoneTrust) { [unowned self] in
            let (p, m) = MemoryPipe.pair()
            connections += 1; current = p
            Task { await serve(m) }
            return p
        }
    }
    private func client(_ ep: MacSyncEndpoint) -> PhoneSyncClient { client { await ep.serve($0) } }

    private func collect(_ r: ClosedRange<Int>) async throws {
        try await phone.insert(Streams(hr: r.map { HRSample(ts: $0, bpm: 60) }, rr: r.map { RRInterval(ts: $0, rrMs: 900) }), deviceId: "my-whoop")
    }
    private func rows(_ s: WhoopStore) async throws -> [Int] {
        let c = try await s.storageStats_rowCountsForTest(); return [c.hr, c.rr]
    }
    private func pending() async throws -> [Int64] { try await phone.pendingOutboxBatches().map(\.sequence) }

    // MARK: inventory

    func testTheArchiveIsAskedOncePerConnectionAndAListTravelsOnlyWhenSomethingDiffers() async throws {
        let c = client(endpoint()), outbox = PhoneOutbox(store: phone)
        try await collect(1...10)
        let first = try await outbox.sync(over: c)
        XCTAssertTrue(first.inventoryAnswered); XCTAssertEqual(first.inventory, InventoryOutcome())
        XCTAssertNil(first.macNewestHR, "an empty archive has no newest reading")
        try await collect(11...20)
        let second = try await outbox.sync(over: c)
        XCTAssertEqual(second.confirmed, [2])
        XCTAssertTrue(second.inventoryAnswered); XCTAssertNil(second.inventory, "already asked on this connection")
        c.disconnect()
        let third = try await outbox.sync(over: c)
        XCTAssertEqual(third.inventory, InventoryOutcome()); XCTAssertEqual(third.macNewestHR, 20)
        XCTAssertEqual(connections, 2)

        let source = try await phone.syncSourceId(), id = try await mac.syncArchiveIdentity(), stamps = try await phone.outboxStamps()
        let same = try await c.inventory(sourceId: source, confirmed: ArchiveInventory.digest(archiveId: id.archiveId, generation: id.generation, batches: stamps))
        XCTAssertEqual(same?.unchanged, true); XCTAssertEqual(same?.receipts, [])
        let all = try await c.inventory(sourceId: source)
        XCTAssertNil(all?.unchanged); XCTAssertEqual(all?.receipts.map(\.sequence), [1, 2])
    }

    func testAConfirmedBatchTheMacLacksIsSentOnceMore() async throws {
        let ep = endpoint(), outbox = PhoneOutbox(store: phone)
        try await collect(1...10)
        _ = try await outbox.sync(over: client(ep))
        try await mac.executeForTest("DELETE FROM syncReceipt"); try await mac.executeForTest("DELETE FROM hrSample")
        let r = try await outbox.sync(over: client(ep))
        XCTAssertEqual(r.inventory?.requeued, 1); XCTAssertEqual(r.requeued, 1); XCTAssertEqual(r.confirmed, [1])
        let macRows = try await rows(mac)
        XCTAssertEqual(macRows, [10, 10], "the beats it still had are not doubled")
        let again = try await outbox.sync(over: client(ep))
        XCTAssertEqual(again.confirmed, []); XCTAssertEqual(again.requeued, 0)
    }

    func testABatchWhoseReceiptGotLostIsNotSentAgain() async throws {
        try await collect(1...10)
        let t = InMemoryTransport(mac: MacArchiveIngestor(store: mac) { _, _ in }), outbox = PhoneOutbox(store: phone)
        t.dropReplies = 1
        let lost = try await outbox.sync(over: t)
        XCTAssertEqual(lost.stoppedAt, 1)
        let ep = endpoint(); var uploads = 0
        ep.onUpload = { _ in uploads += 1 }
        let r = try await outbox.sync(over: client(ep))
        XCTAssertEqual(r.inventory?.alreadyThere, 1); XCTAssertEqual(r.confirmed, []); XCTAssertEqual(uploads, 0)
        let left = try await pending(), macRows = try await rows(mac)
        XCTAssertEqual(left, []); XCTAssertEqual(macRows, [10, 10])
    }

    /// Every way a batch can arrive twice leaves one copy of each row.
    func testReplaysNeverCreateDuplicateRows() async throws {
        let ingestor = MacArchiveIngestor(store: mac) { _, _ in }, outbox = PhoneOutbox(store: phone)
        try await phone.insert(Streams(hr: [HRSample(ts: 5, bpm: 60)], rr: [RRInterval(ts: 5, rrMs: 460), RRInterval(ts: 5, rrMs: 460)]), deviceId: "my-whoop")
        let cut = try await phone.cutOutboxBatch(deviceId: "my-whoop")!
        let sealed = try await outbox.envelope(sequence: cut.sequence).encoded()
        let first = try await ingestor.ingest(sealed), second = try await ingestor.ingest(sealed)
        XCTAssertTrue(first.newlyArchived); XCTAssertFalse(second.newlyArchived)
        // The receipt is gone but the rows are there.
        try await mac.executeForTest("DELETE FROM syncReceipt")
        let third = try await ingestor.ingest(sealed)
        XCTAssertTrue(third.newlyArchived)
        // The same rows from a reinstalled phone, in a batch of its own.
        phone = try await WhoopStore.inMemory()
        try await phone.insert(Streams(hr: [HRSample(ts: 5, bpm: 60)], rr: [RRInterval(ts: 5, rrMs: 460), RRInterval(ts: 5, rrMs: 460)]), deviceId: "my-whoop")
        let r = try await PhoneOutbox(store: phone).sync(over: client(endpoint()))
        XCTAssertEqual(r.confirmed, [1])
        let macRows = try await rows(mac)
        XCTAssertEqual(macRows, [1, 2])
    }

    func testARestoredArchiveIsFilledUpAndSaysWhatMayBeLost() async throws {
        let ep = endpoint(), outbox = PhoneOutbox(store: phone)
        for r in [1...10, 11...20, 21...30] { try await collect(r); _ = try await outbox.sync(over: client(ep)) }
        let deleted = try await outbox.cleanUp(keepFrom: 11)
        XCTAssertGreaterThan(deleted, 0)
        // Restored from a backup made before any of it, except batch 3.
        try await mac.executeForTest("DELETE FROM syncReceipt WHERE sequence < 3")
        try await mac.executeForTest("DELETE FROM hrSample WHERE ts < 21"); try await mac.executeForTest("DELETE FROM rrInterval WHERE ts < 21")
        _ = try await mac.bumpSyncArchiveGeneration()
        let r = try await outbox.sync(over: client(ep))
        XCTAssertEqual(r.inventory?.requeued, 1, "batch 2 is still here; batch 3 came back with the backup")
        XCTAssertEqual(r.inventory?.newlyPossiblyLost, 1, "batch 1 is on neither device")
        XCTAssertEqual(r.confirmed, [2])
        let macRows = try await rows(mac)
        XCTAssertEqual(macRows, [20, 20])
    }

    /// Before this version: an unknown message ends the session, with or without a word.
    private func oldMac(says: Bool) -> (MemoryPipe) async -> Void {
        { [unowned self] pipe in
            guard let s = try? await Handshake.respond(on: pipe, identity: macID, accept: { _ in true }) else { return }
            defer { s.close() }
            while let (type, body) = try? await s.receive() {
                guard type == .upload, let receipt = try? await MacArchiveIngestor(store: mac, rawSink: { _, _ in }).ingest(body) else {
                    if says { try? await s.send(.error, Data("unexpected message".utf8)) }
                    return
                }
                try? await s.send(.upload, try! JSONEncoder().encode(receipt))
            }
        }
    }

    func testAnOlderMacStillGetsEverythingAndIsAskedOnlyOnce() async throws {
        for (says, dials) in [(true, 2), (false, 3)] {
            mac = try await WhoopStore.inMemory(); phone = try await WhoopStore.inMemory(); connections = 0
            let c = client(oldMac(says: says)), outbox = PhoneOutbox(store: phone)
            try await collect(1...10)
            let first = try await outbox.sync(over: c)
            XCTAssertEqual(first.confirmed, [1]); XCTAssertFalse(first.inventoryAnswered); XCTAssertNil(first.stoppedAt)
            XCTAssertEqual(connections, dials)
            try await collect(11...20)
            let second = try await outbox.sync(over: c)
            XCTAssertEqual(second.confirmed, [2]); XCTAssertEqual(connections, dials, "remembered: same connection")
            let request = try await ScoringHandoff.request(store: phone, profile: ScoringProfile())
            do { _ = try await c.exchangeScoring(request); XCTFail("too old") } catch { guard case ChannelError.remote = error else { return XCTFail("\(error)") } }
            XCTAssertEqual(connections, dials); XCTAssertTrue(c.isConnected)
        }
    }

    func testAnUnreachableMacIsDialedOnce() async throws {
        var dials = 0
        let c = PhoneSyncClient(identity: phoneID, trust: phoneTrust) { dials += 1; throw ChannelError.macNotFound }
        do { _ = try await PhoneOutbox(store: phone).sync(over: c); XCTFail("nothing to send, nobody there") } catch {}
        XCTAssertEqual(dials, 1)
        try await collect(1...3)
        let r = try await PhoneOutbox(store: phone).sync(over: c)
        XCTAssertEqual(r.stoppedAt, 1); XCTAssertNotNil(r.stopReason); XCTAssertEqual(dials, 2)
    }

    func testAnswersThatDoNotMatchConfirmNothing() async throws {
        final class Wrong: SyncTransport {
            let inventory: ArchiveInventory; init(_ i: ArchiveInventory) { inventory = i }
            var wantsInventory: Bool { true }
            func inventory(sourceId: String, confirmed: String?) async throws -> ArchiveInventory? { inventory }
            func send(_ envelope: Data) async throws -> Data { throw ChannelError.closed }
        }
        try await collect(1...3)
        let cut = try await phone.cutOutboxBatch(deviceId: "my-whoop")!, source = try await phone.syncSourceId()
        _ = try await PhoneOutbox(store: phone).envelope(sequence: cut.sequence)
        let row = SyncReceiptRow(batchId: cut.batchId, sourceId: source, sequence: 1, digest: "other", archiveId: "A", generation: 1, committedAt: 1)
        let r = try await PhoneOutbox(store: phone).sync(over: Wrong(ArchiveInventory(archiveId: "A", generation: 1,
                                                                                     receipts: [SyncReceipt(row, newlyArchived: false)], newestHR: nil)))
        XCTAssertEqual(r.inventory?.alreadyThere, 0); XCTAssertEqual(r.stoppedAt, 1)
        let left = try await pending()
        XCTAssertEqual(left, [1])
    }

    // MARK: scoring inputs

    private let now = Int(Date().timeIntervalSince1970)
    private var days: [String] { ScoringHandoff.keptDays(now: now) }

    private func score(_ day: String, recovery: Double, on store: WhoopStore) async throws {
        try await store.upsertDailyMetrics([DailyMetric(day: day, totalSleepMin: 420, efficiency: 0.9, deepMin: nil, remMin: nil, lightMin: nil,
                                                        disturbances: nil, restingHr: 50, avgHrv: 60, recovery: recovery, strain: nil,
                                                        exerciseCount: nil)], deviceId: "my-whoop-noop")
    }

    private func exchange(_ c: PhoneSyncClient, _ p: ScoringProfile = ScoringProfile(), open: Set<String> = []) async throws -> (reply: ScoringHandoffReply, written: [String]) {
        let request = try await ScoringHandoff.request(store: phone, profile: p)
        let reply = try await c.exchangeScoring(request)
        return (reply, try await ScoringHandoff.install(reply, to: request, into: phone, openDays: open))
    }

    func testTheNewerProfileWinsBothWays() async throws {
        let ep = endpoint(), c = client(ep)
        var macs = ScoringProfile(age: 40, ageEntered: true, updatedAt: 100)
        ep.onProfile = { p in if p.updatedAt > macs.updatedAt { macs = p }; return macs }
        let untouched = try await exchange(c)
        XCTAssertEqual(untouched.reply.profile.age, 40)
        let older = try await exchange(c, ScoringProfile(age: 20, ageEntered: true, updatedAt: 99))
        XCTAssertEqual(older.reply.profile.age, 40)
        let newer = try await exchange(c, ScoringProfile(age: 41, ageEntered: true, updatedAt: 101))
        XCTAssertEqual(newer.reply.profile.age, 41); XCTAssertEqual(macs.age, 41); XCTAssertEqual(macs.updatedAt, 101)
        XCTAssertEqual(newer.reply.algorithmKey, ScoringHandoff.algorithmKey)
    }

    func testOnlyChangedDaysTravel() async throws {
        let ep = endpoint(), c = client(ep), d = days
        ep.onProfile = { _ in ScoringProfile() }
        XCTAssertEqual(d.count, PhoneRetention.days)
        let older = ScoreHistory.shift(d[0], by: -5)!
        try await score(d[3], recovery: 50, on: mac); try await score(d[4], recovery: 60, on: mac); try await score(older, recovery: 70, on: mac)
        let first = try await exchange(c)
        XCTAssertEqual(first.reply.days.map(\.day), [d[3], d[4]]); XCTAssertEqual(first.written, [d[3], d[4]])
        XCTAssertEqual(first.reply.baseline?.map(\.day), [older])
        let same = try await exchange(c)
        XCTAssertEqual(same.reply.days, []); XCTAssertNil(same.reply.baseline)
        try await score(d[4], recovery: 65, on: mac)
        let changed = try await exchange(c)
        XCTAssertEqual(changed.reply.days.map(\.day), [d[4]]); XCTAssertNil(changed.reply.baseline)
        let held = try await phone.dailyMetrics(deviceId: "my-whoop-noop", from: d[3], to: d[4])
        XCTAssertEqual(held.map(\.recovery), [50, 65])
    }

    /// The phone scores an open day itself. Once it can't any more, it asks for the Mac's version, though the Mac sent it before.
    func testADaySkippedWhileOpenIsAskedForOnceItIsSettled() async throws {
        let ep = endpoint(), c = client(ep), d = days
        ep.onProfile = { _ in ScoringProfile() }
        try await score(d[2], recovery: 50, on: mac); try await score(d[2], recovery: 51, on: phone)
        let r = ZoneTimeline.shared.dayRange(d[2])!
        let mine = try await phone.dailyMetrics(deviceId: "my-whoop-noop", from: d[2], to: d[2])
        try await phone.writeDerived(DerivedBatch(dailies: mine, scoreStates: [
            DayScoreRow(day: d[2], algorithmKey: ScoringHandoff.algorithmKey, configKey: "", inputRevision: 0, calibrationKey: "", baselineKey: "",
                        knownSessionsKey: "", rangeStart: r.from, rangeEnd: r.to, finalized: true, hasResult: true)
        ]), deviceId: "my-whoop-noop", scope: .replaceDays([d[2]], ranges: [r.from...(r.to - 1)]))
        try await phone.setDayMinutes(deviceId: "my-whoop-noop", day: d[2], DayMinutes(start: r.from, bpm: [60]))
        let open = try await exchange(c, open: [d[2]])
        XCTAssertEqual(open.reply.days.map(\.day), [d[2]]); XCTAssertEqual(open.written, [])
        let quiet = try await exchange(c, open: [d[2]])
        XCTAssertEqual(quiet.reply.days, [], "not sent over and over")
        // Its raw data goes: the floor rises past the day.
        let start = ZoneTimeline.shared.dayRange(d[2])!.from
        try await collect((start - 5)...(start + 5))
        _ = try await PhoneOutbox(store: phone).sync(over: c)
        _ = try await PhoneOutbox(store: phone).cleanUp(keepFrom: start + 1_000)
        let settled = try await exchange(c)
        XCTAssertEqual(settled.reply.days.map(\.day), [d[2]]); XCTAssertEqual(settled.written, [d[2]])
        let held = try await phone.dailyMetrics(deviceId: "my-whoop-noop", from: d[2], to: d[2])
        XCTAssertEqual(held.map(\.recovery), [50])
    }

    func testCorrectionsLabelsAndImportedWorkoutsFollowTheMac() async throws {
        let ep = endpoint(), c = client(ep)
        ep.onProfile = { _ in ScoringProfile() }
        let t = now - 86_400
        func fix(_ id: String, _ at: Int) -> SleepCorrectionRow {
            SleepCorrectionRow(id: id, action: "delete", startTs: at, endTs: at + 600, atTs: nil, newStartTs: nil, newEndTs: nil, createdAt: at)
        }
        let label = WorkoutLabelRow(workoutStartTs: t, workoutEndTs: t + 1800, activity: "cycling", provenance: "userSelected", updatedAt: 1)
        func ride(_ source: String, _ at: Int) -> WorkoutRow {
            WorkoutRow(startTs: at, endTs: at + 1800, sport: "Ride", source: source, durationS: 1800, energyKcal: nil, avgHr: nil, maxHr: nil,
                       strain: nil, distanceM: nil, zonesJSON: nil, notes: nil)
        }
        try await mac.saveSleepCorrection(fix("a", t)); try await mac.saveSleepCorrection(fix("old", t - 40 * 86_400))
        try await mac.setWorkoutLabel(label)
        try await mac.upsertWorkouts([ride("whoop", t)], deviceId: "my-whoop")
        try await mac.upsertWorkouts([ride("apple-health", t + 7200)], deviceId: "apple-health")
        _ = try await exchange(c)
        var fixes = try await phone.sleepCorrections(from: 0, to: Int.max), labels = try await phone.workoutLabels()
        XCTAssertEqual(fixes, [fix("a", t)]); XCTAssertEqual(labels, [label])
        let known = try await phone.workouts(deviceId: "my-whoop", from: 0, to: Int.max, limit: 10)
        XCTAssertEqual(known.map(\.startTs), [t, t + 7200])
        // Undone on the Mac: undone here.
        try await mac.deleteSleepCorrection(id: "a"); try await mac.editWorkoutLabel { WorkoutLabels.edit(nil, from: t, to: t + 1800, in: $0) }
        try await mac.replaceImportedWorkouts([], deviceId: "my-whoop", from: 0, to: Int.max)
        _ = try await exchange(c)
        let left = try await phone.workouts(deviceId: "my-whoop", from: 0, to: Int.max, limit: 10)
        XCTAssertEqual(left.map(\.startTs), [t + 7200], "a deleted import goes here too")
        fixes = try await phone.sleepCorrections(from: 0, to: Int.max); labels = try await phone.workoutLabels()
        XCTAssertEqual(fixes, []); XCTAssertEqual(labels.map(WorkoutLabels.isRemoval), [true])
        XCTAssertEqual(name(labels, t), "Unknown")
    }

    // MARK: workout labels, edited on both devices

    private func edit(_ type: ActivityType?, _ start: Int, _ length: Int = 1800, on store: WhoopStore, at time: Int) async throws {
        try await store.editWorkoutLabel { WorkoutLabels.edit(type, from: start, to: start + length, in: $0, now: time) }
    }
    /// What a detected workout is called.
    private func name(_ labels: [WorkoutLabelRow], _ start: Int, _ length: Int = 1800, imported: String? = nil) -> String {
        WorkoutLabels.resolve(WorkoutRow(startTs: start, endTs: start + length, sport: imported ?? "", source: imported == nil ? "noop" : "whoop",
                                         durationS: nil, energyKcal: nil, avgHr: nil, maxHr: nil, strain: nil, distanceM: nil,
                                         zonesJSON: nil, notes: nil), labels: labels).name
    }
    private func labelClient() -> (client: PhoneSyncClient, changes: () -> Int) {
        let ep = endpoint(); var n = 0
        ep.onProfile = { _ in ScoringProfile() }; ep.onLabels = { n += 1 }
        return (client(ep), { n })
    }

    func testAPhoneLabelReachesTheMacAndTheNewestEditWins() async throws {
        let (c, changes) = labelClient(), t = now - 86_400
        try await edit(.running, t, on: phone, at: 100)
        let first = try await exchange(c)
        XCTAssertEqual(first.reply.labelsMerged, true); XCTAssertEqual(changes(), 1, "the Mac's screens reload")
        var there = try await mac.workoutLabels(), here = try await phone.workoutLabels()
        XCTAssertEqual(name(there, t), "Running"); XCTAssertEqual(here, there)
        _ = try await exchange(c)
        XCTAssertEqual(changes(), 1, "nothing new")

        try await edit(.cycling, t, on: phone, at: 200); try await edit(.rowing, t, on: mac, at: 300)
        _ = try await exchange(c)
        there = try await mac.workoutLabels(); here = try await phone.workoutLabels()
        XCTAssertEqual(name(here, t), "Rowing"); XCTAssertEqual(here, there); XCTAssertEqual(changes(), 1)

        try await edit(.yoga, t, on: mac, at: 400); try await edit(.boxing, t, on: phone, at: 500)
        _ = try await exchange(c)
        there = try await mac.workoutLabels(); here = try await phone.workoutLabels()
        XCTAssertEqual(name(there, t), "Boxing"); XCTAssertEqual(here, there); XCTAssertEqual(changes(), 2)
        // This clock runs behind the one that set the label: the edit still counts as later.
        try await edit(.golf, t, on: phone, at: 50)
        _ = try await exchange(c)
        there = try await mac.workoutLabels()
        XCTAssertEqual(name(there, t), "Golf")
    }

    func testAClearedLabelDoesNotComeBack() async throws {
        let (c, _) = labelClient(), t = now - 86_400
        for (clearing, choice) in [(phone!, ActivityType?.some(.unknown)), (mac!, nil)] {
            try await edit(.running, t, on: phone, at: 100)
            _ = try await exchange(c)
            try await edit(choice, t, on: clearing, at: 200)
            for _ in 0..<2 {
                _ = try await exchange(c)
                for store in [mac!, phone!] {
                    let labels = try await store.workoutLabels()
                    XCTAssertEqual(name(labels, t), "Unknown")
                    XCTAssertEqual(name(labels, t, imported: "Ride"), choice == nil ? "Ride" : "Unknown", "removed: the import's own name again")
                }
            }
        }
    }

    /// The two devices drew the same workout's edges a little differently, so its label has two keys.
    func testMovedEdgesAreStillTheSameWorkout() async throws {
        let (c, _) = labelClient(), t = now - 86_400
        try await edit(.running, t, on: phone, at: 200); try await edit(.cycling, t + 90, 1700, on: mac, at: 100)
        try await edit(.golf, t + 7200, on: mac, at: 50)
        _ = try await exchange(c)
        var there = try await mac.workoutLabels(), here = try await phone.workoutLabels()
        XCTAssertEqual(here, there); XCTAssertEqual(here.map(\.activity), ["running", "golf"])
        XCTAssertEqual(name(there, t + 90, 1700), "Running")
        // Each device edits the workout as it sees it; the label keeps its key.
        try await edit(nil, t + 90, 1700, on: mac, at: 300)
        _ = try await exchange(c)
        there = try await mac.workoutLabels(); here = try await phone.workoutLabels()
        XCTAssertEqual(here, there); XCTAssertEqual(here.map(\.workoutStartTs), [t, t + 7200]); XCTAssertEqual(name(here, t), "Unknown")
    }

    func testAnEditDuringTheExchangeStays() async throws {
        let (c, _) = labelClient(), t = now - 86_400, old = now - 60 * 86_400
        try await edit(.running, t, on: phone, at: 100); try await edit(.running, old, on: phone, at: 100)
        let request = try await ScoringHandoff.request(store: phone, profile: ScoringProfile())
        let reply = try await c.exchangeScoring(request)
        try await edit(.cycling, t, on: phone, at: 101); try await edit(.cycling, old, on: phone, at: 101)
        _ = try await ScoringHandoff.install(reply, to: request, into: phone, openDays: [])
        var here = try await phone.workoutLabels()
        XCTAssertEqual(here.map(\.activity), ["cycling", "cycling"])
        _ = try await exchange(c)
        let there = try await mac.workoutLabels()
        XCTAssertEqual(there.map(\.activity), ["cycling", "cycling"])
        // Too old for a day this phone shows, and safe on the Mac.
        here = try await phone.workoutLabels()
        XCTAssertEqual(here.map(\.workoutStartTs), [t])
    }

    func testLabelsWithAnOlderAppOnEitherSide() async throws {
        let t = now - 86_400
        func without(_ keys: [String], _ data: Data) throws -> Data {
            var o = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            for k in keys { XCTAssertNotNil(o.removeValue(forKey: k), k) }
            return try JSONSerialization.data(withJSONObject: o)
        }
        try await edit(.running, t, on: phone, at: 100); try await edit(.golf, t + 7200, on: mac, at: 100)
        try await edit(.golf, t + 14_400, on: mac, at: 100); try await edit(nil, t + 14_400, on: mac, at: 200)
        let request = try JSONEncoder().encode(try await ScoringHandoff.request(store: phone, profile: ScoringProfile()))

        // An older phone: it takes the Mac's list as complete, so it gets no removal rows, and it changes nothing there.
        let old = try JSONDecoder().decode(ScoringHandoffRequest.self, from: without(["labels"], request))
        let answer = try await ScoringHandoff.reply(to: old, store: mac, profile: ScoringProfile(), now: now) { XCTFail("no labels came") }
        XCTAssertEqual(answer.labels.map(\.workoutStartTs), [t + 7200]); XCTAssertNil(answer.labelsMerged)
        let there = try await mac.workoutLabels()
        XCTAssertEqual(there.count, 2)

        // An older Mac never saw the phone's label; its answer must not remove it.
        let reply = try JSONDecoder().decode(ScoringHandoffReply.self, from: try JSONEncoder().encode(answer))
        _ = try await ScoringHandoff.install(reply, to: try JSONDecoder().decode(ScoringHandoffRequest.self, from: request), into: phone, openDays: [])
        let here = try await phone.workoutLabels()
        XCTAssertEqual(here.map(\.activity), ["running", "golf"])
    }

    func testAMacThatCannotShareInputsKeepsTheConnection() async throws {
        let c = client(endpoint())   // no `onProfile`
        do { _ = try await exchange(c); XCTFail("must be refused") } catch { guard case ChannelError.remote = error else { return XCTFail("\(error)") } }
        try await collect(1...3)
        let r = try await PhoneOutbox(store: phone).sync(over: c)
        XCTAssertEqual(r.confirmed, [1]); XCTAssertEqual(connections, 1)
    }
}
