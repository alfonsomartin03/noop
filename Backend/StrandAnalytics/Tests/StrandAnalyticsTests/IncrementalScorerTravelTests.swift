import XCTest
import WhoopProtocol
import WhoopStore
@testable import StrandAnalytics

/// Stored days after a zone change is recorded late: every reading in one day, unaffected days untouched, dates that
/// stopped existing removed. Zones come from a reported log, so the machine running the tests can be anywhere.
final class IncrementalScorerTravelTests: XCTestCase {
    private var saved: [ZoneEntry] = []

    override func setUp() {
        ZoneTimeline.shared.refreshFromSystem()
        saved = ZoneTimeline.shared.snapshot
    }
    override func tearDown() { ZoneTimeline.shared.replaceForTesting(saved) }

    private func wear(_ log: [(Int, String)]) {
        ZoneTimeline.shared.replaceForTesting(saved.filter { $0.origin == nil }.prefix(1) + log.map { ZoneEntry(since: $0.0, id: $0.1, origin: "phone") })
    }

    private func utc(_ d: Int, _ h: Int, _ m: Int = 0) -> Int {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        return Int(c.date(from: DateComponents(year: 2026, month: 10, day: d, hour: h, minute: m))!.timeIntervalSince1970)
    }

    /// Awake, continuous readings every 5 s.
    private func store(from: Int, to: Int) async throws -> WhoopStore {
        let store = try await WhoopStore.inMemory()
        var s = Streams()
        for t in stride(from: from, to: to, by: 5) {
            s.hr.append(HRSample(ts: t, bpm: 72))
            s.gravity.append(GravitySample(ts: t, x: Double((t / 5) % 2) * 0.4, y: 0, z: 1))
        }
        _ = try await store.insert(s, deviceId: "strap")
        return store
    }

    private func score(_ store: WhoopStore, now: Int) async throws -> ScoringOutcome {
        try await IncrementalScorer.run(store: store, request: ScoringRequest(
            rawId: "strap", profile: UserProfile(weightKg: 70, heightCm: 175, age: 30, sex: "male"), maxHROverride: 190,
            scoringVersion: 5, now: now, maxDays: 8))
    }

    private func observed(_ store: WhoopStore) async throws -> [String: Double] {
        Dictionary(uniqueKeysWithValues: try await store.metricSeries(deviceId: "strap-noop", key: "noop.hr_observed_min", from: "0", to: "9")
            .map { ($0.day, $0.value) })
    }

    func testLateZoneChangeMovesOnlyTheDaysItReachesAndCountsEachMinuteOnce() async throws {
        let from = utc(16, 4), now = utc(22, 16), minutes = Double(now - from) / 60
        for destination in ["Europe/Madrid", "Pacific/Honolulu"] {
            wear([(1, "America/New_York")])
            let store = try await store(from: from, to: now)
            _ = try await score(store, now: now)
            let home = try await observed(store)
            XCTAssertEqual(home.values.reduce(0, +), minutes, accuracy: 2)

            wear([(1, "America/New_York"), (utc(19, 15), destination)])
            let out = try await score(store, now: now)
            XCTAssertEqual(out.reasons["2026-10-19"], .range)
            XCTAssertNil(out.reasons["2026-10-17"], "days before the trip are reused")
            XCTAssertNil(out.reasons["2026-10-18"])
            let away = try await observed(store)
            XCTAssertEqual(away.values.reduce(0, +), minutes, accuracy: 2, destination)
            XCTAssertEqual(away["2026-10-18"], home["2026-10-18"])
            // Six hours shorter to Madrid, six longer to Honolulu.
            XCTAssertEqual(away["2026-10-19"]!, destination == "Europe/Madrid" ? 18 * 60 : 30 * 60, accuracy: 1)
            let again = try await score(store, now: now)
            XCTAssertEqual(again.recomputed, [])
        }
    }

    func testDateSkippedAtTheDateLineLosesItsStoredScore() async throws {
        let now = utc(22, 20)
        wear([(1, "Pacific/Pago_Pago")])
        let store = try await store(from: utc(18, 11), to: now)
        _ = try await score(store, now: now)
        var days = try await store.dailyMetrics(deviceId: "strap-noop", from: "0", to: "9").map(\.day)
        XCTAssertTrue(days.contains("2026-10-20"))

        wear([(1, "Pacific/Pago_Pago"), (utc(20, 10, 30), "Pacific/Kiritimati")])
        _ = try await score(store, now: now)
        days = try await store.dailyMetrics(deviceId: "strap-noop", from: "0", to: "9").map(\.day)
        XCTAssertEqual(days, ["2026-10-18", "2026-10-19", "2026-10-21", "2026-10-22", "2026-10-23"])
        let states = try await store.dayScoreStates(deviceId: "strap-noop")
        XCTAssertNil(states["2026-10-20"])
        let total = try await observed(store).values.reduce(0, +)
        XCTAssertEqual(total, Double(now - utc(18, 11)) / 60, accuracy: 2)
    }

    func testChangedHourFindsATravelDayOfMinutes() {
        // The 20th lasts 30 minutes (23:30 in Honolulu becomes 23:30 the next day on Kiritimati).
        wear([(1, "Pacific/Honolulu"), (utc(20, 9, 30), "Pacific/Kiritimati")])
        XCTAssertTrue(IncrementalScorer.days(readingHour: utc(20, 9) / 3600).contains("2026-10-20"))
    }
}
