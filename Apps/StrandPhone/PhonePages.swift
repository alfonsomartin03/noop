import StrandAnalytics
import StrandDesign
import StrandSync
import SwiftUI
import WhoopStore

// Recovery, Sleep and Strain tell a day the same way: the answer (score and a sentence), what shaped it, the evidence, and one next
// step. Other numbers wait behind "More". The next step walks through time: a morning's recovery, the day's strain, the night after.

// MARK: - The parts of a page

/// The frame of a score page: title, day stepper, the day's content, or why there is none.
struct PhoneStoryPage<Content: View, Lead: View>: View {
    let title: String
    let tint: Color
    /// Shown first, also on a day without scores (Sleep ▸ Tonight in the evening).
    @ViewBuilder let lead: (Bool) -> Lead
    @ViewBuilder let content: (PhoneDayFacts) -> Content
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore

    var body: some View {
        let day = nav.active(board.index), f = nav.facts.facts(day, board, profile)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                lead(f.record != nil)
                if let r = f.record {
                    content(f).id(day)   // an opened "More" belongs to its day
                    PhoneScoredNote(record: r).padding(.top, 6)
                } else if board.loaded {
                    PhoneNoScore(day: day, hasAny: !board.index.isEmpty)
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .background(PhoneBackdrop(tint: tint))
        .navigationTitle(title).navigationBarTitleDisplayMode(.large)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { PhoneDayStepper(day: day, oldest: board.index.oldest) } }
    }
}

extension PhoneStoryPage where Lead == EmptyView {
    init(title: String, tint: Color, @ViewBuilder content: @escaping (PhoneDayFacts) -> Content) {
        self.init(title: title, tint: tint, lead: { _ in EmptyView() }, content: content)
    }
}

/// A step of the story, by name.
struct PhoneSection<Content: View>: View {
    let title: String?
    var note: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title3.bold()).foregroundStyle(StrandPalette.textPrimary).accessibilityAddTraits(.isHeader)
                    if let note { Text(note).font(.footnote).foregroundStyle(StrandPalette.textSecondary) }
                }
                .padding(.leading, 4)
            }
            content()
        }
        .padding(.top, title == nil ? 0 : 8)
    }
}

/// Secondary numbers, closed until asked for. `holds` says what is inside, so nothing is hidden without a name.
struct PhoneMore<Content: View>: View {
    let title: String
    let holds: String
    @State private var open = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { withAnimation(StrandMotion.respecting(StrandMotion.gentle)) { open.toggle() } } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
                        Text(holds).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(StrandPalette.accentInk)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .frame(minHeight: 44).phoneCard(padding: 12).contentShape(Rectangle())
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(PhonePressStyle())
            .accessibilityValue(open ? "Open" : "Closed").accessibilityHint(open ? "Hides them" : "Shows them")
            if open { content() }
        }
    }
}

/// One thing that shaped a score: which way it differs, its value, and the comparison in words.
struct PhoneReason: View {
    enum Way { case up, down, same, unknown }
    let title: String
    let value: String?
    let detail: String
    var way: Way = .unknown
    var tint: Color = StrandPalette.textSecondary
    var opens = false
    @Environment(\.dynamicTypeSize) private var typeSize

    /// `usual` compares in words; color only where a direction is good or bad. `about` says first what the number is.
    init(_ title: String, _ value: Double?, usual: Double?, tolerance: Double, higherIsBetter: Bool? = nil, missing: String, opens: Bool = false,
         format: (Double) -> String, about: String? = nil) {
        self.title = title; self.value = value.map(format); self.opens = opens
        func line(_ s: String) -> String { about.map { "\($0) · \(s.prefix(1).lowercased() + s.dropFirst())" } ?? s }
        guard let value else { detail = missing; return }
        guard let usual else { detail = line("Your usual appears after 3 nights"); return }
        let d = value - usual
        if abs(d) < tolerance {
            detail = line("About your usual"); way = .same
        } else {
            detail = line("\(format(abs(d)).replacingOccurrences(of: " ", with: "\u{a0}")) \(d > 0 ? "above" : "below") your usual"); way = d > 0 ? .up : .down
            if let higherIsBetter { tint = higherIsBetter == (d > 0) ? StrandPalette.statusPositiveInk : StrandPalette.statusWarningInk }
        }
    }

    init(_ title: String, _ value: String?, detail: String, opens: Bool = false) {
        self.title = title; self.value = value; self.detail = detail; self.opens = opens
    }

    var body: some View {
        let stacks = typeSize.phoneStacks
        let layout = stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol).font(.footnote.bold()).foregroundStyle(tint).frame(width: 30, height: 30)
                    .background(tint.opacity(0.14), in: Circle()).dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
                    Text(detail).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                if !stacks { Spacer(minLength: 4) }
                Text(value ?? "—").font(.title3.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
            }
            if stacks { Spacer(minLength: 0) }
            if opens { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.textTertiary) }
        }
        .padding(.vertical, 8).frame(minHeight: 44).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var symbol: String? {
        switch way {
        case .up: return "arrow.up"
        case .down: return "arrow.down"
        case .same: return "equal"
        case .unknown: return nil
        }
    }
}

/// The page's one next step.
struct PhoneNextCard: View {
    let title: String, detail: String, symbol: String
    let tint: Color
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.headline).foregroundStyle(StrandPalette.ink(tint)).frame(width: 40, height: 40)
                    .background(tint.opacity(0.18), in: Circle()).dynamicTypeSize(...DynamicTypeSize.xxLarge)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(StrandPalette.textPrimary)
                    Text(detail).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(StrandPalette.accentInk)
            }
            .frame(minHeight: 44).phoneCard(padding: 14).contentShape(Rectangle()).accessibilityElement(children: .combine)
        }
        .buttonStyle(PhonePressStyle())
    }
}

/// Tonight's bedtime as the next step; opens Sleep with Tonight first.
private struct PhoneTonightNext: View {
    /// What the shown day adds to the target, when it is worth saying.
    var because: String?
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore
    @EnvironmentObject private var alarms: AlarmController
    @EnvironmentObject private var collector: PhoneCollector

    var body: some View {
        let now = PhoneClock.now, clock = ZoneTimeline.shared.hourMinute(Int(now.timeIntervalSince1970))
        let plan = PhoneSleepPlan.tonight(board.index, target: PhoneSleepPlan.target(board.index, now: now), age: profile.sleepNeedAge,
                                          alarm: PhoneAlarmGlance(alarms, collector).next, now: now)
        let late = plan.map { NightMoment.isPastBedtime(nowMin: clock.hour * 60 + clock.minute, bedMin: $0.bedMin, wakeMin: $0.wakeMin) } ?? false
        PhoneNextCard(title: plan.map { "\(late ? "Bedtime was" : "Tonight: bed at") \(PhoneFormat.clock($0.bedMin))" } ?? "Tonight's sleep",
                      detail: plan.map { "For \(PhoneFormat.hm($0.targetMin)) asleep" + (because.map { ", \($0)" } ?? "") + "." }
                          ?? "A bedtime appears after a few nights of sleep.",
                      symbol: "moon.stars.fill", tint: StrandPalette.lavender) { nav.open(.sleep, second: true) }
    }
}

/// Says whether the coming night leads: when its page appears and when NOOP returns to the screen, never while reading. It watches
/// the strap and alarms so that the page doesn't have to.
private struct PhoneNightWatcher: View {
    @Binding var leads: Bool
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore
    @EnvironmentObject private var alarms: AlarmController
    @EnvironmentObject private var collector: PhoneCollector
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Color.clear.accessibilityHidden(true).onAppear(perform: ask).onChange(of: phase) { _, p in if p == .active { ask() } }
    }

    private func ask() {
        leads = PhoneSleepPlan.tonightLeads(board.index, age: profile.sleepNeedAge, alarm: PhoneAlarmGlance(alarms, collector), now: PhoneClock.now)
    }
}

private let usualNote = "“Usual” is the average of up to 30 earlier days on this iPhone."

// MARK: - Recovery

struct PhoneRecoveryPage: View {
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var nav: PhoneNav
    @State private var night = false
    @State private var detail: HealthMetricReading?

    /// The vitals that don't count in the score.
    private static let others: [HealthMetric] = [.respiratoryRate, .spo2, .skinTemp]

    var body: some View {
        PhoneStoryPage(title: "Recovery", tint: StrandPalette.recovery078) { f in
            let score = f.values["recovery"]
            PhoneHero(value: score.map { "\(PhoneFormat.whole($0))%" }, fraction: (score ?? 0) / 100,
                      word: score.map(PhoneFormat.recoveryWord) ?? "No score", sentence: summary(f, score),
                      tint: score.map { StrandPalette.recoveryColor($0) } ?? StrandPalette.scoreMissing)
            if f.values["totalSleepMin"] != nil { why(f, scored: score != nil) }
            evidence(f)
            if f.values["totalSleepMin"] != nil { more(f) }
            PhoneSection(title: "What's next") { next(f) }
        }
        .background(PhoneNightWatcher(leads: $night))
        .sheet(item: $detail) { PhoneMetricDetail(reading: $0) }
    }

    private func summary(_ f: PhoneDayFacts, _ score: Double?) -> String {
        guard let score else {
            return RecoveryGap.reason(values: f.values, earlierNights: board.baseline.days.filter { $0.day < f.day && $0.values["avgHrv"] != nil }.count,
                                      isToday: f.day == PhoneDays.today, format: PhoneFormat.hm)
        }
        let lead = PhoneFormat.recoveryLead(score)
        guard let hrv = f.own(.hrv), let p = hrv.position else { return lead + "." }
        switch p {
        case .typical: return lead + ", with HRV typical for you."
        case .higherThanUsual: return lead + ", with HRV within your range and higher than usual."
        case .lowerThanUsual: return lead + ", with HRV within your range but lower than usual."
        case .aboveRange: return lead + ", with HRV above your usual range."
        case .belowRange: return lead + ", with HRV below your usual range."
        }
    }

    /// The score's only inputs, the heaviest first.
    private func why(_ f: PhoneDayFacts, scored: Bool) -> some View {
        let v = f.values, whole = PhoneFormat.whole
        func usual(_ key: String) -> Double? { board.baseline.usual(key, before: f.day) }
        // Breathing has a weight in the scorer but is not passed to it (RecoveryAssessor).
        let all = RecoveryScorer.wHRV + RecoveryScorer.wRHR + RecoveryScorer.wSleep
        func share(_ w: Double) -> String { "\(whole(w / all * 100))% of the score" }
        return PhoneSection(title: scored ? "What shaped it" : "What was measured") {
            VStack(spacing: 0) {
                Button { detail = f.reading(.hrv) } label: {
                    PhoneReason("Heart rate variability", v["avgHrv"], usual: usual("avgHrv"), tolerance: 2, higherIsBetter: true,
                                missing: "Not measured this night", opens: true, format: { "\(whole($0)) ms" }, about: share(RecoveryScorer.wHRV))
                }
                .buttonStyle(PhonePressStyle()).disabled(f.reading(.hrv)?.latest == nil).accessibilityHint("Opens history and personal range")
                Divider()
                Button { detail = f.reading(.restingHR) } label: {
                    PhoneReason("Resting heart rate", v["restingHr"], usual: usual("restingHr"), tolerance: 1, higherIsBetter: false,
                                missing: "Not measured this night", opens: true, format: { "\(whole($0)) bpm" }, about: share(RecoveryScorer.wRHR))
                }
                .buttonStyle(PhonePressStyle()).disabled(f.reading(.restingHR)?.latest == nil).accessibilityHint("Opens history and personal range")
                Divider()
                Button { nav.open(.sleep) } label: {
                    PhoneReason("Sleep efficiency", v["efficiency"], usual: usual("efficiency"), tolerance: 1, higherIsBetter: true,
                                missing: "Not measured this night", opens: true, format: { "\(whole($0))%" }, about: share(RecoveryScorer.wSleep))
                }
                .buttonStyle(PhonePressStyle()).accessibilityHint("Opens this night's sleep")
            }
            .phoneCard(padding: 12)
            Text("A NOOP estimate. " + usualNote).font(.caption).foregroundStyle(StrandPalette.textTertiary).padding(.leading, 4)
        }
    }

    /// HRV night by night, and any other vital that left its range: that one isn't left behind "More".
    @ViewBuilder private func evidence(_ f: PhoneDayFacts) -> some View {
        let unusual = Self.others.compactMap(f.own).filter { $0.status.isDeviation }
        if let hrv = f.own(.hrv), hrv.history.count >= 2 {
            PhoneSection(title: "Your HRV lately") {
                VStack(alignment: .leading, spacing: 10) {
                    PhoneRangeChart(reading: hrv, last: 14).frame(height: 170)
                    Text(hrv.baseline.map { "Shaded: your personal range, \(hrv.metric.text($0.low)) to \(hrv.metric.text($0.high)) ms. The large dot is this night." }
                         ?? "Your personal range appears after \(HealthMonitor.minBaselineDays) nights. The large dot is this night.")
                        .font(.caption).foregroundStyle(StrandPalette.textTertiary)
                }
                .phoneCard()
            }
        }
        if !unusual.isEmpty {
            PhoneSection(title: "Outside your range", note: "These don't count in the score.") {
                PhoneTiles { ForEach(unusual) { tile(f, $0.metric) } }
            }
        }
    }

    private func more(_ f: PhoneDayFacts) -> some View {
        let v = f.values, rest = Self.others.filter { m in !(f.own(m)?.status.isDeviation ?? false) }
        return PhoneMore(title: "More from this night", holds: (rest.map { $0.title } + ["highest HRV"]).formatted(.list(type: .and)).sentenceCased) {
            PhoneTiles {
                ForEach(rest, id: \.self) { tile(f, $0) }
                PhoneTile(label: "Highest HRV", value: v["maxHrv"].map(PhoneFormat.whole), unit: "ms",
                          note: v["maxHrv"] == nil ? "Not measured this night" : "Best 5 minutes asleep", tint: StrandPalette.metricPurple, spark: spark("maxHrv", f.day))
            }
            Text("None of these count in the recovery score.").font(.caption).foregroundStyle(StrandPalette.textTertiary).padding(.leading, 4)
        }
    }

    private func spark(_ key: String, _ day: String) -> [Double] { board.index.days.filter { $0.day <= day }.compactMap { $0.values[key] } }

    /// A vital with the Health Monitor's verdict, which only speaks for this night's own value.
    private func tile(_ f: PhoneDayFacts, _ m: HealthMetric) -> some View {
        let (key, unit, tint, about): (String, String, Color, String) = switch m {
        case .spo2: ("spo2Pct", "%", StrandPalette.accent, "Average during sleep")
        case .skinTemp: ("skinTempDevC", "°C", StrandPalette.metricAmber, "Change from your baseline")
        default: ("respRateBpm", "br/min", StrandPalette.metricCyan, "Average during sleep")
        }
        let own = f.own(m), value = f.values[key]
        let verdict = own.map { r in [r.phoneStatus, r.baseline.map { "\(m.text($0.low)) to \(m.text($0.high))" }].compactMap { $0 }.joined(separator: " · ") }
        return Button { detail = f.reading(m) } label: {
            PhoneTile(label: m.title, value: value.map(m.text), unit: unit, note: value == nil ? "Not measured this night" : verdict ?? about,
                      noteTint: own?.status.isDeviation == true ? StrandPalette.statusWarningInk : StrandPalette.textSecondary,
                      details: value == nil || verdict == nil ? [] : [about], tint: tint, spark: spark(key, f.day))
        }
        .buttonStyle(PhonePressStyle()).disabled(f.reading(m)?.latest == nil).accessibilityHint("Opens history and personal range")
    }

    @ViewBuilder private func next(_ f: PhoneDayFacts) -> some View {
        if nav.isNow(f.day), night {
            PhoneTonightNext()
        } else {
            let strain = f.values["strain"], today = f.day == PhoneDays.today
            PhoneNextCard(title: today ? "Your strain today" : "The strain of that day",
                          detail: strain.map { "\(PhoneFormat.one($0)) of 21\(today ? " so far" : ""), \(PhoneFormat.strainWord($0).lowercased())." }
                              ?? (today ? "It appears once enough heart rate is recorded." : "Not recorded."),
                          symbol: "flame.fill", tint: StrandPalette.metricAmber) { nav.open(.strain) }
        }
    }
}

private extension PhoneDayFacts {
    /// A vital's reading when it is this night's own, not an older one.
    func own(_ m: HealthMetric) -> HealthMetricReading? { reading(m).flatMap { $0.latest?.day == day ? $0 : nil } }
}

extension String {
    /// "Blood oxygen and skin temperature": a list of titles as one phrase.
    var sentenceCased: String { prefix(1).uppercased() + dropFirst().lowercased().replacingOccurrences(of: "hrv", with: "HRV") }
}

// MARK: - Sleep

struct PhoneSleepPage: View {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @State private var night = false

    var body: some View {
        let now = nav.isNow(nav.active(board.index))
        // Tonight comes first in the evening, or when it is what was opened.
        let tonight = now && (nav.tonight || night)
        PhoneStoryPage(title: "Sleep", tint: StrandPalette.sleepDeep) { hasNight in
            // A day without scores still has a night ahead.
            if tonight || (now && !hasNight) { PhoneTonightView() }
        } content: { f in
            if tonight {
                PhoneSection(title: f.day == PhoneDays.today ? (f.values["totalSleepMin"] == nil ? "Today's sleep" : "Last night") : PhoneFormat.nightName(f.day)) { hero(f) }
            } else {
                hero(f)
            }
            if f.values["totalSleepMin"] != nil { night(f) }
            if !tonight {
                PhoneSection(title: "What's next") {
                    if now {
                        PhoneTonightView()
                    } else {
                        let score = f.values["recovery"]
                        PhoneNextCard(title: "Recovery that morning",
                                      detail: score.map { "\(PhoneFormat.whole($0))%, \(PhoneFormat.recoveryWord($0).lowercased())." } ?? "No score for that morning.",
                                      symbol: "heart.fill", tint: StrandPalette.recovery078) { nav.open(.recovery) }
                    }
                }
            }
        }
        .background(PhoneNightWatcher(leads: $night))
    }

    private func hero(_ f: PhoneDayFacts) -> some View {
        let asleep = f.values["totalSleepMin"], hm = PhoneFormat.hm, (goal, isTarget, share) = f.sleepGoal(board.index)
        return PhoneHero(value: asleep.map(hm), unit: "asleep", fraction: share ?? 0,
                         word: share.map { "\(PhoneFormat.whole($0 * 100))% of \(isTarget ? "target" : "usual")" } ?? (asleep == nil ? "No sleep" : "Asleep"),
                         sentence: asleep.map { a in goal.map { SleepBrief.againstGoal(asleep: a, goal: $0, isTarget: isTarget, format: hm) }
                             ?? "Your usual appears after more nights." }
                             ?? (f.day == PhoneDays.today ? "None recorded yet. It appears after you have slept and your strap's data arrives."
                                                          : "No sleep was recorded for this night. The strap has to be worn while you sleep."),
                         tint: StrandPalette.sleepLight)
    }

    @ViewBuilder private func night(_ f: PhoneDayFacts) -> some View {
        let v = f.values, whole = PhoneFormat.whole, usual = { (key: String) in board.baseline.usual(key, before: f.day) }
        // Time asleep is these two multiplied.
        PhoneSection(title: "What shaped it") {
            VStack(spacing: 0) {
                PhoneReason("Time in bed", v["timeInBedMin"] ?? f.night?.minutes, usual: usual("timeInBedMin"), tolerance: SleepBrief.nearMin,
                            missing: "Not recorded for this night", format: PhoneFormat.hm)
                Divider()
                PhoneReason("Efficiency", v["efficiency"], usual: usual("efficiency"), tolerance: 1, higherIsBetter: true,
                            missing: "Not recorded for this night", format: { "\(whole($0))%" }, about: "Share of it asleep")
            }
            .phoneCard(padding: 12)
        }
        PhoneSection(title: "The night") {
            PhoneNightCard(facts: f)
            PhoneSessionsCard(facts: f)
        }
        more(f)
    }

    private func more(_ f: PhoneDayFacts) -> some View {
        let v = f.values, steady = PhoneSleepPlan.consistency(board.index, through: f.day)
        let restorative = v["deepMin"].flatMap { d in v["remMin"].map { d + $0 } }
        return PhoneMore(title: "More from this night", holds: "Consistency, deep and REM sleep together, wake-ups") {
            PhoneTiles {
                PhoneTile(label: "Consistency", value: steady.map { PhoneFormat.whole($0.score) }, unit: "%",
                          note: steady.map { "Last 7 nights: bed ±\(PhoneFormat.hm($0.bed)), wake ±\(PhoneFormat.hm($0.wake))" } ?? "Needs 3 nights", tint: StrandPalette.lavender)
                PhoneTile(label: "Deep + REM", value: restorative.map(PhoneFormat.hm),
                          note: restorative.flatMap { r in v["totalSleepMin"].flatMap { $0 > 0 ? "\(PhoneFormat.whole(r / $0 * 100))% of your sleep" : nil } }
                              ?? "No stages for this night", tint: StrandPalette.sleepDeep)
                PhoneTile(label: "Wake-ups", value: v["disturbances"].map(PhoneFormat.whole),
                          note: v["disturbances"] == nil ? "Not recorded for this night" : "During the night", tint: StrandPalette.sleepAwake)
            }
            Text(usualNote).font(.caption).foregroundStyle(StrandPalette.textTertiary).padding(.leading, 4)
        }
    }
}

/// The night: when it started and ended, its stages over time, and the totals.
private struct PhoneNightCard: View {
    let facts: PhoneDayFacts
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let v = facts.values, n = facts.night, zone = v["sleepUtcOffsetMin"]
        let row = typeSize.phoneStacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top))
        VStack(alignment: .leading, spacing: 14) {
            PhoneCardHeader(title: PhoneFormat.nightName(facts.day), symbol: "bed.double.fill", tint: StrandPalette.sleepLight)
            row {
                fact("Fell asleep", n.map { $0.clock($0.fellAsleep) } ?? v["sleepStartTs"].map { PhoneFormat.time($0, utcOffsetMin: zone) })
                fact("Woke up", n.map { $0.clock($0.wokeUp) } ?? v["sleepEndTs"].map { PhoneFormat.time($0, utcOffsetMin: zone) })
            }
            if let n, !n.stages.isEmpty {
                Hypnogram(intervals: n.stages, height: 170, showsStageAxis: true,
                          nightStart: Date(timeIntervalSince1970: TimeInterval(n.start)), scrubsByMinute: true, showsTimeAxis: true, timeZone: n.zone)
            } else if v["deepMin"] != nil || v["remMin"] != nil {
                Text("Stage totals only: this night has no timed stages on this iPhone.").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            } else {
                Text("This night's sleep stages couldn't be told apart.").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
            stages(v)
        }
        .phoneCard()
    }

    private func fact(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(StrandPalette.textSecondary)
            Text(value ?? "—").font(.headline.monospacedDigit()).foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
        }
        .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    @ViewBuilder private func stages(_ v: [String: Double]) -> some View {
        let rows: [(SleepStage, Double?)] = [(.awake, v["awakeMin"]), (.rem, v["remMin"]), (.light, v["lightMin"]), (.deep, v["deepMin"])]
        let total = rows.reduce(0) { $0 + ($1.1 ?? 0) }
        if total > 0 {
            VStack(spacing: 0) {
                ForEach(rows, id: \.0) { stage, minutes in
                    PhoneRow(stage.label, minutes.map { "\(PhoneFormat.hm($0)) · \(PhoneFormat.whole($0 / total * 100))%" }, dot: StrandPalette.sleepStageColor(stage))
                }
            }
        }
    }
}

/// Main sleep, naps and sessions NOOP isn't sure of, as on the Mac. Only when there is more than one night's sleep to tell.
private struct PhoneSessionsCard: View {
    let facts: PhoneDayFacts
    var body: some View {
        let all = ([facts.night].compactMap { $0 } + facts.otherSleep).sorted { $0.start < $1.start }
        if !facts.otherSleep.isEmpty || (facts.night?.awakeGaps ?? 0) > 0 {
            VStack(alignment: .leading, spacing: 4) {
                PhoneCardHeader(title: "Sleep sessions", symbol: "list.bullet", tint: StrandPalette.sleepLight)
                ForEach(all, id: \.start) { s in
                    PhoneRow(name(s), "\(s.clock(s.start)) – \(s.clock(s.end))", dot: s.kind == "uncertain" ? StrandPalette.textTertiary : StrandPalette.sleepLight)
                }
            }
            .phoneCard()
        }
    }

    private func name(_ s: PhoneNight) -> String {
        switch s.kind {
        case "nap": return "Nap · \(PhoneFormat.hm(s.minutes))"
        case "uncertain": return "Unconfirmed"
        default: return s.awakeGaps > 0 || s.kind == "interruptedPrimary" ? "Main sleep · interrupted" : "Main sleep"
        }
    }
}

/// Tonight: when to go to bed and the alarm, then what the target is made of and the sleep debt.
private struct PhoneTonightView: View {
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore

    var body: some View {
        let v = plan
        PhoneTonightCard(opensSleep: false)
        if !v.isEmpty {
            PhoneMore(title: "How the target is made", holds: "Baseline, exertion, catch-up and sleep debt") {
                target(v)
                debt(v)
                Text("Your full sleep debt history is in NOOP on your Mac.").font(.caption).foregroundStyle(StrandPalette.textTertiary).padding(.leading, 4)
            }
        }
    }

    /// The day whose evening set this night's target: after midnight still yesterday (`PhoneSleepPlan.target`).
    private var plan: [String: Double] {
        let today = PhoneDays.today, v = board.index[today]?.values ?? [:]
        guard v["sleepTargetMin"] == nil, PhoneSleepPlan.target(board.index, now: PhoneClock.now) != nil else { return v }
        return ScoreHistory.shift(today, by: -1, calendar: PhoneDays.cal).flatMap { board.index[$0]?.values } ?? v
    }

    private func target(_ v: [String: Double]) -> some View {
        // Exertion from a partly recorded day is a lower bound.
        let least = (v["sleepExertionCoverage"] ?? 1) < 0.8, sign = least ? "≥ " : "", hm = PhoneFormat.hm
        return VStack(alignment: .leading, spacing: 10) {
            PhoneCardHeader(title: "Tonight's target", symbol: "moon.stars.fill", tint: StrandPalette.lavender,
                            trailing: v["sleepTargetMin"].map { sign + hm($0) })
            if v["sleepTargetMin"] != nil {
                parts(v)
                PhoneRow("Baseline", v["sleepBaselineMin"].map(hm), dot: StrandPalette.sleepNeedBase)
                PhoneRow("Exertion", v["sleepExertionMin"].map { "\(sign)+\(hm($0))" }, dot: StrandPalette.sleepNeedExertion)
                PhoneRow("Catch-up", v["sleepCatchUpMin"].map { "+\(hm($0))" }, dot: StrandPalette.sleepNeedCatchUp)
            } else {
                Text(SleepNeed.supportsAge(profile.sleepNeedAge) ? "It appears once today has been scored."
                     : "NOOP's sleep target is made for adults. Under 18 the plan uses 9 hours.").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
        }
        .phoneCard()
    }

    private func parts(_ v: [String: Double]) -> some View {
        let p = [("sleepBaselineMin", StrandPalette.sleepNeedBase), ("sleepExertionMin", StrandPalette.sleepNeedExertion),
                 ("sleepCatchUpMin", StrandPalette.sleepNeedCatchUp)].compactMap { k, c in v[k].flatMap { $0 >= 1 ? ($0, c) : nil } }
        let total = max(1, p.reduce(0) { $0 + $1.0 })
        return GeometryReader { g in
            HStack(spacing: 2) {
                ForEach(Array(p.enumerated()), id: \.offset) { _, x in
                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(x.1)
                        .frame(width: max(2, (g.size.width - 2 * CGFloat(max(p.count - 1, 0))) * x.0 / total))
                }
            }
        }
        .frame(height: 10).accessibilityHidden(true)
    }

    private func debt(_ v: [String: Double]) -> some View {
        let days = board.index.days.compactMap { d in d.values["sleepDebtMin"].map { (day: d.day, min: $0) } }
        let nights = v["sleepDebtCoveredNights"].map(Int.init)
        return VStack(alignment: .leading, spacing: 10) {
            PhoneCardHeader(title: "Sleep debt", symbol: "hourglass", tint: StrandPalette.sleepNeedCatchUp)
            if let owed = v["sleepDebtMin"] {
                PhoneRow("Now", PhoneFormat.debt(owed))
                if owed >= 1, let left = v["sleepDebtAfterTargetMin"] { PhoneRow("After reaching tonight's target", PhoneFormat.debt(left)) }
                if let nights { Text("From \(nights) of the last 7 nights").font(.footnote).foregroundStyle(StrandPalette.textSecondary) }
            } else {
                Text("Needs \(SleepNeed.minimumCoveredNights) of the last 7 nights" + (nights.map { "; \($0) are complete so far." } ?? "."))
                    .font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
            if days.count >= 2 {
                PhoneTrendLine(points: days.map { ($0.day, $0.min) }, tint: StrandPalette.sleepNeedCatchUp, range: 0...max(60, (days.map(\.min).max() ?? 0) * 1.15),
                               height: 110, format: PhoneFormat.debt)
            }
        }
        .phoneCard()
    }
}

// MARK: - Strain

struct PhoneStrainPage: View {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @EnvironmentObject private var profile: ProfileStore
    @State private var naming: PhoneWorkoutPick?

    var body: some View {
        PhoneStoryPage(title: "Strain", tint: StrandPalette.metricAmber) { f in
            let score = f.values["strain"], today = f.day == PhoneDays.today
            PhoneHero(value: score.map(PhoneFormat.one), unit: "of 21", fraction: (score ?? 0) / 21,
                      word: score.map(PhoneFormat.strainWord) ?? "No score", sentence: summary(f, score, today),
                      tint: score.map { StrandPalette.strainColor($0) } ?? StrandPalette.scoreMissing)
            why(f, today)
            PhoneSection(title: today ? "Your heart rate so far" : "Your heart rate that day") {
                PhoneHeartRateCard(facts: f)
                PhoneZonesCard(facts: f)
            }
            more(f)
            PhoneSection(title: "What's next") { next(f, today) }
        }
        .sheet(item: $naming) { PhoneWorkoutPage(workout: $0.workout, facts: nav.facts.facts($0.day, board, profile)) }
    }

    private func summary(_ f: PhoneDayFacts, _ score: Double?, _ today: Bool) -> String {
        guard let score else {
            return today ? "Nothing to score yet today. It appears once enough heart rate is recorded." : "Too little heart rate was recorded on this day."
        }
        // A day in progress is no match for whole days.
        if today { return "Your heart's work so far today. It can still rise." }
        guard let usual = board.baseline.usual("strain", before: f.day) else { return "Your heart's work over the whole day." }
        let d = score - usual
        return abs(d) < 1 ? "About your usual day." : "\(PhoneFormat.one(abs(d))) \(d > 0 ? "above" : "below") your usual day."
    }

    /// Workouts first, then the minutes that count most. A day without a workout says so in a line instead of an empty card.
    private func why(_ f: PhoneDayFacts, _ today: Bool) -> some View {
        let v = f.values, hard = ["zone3Min", "zone4Min", "zone5Min"].compactMap { v[$0] }
        let effort = hard.count == 3 ? hard.reduce(0, +) : nil
        return PhoneSection(title: "What made it up") {
            if !f.workouts.isEmpty { PhoneWorkoutList(facts: f) }
            PhoneReason("Active time", v["activeMin"].map(PhoneFormat.hm),
                        detail: [v["activeMin"] == nil ? "Not recorded for this day" : "Zone 2 or higher",
                                 effort.map { $0 >= 1 ? "\(PhoneFormat.hm($0)) of it in Zone 3 or higher" : "none in Zone 3 or higher" },
                                 f.workouts.isEmpty ? (today ? "no workout detected yet" : "no workout detected") : nil].compactMap { $0 }.joined(separator: " · "))
                .phoneCard(padding: 12)
        }
    }

    private func more(_ f: PhoneDayFacts) -> some View {
        let v = f.values, least = v["stepsPartial"] == 1
        return PhoneMore(title: "More from this day", holds: "Energy, steps, all workouts and how strain works") {
            PhoneTiles {
                PhoneTile(label: "Energy burned", value: v["kcal"].map { Int($0.rounded()).formatted() }, unit: "kcal",
                          note: v["kcal"] == nil ? "Not recorded for this day" : "Estimated", tint: StrandPalette.metricAmber)
                PhoneTile(label: "Steps", value: v["steps"].map { (least ? "≥ " : "") + Int($0).formatted() },
                          note: v["steps"] == nil ? "Not recorded for this day" : least ? "At least; part of the day is missing" : "Counted by your strap", tint: StrandPalette.statusPositive)
            }
            Button { nav.workouts = true; nav.tab = .trends } label: {
                PhoneReason("Workouts in the last \(PhoneRetention.days) days", "", detail: "In Trends", opens: true).phoneCard(padding: 12)
            }
            .buttonStyle(PhonePressStyle())
            Text("Strain runs from 0 to 21 and comes from your heart rate while awake. A high score means a high load, not a bad day. Muscular work isn't measured.")
                .font(.caption).foregroundStyle(StrandPalette.textTertiary).padding(.leading, 4)
        }
    }

    @ViewBuilder private func next(_ f: PhoneDayFacts, _ today: Bool) -> some View {
        if let w = f.workouts.first(where: { ActivityType(shownAs: $0.sport) == .unknown }) {
            PhoneNextCard(title: "What was this workout?",
                          detail: "\(PhoneFormat.time(Double(w.startTs), utcOffsetMin: w.utcOffsetMin.map(Double.init))), \(PhoneFormat.hm(w.durationMin)). Choose its activity type.",
                          symbol: "questionmark", tint: StrandPalette.accent) { naming = .init(day: f.day, workout: w) }
        } else if nav.isNow(f.day) {
            let extra = today ? f.values["sleepExertionMin"] : nil, least = (f.values["sleepExertionCoverage"] ?? 1) < 0.8
            PhoneTonightNext(because: extra.flatMap { $0 >= 1 ? "\(least ? "at least " : "")\(PhoneFormat.hm($0)) of it for today's workouts" : nil })
        } else if let after = ScoreHistory.shift(f.day, by: 1, calendar: PhoneDays.cal) {
            let asleep = board.index[after]?.values["totalSleepMin"]
            PhoneNextCard(title: "The night after", detail: asleep.map { "\(PhoneFormat.hm($0)) asleep." } ?? "No sleep recorded.",
                          symbol: "bed.double.fill", tint: StrandPalette.sleepLight) { nav.pick(after); nav.open(.sleep) }
        }
    }
}

/// Awake time per heart-rate zone, with unrecorded time as its own slice.
private struct PhoneZonesCard: View {
    let facts: PhoneDayFacts
    @EnvironmentObject private var profile: ProfileStore

    var body: some View {
        let v = facts.values, awake = (0...5).compactMap { v["awakeZone\($0)Min"] }, active = (1...5).compactMap { v["zone\($0)Min"] }
        VStack(alignment: .leading, spacing: 12) {
            PhoneCardHeader(title: awake.count == 6 ? "Time awake in each zone" : "Time in each zone", symbol: "chart.bar.fill", tint: StrandPalette.zone4)
            if awake.count == 6 {
                ZoneSpectrum(awake.enumerated().map { .init(zone: $0, seconds: Int($1 * 60), range: range($0)) },
                             gapSeconds: Int((v["awakeUnrecordedMin"] ?? 0) * 60))
            } else if active.count == 5 {
                ZoneSpectrum(active.enumerated().map { .init(zone: $0 + 1, seconds: Int($1 * 60), range: range($0 + 1)) })
            } else {
                Text("Zone time appears after this day is scored from the strap's heart rate.").font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
        }
        .phoneCard()
    }

    /// Only for days scored here: a day from the Mac may have used other zones.
    private func range(_ z: Int) -> String? {
        guard facts.record?.origin == .phone else { return nil }
        let zones = profile.displayZones().zones
        guard zones.count == 5 else { return nil }
        return z == 0 ? "<\(Int(zones[0].lower.rounded())) bpm" : "\(Int(zones[z - 1].lower.rounded()))–\(Int(zones[z - 1].upper.rounded())) bpm"
    }
}
