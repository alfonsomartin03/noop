import SwiftUI
import StrandDesign
import StrandAnalytics
import WhoopStore
import WhoopProtocol

// MARK: - Today detail pages
//
// Tapping Recovery, Sleep or Strain on Today opens one of these in place (the week strip stays above, so the
// picked day can change while reading). Everything is computed from stored data for that day; a number we cannot
// measure shows "—" with a plain note instead of an invented value.

enum TodayDetail: Hashable { case recovery, sleep, strain }

// MARK: Day helpers

enum DayMath {
    /// Unix-second span of a calendar day (yyyy-MM-dd) on the wearer's clock, in the zone in force that date
    /// (the same keying `Repository.dayString` uses; 23/25 h on DST days).
    static func range(_ day: String) -> (from: Int, to: Int)? { ZoneTimeline.shared.dayRange(day) }

    /// Last `count` values of a metric up to and including `day`, oldest first (days are sorted ascending).
    static func series(_ days: [DailyMetric], upTo day: String, count: Int = 14,
                       _ pick: (DailyMetric) -> Double?) -> [Double] {
        Array(days.filter { $0.day <= day }.compactMap(pick).suffix(count))
    }

    /// Mean of the previous `count` recorded values before `day`; nil with fewer than 3 points.
    static func baseline(_ days: [DailyMetric], before day: String, count: Int = 30,
                         _ pick: (DailyMetric) -> Double?) -> Double? {
        let v = Array(days.filter { $0.day < day }.compactMap(pick).suffix(count))
        return v.count >= 3 ? v.reduce(0, +) / Double(v.count) : nil
    }

    static func hm(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        // Non-breaking: "24h 0m" must not wrap into a caption that reads "0m".
        return m >= 60 ? "\(m / 60)h\u{00A0}\(m % 60)m" : "\(m)m"
    }

    /// Wall-clock time of `ts` in the zone the wearer was in then.
    static func clock(_ ts: Int) -> String { ZoneTimeline.shared.clock(ts) }
    /// Same, but in an explicit zone, so both ends of one night read on one clock.
    static func clock(_ ts: Int, in zone: TimeZone) -> String { ZoneTimeline.shared.clock(ts, in: zone) }
}

// MARK: One day of heart-rate samples, summarised

/// Everything derived from the strap's stored HR samples for one day. Each sample is credited with the time until the
/// next (gaps over a minute count as "strap not recording"), so coverage, zone time and energy are all consistent.
struct DayHRStats {
    let samples: [HRSample]
    let zoneSet: HRZoneSet
    let inZone: TimeInZone
    /// Seconds of the day actually covered by recorded heart rate.
    let coveredS: Double
    /// The supported intervals behind `coveredS` (for the coverage caption; never changes scoring).
    let supportedIntervals: [(start: Int, end: Int)]
    /// Time-weighted mean over supported seconds.
    private let meanBPM: Double?
    /// Time-weighted energy estimate over the recorded time (Keytel), nil when there is no data.
    let kcal: Double?

    /// The profile values a summary needs, so it can be built away from the main actor.
    struct Inputs: Sendable {
        let age: Double, maxHROverride: Double?, body: UserProfile
        @MainActor init(_ profile: ProfileStore) {
            age = Double(profile.age)
            maxHROverride = profile.hrMaxOverride > 0 ? Double(profile.hrMaxOverride) : nil
            body = UserProfile(weightKg: profile.weightKg, heightCm: profile.heightCm, age: Double(profile.age), sex: profile.sex)
        }
    }

    /// `maxHR` is the snapshot the day was scored with, when there is one, so zones here match its load.
    init(hr: [HRSample], inputs: Inputs, restingHR: Int?, maxHR: Double? = nil) {
        // Validated once: everything below reads the same supported seconds.
        let support = SupportedHR(raw: hr)
        samples = hr.sorted { $0.ts < $1.ts }
        zoneSet = HRZones.zones(age: inputs.age, maxHROverride: maxHR ?? inputs.maxHROverride)
        inZone = HRZones.timeInZone(support, zoneSet: zoneSet)
        coveredS = Double(support.observedSeconds)
        supportedIntervals = support.intervals.map { ($0.start, $0.end) }
        meanBPM = LoadSummary(support, requestedS: 0, hrMax: zoneSet.maxHR).meanHR
        kcal = hr.isEmpty ? nil : Calories.estimateDayCalories(support, profile: inputs.body, hrmax: zoneSet.maxHR,
                                                               restingHR: restingHR.map(Double.init))
    }

    /// Off the main actor: a day is ~86,000 samples.
    @MainActor
    static func build(hr: [HRSample], profile: ProfileStore, restingHR: Int?, maxHR: Double? = nil) async -> DayHRStats {
        let inputs = Inputs(profile)
        return await Task.detached(priority: .userInitiated) {
            DayHRStats(hr: hr, inputs: inputs, restingHR: restingHR, maxHR: maxHR)
        }.value
    }

    var isEmpty: Bool { samples.isEmpty }
    var low: HRSample? { samples.min { $0.bpm < $1.bpm } }
    var peak: HRSample? { samples.max { $0.bpm < $1.bpm } }
    var average: Int? { meanBPM.map { Int($0.rounded()) } }
    /// Minutes in Zone 2 or higher (moderate effort and up).
    var activeMin: Double { (2...5).reduce(0.0) { $0 + inZone.seconds(inZone: $1) } / 60 }
    /// Minutes in Zone 3 or higher (aerobic and up).
    var elevatedMin: Double { (3...5).reduce(0.0) { $0 + inZone.seconds(inZone: $1) } / 60 }
}

// MARK: Building blocks

/// Back button + title row at the top of a detail page.
struct DetailHeader: View {
    let title: String
    let tint: Color
    let back: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Button(action: back) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
                    Text("Today").font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(StrandPalette.accentInk)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(StrandPalette.accentMuted, in: Capsule())
            }
            .buttonStyle(.plain)
            Text(title).font(.system(size: 22, weight: .bold)).foregroundStyle(StrandPalette.textPrimary)
            Circle().fill(tint).frame(width: 9, height: 9).shadow(color: tint.opacity(0.8), radius: 5)
            Spacer()
        }
    }
}

/// One metric tile: label, big value, optional comparison line and a small trend.
struct DetailTile: View {
    let title: String
    let value: String?
    var unit: String? = nil
    var caption: String? = nil
    var captionColor: Color = StrandPalette.textSecondary
    var tint: Color
    var spark: [Double]? = nil
    /// Context lines under the caption that must stay readable in full (never truncated; they wrap).
    var details: [String] = []
    /// What VoiceOver reads instead of the visible text, when that text uses symbols or abbreviations ("≥ 20m" would be
    /// read as "greater than or equal to 20 meters"). Title first, then these lines; nil = the visible text, combined.
    var spoken: [String]? = nil

    /// The single VoiceOver label of a tile with `spoken` text.
    var spokenLabel: String? { spoken.map { ([title] + $0).joined(separator: ", ") } }

    var body: some View {
        if let spokenLabel {
            content.accessibilityElement(children: .ignore).accessibilityLabel(spokenLabel)
        } else {
            // One VoiceOver element per tile, read in visual order: title, value + unit, caption, every detail line.
            content.accessibilityElement(children: .combine)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary)
            WidgetValue(value, unit: unit, size: 28)
            if let caption {
                Text(caption).font(.system(size: 11, weight: .medium)).foregroundStyle(captionColor)
                    .lineLimit(details.isEmpty ? 2 : nil)
                    .fixedSize(horizontal: false, vertical: !details.isEmpty)
            }
            if !details.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(details, id: \.self) { line in
                        Text(line).font(.system(size: 11)).foregroundStyle(StrandPalette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 0)
            if let spark, spark.count > 1 { WidgetSpark(spark, tint: tint).frame(height: 26).accessibilityHidden(true) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
        .strandSurface(cornerRadius: 18)
        .overlay(alignment: .topTrailing) {
            Circle().fill(tint).frame(width: 8, height: 8).shadow(color: tint.opacity(0.8), radius: 4).padding(14)
                .accessibilityHidden(true)
        }
        // The sparkline is decorative here (its values are the tile's history, already summarised by the caption).
    }
}

/// Responsive grid of `DetailTile`s.
struct DetailGrid<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: NoopMetrics.gap)], spacing: NoopMetrics.gap, content: content)
    }
}

/// "▲ 4 vs 30-day avg" style comparison against your own recent baseline.
private func versus(_ value: Double?, _ base: Double?, unit: String, decimals: Int = 0,
                    higherIsBetter: Bool?) -> (String, Color)? {
    guard let value, let base else { return nil }
    let d = value - base
    let tiny = abs(d) < pow(10, -Double(decimals)) / 2
    let text = tiny ? "In line with your 30-day average"
        : String(format: "%@ %.\(decimals)f %@ vs 30-day avg", d > 0 ? "▲" : "▼", abs(d), unit)
    guard let hib = higherIsBetter, !tiny else { return (text, StrandPalette.textSecondary) }
    return (text, (d > 0) == hib ? StrandPalette.statusPositiveInk : StrandPalette.statusWarningInk)
}

private struct HeroCard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack(alignment: .center, spacing: 28) { content() }
            .padding(NoopMetrics.cardPadding + 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .strandSurface()
    }
}

// MARK: - Recovery

struct RecoveryDetailView: View {
    @EnvironmentObject var repo: Repository
    let day: DailyMetric?
    let days: [DailyMetric]
    let official: Bool
    let back: () -> Void

    @State private var maxHRV: Repository.NightlyMaxHRVResult?
    /// The night `maxHRV` belongs to: a refresh of the same night keeps the shown value until the new one arrives.
    @State private var maxHRVDay: String?

    /// The shown HRV with the source it ACTUALLY came from and that source's history (field-level; issue #17 review: a day
    /// with an imported recovery but no imported HRV shows NOOP's HRV and must be judged against NOOP's baseline).
    private var dayKey: String { day?.day ?? "" }
    private var hrvReading: Repository.FieldReading? { repo.fieldReading(day: dayKey) { $0.avgHrv } }
    /// Skin temperature resolved the same way: imported = absolute wrist °C, NOOP = change from baseline. Never mixed.
    private var tempReading: Repository.FieldReading? { repo.fieldReading(day: dayKey) { $0.skinTempDevC } }
    /// Shared personal-baseline rule (`PersonalRangePosition`, same as the Health Monitor); nil while < 14 prior nights.
    private func hrvPosition(_ d: DailyMetric?) -> (PersonalRangePosition, PersonalBaseline)? {
        guard let d, let r = hrvReading else { return nil }
        return PersonalRangePosition.assess(day: d.day, value: r.value, points: r.history, metric: .hrv)
    }
    /// Up to 14 values from one source only, ending at the shown night (no mixed-source sparklines).
    private func spark(_ r: Repository.FieldReading?) -> [Double]? {
        r.map { Array($0.history.filter { $0.day <= dayKey }.map(\.value).suffix(14)) }
    }

    var body: some View {
        let d = day
        let score = d?.recovery
        let tint = score.map { StrandPalette.recoveryColor($0) } ?? StrandPalette.textTertiary
        let key = d?.day ?? ""
        VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            DetailHeader(title: "Recovery", tint: tint, back: back)
            HeroCard {
                ProgressRing(fraction: (score ?? 0) / 100, tint: tint, lineWidth: 16) {
                    VStack(spacing: 0) {
                        Text(score.map { "\(Int($0.rounded()))" } ?? "—")
                            .font(.system(size: 46, weight: .bold).monospacedDigit())
                            .foregroundStyle(score == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                        if score != nil { Text("%").font(.system(size: 13, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary) }
                    }
                }
                .frame(width: 168, height: 168)
                VStack(alignment: .leading, spacing: 8) {
                    Text(score.map { StrandPalette.recoveryState($0).capitalized } ?? "No data")
                        .font(.system(size: 28, weight: .bold)).foregroundStyle(StrandPalette.scoreInk(tint))
                    Text(summary(d)).font(.system(size: 14)).foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(official ? "WHOOP score" : "NOOP estimate · weighs HRV ~60%, resting HR ~20%, sleep ~15%, breathing ~5%")
                        .font(.system(size: 11)).foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            DetailGrid {
                let hrv = hrvCaption(d)
                DetailTile(title: "Heart rate variability", value: d?.avgHrv.map { "\(Int($0.rounded()))" }, unit: "ms",
                         caption: hrv.0, captionColor: hrv.1, tint: StrandPalette.metricPurple, spark: spark(hrvReading))
                DetailTile(title: "Nightly maximum HRV (NOOP)", value: maxHRVValue, unit: maxHRVValue == nil ? nil : "ms",
                         caption: maxHRVCaption, tint: StrandPalette.metricPurple, details: maxHRVDetails)
                let rhr = versus(d?.restingHr.map(Double.init), DayMath.baseline(days, before: key) { $0.restingHr.map(Double.init) },
                                 unit: "bpm", higherIsBetter: false)
                DetailTile(title: "Resting heart rate", value: d?.restingHr.map(String.init), unit: "bpm",
                         caption: rhr?.0, captionColor: rhr?.1 ?? StrandPalette.textSecondary, tint: StrandPalette.metricRose,
                         spark: DayMath.series(days, upTo: key) { $0.restingHr.map(Double.init) })
                let resp = versus(d?.respRateBpm, DayMath.baseline(days, before: key) { $0.respRateBpm }, unit: "br/min",
                                  decimals: 1, higherIsBetter: nil)
                DetailTile(title: "Respiratory rate", value: d?.respRateBpm.map { String(format: "%.1f", $0) }, unit: "br/min",
                         caption: resp?.0, tint: StrandPalette.accent,
                         spark: DayMath.series(days, upTo: key) { $0.respRateBpm })
                DetailTile(title: "Blood oxygen", value: d?.spo2Pct.map { String(format: "%.0f", $0) }, unit: "%",
                         caption: d?.spo2Pct == nil ? "Not reported for this night" : "Average during sleep",
                         tint: StrandPalette.metricCyan, spark: DayMath.series(days, upTo: key) { $0.spo2Pct })
                // WHOOP's export is absolute wrist °C; NOOP stores a change from baseline. Never show one as the other.
                // The field's own source picks unit style and label; an unresolvable source shows no value rather than a guess.
                let temp = tempReading
                DetailTile(title: "Skin temperature",
                         value: temp.map { String(format: $0.source == .imported ? "%.1f" : "%+.1f", $0.value) }, unit: temp == nil ? nil : "°C",
                         caption: temp == nil ? (d?.skinTempDevC == nil ? "Not reported for this night" : "Unavailable: source of this value is unknown")
                             : temp!.source == .imported ? "Wrist temperature (WHOOP import)" : "Change from your baseline (NOOP)",
                         tint: StrandPalette.metricAmber, spark: spark(temp))
                DetailTile(title: "Sleep", value: d?.totalSleepMin.map { DayMath.hm($0) },
                         caption: d?.efficiency.map { String(format: "%.0f%% efficiency", $0) } ?? "No sleep recorded",
                         tint: StrandPalette.sleepLight, spark: DayMath.series(days, upTo: key) { $0.totalSleepMin })
            }
        }
        // Re-run when the night, the stored data (late sync, rescoring, corrected sleep) or the shown source changes.
        // SwiftUI cancels the superseded task; a cancelled lookup never overwrites the newer result.
        .task(id: Repository.NightlyMaxHRVRequest(day: key, dataVersion: repo.dataVersion, showingImport: official)) {
            if maxHRVDay != key { maxHRV = nil }
            let result: Repository.NightlyMaxHRVResult = key.isEmpty ? .unavailable("No night selected")
                : await repo.nightlyMaxHRV(day: key, showingImport: official)
            guard !Task.isCancelled else { return }
            maxHRV = result
            maxHRVDay = key
        }
    }

    /// Median-centred reading: within one robust spread of your median is "typical", not "below your norm".
    private func hrvCaption(_ d: DailyMetric?) -> (String?, Color) {
        guard d?.avgHrv != nil else { return (nil, StrandPalette.textSecondary) }
        // A value whose source can't be resolved gets no interpretation (never judged against the wrong baseline).
        guard let r = hrvReading else { return ("No personal-range reading: source of this value is unknown", StrandPalette.textSecondary) }
        let from = r.source == .imported ? "WHOOP import" : "NOOP"
        guard let (pos, b) = hrvPosition(d) else { return ("\(from) · building your personal range (14 earlier nights needed)", StrandPalette.textSecondary) }
        let text = "\(pos.label) · \(from) median \(Int(b.median.rounded())) ms, range \(Int(b.low.rounded()))–\(Int(b.high.rounded()))"
        let color: Color = switch pos {
        case .typical: StrandPalette.statusPositiveInk
        case .higherThanUsual, .lowerThanUsual: StrandPalette.textSecondary
        case .aboveRange, .belowRange: StrandPalette.statusWarningInk
        }
        return (text, color)
    }

    private var maxHRVValue: String? {
        if case .value(let n) = maxHRV { return "\(Int(n.max.rmssd.rounded()))" }
        return nil
    }
    /// Short, always-visible summary: whose data it is and that recovery does not use it.
    private var maxHRVCaption: String {
        switch maxHRV {
        case nil: return "Calculating…"
        case .value?:
            // Always NOOP's own strap data, whichever source the recovery values beside it come from.
            return official ? "NOOP strap data, not the WHOOP import · not used for recovery"
                : "NOOP strap data · not used for recovery"
        case .unavailable?: return "Unavailable for this night"
        }
    }

    /// Eligible-night context, one fact per line so none is cut off at narrow tile widths.
    private var maxHRVDetails: [String] {
        if case .unavailable(let why)? = maxHRV { return [why] }
        guard case .value(let n)? = maxHRV else { return [] }
        let sleep = "\(DayMath.clock(n.sleepStart))–\(DayMath.clock(n.sleepEnd))" + (n.fragments > 1 ? " in \(n.fragments) parts" : "")
        return MaxHRVCaption.details(windowStart: DayMath.clock(n.max.windowStart), sleep: sleep, validWindows: n.max.validWindows)
    }

    private func summary(_ d: DailyMetric?) -> String {
        guard let d, let r = d.recovery else { return "No recovery score for this day yet. Wear the strap overnight or import your WHOOP export." }
        let lead = r >= 67 ? "Your body is well recovered" : r >= 34 ? "Recovery is moderate" : "Recovery is low"
        var tail = ""
        if let (pos, _) = hrvPosition(d) {
            tail = switch pos {
            case .typical: ", with HRV typical for you."
            case .higherThanUsual: ", with HRV within your range and higher than usual."
            case .lowerThanUsual: ", with HRV within your range but lower than usual."
            case .aboveRange: ", with HRV above your usual range."
            case .belowRange: ", with HRV below your usual range."
            }
        } else { tail = "." }
        return lead + tail
    }
}

/// Detail lines for the nightly maximum HRV tile (pure, so the wording is testable).
enum MaxHRVCaption {
    static func details(windowStart: String, sleep: String, validWindows: Int) -> [String] {
        ["Highest 5-min RMSSD at \(windowStart)",
         "Main sleep \(sleep)",
         "\(validWindows) clean \(validWindows == 1 ? "window" : "windows")"]
    }
}

// MARK: - Sleep

struct SleepDetailView: View {
    @EnvironmentObject var repo: Repository
    let day: DailyMetric?
    let days: [DailyMetric]
    let back: () -> Void

    @State private var sessions: [CachedSleepSession] = []
    @State private var need: SleepNeed.Summary?
    @State private var importedDebt: Double?

    private var key: String { day?.day ?? "" }

    /// The longest session ending on this day (the night's main sleep), per recent day.
    private var nights: [CachedSleepSession] {
        var best: [String: CachedSleepSession] = [:]
        for s in sessions {
            let k = Repository.dayString(Date(timeIntervalSince1970: TimeInterval(s.endTs)))
            if let cur = best[k], cur.endTs - cur.startTs >= s.endTs - s.startTs { continue }
            best[k] = s
        }
        return best.keys.sorted().map { best[$0]! }
    }
    private var tonight: CachedSleepSession? {
        guard let r = DayMath.range(key) else { return nil }
        return SleepTimeline.pick(sessions, range: r, day: day)
    }
    /// Zone the shown night was slept in; every clock time of that night is read in it.
    private var nightZone: TimeZone {
        tonight.map { ZoneTimeline.shared.zone(forSpan: $0.startTs, $0.endTs) } ?? .autoupdatingCurrent
    }
    /// Real sleep onset / final wake as unix seconds (stage timeline), falling back to the session's bed / wake times.
    private var onsetWake: (onset: Int, wake: Int)? {
        guard let t = tonight else { return nil }
        if let tl = SleepTimeline.intervals(session: t) {
            let asleep = tl.filter { $0.stage != .awake }
            if let f = asleep.first, let l = asleep.last {
                return (t.startTs + Int(f.start), t.startTs + Int(l.end))
            }
        }
        return (t.startTs, t.endTs)
    }

    var body: some View {
        let d = day
        let asleep = d?.totalSleepMin
        let tint = StrandPalette.sleepLight
        VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            DetailHeader(title: "Sleep", tint: tint, back: back)
            HeroCard {
                ProgressRing(fraction: need.map { min(1, $0.asleepMin / max($0.needMin, 1)) } ?? 0, tint: tint, lineWidth: 16) {
                    VStack(spacing: 2) {
                        Text(asleep.map { DayMath.hm($0) } ?? "—")
                            .font(.system(size: 30, weight: .bold).monospacedDigit())
                            .foregroundStyle(asleep == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                            .minimumScaleFactor(0.6).lineLimit(1)
                        Text("asleep").font(.system(size: 12, weight: .medium)).foregroundStyle(StrandPalette.textSecondary)
                    }
                }
                .frame(width: 168, height: 168)
                VStack(alignment: .leading, spacing: 10) {
                    if let n = need {
                        Text("\(Int((n.asleepMin / max(n.needMin, 1) * 100).rounded()))% of your sleep need")
                            .font(.system(size: 22, weight: .bold)).foregroundStyle(StrandPalette.textPrimary)
                        Text(n.isOfficial ? "WHOOP target · \(DayMath.hm(n.needMin))"
                                           : "Historical performance target · \(DayMath.hm(n.needMin))")
                            .font(.system(size: 14)).foregroundStyle(StrandPalette.textSecondary)
                        Text(n.isOfficial ? importedDebt.map { "WHOOP import · Sleep debt \(DayMath.hm($0))" } ?? "WHOOP import"
                                          : "NOOP sleep performance")
                            .font(.system(size: 11)).foregroundStyle(StrandPalette.textTertiary)
                    } else {
                        Text("No sleep recorded").font(.system(size: 22, weight: .bold)).foregroundStyle(StrandPalette.textTertiary)
                    }
                    if d?.totalSleepMin != nil {
                        SleepStageBar(deep: d?.deepMin, rem: d?.remMin, light: d?.lightMin)
                    }
                }
            }
            nightTimeline
            if !key.isEmpty { SleepNeedCard(day: key) }
            DetailGrid {
                DetailTile(title: "Hours of sleep", value: asleep.map { DayMath.hm($0) },
                         caption: onsetWake.map { "Asleep \(DayMath.clock($0.onset, in: nightZone)) → \(DayMath.clock($0.wake, in: nightZone))" },
                         tint: tint, spark: DayMath.series(days, upTo: key) { $0.totalSleepMin })
                let c = consistency
                DetailTile(title: "Consistency", value: c.map { "\(Int($0.score.rounded()))" }, unit: c == nil ? nil : "%",
                         caption: c.map { "Bed ±\(Int($0.bedSD.rounded())) min · wake ±\(Int($0.wakeSD.rounded())) min" } ?? "Needs 3+ nights",
                         tint: StrandPalette.accent)
                DetailTile(title: "Efficiency", value: d?.efficiency.map { String(format: "%.0f", $0) }, unit: "%",
                         caption: "Time asleep while in bed", tint: StrandPalette.statusPositive,
                         spark: DayMath.series(days, upTo: key) { $0.efficiency })
                let rest = (d?.deepMin ?? 0) + (d?.remMin ?? 0)
                DetailTile(title: "Restorative sleep", value: d?.totalSleepMin == nil ? nil : DayMath.hm(rest),
                         caption: asleep.flatMap { $0 > 0 ? String(format: "%.0f%% of the night (deep + REM)", rest / $0 * 100) : nil },
                         tint: StrandPalette.sleepDeep)
                DetailTile(title: "Deep sleep", value: d?.deepMin.map { DayMath.hm($0) }, tint: StrandPalette.sleepDeep,
                         spark: DayMath.series(days, upTo: key) { $0.deepMin })
                DetailTile(title: "REM sleep", value: d?.remMin.map { DayMath.hm($0) }, tint: StrandPalette.sleepREM,
                         spark: DayMath.series(days, upTo: key) { $0.remMin })
                DetailTile(title: "Light sleep", value: d?.lightMin.map { DayMath.hm($0) }, tint: StrandPalette.sleepLight)
                DetailTile(title: "Disturbances", value: d?.disturbances.map(String.init),
                         caption: d?.disturbances == nil ? nil : "Times you woke during the night",
                         tint: StrandPalette.sleepAwake)
                DetailTile(title: "Resting HR & HRV", value: d?.restingHr.map { "\($0)" }, unit: "bpm",
                         caption: d?.avgHrv.map { "HRV \(Int($0.rounded())) ms during sleep" }, tint: StrandPalette.metricRose)
            }
            Text("Sleep stress isn't shown: it needs a stress model that NOOP doesn't have yet.")
                .font(.system(size: 11)).foregroundStyle(StrandPalette.textTertiary)
        }
        .task(id: "\(key)-\(repo.dataVersion)") { await load() }
    }

    /// The night as a large stage-over-time graph: hover anywhere to read the stage and clock time, with when you fell
    /// asleep and woke up above it. Only genuine timestamped stages are drawn: imported nights hold stage totals only, so
    /// they get a note instead of an invented order.
    @ViewBuilder private var nightTimeline: some View {
        if let ivs = SleepTimeline.intervals(session: tonight) {
            let asleepIvs = ivs.filter { $0.stage != .awake }
            let origin = tonight.map { TimeInterval($0.startTs) }
            let fell = asleepIvs.first?.start
            let woke = asleepIvs.last?.end
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Night timeline").font(.system(size: 17, weight: .semibold)).foregroundStyle(StrandPalette.textPrimary)
                    Spacer()
                    Text("Move across the night to see the stage, minute by minute").font(.system(size: 12)).foregroundStyle(StrandPalette.textTertiary)
                }
                HStack(spacing: NoopMetrics.gap) {
                    timeStat("Fell asleep", clockAt(origin, fell), StrandPalette.sleepLight)
                    timeStat("Woke up", clockAt(origin, woke), StrandPalette.accent)
                    if let t = tonight { timeStat("Time in bed", DayMath.hm(Double(t.endTs - t.startTs) / 60), StrandPalette.sleepDeep) }
                }
                Hypnogram(intervals: ivs, height: 280, showsStageAxis: true,
                          nightStart: tonight.map { Date(timeIntervalSince1970: TimeInterval($0.startTs)) },
                          scrubsByMinute: true, showsTimeAxis: true, timeZone: nightZone)
            }
            .padding(NoopMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .strandSurface()
        } else if tonight != nil {
            VStack(alignment: .leading, spacing: 6) {
                Text("Night timeline").font(.system(size: 17, weight: .semibold)).foregroundStyle(StrandPalette.textPrimary)
                Text("Stage timeline unavailable: this night has stage totals only (an import), so the order of stages isn't known. Nights scored from your strap show their estimated timeline.")
                    .font(.system(size: 12)).foregroundStyle(StrandPalette.textTertiary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(NoopMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .strandSurface()
        }
    }

    private var d0: DailyMetric? { day }

    private func clockAt(_ origin: TimeInterval?, _ offset: TimeInterval?) -> String {
        guard let origin, let offset else { return "—" }
        return DayMath.clock(Int(origin + offset), in: nightZone)
    }

    private func timeStat(_ label: String, _ value: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary)
            Text(value).font(.system(size: 22, weight: .bold).monospacedDigit()).foregroundStyle(tint)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StrandPalette.surfaceInset, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// How steady bed and wake times are across the last 7 nights: 100% = identical, 0% = 2 h of spread or more.
    private var consistency: (score: Double, bedSD: Double, wakeSD: Double)? {
        let recent = nights.filter { Repository.dayString(Date(timeIntervalSince1970: TimeInterval($0.endTs))) <= key }.suffix(7)
        guard recent.count >= 3 else { return nil }
        func minutesIntoDay(_ ts: Int, shiftNoon: Bool) -> Double {
            let hm = ZoneTimeline.shared.hourMinute(ts)
            var m = Double(hm.hour * 60 + hm.minute)
            if shiftNoon { m = (m + 720).truncatingRemainder(dividingBy: 1440) }   // bedtimes wrap past midnight
            return m
        }
        func sd(_ v: [Double]) -> Double {
            let mean = v.reduce(0, +) / Double(v.count)
            return (v.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(v.count)).squareRoot()
        }
        let bed = sd(recent.map { minutesIntoDay($0.startTs, shiftNoon: true) })
        let wake = sd(recent.map { minutesIntoDay($0.endTs, shiftNoon: false) })
        return (max(0, 100 - (bed + wake) / 2 / 1.2), bed, wake)
    }

    private func load() async {
        guard let r = DayMath.range(key) else { return }
        // The merged list (WHOOP import plus the strap's own scored nights), so on-device nights have their real times.
        sessions = repo.sleeps.filter { $0.endTs >= r.from - 8 * 86_400 && $0.startTs <= r.to + 12 * 3_600 }
        let loadedKey = key
        let store = await repo.storeHandle()
        let needMin = (try? await store?.metricSeries(deviceId: repo.deviceId, key: "sleep_need_min",
                                                      from: loadedKey, to: loadedKey))?.first?.value
        let debt = (try? await store?.metricSeries(deviceId: repo.deviceId, key: "sleep_debt_min",
                                                   from: loadedKey, to: loadedKey))?.first?.value
        guard !Task.isCancelled, loadedKey == key else { return }
        let recent = days.filter { $0.day < key }.suffix(14).compactMap(\.totalSleepMin)
        if let imported = SleepNeed.summarize(officialNeed: needMin, officialDebt: debt,
                                              asleep: repo.official[key]?.totalSleepMin, recentAsleep: []),
           imported.isOfficial {
            need = imported
            importedDebt = debt.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        } else {
            importedDebt = nil
            need = SleepNeed.summarize(officialNeed: nil, officialDebt: nil,
                                       asleep: day?.totalSleepMin, recentAsleep: recent)
        }
    }
}

// MARK: - Strain

struct StrainDetailView: View {
    @EnvironmentObject var repo: Repository
    @EnvironmentObject var profile: ProfileStore
    let day: DailyMetric?
    let dayKey: String
    let days: [DailyMetric]
    let back: () -> Void

    @State private var cached: DayHRStats?
    @State private var workouts: [WorkoutRow] = []
    @State private var selectedWorkout: WorkoutSelection?
    @State private var strapSteps: StepCounterSample.Window?
    @State private var activity: ActivityCoverage?
    @State private var load: DayLoadRecord?

    private static let strengthWords = ["strength", "weight", "lift", "functional", "crossfit", "gym", "resistance", "hiit"]

    /// Built once per load (it sorts a day of samples), not per render.
    private var stats: DayHRStats { cached ?? DayHRStats(hr: [], inputs: .init(profile), restingHR: nil) }
    private var zones: HRZoneSet { stats.zoneSet }
    private var strengthSeconds: Double {
        workouts.filter { w in Self.strengthWords.contains { w.sport.lowercased().contains($0) } }
            .reduce(0) { $0 + ($1.durationS ?? Double(max($1.endTs - $1.startTs, 0))) }
    }

    var body: some View {
        let v = day?.strain
        let tint = v.map { StrandPalette.strainColor($0) } ?? StrandPalette.scoreMissing
        VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            DetailHeader(title: "Strain", tint: tint, back: back)
            HeroCard {
                ProgressRing(fraction: (v ?? 0) / 21, tint: tint, lineWidth: 16) {
                    VStack(spacing: 0) {
                        Text(v.map { String(format: "%.1f", $0) } ?? "—")
                            .font(.system(size: 46, weight: .bold).monospacedDigit())
                            .foregroundStyle(v == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                        Text("of 21").font(.system(size: 13, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary)
                    }
                }
                .frame(width: 168, height: 168)
                VStack(alignment: .leading, spacing: 8) {
                    Text(v.map(word) ?? "No data").font(.system(size: 28, weight: .bold)).foregroundStyle(StrandPalette.scoreInk(tint))
                    Text(v == nil ? "No strain recorded for this day yet."
                                  : "Cardiovascular load from your awake-time heart rate, on a 0–21 scale. A high score means a high load, not a bad day. Muscular work isn't measured.")
                        .font(.system(size: 14)).foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let coverageNote {
                        Text(coverageNote).font(.system(size: 12)).foregroundStyle(StrandPalette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            zoneCard

            DetailGrid {
                let st = stats
                DetailTile(title: "Active time", value: st.isEmpty ? nil : DayMath.hm(awakeActiveMin ?? st.activeMin),
                           caption: st.isEmpty ? "No heart-rate data for this day" : "Zone 2 or higher, from your strap",
                           tint: StrandPalette.statusPositive)
                DetailTile(title: "Energy burned", value: st.kcal.map { "\(Int($0.rounded()))" }, unit: "kcal",
                           caption: st.isEmpty ? nil : "Estimated from heart rate over \(DayMath.hm(st.coveredS / 60)) recorded",
                           tint: StrandPalette.metricAmber)
                DetailTile(title: "Average heart rate", value: st.average.map(String.init), unit: "bpm",
                           caption: st.low.map { "Low \($0.bpm) at \(DayMath.clock($0.ts))" }, tint: StrandPalette.metricRose)
                DetailTile(title: "Peak heart rate", value: st.peak.map { "\($0.bpm)" }, unit: "bpm",
                           caption: st.peak.map { "At \(DayMath.clock($0.ts)) · \(Int((Double($0.bpm) / max(zones.maxHR, 1) * 100).rounded()))% of max" },
                           tint: StrandPalette.statusCritical)
                DetailTile(title: "Workouts", value: "\(workouts.count)",
                           caption: workouts.isEmpty ? "None detected or logged" : DayMath.hm(workouts.reduce(0) { $0 + ($1.durationS ?? 0) } / 60) + " total",
                           tint: StrandPalette.metricAmber)
                if strengthSeconds > 0 {
                    DetailTile(title: "Strength time", value: DayMath.hm(strengthSeconds / 60),
                               caption: "Weights, gym and functional sessions", tint: StrandPalette.metricRose)
                }
                if let a = activity { Self.activityTile(a) }
                if let s = strapSteps { Self.stepsTile(s) }
            }
            .id("strain-tiles")

            if !workouts.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Workouts").font(.system(size: 17, weight: .semibold)).foregroundStyle(StrandPalette.textPrimary)
                    ForEach(Array(workouts.enumerated()), id: \.offset) { _, w in
                        Button { selectedWorkout = WorkoutSelection(row: w) } label: { workoutRow(w).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
        .task(id: "\(dayKey)-\(repo.dataVersion)") { await load() }
        .sheet(item: $selectedWorkout) { WorkoutDetailView(workout: $0.row) }
    }

    static func duration(_ seconds: Int) -> String { DayMath.hm(Double(seconds) / 60) }

    /// Durations as VoiceOver should say them: "11 hours, 50 minutes", never "11h 50m" (read as meters).
    static func spokenDuration(_ seconds: Int) -> String {
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.allowedUnits = [.hour, .minute]
        return f.string(from: TimeInterval((seconds + 30) / 60 * 60)) ?? ""
    }

    /// #83 Walking & running tile; experimental, partial totals shown as "≥" and spoken as "at least".
    static func activityTile(_ a: ActivityCoverage) -> DetailTile {
        let caption = a.caption(duration: duration) + " · experimental"
        return DetailTile(title: "Walking & running", value: a.value(duration: duration), caption: caption,
                          tint: StrandPalette.statusPositive, details: a.details(duration: duration),
                          spoken: [(a.isLowerBound ? "at least " : "") + spokenDuration(a.activeSeconds),
                                   a.caption(duration: spokenDuration) + ", experimental"]
                            + a.details(duration: spokenDuration).map { $0.replacingOccurrences(of: " · ", with: ", ") })
    }

    /// Strap step-counter tile (counter accepted as accurate by the owner 2026-11-27, #84); an incomplete count is "≥" and spoken as "at least".
    static func stepsTile(_ s: StepCounterSample.Window) -> DetailTile {
        let n = s.steps.formatted()
        return DetailTile(title: "Steps", value: (s.isComplete ? "" : "≥ ") + n,
                          caption: "Recorded strap increases",
                          tint: StrandPalette.statusPositive, details: stepDetails(s),
                          spoken: [(s.isComplete ? "" : "at least ") + n + " steps", "Recorded strap increases"]
                            + stepDetails(s, duration: spokenDuration))
    }

    /// Walking/running time over the day's synced seconds (#83), from the same window as the steps tile.
    static func activity(_ w: StepCounterSample.Window?, day: (from: Int, to: Int), now: Date = Date()) -> ActivityCoverage? {
        w.map { ActivityCoverage.compute(window: $0, dayStart: day.from, dayEnd: day.to, now: Int(now.timeIntervalSince1970)) }
    }

    /// What the step count leaves out (walking/running time is its own tile).
    static func stepDetails(_ s: StepCounterSample.Window, duration: (Int) -> String = duration) -> [String] {
        var out: [String] = []
        if !s.hasStartReference { out.append("Counted from the first synced step of the day.") }
        if s.resets > 0 { out.append("Counter reset detected; steps after it are counted from the strap's new count.") }
        if s.unknownSeconds >= 60 {
            out.append("No synced data for \(duration(s.unknownSeconds)); walking and running time there is not counted.")
        }
        out.append("The strap resets this counter on its own (seen right after alarm wake-ups and once after it was taken off) and its accuracy is unverified, so this may be an incomplete daily count.")
        return out
    }

    /// Minutes in Zone 2 or higher while awake, when NOOP scored the day.
    private var awakeActiveMin: Double? {
        load?.summary.map { Double($0.zoneSeconds[2...5].reduce(0, +)) / 60 }
    }

    /// Says how much of the awake day the score covers, or why there is none. Only for a score NOOP computed: imports win.
    private var coverageNote: String? {
        guard let load, let summary = load.summary else { return nil }
        if load.status == .insufficient, day?.strain == nil { return "Too little awake-time heart-rate data to score this day." }
        guard load.strainIndex == day?.strain else { return nil }
        var parts: [String] = []
        if load.status == .partial {
            parts.append("Based on \(DayMath.hm(Double(summary.observedS) / 60)) of awake time recorded. Time not recorded is unknown, not rest.")
        }
        if load.reasons.contains(where: LoadReason.sleepUncertainty.contains) {
            parts.append("Sleep isn't fully classified for this day, so this may change.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private var zoneCard: some View {
        // The same seconds the score was computed from, as a zone spectrum (shared with Activity Trends). Zone 0 is shown
        // for context and carries no load; awake time with no supported reading is its own hatched slice, never a zone.
        let summary = load?.summary
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Awake-time heart-rate zones").font(.system(size: 17, weight: .semibold)).foregroundStyle(StrandPalette.textPrimary)
                Spacer()
                Text(summary == nil ? "Shown once this day is scored" : "Max HR \(Int(zones.maxHR.rounded())) bpm")
                    .font(.system(size: 12)).foregroundStyle(StrandPalette.textTertiary)
            }
            if let summary, summary.zoneSeconds.count >= 6 {
                ZoneSpectrum((0...5).map { z in
                    ZoneSpectrumSegment(zone: z, seconds: summary.zoneSeconds[z],
                                        range: z == 0 ? "<\(Int(zones.zones[0].lower.rounded())) bpm"
                                                      : "\(Int(zones.zones[z - 1].lower.rounded()))–\(Int(zones.zones[z - 1].upper.rounded())) bpm")
                }, gapSeconds: summary.unknownS, gapLabel: "Not recorded")
            } else {
                Text("Zone time appears after NOOP scores this day from the strap's heart rate.")
                    .font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
            }
        }
        .padding(NoopMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .strandSurface()
    }

    private func workoutTint(_ w: WorkoutRow) -> Color {
        w.strain.map { StrandPalette.strainColor($0) } ?? StrandPalette.scoreMissing
    }

    private func workoutRow(_ w: WorkoutRow) -> some View {
        let secs = w.durationS ?? Double(max(w.endTs - w.startTs, 0))
        return HStack(spacing: 14) {
            Image(systemName: "figure.run").font(.system(size: 14, weight: .semibold))
                .foregroundStyle(workoutTint(w)).frame(width: 30, height: 30)
                .background(workoutTint(w).opacity(0.2), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(w.sport).font(.system(size: 14, weight: .semibold)).foregroundStyle(StrandPalette.textPrimary)
                Text("\(DayMath.clock(w.startTs)) · \(DayMath.hm(secs / 60))" + (w.avgHr.map { " · avg \($0) bpm" } ?? ""))
                    .font(.system(size: 12)).foregroundStyle(StrandPalette.textSecondary)
            }
            Spacer()
            if let s = w.strain {
                Text(String(format: "%.1f", s)).font(.system(size: 18, weight: .bold).monospacedDigit())
                    .foregroundStyle(StrandPalette.scoreInk(StrandPalette.strainColor(s)))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .strandSurface(cornerRadius: 16)
    }

    private func word(_ v: Double) -> String {
        switch v {
        case ..<6:  return "Light load"
        case ..<10: return "Moderate load"
        case ..<14: return "Strenuous"
        default:    return "All out"
        }
    }

    private func load() async {
        guard let r = DayMath.range(dayKey) else { return }
        let samples = await repo.hrSamples(from: r.from, to: r.to, limit: 200_000)
        load = await repo.dayLoad(dayKey)
        cached = await DayHRStats.build(hr: samples, profile: profile, restingHR: day?.restingHr, maxHR: load?.calibration.hrMax)
        workouts = await repo.workoutRows().filter { $0.startTs >= r.from && $0.startTs < r.to }.sorted { $0.startTs < $1.startTs }
        strapSteps = await repo.strapSteps(from: r.from, to: r.to)
        activity = Self.activity(strapSteps, day: r)
    }
}
