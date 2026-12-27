import XCTest
import StrandAnalytics
@testable import NOOP

/// The iPhone and the Mac score with one profile: the later edit wins, and a default nobody entered never does.
@MainActor
final class ProfileAdoptionTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "ProfileAdoptionTests." + UUID().uuidString
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    func testUntouchedDefaultsLoseToAnyEntry() {
        let fresh = ProfileStore(defaults: defaults()), used = ProfileStore(defaults: defaults())
        XCTAssertEqual(fresh.scoringProfile.updatedAt, 0); XCTAssertFalse(fresh.scoringProfile.ageEntered)
        used.age = 44; used.sex = "female"
        XCTAssertFalse(used.adopt(fresh.scoringProfile))
        XCTAssertTrue(fresh.adopt(used.scoringProfile))
        XCTAssertEqual(fresh.sleepNeedAge, 44); XCTAssertEqual(fresh.enteredSex, "female")
        XCTAssertNil(fresh.enteredWeightKg, "nobody entered a weight on either device"); XCTAssertNil(fresh.enteredHeightCm)
        XCTAssertEqual(fresh.scoringProfile, used.scoringProfile, "same values, same date")
        XCTAssertFalse(used.adopt(fresh.scoringProfile)); XCTAssertFalse(fresh.adopt(used.scoringProfile))
    }

    func testTheNewestOfTwoEnteredProfilesWinsWithEveryValue() {
        let a = ProfileStore(defaults: defaults()), b = ProfileStore(defaults: defaults())
        for p in [a, b] { p.age = 40; p.sex = "male"; p.weightKg = 80; p.heightCm = 180; p.hrMaxOverride = 180; p.setCustomZones([100, 120, 140, 160, 180]) }
        b.weightKg = 82; b.hrMaxOverride = 0; b.resetZonesToAutomatic()
        b.birthDate = Calendar.current.date(byAdding: .day, value: -Int(35.5 * 365.25), to: Date())
        XCTAssertFalse(b.adopt(a.scoringProfile))
        XCTAssertTrue(a.adopt(b.scoringProfile))
        XCTAssertEqual(a.scoringProfile, b.scoringProfile)
        XCTAssertEqual(a.weightKg, 82); XCTAssertEqual(a.hrMaxOverride, 0); XCTAssertEqual(a.zoneScheme, .automatic); XCTAssertEqual(a.age, 35)
        b.birthDate = nil
        XCTAssertTrue(a.adopt(b.scoringProfile)); XCTAssertNil(a.birthDate, "a removal travels too")
    }

    /// A new phone where only the weight was typed must not reset the Mac's age and sex. The mix goes back once, then rests.
    func testANewPhoneKeepsWhatOnlyTheMacKnows() {
        let macDefaults = defaults()
        let mac = ProfileStore(defaults: macDefaults), phone = ProfileStore(defaults: defaults())
        mac.age = 52; mac.sex = "female"; mac.weightKg = 60
        phone.weightKg = 62
        XCTAssertTrue(mac.adopt(phone.scoringProfile))
        XCTAssertEqual(mac.age, 52); XCTAssertEqual(mac.sex, "female"); XCTAssertEqual(mac.weightKg, 62)
        XCTAssertTrue(phone.adopt(mac.scoringProfile))
        XCTAssertEqual(phone.scoringProfile, mac.scoringProfile); XCTAssertEqual(phone.sleepNeedAge, 52)
        XCTAssertFalse(mac.adopt(phone.scoringProfile))
        XCTAssertEqual(ProfileStore(defaults: macDefaults).scoringProfile, mac.scoringProfile, "kept across launches")
    }

    func testProfilesFromBeforeTheSharedDateCountFromTheirNewestValue() {
        let dated = defaults(), undated = defaults()
        dated.set(41, forKey: "profile.age"); dated.set(500.0, forKey: "profile.age.updatedAt")
        dated.set(70.0, forKey: "profile.weightKg"); dated.set(900.0, forKey: "profile.weightKg.updatedAt")
        undated.set(185, forKey: "profile.hrMaxOverride")
        XCTAssertEqual(ProfileStore(defaults: dated).scoringProfile.updatedAt, 900)
        let old = ProfileStore(defaults: undated).scoringProfile
        XCTAssertGreaterThan(old.updatedAt, 0); XCTAssertLessThan(old.updatedAt, 500)
    }

    func testBirthdaysAndRepeatedValuesAreNoEdits() {
        let d = defaults()
        let p = ProfileStore(defaults: d)
        p.birthDate = Calendar.current.date(byAdding: .year, value: -40, to: Date())
        let before = p.scoringProfile.updatedAt
        XCTAssertGreaterThan(before, 0)
        p.syncAgeFromBirthDate(now: Calendar.current.date(byAdding: .year, value: 1, to: Date())!)
        XCTAssertEqual(p.age, 41); XCTAssertEqual(p.scoringProfile.updatedAt, before)
        let age = p.age; p.age = age
        XCTAssertEqual(p.scoringProfile.updatedAt, before)
        XCTAssertEqual(ProfileStore(defaults: d).scoringProfile.updatedAt, before, "a launch is no edit")
    }
}
