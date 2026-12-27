import StrandAnalytics
import StrandDesign
import SwiftUI
import UserNotifications
import WhoopStore

// Body stress (docs/STRESS.md): the card, its sheet, the alert and the breathing screen.

/// The kept days' stress levels, the alert switch and what was alerted. Computed after each scoring run; views only read it.
@MainActor
final class PhoneStressModel: ObservableObject {
    /// An alert that was sent. Stays on this iPhone.
    struct Alert: Codable, Equatable {
        let at: Int
        /// "Was this right?"
        var right: Bool?
        /// The user closed the question.
        var closed: Bool?
    }

    nonisolated static let noticePrefix = "noop.stress."
    private static let onKey = "noop.stress.alerts", alertsKey = "noop.stress.sent"

    @Published private(set) var days: [String: StressAnalyzer.Day] = [:]
    @Published private(set) var loaded = false
    @Published private(set) var alertsOn: Bool
    @Published private(set) var alerts: [Alert] = []
    /// iOS doesn't let NOOP show notifications.
    @Published private(set) var noticesBlocked = false
    /// Alerts wait until the usual sleep times are known.
    @Published private(set) var knowsNight = true
    /// Set by a tapped notification, also before any screen exists.
    @Published var openBreathing = false

    private let openStore: () async throws -> WhoopStore
    private let defaults = UserDefaults.standard
    private var updating = false

    init(openStore: @escaping () async throws -> WhoopStore) {
        self.openStore = openStore
        alertsOn = defaults.bool(forKey: Self.onKey)
        alerts = defaults.data(forKey: Self.alertsKey).flatMap { try? JSONDecoder().decode([Alert].self, from: $0) } ?? []
        #if DEBUG
        if PhoneDemo.on { showDemo() }
        #endif
        checkPermission()
    }

    // MARK: after a scoring run

    /// Measures what is new and alerts when it should. Away from the main thread; `onDuty` = the strap reports here.
    func update(onDuty: Bool) async {
        guard !PhoneOffline.on, !updating else { return }
        updating = true
        defer { updating = false }
        do {
            let store = try await openStore(), now = Int(Date().timeIntervalSince1970)
            let r = try await Task.detached(priority: .utility) {
                try await DeviceStress.run(store: store, rawId: PhoneScoringModel.rawId, now: now)
            }.value
            let next = Dictionary(r.days.map { ($0.day, $0) }) { $1 }
            if next != days { days = next }
            if knowsNight != (r.quiet != nil) { knowsNight = r.quiet != nil }
            loaded = true
            if onDuty { await alertIfDue(r) }
        } catch {
            PhoneDiagnostics.shared.log(.scoring, .error, "body stress could not be calculated: \(error.localizedDescription)")
        }
    }

    private func alertIfDue(_ r: DeviceStress.Result) async {
        guard alertsOn else { return }
        guard await permitted() else {
            noticesBlocked = true
            PhoneDiagnostics.shared.log(.scoring, .warning, "stress alerts are on, but notifications are off for NOOP")
            return
        }
        noticesBlocked = false
        // Read the clock again: the calculation can have been suspended for a long time in between.
        let now = Int(Date().timeIntervalSince1970), zones = ZoneTimeline.shared
        let decision = StressAlert.decide(readings: r.days.suffix(2).flatMap(\.readings), now: now, enabled: alertsOn, quiet: r.quiet,
                                          alerted: alerts.map(\.at), minuteOfDay: zones.minuteOfDay, dayOf: zones.dayString)
        guard case .alert = decision else { return }
        // Saved first: if iOS ends the app now, one alert is lost rather than sent twice.
        alerts = Array((alerts + [Alert(at: now)]).suffix(50))
        save()
        let c = UNMutableNotificationContent()
        c.title = "Your body stress is raised"
        c.body = "Your heart rate has been higher and your HRV lower than usual for you while still. Want to take a minute to breathe?"
        c.sound = .default
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "\(Self.noticePrefix)\(now)", content: c, trigger: nil))
            PhoneDiagnostics.shared.log(.scoring, .info, "stress alert sent")
        } catch {
            PhoneDiagnostics.shared.log(.scoring, .error, "stress alert could not be shown: \(error.localizedDescription)")
        }
    }

    // MARK: choices

    func setAlerts(_ on: Bool) {
        alertsOn = on
        if !PhoneOffline.on { defaults.set(on, forKey: Self.onKey) }
        guard on, !PhoneOffline.on else { return }
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            noticesBlocked = await !permitted()
        }
    }

    /// The newest measured level counts as "now" for this long: the strap reports every 10 to 15 minutes.
    static let nowS = 1200
    /// The newest measured window is high and recent. Today only.
    var isHighNow: Bool {
        guard let last = days[PhoneDays.today]?.readings.last(where: { $0.level != nil }) else { return false }
        return last.level == .high && PhoneClock.now.timeIntervalSince1970 - Double(last.end) < Double(Self.nowS)
    }

    /// The newest alert still waiting for an answer, for a day.
    var question: Alert? {
        alerts.last.flatMap { $0.right == nil && $0.closed != true && PhoneClock.now.timeIntervalSince1970 - Double($0.at) < 86_400 ? $0 : nil }
    }

    /// nil closes the question without an answer.
    func answer(_ alert: Alert, right: Bool?) {
        guard let i = alerts.firstIndex(where: { $0.at == alert.at }) else { return }
        if let right { alerts[i].right = right } else { alerts[i].closed = true }
        save()
    }

    func checkPermission() {
        guard alertsOn, !PhoneOffline.on else { return }
        Task { noticesBlocked = await !permitted() }
    }

    private func save() {
        guard !PhoneOffline.on, let d = try? JSONEncoder().encode(alerts) else { return }
        defaults.set(d, forKey: Self.alertsKey)
    }

    private func permitted() async -> Bool {
        let s = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return s == .authorized || s == .provisional
    }

    #if DEBUG
    /// Made-up days: `-noop.demo.stress high|asked|building|calm|empty|rough`, plus `-noop.demo.stressAlerts YES`.
    private func showDemo() {
        let kind = defaults.string(forKey: "noop.demo.stress") ?? "calm", now = Int(PhoneClock.now.timeIntervalSince1970), zones = ZoneTimeline.shared
        loaded = true
        alertsOn = defaults.bool(forKey: "noop.demo.stressAlerts")
        alerts = kind == "asked" || kind == "high" && alertsOn ? [Alert(at: now - 900)] : []
        guard kind != "empty" else { return }
        var t = now
        for back in 0..<PhoneRetention.days {
            let day = zones.dayString(t)
            guard let r = zones.dayRange(day) else { break }
            var rows: [StressAnalyzer.Reading] = []
            let wake = r.from + 7 * 3600, end = min(r.to, now) / 300 * 300
            for start in stride(from: r.from, to: max(end, r.from), by: 300) {
                let i = (start - r.from) / 300, recent = back == 0 && start >= end - 1500
                func gap(_ g: StressAnalyzer.Gap) { rows.append(.init(start: start, day: day, gap: g)) }
                if start < wake + 1800 { gap(.asleep); continue }
                if !recent, (i / 5 + back) % 3 == 0 || i % 17 == 0 { gap(.moving); continue }
                if kind == "building" { gap(.noBaseline); continue }
                var z = 0.9 * sin(Double(i) / 9 + Double(back)) - 0.1
                if kind == "rough", back == 0 { z += 1.3 }
                if recent { z = kind == "high" ? 1.9 : -0.2 }
                rows.append(.init(start: start, day: day, zHR: z, zHRV: z))
            }
            days[day] = .init(day: day, readings: rows, progress: kind == "building" ? .init(days: max(0, 3 - back), windows: 40) : .init(days: 14, windows: 300))
            t = r.from - 1
        }
    }
    #endif
}

/// Opens the breathing screen after a tapped notification, also when it started the app.
struct PhoneStressRoute: ViewModifier {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var stress: PhoneStressModel
    func body(content: Content) -> some View {
        content.onReceive(stress.$openBreathing) { open in
            guard open else { return }
            // Published before it is set, and a sheet can't be changed while the first screen is being built.
            DispatchQueue.main.async { stress.openBreathing = false; nav.sheet = .breathe }
        }
    }
}

// MARK: - looks

private extension StressAnalyzer.Level {
    var name: String { switch self { case .calm: "Calm"; case .usual: "Usual"; case .raised: "Raised"; case .high: "High" } }
    var tint: Color {
        switch self {
        case .calm: StrandPalette.sleepREM
        case .usual: StrandPalette.accent
        case .raised: StrandPalette.metricAmber
        case .high: StrandPalette.sleepAwake
        }
    }
    /// Share of the chart's height: the level shows without its color too.
    var height: CGFloat { [0.28, 0.5, 0.75, 1][rawValue] }
    var meaning: String {
        switch self {
        case .calm: "Heart rate lower and HRV higher than your usual."
        case .usual: "About what is normal for you when still."
        case .raised: "Somewhat above your usual."
        case .high: "Clearly above your usual."
        }
    }
}

/// What the card and sheet say about a day, prepared from its readings.
private struct StressSummary {
    let isToday: Bool, day: StressAnalyzer.Day?
    let title: String, detail: String
    /// `detail` for the small card.
    let short: String
    let tint: Color

    init(_ label: String, _ day: StressAnalyzer.Day?, now: Int = Int(PhoneClock.now.timeIntervalSince1970)) {
        isToday = label == PhoneDays.today; self.day = day
        func clock(_ ts: Int) -> String { Date(timeIntervalSince1970: TimeInterval(ts)).formatted(date: .omitted, time: .shortened) }
        let scored = day?.readings.filter { $0.level != nil } ?? []
        guard let day, day.progress.ready else {
            let days = day?.progress.days ?? 0, most = StressAnalyzer.minBaselineDays
            title = "Building your baseline"
            detail = days < most ? "\(days) of \(most) days. NOOP first learns what is normal for you."
                : "Almost there: NOOP needs a few more still moments."
            short = days < most ? "\(days) of \(most) days" : "Almost there"
            tint = StrandPalette.scoreMissing
            return
        }
        guard let last = scored.last, let level = last.level else {
            title = isToday ? "Not measured yet" : "Not measured"
            detail = "NOOP measures when you are awake and still."
            short = "Measures while you are still"
            tint = StrandPalette.scoreMissing
            return
        }
        let high = scored.filter { $0.level == .high }.count * StressAnalyzer.windowS / 60
        if isToday {
            title = level.name; tint = level.tint
            detail = now - last.end < PhoneStressModel.nowS ? "Now, compared with your usual" : "At \(clock(last.end)), when last measured"
            // The hour stays in view: an old level must not read as the present one.
            short = (now - last.end < PhoneStressModel.nowS ? "Now" : "At \(clock(last.end))") + (day.runsHigh ? ", high most of today" : "")
        } else {
            // Past days: the level with the most measured time.
            let most = StressAnalyzer.Level.allCases.max { a, b in scored.filter { $0.level == a }.count < scored.filter { $0.level == b }.count } ?? level
            title = "Mostly \(most.name.lowercased())"; tint = most.tint
            detail = high == 0 ? "No high body stress measured" : "High for \(PhoneFormat.hm(Double(high))) of the measured time"
            short = high == 0 ? "None of it high" : "High for \(PhoneFormat.hm(Double(high)))"
        }
    }
}

/// Bars for a stretch of a day: taller and warmer = higher; a dot = not measured.
private struct StressBars: View {
    let day: StressAnalyzer.Day
    let from: Int, to: Int, slotS: Int

    private struct Slot { var level: StressAnalyzer.Level?, asleep = false, past = false }

    private var slots: [Slot] {
        var out = [Slot](repeating: Slot(), count: max(1, (to - from) / slotS)), z = [[Double]](repeating: [], count: out.count)
        for x in day.readings where x.start >= from {
            let i = (x.start - from) / slotS
            guard i < out.count else { continue }
            out[i].past = true
            if let v = x.z { z[i].append(v) } else if x.gap == .asleep { out[i].asleep = true }
        }
        for i in out.indices where !z[i].isEmpty { let s = z[i].sorted(); out[i].level = .init(z: s[s.count / 2]) }
        return out
    }

    var body: some View {
        let slots = slots
        Canvas { ctx, size in
            let step = size.width / CGFloat(slots.count), w = max(1.5, step - 1)
            for (i, s) in slots.enumerated() where s.past {
                let x = CGFloat(i) * step
                if let l = s.level {
                    let h = size.height * l.height
                    ctx.fill(Path(roundedRect: CGRect(x: x, y: size.height - h, width: w, height: h), cornerRadius: w / 2), with: .color(StrandPalette.ink(l.tint)))
                } else {
                    let color = s.asleep ? StrandPalette.sleepDeep.opacity(0.35) : StrandPalette.textTertiary.opacity(0.55)
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: size.height - 2.5, width: min(w, 2.5), height: 2.5)), with: .color(color))
                }
            }
        }
    }
}

/// The small card's mark: the last 12 hours of today, or a whole past day, in half hours. The words beside it say the level.
private struct StressMark: View {
    let day: StressAnalyzer.Day
    var body: some View {
        let r = ZoneTimeline.shared.dayRange(day.day) ?? (from: day.readings.first?.start ?? 0, to: day.readings.last?.end ?? 0)
        // On the half hour, so the bars don't regroup with every reading.
        let end = min(r.to, (Int(PhoneClock.now.timeIntervalSince1970) / 1800 + 1) * 1800), today = day.day == PhoneDays.today
        StressBars(day: day, from: today ? end - 12 * 3600 : r.from, to: today ? end : r.to, slotS: today ? 1800 : 3600)
            .frame(width: 104, height: 26).accessibilityHidden(true)
    }
}

/// How many of the days a baseline needs are there.
private struct StressBaselineMark: View {
    let days: Int
    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<StressAnalyzer.minBaselineDays, id: \.self) { i in
                Circle().fill(i < days ? StrandPalette.accent : StrandPalette.textTertiary.opacity(0.3)).frame(width: 8, height: 8)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The day from midnight to midnight in 15-minute columns.
private struct StressTimeline: View {
    let day: StressAnalyzer.Day
    var height: CGFloat = 56

    private var range: (from: Int, to: Int) {
        ZoneTimeline.shared.dayRange(day.day) ?? ((day.readings.first?.start ?? 0), (day.readings.last?.end ?? 0))
    }

    var body: some View {
        let r = range
        VStack(spacing: 4) {
            StressBars(day: day, from: r.from, to: r.to, slotS: 900).frame(height: height)
            HStack {
                ForEach([0, 6, 12, 18, 24], id: \.self) { h in
                    Text(hour(h, r)).frame(maxWidth: .infinity, alignment: h == 0 ? .leading : h == 24 ? .trailing : .center)
                }
            }
            .font(.caption2.monospacedDigit()).foregroundStyle(StrandPalette.textTertiary)
        }
        .accessibilityElement().accessibilityLabel("Body stress through the day").accessibilityValue(spoken)
    }

    private func hour(_ h: Int, _ r: (from: Int, to: Int)) -> String {
        // A day of 23 or 25 hours keeps honest labels: they come from the clock at that point.
        let ts = h == 24 ? r.to : r.from + (r.to - r.from) * h / 24
        return ZoneTimeline.shared.clock(ts)
    }

    private var spoken: String {
        let parts = StressAnalyzer.Level.allCases.reversed().compactMap { l -> String? in
            let n = day.readings.filter { $0.level == l }.count * StressAnalyzer.windowS / 60
            return n == 0 ? nil : "\(l.name) \(n) minutes"
        }
        return parts.isEmpty ? "Nothing measured" : parts.joined(separator: ", ") + ". The rest was not measured."
    }
}

// MARK: - card

/// Body stress of `day` in one row; the sheet behind it holds the timeline, its legend and the alerts. The card grows only
/// for an action or an answer, one at a time. Needs `PhoneNav` and `PhoneStressModel` around it.
struct PhoneStressCard: View {
    let day: String
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var stress: PhoneStressModel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let d = stress.days[day], isToday = day == PhoneDays.today
        // An older day without readings has nothing to say.
        if stress.loaded, isToday || d?.readings.contains(where: { $0.level != nil }) == true {
            let s = StressSummary(day, d), ready = d?.progress.ready == true
            VStack(alignment: .leading, spacing: 10) {
                Button { nav.sheet = .stress } label: {
                    PhoneCompactRow(symbol: "waveform.path", tint: StrandPalette.accent, title: "Body stress", value: s.title,
                                    valueTint: ready ? StrandPalette.scoreInk(s.tint) : StrandPalette.textPrimary, detail: s.short) {
                        if !ready { StressBaselineMark(days: d?.progress.days ?? 0) }
                        else if let d, d.readings.contains(where: { $0.level != nil }) { StressMark(day: d) }
                    }
                }
                .buttonStyle(PhonePressStyle()).accessibilityHint("Shows the day and what it means")
                if isToday { extra }
            }
            .phoneCard(padding: 12)
        }
    }

    @ViewBuilder private var extra: some View {
        if stress.isHighNow {
            Button { nav.sheet = .breathe } label: { Label("Breathe for 2 minutes", systemImage: "wind").frame(maxWidth: .infinity, minHeight: 30) }
                .buttonStyle(.borderedProminent).tint(StrandPalette.accent)
        } else if let q = stress.question {
            let layout = typeSize.phoneStacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            Divider().overlay(StrandPalette.hairline)
            layout {
                Text("Alert at \(PhoneFormat.when(Date(timeIntervalSince1970: TimeInterval(q.at)))): was this right?")
                    .font(.footnote).foregroundStyle(StrandPalette.textSecondary).frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 4) {
                    answer("Yes", "Yes, the alert was right") { stress.answer(q, right: true) }
                    answer("No", "No, the alert was wrong") { stress.answer(q, right: false) }
                    Button { stress.answer(q, right: nil) } label: {
                        Image(systemName: "xmark").font(.caption.bold()).foregroundStyle(StrandPalette.textTertiary)
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Close the question")
                }
            }
        } else if stress.alertsOn, stress.noticesBlocked {
            Text("Alerts are on, but notifications are off for NOOP in iOS Settings.").font(.footnote).foregroundStyle(StrandPalette.statusWarningInk)
        }
    }

    private func answer(_ text: String, _ spoken: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(text).font(.footnote.weight(.semibold)).foregroundStyle(StrandPalette.accentInk)
                .padding(.horizontal, 14).frame(minHeight: 32).background(StrandPalette.accent.opacity(0.14), in: Capsule())
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(spoken)
    }
}

// MARK: - switch

/// The alert switch with what it needs to work; used in the sheet and in Settings.
struct PhoneStressAlertToggle: View {
    @EnvironmentObject private var stress: PhoneStressModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        Toggle("Alert me when it stays high", isOn: Binding(get: { stress.alertsOn }, set: { stress.setAlerts($0) }))
            .tint(StrandPalette.accent)
        if stress.alertsOn, stress.noticesBlocked {
            Button("Allow notifications in iOS Settings") { URL(string: UIApplication.openNotificationSettingsURLString).map { openURL($0) } }
                .font(.footnote)
        } else if stress.alertsOn, !stress.knowsNight {
            Text("Alerts start once NOOP knows your usual sleep times, after 5 nights.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    static let note = "At most twice a day, and not around your usual sleep. An alert comes about 20 to 40 minutes after your body stress rises, "
        + "because your strap reports every 10 minutes at best. While it is on, NOOP downloads from your strap more often, which uses some of its battery."
}

struct PhoneStressSettingsSection: View {
    @EnvironmentObject private var stress: PhoneStressModel
    var body: some View {
        Section { PhoneStressAlertToggle() } header: { Text("Body stress") } footer: { Text(PhoneStressAlertToggle.note) }
            .onAppear { stress.checkPermission() }
    }
}

// MARK: - sheet

struct PhoneStressSheet: View {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var stress: PhoneStressModel
    @Environment(\.dismiss) private var dismiss
    @State private var breathing = false

    var body: some View {
        let label = nav.stressDay(nav.active(board.index)), d = stress.days[label], s = StressSummary(label, d)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        PhoneCardHeader(title: PhoneFormat.dayTitle(label), symbol: "waveform.path", tint: StrandPalette.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title).font(.title2.bold()).foregroundStyle(d?.progress.ready == true ? StrandPalette.scoreInk(s.tint) : StrandPalette.textPrimary)
                            Text(s.detail).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
                        }
                        if let d, d.progress.ready {
                            StressTimeline(day: d, height: 96)
                            HStack(spacing: 5) {
                                Circle().fill(StrandPalette.textTertiary).frame(width: 4, height: 4)
                                Text("Dots: not measured, because you were moving or asleep").font(.caption).foregroundStyle(StrandPalette.textTertiary)
                            }
                            .accessibilityHidden(true)
                            if d.runsHigh {
                                Text(label == PhoneDays.today ? "Your body has run higher than usual most of today." : "Your body ran higher than usual most of this day.")
                                    .font(.footnote).foregroundStyle(StrandPalette.statusWarningInk)
                            }
                            times(d)
                        }
                        Button { breathing = true } label: { Label("Breathe", systemImage: "wind").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).controlSize(.large).tint(StrandPalette.accent)
                    }
                    .phoneCard()
                    VStack(alignment: .leading, spacing: 8) {
                        if !stress.alertsOn {
                            PhoneCardHeader(title: "Want a nudge to relax?", symbol: "bell.badge.fill", tint: StrandPalette.accent)
                        }
                        PhoneStressAlertToggle().font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
                        Text(PhoneStressAlertToggle.note).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
                    }
                    .phoneCard()
                    text("What it measures", "ruler.fill",
                         ["While you are awake and still, NOOP compares your heart rate and its beat-to-beat variation (HRV) with your own still moments of the last 14 days.",
                          "A higher heart rate and lower HRV than usual mean that your body is more activated."])
                    text("What it can't tell", "questionmark.circle.fill",
                         ["Whether you feel stressed, or whether it is bad. Excitement, caffeine, alcohol, illness, heat or a meal can look the same.",
                          "Anything while you move: the strap can't read your beats well enough then. NOOP also leaves out 2 hours after a workout and half an hour after sleep.",
                          "It is an estimate, not a medical measurement."])
                }
                .padding(16)
            }
            .background(PhoneBackdrop(tint: StrandPalette.accent))
            .navigationTitle("Body stress").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear { stress.checkPermission() }
        .fullScreenCover(isPresented: $breathing) { PhoneBreatheView() }
    }

    private func times(_ d: StressAnalyzer.Day) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(StressAnalyzer.Level.allCases.reversed(), id: \.self) { l in
                let n = d.readings.filter { $0.level == l }.count * StressAnalyzer.windowS / 60
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(StrandPalette.ink(l.tint)).frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(l.name).font(.footnote.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
                        Text(l.meaning).font(.caption).foregroundStyle(StrandPalette.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Text(n == 0 ? "—" : PhoneFormat.hm(Double(n))).font(.footnote.monospacedDigit()).foregroundStyle(StrandPalette.textPrimary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func text(_ title: String, _ symbol: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PhoneCardHeader(title: title, symbol: symbol, tint: StrandPalette.accent)
            ForEach(lines, id: \.self) { Text($0).font(.footnote).foregroundStyle(StrandPalette.textSecondary) }
        }
        .phoneCard()
    }
}

// MARK: - breathing

/// Slow breathing at six breaths a minute: five seconds in, five out.
struct PhoneBreatheView: View {
    private static let phaseS = 5
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var minutes = 2
    /// Phases done; nil = not started.
    @State private var step: Int?
    @State private var finished = false
    @State private var large = false

    private var phases: Int { minutes * 60 / Self.phaseS }
    private var inhale: Bool { (step ?? 0) % 2 == 0 }
    private var cue: String { finished ? "Well done" : step == nil ? "Ready?" : inhale ? "Breathe in" : "Breathe out" }

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Spacer(minLength: 0)
                circle
                Text(status).font(.subheadline.monospacedDigit()).foregroundStyle(StrandPalette.textSecondary).multilineTextAlignment(.center)
                Spacer(minLength: 0)
                if step == nil {
                    Picker("Length", selection: $minutes) { ForEach([1, 2, 5], id: \.self) { Text("\($0) min").tag($0) } }
                        .pickerStyle(.segmented)
                }
                Button { if step == nil { finished = false; step = 0 } else { stop() } } label: {
                    Text(step != nil ? "Stop" : finished ? "Again" : "Start").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).tint(StrandPalette.accent)
                Text("Breathe gently through your nose if you can. Stop if you feel light-headed.")
                    .font(.footnote).foregroundStyle(StrandPalette.textTertiary).multilineTextAlignment(.center)
            }
            .padding(24)
            .background(PhoneBackdrop(tint: StrandPalette.sleepREM))
            .navigationTitle("Breathe").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task(id: step == nil) { await run() }
        .sensoryFeedback(trigger: step) { _, new in new.map { $0 % 2 == 0 ? .impact(weight: .medium) : .impact(weight: .light) } }
        .sensoryFeedback(.success, trigger: finished) { _, done in done }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        #if DEBUG
        .onAppear { if PhoneDemo.on, UserDefaults.standard.bool(forKey: "noop.demo.breathing") { step = 0 } }
        #endif
    }

    private var status: String {
        if finished { return "Notice how you feel now." }
        guard let step else { return "Six slow breaths a minute: 5 seconds in, 5 seconds out." }
        let left = (phases - step) * Self.phaseS
        return "\(left / 60):\(String(format: "%02d", left % 60)) left"
    }

    private var circle: some View {
        ZStack {
            Circle().fill(StrandPalette.sleepREM.opacity(0.12))
            Circle().fill(LinearGradient(colors: [StrandPalette.sleepREM.opacity(0.55), StrandPalette.accent.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                .scaleEffect(reduceMotion ? 0.75 : large ? 1 : 0.5)
                .opacity(reduceMotion && step != nil && !inhale ? 0.45 : 1)
            Text(cue).font(.title2.bold()).foregroundStyle(StrandPalette.textPrimary).lineLimit(1).minimumScaleFactor(0.5).padding(.horizontal, 24)
        }
        .frame(maxWidth: 280).aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .combine)
    }

    private func run() async {
        guard step != nil else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        let clock = ContinuousClock(), began = clock.now
        for i in 0..<phases {
            step = i
            // Reduce Motion: the words and a change of tone lead, nothing grows.
            if !reduceMotion { withAnimation(.easeInOut(duration: Double(Self.phaseS))) { large = i % 2 == 0 } }
            AccessibilityNotification.Announcement(i % 2 == 0 ? "Breathe in" : "Breathe out").post()
            do { try await clock.sleep(until: began + .seconds((i + 1) * Self.phaseS)) } catch { return }
        }
        finished = true
        AccessibilityNotification.Announcement("Well done. Notice how you feel now.").post()
        step = nil
    }

    private func stop() {
        step = nil
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4)) { large = false }
    }
}
