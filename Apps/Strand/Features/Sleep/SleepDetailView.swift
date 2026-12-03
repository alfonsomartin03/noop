import SwiftUI
import StrandDesign
import StrandAnalytics
import WhoopStore
import WhoopProtocol

// MARK: - Sleep

struct SleepDetailView: View {
    @EnvironmentObject var repo: Repository
    @EnvironmentObject var profile: ProfileStore
    let day: DailyMetric?
    let days: [DailyMetric]
    let back: () -> Void

    @State private var sessions: [CachedSleepSession] = []
    @State private var need: SleepNeed.Summary?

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
                ProgressRing(fraction: goal.map { min(1, $0.asleep / max($0.minutes, 1)) } ?? 0, tint: tint, lineWidth: 16) {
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
                    if let g = goal {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(Int((g.asleep / max(g.minutes, 1) * 100).rounded()))%")
                                .font(.system(size: 34, weight: .bold).monospacedDigit()).foregroundStyle(StrandPalette.textPrimary)
                            Text("of \(DayMath.hm(g.minutes)) \(g.name)")
                                .font(.system(size: 14)).foregroundStyle(StrandPalette.textSecondary)
                        }
                    } else {
                        Text("No sleep recorded").font(.system(size: 22, weight: .bold)).foregroundStyle(StrandPalette.textTertiary)
                    }
                    if d?.totalSleepMin != nil {
                        SleepStageBar(deep: d?.deepMin, rem: d?.remMin, light: d?.lightMin)
                    }
                }
            }
            if !key.isEmpty { SleepPlanRow(day: key) }
            nightTimeline
            DetailGrid {
                let c = consistency
                DetailTile(title: "Consistency", value: c.map { "\(Int($0.score.rounded()))" }, unit: c == nil ? nil : "%",
                         caption: c.map { "Bed ±\(Int($0.bedSD.rounded()))m · wake ±\(Int($0.wakeSD.rounded()))m" },
                         tint: StrandPalette.accent)
                DetailTile(title: "Efficiency", value: d?.efficiency.map { String(format: "%.0f", $0) }, unit: "%", tint: StrandPalette.statusPositive)
                let rest = (d?.deepMin ?? 0) + (d?.remMin ?? 0)
                DetailTile(title: "Restorative", value: d?.totalSleepMin == nil ? nil : DayMath.hm(rest),
                         caption: asleep.flatMap { $0 > 0 ? String(format: "%.0f%% deep + REM", rest / $0 * 100) : nil },
                         tint: StrandPalette.sleepDeep)
                DetailTile(title: "Disturbances", value: d?.disturbances.map(String.init),
                         tint: StrandPalette.sleepAwake)
                DetailTile(title: "Resting HR", value: d?.restingHr.map { "\($0)" }, unit: "bpm",
                         caption: d?.avgHrv.map { "HRV \(Int($0.rounded())) ms" }, tint: StrandPalette.metricRose)
            }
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
                Text("Night").font(.system(size: 17, weight: .semibold)).foregroundStyle(StrandPalette.textPrimary)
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
                Text("Night").font(.system(size: 17, weight: .semibold)).foregroundStyle(StrandPalette.textPrimary)
                Text("Stage totals only").font(.system(size: 12)).foregroundStyle(StrandPalette.textTertiary)
            }
            .padding(NoopMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .strandSurface()
        }
    }

    private var d0: DailyMetric? { day }

    /// What the night is measured against, one number: WHOOP's reported need on imported nights, else the target set
    /// the evening before, else (no estimate) the usual sleep.
    private var goal: (asleep: Double, minutes: Double, name: String)? {
        guard let n = need else { return nil }
        if n.isOfficial { return (n.asleepMin, n.needMin, "need") }
        if repo.sleepNeedNights[key] != nil, let eve = SleepNeed.previousDate(key),
           let target = repo.sleepEstimate(on: eve, age: profile.sleepNeedAge)?.upcomingMin {
            return (n.asleepMin, target, "target")
        }
        return (n.asleepMin, n.needMin, "usual")
    }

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
        } else {
            need = SleepNeed.summarize(officialNeed: nil, officialDebt: nil,
                                       asleep: day?.totalSleepMin, recentAsleep: recent)
        }
    }
}
