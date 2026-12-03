import Foundation
import StrandAnalytics
import WhoopProtocol
import WhoopStore

// perf_probe — times the real read and processing steps behind NOOP's screens and scoring. Build with -c release.
//
// Opening a store runs migrations, so ALWAYS point this at a COPY of the database:
//   sqlite3 "file:<app db>?mode=ro" ".backup /path/to/copy.sqlite"
//   swift run -c release perf_probe /path/to/copy.sqlite <device-id> <age> [hrMaxOverride]
//
// Figures are medians of repeated runs on one machine and one person's history: representative, not a benchmark.

let args = CommandLine.arguments
guard args.count >= 4, let age = Double(args[3]) else {
    print("usage: perf_probe <copy.sqlite> <device-id> <age> [hrMaxOverride]"); exit(2)
}
let rawId = args[2], computedId = rawId + "-noop"
let maxHR = args.count > 4 ? Double(args[4]) : nil
let profile = UserProfile(weightKg: 68, heightCm: 165, age: age)

extension String {
    var hashStable: String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }
}

func ms(_ start: ContinuousClock.Instant) -> Double {
    let d = ContinuousClock.now - start
    return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}
func timed<T>(_ label: String, runs: Int = 5, _ body: () async throws -> T) async rethrows -> T {
    var times: [Double] = [], out: T? = nil
    for _ in 0..<runs { let t = ContinuousClock.now; out = try await body(); times.append(ms(t)) }
    let m = times.sorted()[times.count / 2]
    print(String(format: "%9.2f ms  %@", m, label))
    return out!
}

let store = try await WhoopStore(path: args[1])
ZoneTimeline.shared.refreshFromSystem()

// --score: one incremental scoring pass, reporting what it recomputed. --hash: a digest of every derived result.
// --fa-replay: #49 functional-age pace projection vs no change on impacts (aggregates only).
// --sleepperf: NOOP sleep performance (and its asleep/need inputs) vs the imported WHOOP export, nights paired by sleep interval.
// --fitness-inputs: #114 candidate-input coverage and week-to-week repeatability (aggregates only, no values).
// Prints aggregates only; nothing is fitted, so every paired night is out-of-sample (issue #16).
if let mode = args.dropFirst(5).first {
    let computed = rawId + "-noop"
    if mode == "--fitness-inputs" {
        let metrics = try await store.dailyMetrics(deviceId: computed, from: "0", to: "9")
        let loads = Dictionary(try await store.loadRecords(deviceId: computed, from: "0", to: "9").compactMap(DayLoadRecord.init(row:))
            .map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a })
        let until = try await store.latestHRSampleTs(deviceId: rawId)
        var days: [FitnessScaleInputs.Day] = []
        var completeStepDays = 0, stepDays = 0
        for m in metrics {
            var steps: Int?
            if let r = ZoneTimeline.shared.dayRange(m.day), let until {
                let rows = try await store.stepCounterSamples(deviceId: rawId, from: r.from - 86_400, to: r.to)
                if rows.contains(where: { $0.ts >= r.from && $0.ts < r.to }) {
                    stepDays += 1
                    let hr = try await store.hrSamples(deviceId: rawId, from: r.from, to: r.to - 1, limit: 200_000)
                    let known = StepCounterSample.knownRuns(hr.map(\.ts) + rows.map(\.ts).filter { $0 >= r.from && $0 < r.to })
                    let w = StepCounterSample.window(rows, from: r.from, to: r.to, until: until + 1, known: known)
                    if w.isComplete { steps = w.steps; completeStepDays += 1 }
                }
            }
            let load = loads[m.day].flatMap { $0.status == .complete ? $0.summary?.zoneSeconds : nil }
            days.append(.init(day: m.day, restingHR: m.restingHr.map(Double.init), rmssd: m.avgHrv,
                              calibratedZoneSeconds: load, completeSteps: steps))
        }
        let profile = FitnessScaleInputs.Profile(ageYears: age, sex: nil, heightCm: nil, weightKg: nil)
        let asOfs = days.map(\.day).sorted()
        let snaps = asOfs.compactMap { FitnessScaleInputs.snapshot(days: days, profile: profile, asOfDay: $0) }
        print("\(FitnessScaleInputs.version): \(days.count) NOOP days (\(asOfs.first ?? "-") … \(asOfs.last ?? "-")), \(snaps.count) as-of snapshots")
        print("days with: resting HR \(days.filter { $0.restingHR != nil }.count), RMSSD \(days.filter { $0.rmssd != nil }.count), complete load \(days.filter { $0.calibratedZoneSeconds != nil }.count), step rows \(stepDays), complete step days \(completeStepDays)")
        print("feature                 available  pairs  median|Δ7d|  p90|Δ7d|")
        for r in FitnessScaleInputs.repeatability(snaps) where ![.age, .sex, .heightCm, .weightKg, .bmi].contains(r.feature) {
            print(String(format: "%-22@ %8.0f%%  %5d  %11@  %8@", r.feature.rawValue, r.availability * 100, r.pairs,
                         r.medianAbsChange.map { String(format: "%.3f", $0) } ?? "—", r.p90AbsChange.map { String(format: "%.3f", $0) } ?? "—"))
        }
        let reasons = Dictionary(grouping: snaps.flatMap(\.values).filter { $0.value == nil && $0.validDays != nil }, by: \.feature.rawValue)
            .mapValues { Set($0.compactMap(\.reason)).count }
        print("unavailable feature kinds:", reasons.keys.sorted())
    } else if mode == "--fa-replay" {
        // #49 replay evaluation (design frozen in docs/HEALTH_MODELS.md): the pace's 6-month projection vs no change,
        // on impacts only. Prints aggregates only — never an age, an impact level or a date range of the person's data.
        let rows = FunctionalAgeSnapshot.days(
            computed: try await store.dailyMetrics(deviceId: computed, from: "0000-00-00", to: "9999-99-99"),
            imported: try await store.dailyMetrics(deviceId: rawId, from: "0000-00-00", to: "9999-99-99"))
        let cal = Calendar.current
        let f = DateFormatter(); f.calendar = cal; f.timeZone = cal.timeZone
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        guard let first = rows.map(\.day).min().flatMap(f.date(from:)),
              let yesterday = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: Date())),
              let last = cal.date(byAdding: .month, value: -FunctionalAgeSnapshot.horizonMonths, to: yesterday),
              let start = cal.date(byAdding: .day, value: FunctionalAgeSnapshot.longMinDays, to: first) else {
            print("no rows"); exit(1)
        }
        for weeks in [1, FunctionalAgeSnapshot.paceSmoothingWeeks] {
            print(weeks == 1 ? "\n== unsmoothed pace (single 30-day window)" : "\n== pace smoothed over \(weeks) weekly 30-day windows (shipped)")
            let run = FunctionalAgeReplay.run(days: rows, from: start, to: last, calendar: cal, smoothingWeeks: weeks)
            print("model", FunctionalAge.modelVersion, "| rows", rows.count, "(imported", rows.filter { $0.restingHR?.imported ?? $0.sleepHours?.imported ?? false }.count, ")",
                  "| grid points ready at t:", run.currentImpacts.count, "| evaluated", run.points.count)
            var skipped: [String: Int] = [:]   // numbers masked so one reason prints once
            for (k, v) in run.skipped { skipped[k.replacingOccurrences(of: "[0-9]+ of", with: "N of", options: .regularExpression), default: 0] += v }
            for (k, v) in skipped.sorted(by: { $0.value > $1.value }) { print("  skipped \(v): \(k)") }
            var src: [String: Int] = [:]
            for p in run.points { src[p.sources.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",") , default: 0] += 1 }
            for (k, v) in src.sorted(by: { $0.value > $1.value }) { print("  sources \(v): \(k)") }
            guard let r = FunctionalAgeReplay.report(run) else { print("nothing to evaluate"); continue }
            func e(_ x: FunctionalAgeReplay.Errors) -> String { String(format: "MAE %.3f  medianAE %.3f  bias %+.3f y", x.mae, x.medianAE, x.bias) }
            print("all \(r.n):           projection [\(e(r.projection))]  baseline [\(e(r.baseline))]")
            print("non-overlapping \(r.nonOverlapping): projection [\(e(r.nonOverlappingProjection))]  baseline [\(e(r.nonOverlappingBaseline))]")
            print(String(format: "projection closer on %.0f %% of points; week-to-week |dD| median %.3f p90 %.3f y",
                         r.projectionCloser * 100, r.weeklyChangeMedian ?? .nan, r.weeklyChangeP90 ?? .nan))
            print("decision rule (projection MAE < baseline MAE):", r.projectionSupported ? "SUPPORTED" : "NOT SUPPORTED")
            print(String(format: "week-to-week |d pace| median %.2fx p90 %.2fx", r.weeklyPaceChangeMedian ?? .nan, r.weeklyPaceChangeP90 ?? .nan))
        }
    } else if mode == "--sleepperf" {
        // Pairs by sleep interval; WHOOP values only from the cycle that declares the matched sleep (SleepPairing).
        // Cycles imported before 2026-11-13 lack sleep_onset_ts/wake_onset_ts: re-import the export to add them.
        let inputs = try await SleepPairing.load(store: store, rawId: rawId, computedId: computed)
        let nights = inputs.nights, whoopSleeps = inputs.whoopSleeps, cycles = inputs.cycles
        let result = SleepPairing.pair(inputs)
        print("NOOP nights", nights.count, nights.first?.day ?? "-", "…", nights.last?.day ?? "-", SleepPerformance.version,
              "| WHOOP main sleeps", whoopSleeps.count, "cycles", cycles.count, "with a declared sleep", cycles.filter { $0.declaredSleep != nil }.count)
        print("paired", result.pairs.count, "(warm-up", result.pairs.filter(\.warmUp).count, ") excluded", result.excluded)
        for row in SleepPairing.report(result.pairs).rows {
            func f(_ a: SleepPerformance.Agreement?) -> String {
                a.map { String(format: "n=%d MAE %.1f medianAE %.1f bias %+.1f", $0.n, $0.mae, $0.medianAE, $0.bias) } ?? "n=0"
            }
            print("\(row.label): all [\(f(row.all))]  stable-history [\(f(row.stable))]  missing \(row.missing)")
        }
    } else if mode == "--score" {
        let t = ContinuousClock.now
        let out = try await IncrementalScorer.run(store: store, request: ScoringRequest(
            rawId: rawId, profile: profile, maxHROverride: maxHR, scoringVersion: 6, now: Int(Date().timeIntervalSince1970), maxDays: 21))
        print(String(format: "%8.0f ms  recomputed %d: %@", ms(t), out.recomputed.count, out.recomputed.joined(separator: " ")))
        print("          reasons:", Dictionary(grouping: out.reasons.values, by: \.rawValue).mapValues(\.count))
    } else {
        let d = try await store.dailyMetrics(deviceId: computed, from: "0", to: "9")
        let w = try await store.workouts(deviceId: computed, from: 0, to: Int.max, limit: 5000)
        let l = try await store.loadRecords(deviceId: computed, from: "0", to: "9")
        let p = try await store.provenance(deviceId: computed, from: "0", to: "9")
        let s = try await store.sleepSessions(deviceId: computed, from: 0, to: Int.max, limit: 5000)
        print("days", d.count, "workouts", w.count, "records", l.count)
        print("\(d)".hashStable, "\(w)".hashStable, "\(l)".hashStable, "\(p)".hashStable, "\(s)".hashStable)
    }
    exit(0)
}
let stored = try await store.dailyMetrics(deviceId: computedId, from: "0000-00-00", to: "9999-99-99")
let day = stored.filter { ($0.strain ?? 0) > 10 }.map(\.day).sorted().last ?? stored.last!.day
let range = ZoneTimeline.shared.dayRange(day)!
let from = range.from - 16 * 3600, to = range.to, tail = to + AnalyticsEngine.followingWindowS
print("day:", day, " history days:", stored.count)

print("\n-- reads, one day's scoring window (-16 h to midnight) --")
let hr = try await timed("hrSamples") { try await store.hrSamples(deviceId: rawId, from: from, to: to, limit: 200_000) }
let rr = try await timed("rrIntervals") { try await store.rrIntervals(deviceId: rawId, from: from, to: to, limit: 200_000) }
let resp = try await timed("respSamples") { try await store.respSamples(deviceId: rawId, from: from, to: to, limit: 200_000) }
let grav = try await timed("gravitySamples") { try await store.gravitySamples(deviceId: rawId, from: from, to: to, limit: 200_000) }
print("rows: hr \(hr.count) rr \(rr.count) resp \(resp.count) gravity \(grav.count)")

print("\n-- reads behind screens --")
_ = try await timed("dailyMetrics, all (x2 in refresh)") { try await store.dailyMetrics(deviceId: computedId, from: "0000-00-00", to: "9999-99-99") }
_ = try await timed("dailyMetrics imported, all") { try await store.dailyMetrics(deviceId: rawId, from: "0000-00-00", to: "9999-99-99") }
_ = try await timed("sleepSessions imported") { try await store.sleepSessions(deviceId: rawId, from: 0, to: Int.max, limit: 4000) }
_ = try await timed("sleepSessions computed") { try await store.sleepSessions(deviceId: computedId, from: 0, to: Int.max, limit: 4000) }
let imports = try await timed("workouts imported") { try await store.workouts(deviceId: rawId, from: 0, to: Int.max, limit: 5000) }
let detected = try await timed("workouts computed") { try await store.workouts(deviceId: computedId, from: 0, to: Int.max, limit: 5000) }
_ = try await timed("provenance, all") { try await store.provenance(deviceId: computedId, from: "0000-00-00", to: "9999-99-99") }
_ = try await timed("loadRecords, one day") { try await store.loadRecords(deviceId: computedId, from: day, to: day) }

print("\n-- on the main actor when a Today or Strain screen opens --")
let dayHR = try await store.hrSamples(deviceId: rawId, from: range.from, to: range.to, limit: 200_000)
_ = await timed("hr.sorted (already sorted)") { dayHR.sorted { $0.ts < $1.ts } }
let zones = HRZones.zones(maxHR: maxHR ?? 190)
_ = await timed("HRZones.timeInZone") { HRZones.timeInZone(dayHR, zoneSet: zones) }
_ = await timed("SupportedHR(raw:)") { SupportedHR(raw: dayHR) }
_ = await timed("LoadSummary") { LoadSummary(SupportedHR(raw: dayHR), requestedS: 0, hrMax: maxHR ?? 190) }
_ = await timed("estimateDayCalories") { Calories.estimateDayCalories(dayHR, profile: profile, hrmax: maxHR, restingHR: 55) }
_ = await timed("workoutRows overlap filter + reconcile") {
    WorkoutReconciliation.reconcile(detected.filter { w in !imports.contains { w.startTs < $0.endTs && $0.startTs < w.endTs } })
}

print("\n-- scoring one day --")
let cleaned = HRQuality.clean(hr)
_ = await timed("HRQuality.clean") { HRQuality.clean(hr) }
_ = await timed("SleepStager.detectSleep", runs: 3) { SleepStager.detectSleep(hr: cleaned, rr: rr, resp: resp, gravity: grav) }
let support = SupportedHR(cleaned: cleaned).clipped(to: TimeSpan(range.from, range.to))
let cal = HRCalibration.resolve(day: day, declaredMax: maxHR, age: age)
_ = await timed("WorkoutDetector.detect") {
    WorkoutDetector.detect(cleaned: cleaned.filter { $0.ts >= range.from && $0.ts < range.to }, support: support,
                           gravity: grav.filter { $0.ts >= range.from && $0.ts < range.to }, calibration: cal, profile: profile)
}
let tailHR = try await store.hrSamples(deviceId: rawId, from: to, to: tail, limit: 200_000)
let tailGrav = try await store.gravitySamples(deviceId: rawId, from: to, to: tail, limit: 200_000)
_ = await timed("analyzeDay (no following)", runs: 3) {
    AnalyticsEngine.analyzeDay(day: day, hr: hr, rr: rr, resp: resp, gravity: grav, profile: profile, maxHROverride: maxHR, dayRange: range)
}
_ = await timed("analyzeDay (following, hr+gravity)", runs: 3) {
    AnalyticsEngine.analyzeDay(day: day, hr: hr, rr: rr, resp: resp, gravity: grav, profile: profile, maxHROverride: maxHR,
                               dayRange: range, following: .init(hr: tailHR, gravity: tailGrav))
}

print("\n-- one full analyzeRecent pass over stored days, as the 15-minute loop runs it --")
let days = stored.map(\.day).sorted()
var readMs = 0.0, computeMs = 0.0
let t0 = ContinuousClock.now
for d in days {
    guard let r = ZoneTimeline.shared.dayRange(d) else { continue }
    let t1 = ContinuousClock.now
    let f = r.from - 16 * 3600, e = r.to, x = e + AnalyticsEngine.followingWindowS
    let h = try await store.hrSamples(deviceId: rawId, from: f, to: e, limit: 200_000)
    guard h.count >= 200 else { continue }
    let a = try await store.rrIntervals(deviceId: rawId, from: f, to: e, limit: 200_000)
    let b = try await store.respSamples(deviceId: rawId, from: f, to: e, limit: 200_000)
    let c = try await store.gravitySamples(deviceId: rawId, from: f, to: e, limit: 200_000)
    let fo = AnalyticsEngine.FollowingData(
        hr: try await store.hrSamples(deviceId: rawId, from: e, to: x, limit: 200_000),
        rr: try await store.rrIntervals(deviceId: rawId, from: e, to: x, limit: 200_000),
        resp: try await store.respSamples(deviceId: rawId, from: e, to: x, limit: 200_000),
        gravity: try await store.gravitySamples(deviceId: rawId, from: e, to: x, limit: 200_000))
    readMs += ms(t1)
    let t2 = ContinuousClock.now
    _ = AnalyticsEngine.analyzeDay(day: d, hr: h, rr: a, resp: b, gravity: c, profile: profile, maxHROverride: maxHR,
                                   dayRange: r, following: fo)
    computeMs += ms(t2)
}
print(String(format: "%9.0f ms  total for %d days (reads %.0f, compute %.0f)", ms(t0), days.count, readMs, computeMs))
