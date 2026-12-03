import Foundation
import Combine
import StrandAnalytics

/// User profile (age/sex/body metrics/HR-max) persisted in UserDefaults.
/// Powers HR zones, calories and recovery baselines.
@MainActor
// Each property writes itself to UserDefaults in didSet, so there is no separate 'save' step.
final class ProfileStore: ObservableObject {
    @Published var age: Int { didSet { d.set(age, forKey: K.age); stamp(K.age) } }
    @Published var sex: String { didSet { d.set(sex, forKey: K.sex); stamp(K.sex) } }          // "male" | "female" | "nonbinary"
    @Published var weightKg: Double { didSet { d.set(weightKg, forKey: K.weight); stamp(K.weight) } }
    @Published var heightCm: Double { didSet { d.set(heightCm, forKey: K.height); stamp(K.height) } }

    // MARK: Entered values (#115)
    //
    // The properties above fall back to defaults (30, male, 178 cm, 75 kg) when nothing was ever saved. A value is
    // "entered" only when its key exists; each save also records when (`<key>.updatedAt`). Models that must not run on
    // fallbacks (the Fitness Scale) read these instead.

    private func stamp(_ key: String) { d.set(Date().timeIntervalSince1970, forKey: key + ".updatedAt") }
    private func entered(_ key: String) -> Bool { d.object(forKey: key) != nil }
    func updatedAt(_ key: String) -> Date? { (d.object(forKey: key + ".updatedAt") as? Double).map { Date(timeIntervalSince1970: $0) } }

    var enteredSex: String? { entered(K.sex) ? sex : nil }
    var enteredHeightCm: Double? { entered(K.height) ? heightCm : nil }
    var enteredWeightKg: Double? { entered(K.weight) ? weightKg : nil }
    var sexUpdatedAt: Date? { updatedAt(K.sex) }
    var heightUpdatedAt: Date? { updatedAt(K.height) }
    var weightUpdatedAt: Date? { updatedAt(K.weight) }

    /// Fitness Scale profile on `asOf`: continuous age from a birth date, else a declared age; only entered values.
    func fitnessProfile(asOf: Date = Date()) -> FitnessScaleInputs.Profile {
        let years = birthDate.flatMap { FunctionalAge.chronologicalAge(birth: $0, asOf: asOf) } ?? (entered(K.age) ? Double(age) : nil)
        return .init(ageYears: years, sex: enteredSex, heightCm: enteredHeightCm, weightKg: enteredWeightKg)
    }
    /// 0 = auto-estimate from age.
    @Published var hrMaxOverride: Int { didSet { d.set(hrMaxOverride, forKey: K.hrMax) } }
    /// Display zones (#113): automatic %HRmax bands, or five fixed BPM cutoffs saved together under one key. Only live
    /// zone, zone time, Activity trends and the phone's zone minutes read it; scores keep the calibrated bands.
    @Published private(set) var zoneScheme: HRZoneScheme

    /// Saves a valid set atomically; an invalid one is refused and nothing changes.
    @discardableResult
    func setCustomZones(_ lowerBPM: [Int]) -> HRZoneCutoffs.Invalid? {
        do {
            let c = try HRZoneCutoffs(lowerBPM)
            d.set(c.lowerBPM, forKey: K.zones)
            zoneScheme = .custom(c)
            return nil
        } catch let e as HRZoneCutoffs.Invalid { return e } catch { return nil }
    }

    func resetZonesToAutomatic() {
        d.removeObject(forKey: K.zones)
        zoneScheme = .automatic
    }

    /// The zones shown for a calibrated HRmax (default: the profile's current one).
    func displayZones(maxHR: Double? = nil) -> HRZoneSet { zoneScheme.zoneSet(maxHR: maxHR ?? Double(hrMax)) }

    /// Optional birth date for functional age and sleep-need eligibility.
    @Published var birthDate: Date? {
        didSet {
            if let b = birthDate { d.set(b.timeIntervalSince1970, forKey: K.birth) } else { d.removeObject(forKey: K.birth) }
            syncAgeFromBirthDate()
        }
    }

    /// With a birth date, the whole-year age (zones, Tanaka max HR) follows it instead of being entered separately.
    func syncAgeFromBirthDate(now: Date = Date()) {
        guard let b = birthDate, let years = Calendar.current.dateComponents([.year], from: b, to: now).year,
              (13...100).contains(years), years != age else { return }
        age = years
    }

    /// Uses the declared profile age when present. A new profile's default HR age is only a fallback.
    var sleepNeedAge: Int? {
        if let birthDate { return Calendar.current.dateComponents([.year], from: birthDate, to: Date()).year }
        return d.object(forKey: K.age) == nil ? nil : age
    }

    /// Optional measured VO₂max (ml/kg/min) with its test method and date; used only by the functional-age model (#49).
    /// NOOP's HR-ratio estimate is never stored here.
    @Published var measuredVO2: Double? {
        didSet { if let v = measuredVO2 { d.set(v, forKey: K.vo2) } else { d.removeObject(forKey: K.vo2) } }
    }
    @Published var measuredVO2Method: String { didSet { d.set(measuredVO2Method, forKey: K.vo2Method) } }
    @Published var measuredVO2Date: Date { didSet { d.set(measuredVO2Date.timeIntervalSince1970, forKey: K.vo2Date) } }


    private let d: UserDefaults
    private enum K {
        static let age = "profile.age", sex = "profile.sex", weight = "profile.weightKg"
        static let height = "profile.heightCm", hrMax = "profile.hrMaxOverride", birth = "profile.birthDate"
        static let zones = "profile.hrZoneCutoffs"
        static let vo2 = "profile.vo2max", vo2Method = "profile.vo2maxMethod", vo2Date = "profile.vo2maxDate"
    }

    /// `defaults` is for render tests (a throwaway suite); the app uses `.standard`.
    init(defaults: UserDefaults = .standard) {
        d = defaults
        age = d.object(forKey: K.age) as? Int ?? 30
        sex = d.string(forKey: K.sex) ?? "male"
        weightKg = d.object(forKey: K.weight) as? Double ?? 75
        heightCm = d.object(forKey: K.height) as? Double ?? 178
        hrMaxOverride = d.object(forKey: K.hrMax) as? Int ?? 0
        zoneScheme = HRZoneScheme(persisted: d.array(forKey: K.zones))
        birthDate = (d.object(forKey: K.birth) as? Double).map { Date(timeIntervalSince1970: $0) }
        measuredVO2 = d.object(forKey: K.vo2) as? Double
        measuredVO2Method = d.string(forKey: K.vo2Method) ?? "Lab test (CPET)"
        measuredVO2Date = (d.object(forKey: K.vo2Date) as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
        syncAgeFromBirthDate()   // a birthday since the last launch moves the age on
    }

    /// Tanaka estimate unless overridden.
    // 0 means 'not overridden': fall back to the Tanaka age formula.
    var hrMax: Int { hrMaxOverride > 0 ? hrMaxOverride : Int((208 - 0.7 * Double(age)).rounded()) }
}
