import XCTest
import WhoopProtocol
@testable import StrandAnalytics
@testable import NOOP

/// #113: the profile's display zones, how they persist, and that live/day views follow them while HRmax stays calibrated.
@MainActor
final class CustomZonesTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "custom-zones-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testSaveResetAndPersistence() {
        let d = defaults()
        let p = ProfileStore(defaults: d)
        XCTAssertEqual(p.zoneScheme, .automatic, "new and legacy profiles start automatic")
        XCTAssertNil(p.setCustomZones([100, 120, 140, 160, 180]))
        XCTAssertEqual(ProfileStore(defaults: d).zoneScheme.identity, "zones-display-v1:custom:100,120,140,160,180")

        // An invalid set is refused and the saved one stays.
        XCTAssertEqual(p.setCustomZones([100, 90, 140, 160, 180]), .notIncreasing(zone: 2))
        XCTAssertEqual(ProfileStore(defaults: d).zoneScheme.identity, "zones-display-v1:custom:100,120,140,160,180")

        p.resetZonesToAutomatic()
        XCTAssertEqual(ProfileStore(defaults: d).zoneScheme, .automatic)
    }

    func testCorruptPersistedValueFallsBackToAutomatic() {
        let d = defaults()
        d.set([100, 120, 300, 160, 180], forKey: "profile.hrZoneCutoffs")
        XCTAssertEqual(ProfileStore(defaults: d).zoneScheme, .automatic)
        d.set("nonsense", forKey: "profile.hrZoneCutoffs")
        XCTAssertEqual(ProfileStore(defaults: d).zoneScheme, .automatic)
    }

    func testCustomCutoffsDoNotFollowAgeOrHRmax() {
        let p = ProfileStore(defaults: defaults())
        p.setCustomZones([110, 130, 150, 165, 175])
        let before = p.displayZones().zones.map(\.lower)
        p.age = 60; p.hrMaxOverride = 150
        XCTAssertEqual(p.displayZones().zones.map(\.lower), before)
        XCTAssertEqual(p.hrMax, 150, "the manual max stays its own control")
    }

    func testLiveZoneFollowsScheme() throws {
        let custom = HRZoneScheme.custom(try HRZoneCutoffs([110, 130, 150, 165, 175]))
        XCTAssertEqual(LiveHeartRate.zone(bpm: 150, maxHR: 200), 3)
        XCTAssertEqual(LiveHeartRate.zone(bpm: 150, maxHR: 200, scheme: custom), 3)
        XCTAssertEqual(LiveHeartRate.zone(bpm: 149, maxHR: 200, scheme: custom), 2)
        XCTAssertEqual(LiveHeartRate.zone(bpm: 220, maxHR: 200, scheme: custom), 5)
        XCTAssertEqual(LiveHeartRate.zone(bpm: 109, maxHR: 200, scheme: custom), 0)
    }

    func testDayStatsUseDisplayZonesButKeepCalibratedMax() {
        let p = ProfileStore(defaults: defaults())
        p.hrMaxOverride = 200
        let hr = (0..<600).map { HRSample(ts: 1_800_000_000 + $0, bpm: 150) }
        let auto = DayHRStats(hr: hr, inputs: .init(p), restingHR: nil)
        XCTAssertEqual(auto.inZone.seconds(inZone: 3), 600, accuracy: 1)
        p.setCustomZones([100, 120, 130, 140, 145])
        let custom = DayHRStats(hr: hr, inputs: .init(p), restingHR: nil)
        XCTAssertEqual(custom.inZone.seconds(inZone: 5), 600, accuracy: 1)
        XCTAssertEqual(custom.zoneSet.maxHR, 200)
        XCTAssertEqual(custom.kcal, auto.kcal, "energy uses the calibrated max, not the display zones")
    }
}
