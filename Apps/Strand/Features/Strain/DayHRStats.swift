import StrandAnalytics
import WhoopProtocol

/// One day of heart-rate samples, summarised. The maths is shared with the iPhone: see `DayHeartStats`.
typealias DayHRStats = DayHeartStats

extension DayHeartStats.Inputs {
    @MainActor init(_ profile: ProfileStore) {
        self.init(age: Double(profile.age), maxHROverride: profile.hrMaxOverride > 0 ? Double(profile.hrMaxOverride) : nil,
                  body: UserProfile(weightKg: profile.weightKg, heightCm: profile.heightCm, age: Double(profile.age), sex: profile.sex),
                  scheme: profile.zoneScheme)
    }
}

extension DayHeartStats {
    /// Off the main actor: a day is ~86,000 samples.
    @MainActor
    static func build(hr: [HRSample], profile: ProfileStore, restingHR: Int?, maxHR: Double? = nil) async -> DayHeartStats {
        let inputs = Inputs(profile)
        return await Task.detached(priority: .userInitiated) {
            DayHeartStats(hr: hr, inputs: inputs, restingHR: restingHR, maxHR: maxHR)
        }.value
    }
}
