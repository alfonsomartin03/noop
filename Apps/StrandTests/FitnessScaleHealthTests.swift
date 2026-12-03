import XCTest
import SwiftUI
import WhoopStore
@testable import StrandAnalytics
@testable import NOOP

/// #115: entered profile values, repository inputs (NOOP rows only, complete load days only) and the Health card states.
@MainActor
final class FitnessScaleHealthTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "fitness-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testFallbacksAreNotEnteredValues() {
        let d = defaults()
        let p = ProfileStore(defaults: d)
        XCTAssertEqual(p.heightCm, 178, "the fallback still drives calories")
        XCTAssertNil(p.enteredHeightCm); XCTAssertNil(p.enteredWeightKg); XCTAssertNil(p.enteredSex)
        XCTAssertNil(p.fitnessProfile().ageYears, "a never-entered age is missing")
        p.heightCm = 170; p.sex = "female"; p.age = 41
        XCTAssertEqual(p.enteredHeightCm, 170); XCTAssertEqual(p.enteredSex, "female")
        XCTAssertNotNil(p.heightUpdatedAt)
        let reloaded = ProfileStore(defaults: d).fitnessProfile()
        XCTAssertEqual(reloaded.heightCm, 170); XCTAssertEqual(reloaded.ageYears, 41); XCTAssertNil(reloaded.weightKg)
    }

    func testBirthDateGivesContinuousAge() throws {
        let p = ProfileStore(defaults: defaults())
        let asOf = Date(timeIntervalSince1970: 1_796_000_000)
        p.birthDate = Calendar.current.date(byAdding: .day, value: -Int(30.5 * 365.2425), to: asOf)
        XCTAssertEqual(try XCTUnwrap(p.fitnessProfile(asOf: asOf).ageYears), 30.5, accuracy: 0.01)
    }

    private func metric(_ day: String, rhr: Int?, hrv: Double?) -> DailyMetric {
        DailyMetric(day: day, totalSleepMin: nil, efficiency: nil, deepMin: nil, remMin: nil, lightMin: nil,
                    disturbances: nil, restingHr: rhr, avgHrv: hrv, recovery: nil, strain: nil, exerciseCount: nil)
    }

    func testRepositoryDaysUseNOOPRowsOnly() async {
        let repo = Repository(deviceId: "fixture", store: try! await WhoopStore.inMemory())
        let day = Repository.dayString(Date().addingTimeInterval(-2 * 86_400))
        repo.estimates = [day: metric(day, rhr: 54, hrv: 61)]
        repo.official = [day: metric(day, rhr: 60, hrv: 40)]
        let days = await repo.fitnessScaleDays()
        XCTAssertEqual(days.count, 1)
        XCTAssertEqual(days.first?.restingHR, 54); XCTAssertEqual(days.first?.rmssd, 61)
        XCTAssertNil(days.first?.calibratedZoneSeconds, "no stored load record")
        XCTAssertNil(days.first?.completeSteps, "steps are deferred by the #114 spec")
    }

    // MARK: Render harness (env-gated, like the other Health renders)

    func testRenderStates() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["NOOP_RENDER_HEALTH"] == "1", "set NOOP_RENDER_HEALTH=1 to render")
        let out = ProcessInfo.processInfo.environment["NOOP_RENDER_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("noop-health-fitness", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        print("HEALTH_RENDER_DIR \(out.path)")
        let asOf = "2026-12-03"
        func nights(_ n: Int, before: String = asOf) -> [FitnessScaleInputs.Day] {
            FitnessScaleInputs.labels(before: before, count: n)!.map {
                .init(day: $0, restingHR: 54, rmssd: 62, calibratedZoneSeconds: [60_000, 3000, 1500, 900, 300, 60])
            }
        }
        let adult = FitnessScaleInputs.Profile(ageYears: 34.2, sex: "female", heightCm: 168, weightKg: 61)
        let states: [(String, FitnessScale.Result?, Bool)] = [
            ("awaiting", FitnessScale.evaluate(days: nights(24), profile: adult, asOfDay: asOf), true),
            ("incomplete", FitnessScale.evaluate(days: nights(24), profile: .init(ageYears: 34, sex: nil, heightCm: nil, weightKg: nil), asOfDay: asOf), true),
            ("collecting", FitnessScale.evaluate(days: nights(6), profile: adult, asOfDay: asOf), true),
            ("stale", FitnessScale.evaluate(days: nights(20, before: "2026-11-25"), profile: adult, asOfDay: asOf), true),
            ("unsupported", FitnessScale.evaluate(days: nights(24), profile: .init(ageYears: 16, sex: "male", heightCm: 170, weightKg: 60), asOfDay: asOf), true),
            ("loading", nil, false),
        ]
        for (name, result, loaded) in states {
            for (width, scheme) in [(1180.0, ColorScheme.light), (760, .dark), (420, .light)] {
                let view = FitnessScaleHeroCard(result: result, loaded: loaded)
                    .padding(20).frame(width: width).background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.colorScheme, scheme)
                let r = ImageRenderer(content: view); r.scale = 2
                let img = try XCTUnwrap(r.nsImage)
                let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(img.tiffRepresentation)))
                try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    .write(to: out.appendingPathComponent("\(name)-\(Int(width))-\(scheme == .dark ? "dark" : "light").png"))
            }
        }
    }
}
