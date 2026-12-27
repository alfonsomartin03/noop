import StrandDesign
import StrandSync
import SwiftUI

/// Where the first run stands, across launches (`SetupFlow` decides, `PhoneSetupGate` shows).
enum PhoneSetup {
    static let doneKey = "noop.setup.done", stepKey = "noop.setup.step"

    /// Started and not finished: permissions other than the current step's must wait.
    static var isRunning: Bool {
        let d = UserDefaults.standard
        return !d.bool(forKey: doneKey) && d.string(forKey: stepKey).flatMap(SetupStep.init) != nil
    }

    static func decide(finished: Bool, saved: String, scoresKnown: Bool, hasScores: Bool) -> SetupFlow.Decision {
        SetupFlow.decide(finished: finished, saved: SetupStep(rawValue: saved), strapDecided: BluetoothChoice.stored() != .undecided,
                         scoresKnown: scoresKnown, hasScores: hasScores)
    }
}

/// The app, or the first run in its place until it is finished. Doesn't watch the scores itself, so they never redraw it.
struct PhoneSetupGate<Content: View>: View {
    @AppStorage(PhoneSetup.doneKey) private var finished = false
    @AppStorage(PhoneSetup.stepKey) private var saved = ""
    @State private var demoClosed = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        // Made-up or copied data is no new iPhone.
        if PhoneOffline.on || LaunchMode.fixtureStore != nil {
            if let demo = Self.demoStep, !demoClosed { PhoneSetupView(step: demo, moved: { _ in }, finished: { demoClosed = true }) } else { content() }
        } else {
            switch PhoneSetup.decide(finished: finished, saved: saved, scoresKnown: false, hasScores: false) {
            case .hide:
                content().onAppear { if !finished { finished = true } }   // this iPhone was set up before the first run existed
            case .show(let step):
                PhoneSetupView(step: step, moved: { saved = $0.rawValue }, finished: { finished = true })
            case .wait:
                PhoneSetupLookup { d in
                    if d == .hide { finished = true } else { saved = SetupStep.welcome.rawValue }
                }
            }
        }
    }

    /// `-noop.demo.setup welcome|strap|connect|profile|notifications|mac|done`
    private static var demoStep: SetupStep? {
        #if DEBUG
        PhoneDemo.on ? UserDefaults.standard.string(forKey: "noop.demo.setup").flatMap(SetupStep.init) : nil
        #else
        nil
        #endif
    }
}

/// A moment's wait for the scores, to tell a new user from one who already has some.
private struct PhoneSetupLookup: View {
    let decided: (SetupFlow.Decision) -> Void
    @EnvironmentObject private var board: PhoneScoreboard

    var body: some View {
        PhoneBackdrop(tint: StrandPalette.accent).onChange(of: board.loaded, initial: true) { _, loaded in
            guard loaded else { return }
            decided(PhoneSetup.decide(finished: false, saved: "", scoresKnown: true, hasScores: !board.index.isEmpty))
        }
    }
}

/// The first run: one decision per step. Everything in it can be done or changed later in Settings.
struct PhoneSetupView: View {
    @State var step: SetupStep
    let moved: (SetupStep) -> Void
    let finished: () -> Void
    @EnvironmentObject private var collector: PhoneCollector
    @EnvironmentObject private var profile: ProfileStore
    @EnvironmentObject private var sync: PhoneSyncModel
    @Environment(\.openURL) private var openURL
    @State private var notices = PhoneNotices.notAsked
    @State private var person = PhoneSetupBody()
    @State private var typing = false

    var body: some View {
        VStack(spacing: 0) {
            top
            ScrollView {
                VStack(alignment: .leading, spacing: 18) { page }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 24)
            }
            .id(step)   // each step starts at its top
            .scrollBounceBehavior(.basedOnSize)
            if !typing { buttons }   // the keyboard leaves room for the fields only
        }
        .background(PhoneBackdrop(tint: StrandPalette.accent))
        .tint(StrandPalette.accentInk)
        .modifier(PhoneNoticesWatch(state: $notices))
        .modifier(PhonePairingCode())
        .modifier(PhoneKeyboardDone())
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in typing = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in typing = false }
        .onAppear { if person.isEmpty { person = PhoneSetupBody(profile) } }
    }

    private func go(_ to: SetupStep?) {
        guard let to else { finished(); return }
        withAnimation(StrandMotion.respecting(StrandMotion.gentle)) { step = to }
        moved(to)
        AccessibilityNotification.ScreenChanged().post()
    }

    // MARK: frame

    private var top: some View {
        HStack(spacing: 12) {
            Button { go(step.previous) } label: { Image(systemName: "chevron.left").font(.headline).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Back").opacity(step.previous == nil ? 0 : 1).disabled(step.previous == nil)
            ProgressView(value: Double(step.number), total: Double(SetupStep.allCases.count)).tint(StrandPalette.accent)
                .accessibilityLabel("Setup").accessibilityValue("Step \(step.number) of \(SetupStep.allCases.count)")
            Text("\(step.number) of \(SetupStep.allCases.count)").font(.footnote.monospacedDigit()).foregroundStyle(StrandPalette.textSecondary)
                .lineLimit(1).fixedSize().dynamicTypeSize(...DynamicTypeSize.xxLarge).frame(minWidth: 44).accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
    }

    private var buttons: some View {
        let b = main
        return VStack(spacing: 4) {
            PhoneMainButton(b.title, busy: step == .mac && sync.busy, action: b.action).disabled(!b.enabled)
            if let skip = b.skip {
                Button(skip) { go(step.next) }.font(.body.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 8)
    }

    /// The step's one decision, and how to pass on it.
    private var main: (title: String, skip: String?, enabled: Bool, action: () -> Void) {
        let on = { go(step.next) }
        switch step {
        case .welcome: return ("Get started", nil, true, on)
        case .strap: return ("Continue", nil, true, on)
        case .connect:
            return collector.facts.active ? ("Continue", nil, true, on) : ("Connect strap", "Connect later", true, { collector.start() })
        case .profile:
            return ("Save and continue", "Not now", person.canSave, { person.save(to: profile); on() })
        case .notifications:
            return notices == .allowed ? ("Continue", nil, true, on)
                : (notices == .notAsked ? "Allow notifications" : "Open iOS Settings", "Not now", true, { PhoneNoticesButton.act(notices, openURL) })
        case .mac:
            return sync.macs.isEmpty ? ("Pair with Mac", "Not now", !sync.busy, { Task { await sync.pair() } }) : ("Continue", nil, true, on)
        case .done: return ("Open NOOP", nil, true, finished)
        }
    }

    // MARK: steps

    @ViewBuilder private var page: some View {
        switch step {
        case .welcome:
            heading("NOOP", "Your WHOOP strap, without the cloud", "Sleep, recovery and strain, worked out on this iPhone.")
            VStack(alignment: .leading, spacing: 18) {
                point("moon.stars.fill", StrandPalette.lavender, "Each morning", "How you slept and how recovered you are.")
                point("flame.fill", StrandPalette.metricAmber, "During the day", "Your heart rate, strain and workouts.")
                point("alarm.fill", StrandPalette.accent, "At night", "When to go to bed, and an alarm on your wrist.")
                point("lock.fill", StrandPalette.statusPositive, "Only yours", "Your data stays on this iPhone and, if you like, your own Mac.")
            }
            .phoneCard()
        case .strap:
            heading(nil, "Your strap moves to this iPhone", "It talks to one device at a time. From now on that is this iPhone.")
            VStack(alignment: .leading, spacing: 18) {
                point("iphone", StrandPalette.accent, "This iPhone takes over", "It collects your data, rings your alarms and warns you when the strap's battery is low.")
                point("laptopcomputer", StrandPalette.lavender, "The strap leaves your Mac",
                      "If NOOP on your Mac uses the strap, turn on companion mode there: Settings ▸ Sync & data ▸ iPhone sync. The Mac then gets everything from this iPhone.")
                point("xmark.app", StrandPalette.metricRose, "The WHOOP app can't use it too", "Turn it off or remove it first.")
            }
            .phoneCard()
        case .connect:
            PhoneStrapStatus(inSetup: true).phoneCard()
            if collector.facts.active, !collector.facts.ready {
                Text("You can continue. NOOP keeps looking meanwhile.").font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
            }
        case .profile:
            heading(nil, "About you", "Your scores, heart-rate zones and sleep need depend on these four.")
            VStack(alignment: .leading, spacing: 10) {
                PhoneNumberField(label: "Age", unit: "years", kind: .age, text: $person.age)
                Divider()
                PhoneSetupSex(sex: $person.sex)
                Divider()
                PhoneNumberField(label: "Weight", unit: "kg", kind: .weight, text: $person.weight)
                Divider()
                PhoneNumberField(label: "Height", unit: "cm", kind: .height, text: $person.height)
            }
            .phoneCard()
            Text("They stay on this iPhone and your own Mac.").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
        case .notifications:
            heading("bell.badge.fill", notices == .allowed ? "Notifications are on" : "Let alarms make a sound",
                    "Your strap buzzes to wake you. With notifications this iPhone sounds too, and tells you when the strap needs charging.")
            if notices == .denied {
                StrandNotice(symbol: "bell.slash", title: "Notifications are off for NOOP", message: "Turn them on in iOS Settings, then come back here.",
                             tint: StrandPalette.statusWarning)
            }
        case .mac:
            if let mac = sync.macs.first {
                heading("checkmark.circle.fill", "Paired with \(mac.name)", "Your data goes there by itself whenever both are on the same network.")
            } else {
                heading("laptopcomputer", "Keep everything on your Mac", "Optional. This iPhone keeps the last 10 days; NOOP on a Mac keeps them all. Your scores work without it.")
                PhoneMacSteps().phoneCard()
                if let m = sync.notice { StrandNotice(symbol: "info.circle", title: "Not paired yet", message: m) }
            }
        case .done: donePage
        }
    }

    @ViewBuilder private var donePage: some View {
        let strap = collector.facts, missing = profile.phoneMissing
        heading("checkmark.circle.fill", strap.active ? "You're set" : "Almost there",
                strap.active ? "Wear your strap to bed. Your first scores appear in the morning and get better over the next few nights."
                    : "Your scores start once your strap is connected. Connect it under Settings ▸ Strap.")
        VStack(alignment: .leading, spacing: 14) {
            result(strap.active, strap.ready ? "Strap connected" : strap.active ? "Looking for your strap" : "Strap not connected", "Settings ▸ Strap")
            result(missing.isEmpty, missing.isEmpty ? "About you" : "Missing: \(missing.formatted(.list(type: .and)))", "Settings ▸ Profile")
            result(notices == .allowed, notices == .allowed ? "Notifications on" : "Notifications off", "Settings ▸ Notifications")
            result(!sync.macs.isEmpty, sync.macs.first.map { "Paired with \($0.name)" } ?? "No Mac, optional", "Settings ▸ Your Mac")
        }
        .phoneCard()
    }

    // MARK: pieces

    private func heading(_ symbol: String?, _ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if symbol == "NOOP" {
                Text("NOOP").font(.headline).foregroundStyle(StrandPalette.accentInk)
            } else if let symbol {
                Image(systemName: symbol).font(.largeTitle).foregroundStyle(StrandPalette.accentInk).accessibilityHidden(true)
            }
            Text(title).font(.largeTitle.bold()).foregroundStyle(StrandPalette.textPrimary).accessibilityAddTraits(.isHeader)
            Text(text).font(.body).foregroundStyle(StrandPalette.textSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func point(_ symbol: String, _ tint: Color, _ title: String, _ text: String) -> some View {
        PhoneSetupLine(symbol: symbol, tint: StrandPalette.ink(tint), title: title, text: text)
    }

    /// What was skipped says where to find it.
    private func result(_ done: Bool, _ title: String, _ place: String) -> some View {
        PhoneSetupLine(symbol: done ? "checkmark.circle.fill" : "circle.dashed", tint: done ? StrandPalette.statusPositiveInk : StrandPalette.textTertiary,
                       title: title, text: done ? nil : "Later under \(place)")
    }
}

private struct PhoneSetupLine: View {
    let symbol: String, tint: Color, title: String, text: String?
    @ScaledMetric(relativeTo: .headline) private var width: CGFloat = 28
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            Image(systemName: symbol).font(.headline).foregroundStyle(tint).frame(minWidth: width).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(StrandPalette.textPrimary)
                if let text { Text(text).font(.subheadline).foregroundStyle(StrandPalette.textSecondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PhoneSetupSex: View {
    @Binding var sex: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
        layout {
            Text("Sex")
            if !typeSize.isAccessibilitySize { Spacer() }
            Picker("Sex", selection: $sex) {
                if sex == nil { Text("Choose").tag(String?.none) }
                ForEach(ProfileStore.phoneSexes, id: \.tag) { Text($0.name).tag(String?.some($0.tag)) }
            }
            .labelsHidden().padding(.horizontal, -12)   // the menu's own margin
        }
        .frame(minHeight: 32)
    }
}

/// What was typed at "About you". Only values that were really entered are saved; the rest stay unknown.
private struct PhoneSetupBody: Equatable {
    var age = "", weight = "", height = "", sex: String?

    init() {}
    @MainActor init(_ p: ProfileStore) {
        func text(_ v: Double?) -> String { v?.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) ?? "" }
        age = p.sleepNeedAge.map(String.init) ?? ""; weight = text(p.enteredWeightKg); height = text(p.enteredHeightCm); sex = p.enteredSex
    }

    var isEmpty: Bool { self == PhoneSetupBody() }
    var canSave: Bool {
        !isEmpty && [(BodyValue.age, age), (.weight, weight), (.height, height)].allSatisfy { $1.isEmpty || $0.parse($1) != nil }
    }

    @MainActor func save(to p: ProfileStore) {
        // A birth date (from the Mac) decides the age by itself.
        if p.birthDate == nil, let v = BodyValue.age.parse(age) { p.age = Int(v) }
        if let sex { p.sex = sex }
        if let v = BodyValue.weight.parse(weight) { p.weightKg = v }
        if let v = BodyValue.height.parse(height) { p.heightCm = v }
    }
}
