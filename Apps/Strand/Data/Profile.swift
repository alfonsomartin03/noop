import Foundation
import Combine
import StrandAnalytics

/// User profile (age/sex/body metrics/HR-max) persisted in UserDefaults.
/// Powers HR zones, calories and recovery baselines.
@MainActor
// Each property writes itself to UserDefaults in didSet, so there is no separate 'save' step.
final class ProfileStore: ObservableObject {
    @Published var age: Int { didSet { save(age, K.age, changed: age != oldValue) } }
    @Published var sex: String { didSet { save(sex, K.sex, changed: sex != oldValue) } }          // "male" | "female" | "nonbinary"
    @Published var weightKg: Double { didSet { save(weightKg, K.weight, changed: weightKg != oldValue) } }
    @Published var heightCm: Double { didSet { save(heightCm, K.height, changed: heightCm != oldValue) } }

    // MARK: Entered values (#115)
    //
    // The properties above fall back to defaults (30, male, 178 cm, 75 kg) when nothing was ever saved. A value is
    // "entered" only when its key exists; each save also records when (`<key>.updatedAt`). Models that must not run on
    // fallbacks (the Fitness Scale) read these instead.

    /// Not the user's doing: a value taken over from the other device, or an age following its birth date.
    private var automatic = false

    /// Saving a value again unchanged is no edit, unless it is the first time (a default the user confirms).
    private func save(_ value: Any, _ key: String, changed: Bool) {
        let edited = changed || !entered(key)
        d.set(value, forKey: key)
        if edited { stamp(key) }
    }
    private func stamp(_ key: String) {
        guard !automatic else { return }
        let now = Date().timeIntervalSince1970
        d.set(now, forKey: key + ".updatedAt")
        if K.scoring.contains(key) { d.set(now, forKey: K.updated) }
    }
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
    @Published var hrMaxOverride: Int { didSet { save(hrMaxOverride, K.hrMax, changed: hrMaxOverride != oldValue) } }
    /// Display zones (#113): automatic %HRmax bands, or five fixed BPM cutoffs saved together under one key. Only live
    /// zone, zone time, Activity trends and the phone's zone minutes read it; scores keep the calibrated bands.
    @Published private(set) var zoneScheme: HRZoneScheme

    /// Saves a valid set atomically; an invalid one is refused and nothing changes.
    @discardableResult
    func setCustomZones(_ lowerBPM: [Int]) -> HRZoneCutoffs.Invalid? {
        do {
            let c = try HRZoneCutoffs(lowerBPM)
            if zoneScheme != .custom(c) { stamp(K.zones) }
            d.set(c.lowerBPM, forKey: K.zones)
            zoneScheme = .custom(c)
            return nil
        } catch let e as HRZoneCutoffs.Invalid { return e } catch { return nil }
    }

    func resetZonesToAutomatic() {
        if zoneScheme != .automatic { stamp(K.zones) }
        d.removeObject(forKey: K.zones)
        zoneScheme = .automatic
    }

    /// The zones shown for a calibrated HRmax (default: the profile's current one).
    func displayZones(maxHR: Double? = nil) -> HRZoneSet { zoneScheme.zoneSet(maxHR: maxHR ?? Double(hrMax)) }

    /// Optional birth date for functional age and sleep-need eligibility.
    @Published var birthDate: Date? {
        didSet {
            if let b = birthDate { d.set(b.timeIntervalSince1970, forKey: K.birth) } else { d.removeObject(forKey: K.birth) }
            if birthDate != oldValue { stamp(K.birth) }
            syncAgeFromBirthDate()
        }
    }

    /// With a birth date, the whole-year age (zones, Tanaka max HR) follows it instead of being entered separately.
    func syncAgeFromBirthDate(now: Date = Date()) {
        guard let b = birthDate, let years = Calendar.current.dateComponents([.year], from: b, to: now).year,
              (13...100).contains(years), years != age else { return }
        let was = automatic
        automatic = true; defer { automatic = was }   // a birthday is no edit: it must not beat one on the other device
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
        static let updated = "profile.updatedAt"
        /// What scores depend on, shared with the other device.
        static let scoring = [age, sex, weight, height, hrMax, zones, birth]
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

    // MARK: Shared with the other device

    /// Unix seconds of the last edit that scores depend on; 0 = never. A profile from before this stamp existed counts from
    /// its newest dated value, and one without dates still beats untouched defaults.
    private var scoringUpdatedAt: Double {
        if let t = d.object(forKey: K.updated) as? Double { return t }
        let dated = K.scoring.compactMap { d.object(forKey: $0 + ".updatedAt") as? Double }.max()
        return dated ?? (K.scoring.contains(where: entered) ? 1 : 0)
    }
    /// The user set it, or removed it on purpose (then only its date is left).
    private func decided(_ key: String) -> Bool { entered(key) || d.object(forKey: key + ".updatedAt") != nil }

    /// The values scores depend on, as this device has them.
    var scoringProfile: ScoringProfile {
        var cutoffs: [Int]?
        if case .custom(let c) = zoneScheme { cutoffs = c.lowerBPM }
        return ScoringProfile(age: age, sex: sex, weightKg: weightKg, heightCm: heightCm, hrMaxOverride: hrMaxOverride,
                              zoneCutoffs: cutoffs, birthDate: birthDate?.timeIntervalSince1970,
                              ageEntered: sleepNeedAge != nil, updatedAt: scoringUpdatedAt,
                              entered: K.scoring.filter(decided))
    }

    /// Takes over the other device's profile when it was edited later, keeping its date, so the two settle on one. A value
    /// nobody entered there never replaces one entered here; the mix is then a moment newer and goes back to the other
    /// device once. Returns whether anything was taken over.
    @discardableResult
    func adopt(_ p: ScoringProfile) -> Bool {
        guard p.updatedAt > scoringUpdatedAt else { return false }
        // From an app that doesn't say which values were entered: whatever differs from the defaults was.
        let base = ScoringProfile()
        let theirs = Set(p.entered ?? [p.sex != base.sex ? K.sex : nil, p.weightKg != base.weightKg ? K.weight : nil,
                                       p.heightCm != base.heightCm ? K.height : nil, p.hrMaxOverride != 0 ? K.hrMax : nil,
                                       p.zoneCutoffs != nil ? K.zones : nil, p.birthDate != nil ? K.birth : nil,
                                       p.ageEntered && p.birthDate == nil ? K.age : nil].compactMap { $0 })
        let kept = K.scoring.contains { decided($0) && !theirs.contains($0) }
        let stampedAt = kept ? p.updatedAt + 0.001 : p.updatedAt
        automatic = true; defer { automatic = false }
        for key in theirs {
            switch key {
            case K.age: age = p.age
            case K.sex: sex = p.sex
            case K.weight: weightKg = p.weightKg
            case K.height: heightCm = p.heightCm
            case K.hrMax: hrMaxOverride = p.hrMaxOverride
            case K.zones: if let z = p.zoneCutoffs { setCustomZones(z) } else { resetZonesToAutomatic() }
            case K.birth: birthDate = p.birthDate.map { Date(timeIntervalSince1970: $0) }
            default: continue   // a value this version doesn't know
            }
            d.set(p.updatedAt, forKey: key + ".updatedAt")
        }
        syncAgeFromBirthDate()   // whichever order age and birth date came in
        d.set(stampedAt, forKey: K.updated)
        return true
    }

    /// Tanaka estimate unless overridden.
    // 0 means 'not overridden': fall back to the Tanaka age formula.
    var hrMax: Int { hrMaxOverride > 0 ? hrMaxOverride : Int((208 - 0.7 * Double(age)).rounded()) }
}
