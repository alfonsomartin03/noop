import XCTest
@testable import StrandAnalytics
import WhoopProtocol
import WhoopStore

/// Custom display zones (#113): validation, boundaries, persistence fallback, re-bucketing, and that scores never move.
final class HRZoneSchemeTests: XCTestCase {
    private let cutoffs = [100, 120, 140, 160, 180]

    func testValidationRejectsBadSets() {
        XCTAssertThrowsError(try HRZoneCutoffs([100, 120, 140, 160])) { XCTAssertEqual($0 as? HRZoneCutoffs.Invalid, .count(4)) }
        XCTAssertThrowsError(try HRZoneCutoffs([39, 120, 140, 160, 180])) {
            XCTAssertEqual($0 as? HRZoneCutoffs.Invalid, .outOfRange(zone: 1, bpm: 39))
        }
        XCTAssertThrowsError(try HRZoneCutoffs([100, 120, 140, 160, 241])) {
            XCTAssertEqual($0 as? HRZoneCutoffs.Invalid, .outOfRange(zone: 5, bpm: 241))
        }
        XCTAssertThrowsError(try HRZoneCutoffs([100, 120, 120, 160, 180])) {
            XCTAssertEqual($0 as? HRZoneCutoffs.Invalid, .notIncreasing(zone: 3))
        }
        XCTAssertNoThrow(try HRZoneCutoffs([40, 41, 42, 43, 240]))
    }

    func testExactCutoffIsHigherZoneAndZone5IsOpenEnded() throws {
        let set = try HRZoneCutoffs(cutoffs).zoneSet(maxHR: 175)
        XCTAssertEqual(set.zoneNumber(forBPM: 99), 0)
        XCTAssertEqual(set.zoneNumber(forBPM: 100), 1)
        XCTAssertEqual(set.zoneNumber(forBPM: 119), 1)
        XCTAssertEqual(set.zoneNumber(forBPM: 120), 2)
        XCTAssertEqual(set.zoneNumber(forBPM: 180), 5)
        XCTAssertEqual(set.zoneNumber(forBPM: 230), 5, "above HRmax stays in Zone 5")
        XCTAssertEqual(set.zones[4].upper, 181, "label edge above a cutoff higher than HRmax")
        XCTAssertEqual(set.source, "custom")
    }

    func testCustomCutoffsIgnoreHRmax() throws {
        let c = try HRZoneCutoffs(cutoffs)
        XCTAssertEqual(c.zoneSet(maxHR: 170).zones.map(\.lower), c.zoneSet(maxHR: 200).zones.map(\.lower))
    }

    func testPersistedValuesFallBackToAutomatic() {
        XCTAssertEqual(HRZoneScheme(persisted: nil), .automatic)
        XCTAssertEqual(HRZoneScheme(persisted: [100, 120]), .automatic)
        XCTAssertEqual(HRZoneScheme(persisted: [100, 120, 110, 160, 180]), .automatic)
        XCTAssertEqual(HRZoneScheme(persisted: [100, 120, 140.5, 160, 180]), .automatic)
        XCTAssertEqual(HRZoneScheme(persisted: [100, 120, "x", 160, 180]), .automatic)
        XCTAssertEqual(HRZoneScheme(persisted: ["100", "120", "140", "160", "180"]).isCustom, true)
        XCTAssertEqual(HRZoneScheme(persisted: [100, 120, 140.0, 160, 180]).identity, "zones-display-v1:custom:100,120,140,160,180")
        XCTAssertEqual(HRZoneScheme.automatic.identity, "zones-display-v1:auto")
    }

    func testAutomaticStartingPointMatchesBands() {
        XCTAssertEqual(HRZoneCutoffs.automatic(maxHR: 200), [100, 120, 140, 160, 180])
        XCTAssertEqual(HRZoneCutoffs.automatic(maxHR: 187), [94, 112, 131, 150, 168])
    }

    private func dayRecord(bpms: [(bpm: Int, seconds: Int)], hrMax: Double = 200) -> DayLoadRecord {
        let t0 = 1_793_577_600
        var ts = t0 + 3600
        var hr: [HRSample] = []
        for p in bpms { for _ in 0..<p.seconds { hr.append(HRSample(ts: ts, bpm: p.bpm)); ts += 1 } }
        let cal = HRCalibration.resolve(declaredMax: hrMax, age: 30, declaredResting: 55)
        return DayLoadRecord.compute(day: "d", span: TimeSpan(t0, t0 + 86_400), support: SupportedHR(raw: hr), sessions: [],
                                     calibration: cal, quality: HRQuality.cleanWithReport(hr).1)
    }

    func testHistogramReproducesStoredSplitUnderAutomaticZones() throws {
        let rec = dayRecord(bpms: [(90, 600), (110, 600), (130, 600), (150, 600), (170, 600), (195, 600), (205, 300)])
        let summary = try XCTUnwrap(rec.summary)
        let set = HRZoneScheme.automatic.zoneSet(maxHR: try XCTUnwrap(rec.calibration.hrMax))
        XCTAssertEqual(summary.zoneSeconds(in: set), summary.zoneSeconds)
        XCTAssertEqual(summary.bpmHistogram?.totalSeconds, summary.observedS)
    }

    func testCustomZonesRebucketWithoutChangingLoad() throws {
        let rec = dayRecord(bpms: [(110, 600), (130, 600), (150, 600)])
        let summary = try XCTUnwrap(rec.summary)
        let custom = HRZoneScheme.custom(try HRZoneCutoffs([105, 125, 145, 165, 185]))
        let split = try XCTUnwrap(summary.zoneSeconds(in: custom.zoneSet(maxHR: 200)))
        // 110 → Z1, 130 → Z2, 150 → Z3 (custom); automatic for HRmax 200 has 110 → Z1, 130 → Z2, 150 → Z3 too, so move one:
        XCTAssertEqual(split[1] + split[2] + split[3], summary.observedS)
        let shifted = HRZoneScheme.custom(try HRZoneCutoffs([115, 125, 135, 145, 155]))
        let s2 = try XCTUnwrap(summary.zoneSeconds(in: shifted.zoneSet(maxHR: 200)))
        XCTAssertEqual(s2[0], 600); XCTAssertEqual(s2[2], 600); XCTAssertEqual(s2[4], 600)
        // Scores are computed from the calibrated bands only: the record (load, index, split) is the same object either way.
        XCTAssertEqual(rec.summary?.zoneLoad, summary.zoneLoad)
        let again = dayRecord(bpms: [(110, 600), (130, 600), (150, 600)])
        XCTAssertEqual(again.strainIndex, rec.strainIndex)
        XCTAssertEqual(again.summary?.zoneSeconds, summary.zoneSeconds)
    }

    func testTrendTotalsUseSchemeAndReportUnavailableDays() throws {
        let rec = dayRecord(bpms: [(150, 1200)])
        var json = try XCTUnwrap(rec.row).payload
        // A record scored before histograms existed.
        json = json.replacingOccurrences(of: #""bpmHistogram":\{[^}]*\},"#, with: "", options: .regularExpression)
        XCTAssertFalse(json.contains("bpmHistogram"))
        let legacyRow = LoadRecordRow(day: "e", scope: LoadRecordRow.dayScope, startTs: 0, algorithmVersion: "old",
                                      payload: json.replacingOccurrences(of: #""day":"d""#, with: #""day":"e""#))
        let legacy = try XCTUnwrap(DayLoadRecord(row: legacyRow))
        XCTAssertNil(legacy.summary?.bpmHistogram)

        let auto = ZoneTotals.sum([rec, legacy])
        XCTAssertEqual(auto.days, 2); XCTAssertEqual(auto.unavailableDays, 0)

        let custom = ZoneTotals.sum([rec, legacy], scheme: .custom(try HRZoneCutoffs([100, 120, 140, 145, 190])))
        XCTAssertEqual(custom.days, 1)
        XCTAssertEqual(custom.unavailableDays, 1)
        XCTAssertEqual(custom.seconds[3], rec.summary!.observedS, "150 bpm is Zone 4 under these cutoffs")
    }
}
