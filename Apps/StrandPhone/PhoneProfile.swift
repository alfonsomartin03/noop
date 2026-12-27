import StrandAnalytics
import StrandDesign
import SwiftUI

/// The numbers the scores depend on, in the Mac's words (Settings ▸ Profile). Either device may edit them; the newest edit
/// wins at the next sync. Pushed from Settings.
struct PhoneProfileView: View {
    @EnvironmentObject private var profile: ProfileStore

    /// What the scores assume because it was never entered.
    private var assumed: [String] {
        [profile.sleepNeedAge == nil ? "age \(profile.age)" : nil,
         profile.enteredSex == nil ? Self.sexes.first { $0.tag == profile.sex }?.name.lowercased() : nil,
         profile.enteredWeightKg == nil ? "\(weight) kg" : nil,
         profile.enteredHeightCm == nil ? "\(height) cm" : nil].compactMap { $0 }
    }
    private var weight: String { profile.weightKg.formatted(.number.precision(.fractionLength(1))) }
    private var height: String { profile.heightCm.formatted(.number.precision(.fractionLength(0))) }
    private static let sexes = [(name: "Male", tag: "male"), (name: "Female", tag: "female"), (name: "Non-binary", tag: "nonbinary")]

    var body: some View {
        Form {
            if !assumed.isEmpty {
                Section {
                    Label("You haven't entered everything. Until you do, your scores assume \(assumed.formatted(.list(type: .and))).\(profile.sleepNeedAge == nil ? " Sleep need isn't estimated without your age." : "")",
                          systemImage: "person.fill.questionmark").font(.footnote)
                    Button("These are right for me", action: confirm)
                }
            }
            Section {
                ageRows
                Picker("Sex", selection: $profile.sex) { ForEach(Self.sexes, id: \.tag) { Text($0.name).tag($0.tag) } }
                Stepper(value: $profile.weightKg, in: 30...250, step: 0.5) { LabeledContent("Weight", value: "\(weight) kg") }
                Stepper(value: $profile.heightCm, in: 120...230, step: 1) { LabeledContent("Height", value: "\(height) cm") }
            } header: { Text("Body") } footer: {
                Text("These power heart-rate zones, calorie estimates and recovery baselines. A change reaches your Mac with the next sync.")
            }
            Section {
                Stepper(value: Binding(get: { profile.hrMax }, set: { profile.hrMaxOverride = $0 }), in: 100...230) {
                    LabeledContent("Max heart rate", value: "\(profile.hrMax) bpm")
                }
                if profile.hrMaxOverride > 0 { Button("Use estimate") { profile.hrMaxOverride = 0 } }
            } footer: { Text(profile.hrMaxOverride > 0 ? "Set by you" : "Estimated from age (Tanaka)") }
            PhoneZoneSection(profile: profile)
        }
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var ageRows: some View {
        if let b = profile.birthDate {
            DatePicker("Birth date", selection: Binding(get: { b }, set: { profile.birthDate = $0 }), in: ...Date(), displayedComponents: .date)
            LabeledContent("Age", value: "\(profile.age) years")
            Button("Remove birth date") { profile.birthDate = nil }
        } else {
            Stepper(value: $profile.age, in: 13...100) { LabeledContent("Age", value: "\(profile.age) years") }
            Button("Add birth date") { profile.birthDate = Calendar.current.date(byAdding: .year, value: -profile.age, to: Date()) }
        }
    }

    /// Setting a value marks it as entered, also when it stays the same.
    private func confirm() {
        if profile.sleepNeedAge == nil { let v = profile.age; profile.age = v }
        if profile.enteredSex == nil { let v = profile.sex; profile.sex = v }
        if profile.enteredWeightKg == nil { let v = profile.weightKg; profile.weightKg = v }
        if profile.enteredHeightCm == nil { let v = profile.heightCm; profile.heightCm = v }
    }
}

/// Automatic %HRmax bands, or five cutoffs of the wearer's own; saved only as a valid set.
private struct PhoneZoneSection: View {
    @ObservedObject var profile: ProfileStore
    /// Lower cutoffs being edited; nil while not editing.
    @State private var draft: [Int]?

    private var saved: [Int]? { if case .custom(let c) = profile.zoneScheme { return c.lowerBPM } else { return nil } }
    private var automatic: [Int] { HRZoneCutoffs.automatic(maxHR: Double(profile.hrMax)) }

    var body: some View {
        let cutoffs = draft ?? saved ?? automatic
        Section {
            Picker("Zones", selection: Binding(get: { profile.zoneScheme.isCustom || draft != nil }, set: { custom in
                if custom { draft = saved ?? automatic } else { draft = nil; profile.resetZonesToAutomatic() }
            })) {
                Text("Automatic").tag(false)
                Text("Custom").tag(true)
            }
            .pickerStyle(.segmented)
            ForEach(0..<5, id: \.self) { i in
                if draft != nil {
                    Stepper(value: Binding(get: { draft?[i] ?? cutoffs[i] }, set: { draft?[i] = $0 }), in: HRZoneCutoffs.acceptedBPM) {
                        zone(i, cutoffs)
                    }
                } else { zone(i, cutoffs) }
            }
            if let draft {
                if let p = Self.problem(draft) { Text(p).font(.footnote).foregroundStyle(StrandPalette.statusCriticalInk) }
                Button("Save") { if profile.setCustomZones(draft) == nil { self.draft = nil } }
                    .disabled(Self.problem(draft) != nil || draft == saved)
                Button("Start from automatic") { self.draft = automatic }
                Button("Cancel", role: .cancel) { self.draft = nil }
            } else if profile.zoneScheme.isCustom {
                Button("Edit") { draft = saved }
            }
        } header: { Text("Heart-rate zones") } footer: {
            Text("Used for zone colours and zone time. Strain, load and sleep need always use the bands from max heart rate.")
        }
    }

    private func zone(_ i: Int, _ c: [Int]) -> some View {
        LabeledContent {
            Text(i == 4 ? "\(c[4])+ bpm" : c[i + 1] > c[i] ? "\(c[i])–\(c[i + 1] - 1) bpm" : "\(c[i]) bpm").monospacedDigit()
        } label: {
            Label { Text("Zone \(i + 1)") } icon: { Image(systemName: "circle.fill").foregroundStyle(StrandPalette.hrZoneColor(i + 1)) }
        }
    }

    private static func problem(_ cutoffs: [Int]) -> String? {
        do { _ = try HRZoneCutoffs(cutoffs); return nil }
        catch HRZoneCutoffs.Invalid.notIncreasing(let z) { return "Zone \(z) must start above Zone \(z - 1)." }
        catch HRZoneCutoffs.Invalid.outOfRange(let z, _) {
            return "Zone \(z) must be \(HRZoneCutoffs.acceptedBPM.lowerBound)–\(HRZoneCutoffs.acceptedBPM.upperBound) bpm."
        }
        catch { return "Five increasing values are needed." }
    }
}
