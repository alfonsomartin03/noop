import StrandAnalytics
import StrandDesign
import StrandSync
import SwiftUI

extension ProfileStore {
    /// What scores need and nobody entered yet.
    var phoneMissing: [String] {
        [sleepNeedAge == nil ? "age" : nil, enteredSex == nil ? "sex" : nil, enteredWeightKg == nil ? "weight" : nil,
         enteredHeightCm == nil ? "height" : nil].compactMap { $0 }
    }
    static let phoneSexes = [(name: "Male", tag: "male"), (name: "Female", tag: "female"), (name: "Non-binary", tag: "nonbinary")]
}

/// The numbers the scores depend on, in the Mac's words (Settings ▸ Profile). Either device may edit them; the newest edit
/// wins at the next sync. Pushed from Settings.
struct PhoneProfileView: View {
    @EnvironmentObject private var profile: ProfileStore

    var body: some View {
        let missing = profile.phoneMissing
        Form {
            Section {
                ageRows
                Picker("Sex", selection: Binding(get: { profile.enteredSex }, set: { if let s = $0 { profile.sex = s } })) {
                    if profile.enteredSex == nil { Text("Choose").tag(String?.none) }
                    ForEach(ProfileStore.phoneSexes, id: \.tag) { Text($0.name).tag(String?.some($0.tag)) }
                }
                PhoneSavedNumber(label: "Weight", unit: "kg", kind: .weight, value: profile.enteredWeightKg, assumed: profile.weightKg) { profile.weightKg = $0 }
                PhoneSavedNumber(label: "Height", unit: "cm", kind: .height, value: profile.enteredHeightCm, assumed: profile.heightCm) { profile.heightCm = $0 }
                if missing.contains(where: { $0 != "sex" }) { Button("The grey values are right", action: confirm) }
            } header: { Text("Body") } footer: {
                Text(missing.isEmpty ? "Your scores use these. A change reaches your Mac with the next sync."
                     : "Your scores need these. Until you enter them, they assume \(assumed)\(profile.sleepNeedAge == nil ? ", and your sleep need isn't estimated" : "").")
            }
            Section {
                Stepper(value: Binding(get: { profile.hrMax }, set: { profile.hrMaxOverride = $0 }), in: 100...230) {
                    LabeledContent("Max heart rate", value: "\(profile.hrMax) bpm")
                }
                if profile.hrMaxOverride > 0 { Button("Use estimate") { profile.hrMaxOverride = 0 } }
                NavigationLink {
                    Form { PhoneZoneSection(profile: profile) }.navigationTitle("Heart-rate zones").navigationBarTitleDisplayMode(.inline)
                } label: { LabeledContent("Heart-rate zones", value: profile.zoneScheme.isCustom ? "Custom" : "Automatic") }
            } header: { Text("Heart rate") } footer: {
                Text(profile.hrMaxOverride > 0 ? "Max heart rate set by you." : "Max heart rate is estimated from your age. Change it only if you measured it.")
            }
        }
        .navigationTitle("Profile").navigationBarTitleDisplayMode(.inline)
        .modifier(PhoneKeyboardDone())
    }

    @ViewBuilder private var ageRows: some View {
        if let b = profile.birthDate {
            DatePicker("Birth date", selection: Binding(get: { b }, set: { profile.birthDate = $0 }), in: ...Date(), displayedComponents: .date)
            LabeledContent("Age", value: "\(profile.age) years")
            Button("Remove birth date") { profile.birthDate = nil }
        } else {
            PhoneSavedNumber(label: "Age", unit: "years", kind: .age, value: profile.sleepNeedAge.map(Double.init), assumed: Double(profile.age)) { profile.age = Int($0) }
            Button("Use birth date instead") { profile.birthDate = Calendar.current.date(byAdding: .year, value: -profile.age, to: Date()) }
        }
    }

    private var assumed: String {
        let sex = profile.enteredSex == nil ? ProfileStore.phoneSexes.first { $0.tag == profile.sex }?.name.lowercased() : nil
        return [profile.phoneMissing == ["sex"] ? nil : "the grey values", sex].compactMap { $0 }.joined(separator: " and ")
    }

    /// The grey numbers, not the sex: that one isn't shown as a value. Setting a value marks it as entered, also when it stays the same.
    private func confirm() {
        if profile.sleepNeedAge == nil { let v = profile.age; profile.age = v }
        if profile.enteredWeightKg == nil { let v = profile.weightKg; profile.weightKg = v }
        if profile.enteredHeightCm == nil { let v = profile.heightCm; profile.heightCm = v }
    }
}

/// A number to type: name, field, unit; says the range once what is typed can't be right.
struct PhoneNumberField: View {
    let label: String, unit: String, kind: BodyValue
    @Binding var text: String
    var prompt = "–"
    /// While typing, "17" isn't wrong yet.
    @FocusState private var typing: Bool
    var ended: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(label)
                TextField(label, text: $text, prompt: Text(prompt)).multilineTextAlignment(.trailing).monospacedDigit()
                    .keyboardType(kind == .weight ? .decimalPad : .numberPad).focused($typing).frame(minWidth: 50)
                    .accessibilityLabel("\(label), \(unit)")
                Text(unit).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .contentShape(Rectangle()).onTapGesture { typing = true }
            if !typing, !text.isEmpty, kind.parse(text) == nil {
                Text("Enter \(Int(kind.range.lowerBound)) to \(Int(kind.range.upperBound)) \(unit).").font(.footnote).foregroundStyle(StrandPalette.statusCriticalInk)
            }
        }
        .frame(minHeight: 32)
        .onChange(of: typing) { _, on in if !on { ended() } }
        .onDisappear { if typing { ended() } }
    }
}

/// A profile value: saved when the field is left, since half of "178" is a number too.
private struct PhoneSavedNumber: View {
    let label: String, unit: String, kind: BodyValue
    let value: Double?, assumed: Double
    let save: (Double) -> Void
    @State private var text = ""

    var body: some View {
        PhoneNumberField(label: label, unit: unit, kind: kind, text: $text, prompt: Self.text(assumed)) {
            if let v = kind.parse(text), v != value { save(v) } else if text.isEmpty { text = value.map(Self.text) ?? "" }
        }
        .onAppear { text = value.map(Self.text) ?? "" }
        .onChange(of: value) { _, v in text = v.map(Self.text) ?? "" }
    }

    static func text(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) }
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
        } footer: {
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
