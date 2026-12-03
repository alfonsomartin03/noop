import Foundation
import StrandAnalytics
import WhoopProtocol
import WhoopStore

// workout_end — #112 evaluation of detected workout ends against the wearer's labelled stops.
// Protocol (frozen): docs/WORKOUT_END_EVALUATION.md. Read-only; opening a store runs migrations, so ALWAYS use a COPY:
//   sqlite3 "file:<app db>?mode=ro" ".backup /path/to/copy.sqlite"
//
//   workout_end sheet    <copy.sqlite> <device-id> <out.csv>
//       Blind label sheet: each stored NOOP session's date and approximate start only (never its end or duration).
//   workout_end trace    <copy.sqlite> <device-id> <hrMax> [from yyyy-MM-dd] [to yyyy-MM-dd]
//       Developer view: replays the current detector per local day and prints which stage set each end. Do not show
//       this to the wearer before the labels are done.
//   workout_end evaluate <copy.sqlite> <device-id> <hrMax> <labels.csv> [--holdout]
//       Scores the current detector on the tuning split; `--holdout` adds the holdout (§4: once per decision).
//
// Labels CSV columns (header required): date,start,stop,confidence,activity,cooldown,notes
//   date yyyy-MM-dd, start/stop HH:mm local (a stop before the start is the next day), confidence one of
//   timestamped|note|recalled|proxy (empty = unlabelled). Keep the file in .local/workout-labels/ (ignored by git).

let args = CommandLine.arguments
func usage() -> Never {
    print("usage: workout_end sheet <copy> <device> <out.csv> | trace <copy> <device> <hrMax> [from] [to] | evaluate <copy> <device> <hrMax> <labels.csv> [--holdout]")
    exit(2)
}
guard args.count >= 4 else { usage() }
let mode = args[1], rawId = args[3], computedId = rawId + "-noop"
let store = try await WhoopStore(path: args[2])
ZoneTimeline.shared.refreshFromSystem()

let local: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"; return f }()
func clock(_ ts: Int) -> String { local.string(from: Date(timeIntervalSince1970: TimeInterval(ts))) }
func mins(_ s: Int?) -> String { s.map { String(format: "%+.1f", Double($0) / 60) } ?? "—" }

/// The detector exactly as the scorer runs it: per local day, on that day's cleaned samples.
func replay(from: String, to: String, hrMax: Double) async throws -> [(day: String, trace: WorkoutDetector.EndTrace)] {
    var out: [(String, WorkoutDetector.EndTrace)] = []
    var day = from
    while day <= to {
        guard let r = ZoneTimeline.shared.dayRange(day) else { break }
        let hr = HRQuality.clean(try await store.hrSamples(deviceId: rawId, from: r.from, to: r.to, limit: 200_000))
        let support = SupportedHR(cleaned: hr)
        out += WorkoutDetector.endTraces(cleaned: hr, support: support, hrMax: hrMax).map { (day, $0) }
        day = AnalyticsEngine.dayString(r.to + 3600)
    }
    return out
}

switch mode {
case "sheet":
    let rows = try await store.workouts(deviceId: computedId, from: 0, to: Int.max, limit: 10_000).sorted { $0.startTs < $1.startTs }
    var csv = "date,detected_start_approx,start,stop,confidence,activity,cooldown,notes\n"
    for w in rows {
        // Rounded to 5 min so the sheet identifies the session without anchoring the start either.
        let t = (w.startTs / 300) * 300
        let parts = clock(t).split(separator: " ")
        csv += "\(parts[0]),\(parts[1]),,,,,,\n"
    }
    try csv.write(toFile: args[4], atomically: true, encoding: .utf8)
    print("wrote \(rows.count) sessions to \(args[4]); add rows for sessions NOOP missed")

case "trace":
    guard args.count >= 5, let hrMax = Double(args[4]) else { usage() }
    let days = try await store.dailyMetrics(deviceId: computedId, from: "0000-00-00", to: "9999-99-99").map(\.day).sorted()
    guard let first = days.first, let last = days.last else { print("no scored days"); exit(0) }
    let from = args.count > 5 ? args[5] : first, to = args.count > 6 ? args[6] : last
    print("day        start            end              ok  stage         med  lastMin  tail_min  joined_end")
    var tails: [WorkoutDetector.EndStage: [Int]] = [:]
    for (day, t) in try await replay(from: from, to: to, hrMax: hrMax) {
        guard let f = t.final else { continue }
        print(String(format: "%@ %@ %@ %@ %-13@ %4@ %7@ %8@  %@", day, clock(f.start), clock(f.end), t.accepted ? "yes" : "no ",
                     t.endStage.rawValue, t.medianBPM.map { String(Int($0)) } ?? "—", t.lastMinuteMedianBPM.map { String(Int($0)) } ?? "—",
                     mins(t.tailS), clock(t.joined.end)))
        if t.accepted, let tail = t.tailS { tails[t.endStage, default: []].append(tail) }
    }
    print("\naccepted sessions by end stage: count, median tail after the last at-or-above-median minute (min)")
    for (stage, v) in tails.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
        let s = v.sorted(); print("  \(stage.rawValue): \(v.count), \(mins(s[s.count / 2]))")
    }

case "evaluate":
    guard args.count >= 6, let hrMax = Double(args[4]) else { usage() }
    let text = try String(contentsOfFile: args[5], encoding: .utf8)
    var lines = text.split(whereSeparator: \.isNewline).map(String.init)
    let header = lines.removeFirst().split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    func col(_ name: String) -> Int? { header.firstIndex(of: name) }
    guard let cd = col("date"), let cs = col("start"), let ce = col("stop"), let cc = col("confidence") else {
        print("labels need columns date,start,stop,confidence"); exit(2)
    }
    var refs: [WorkoutEndEvaluation.Reference] = [], unlabelled = 0
    for line in lines {
        let f = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard f.count > max(cd, cs, ce, cc), let conf = WorkoutEndEvaluation.Confidence(rawValue: f[cc]),
              let a = local.date(from: "\(f[cd]) \(f[cs])"), var b = local.date(from: "\(f[cd]) \(f[ce])") else { unlabelled += 1; continue }
        if b <= a { b = b.addingTimeInterval(86_400) }
        let s = Int(a.timeIntervalSince1970), e = Int(b.timeIntervalSince1970)
        let near = try await store.hrSamples(deviceId: rawId, from: e - 120, to: e + 120, limit: 1000)
        refs.append(.init(span: TimeSpan(s, e), confidence: conf, activity: col("activity").flatMap { $0 < f.count ? f[$0] : nil },
                          truncated: near.isEmpty))
    }
    guard let lo = refs.map(\.span.start).min(), let hi = refs.map(\.span.end).max() else { print("no labelled sessions"); exit(0) }
    let detected = try await replay(from: AnalyticsEngine.dayString(lo), to: AnalyticsEngine.dayString(hi), hrMax: hrMax)
        .filter(\.trace.accepted).compactMap(\.trace.final)
    let split = WorkoutEndEvaluation.split(refs)
    func within(_ set: [WorkoutEndEvaluation.Reference]) -> [TimeSpan] {
        guard let a = set.map(\.span.start).min(), let b = set.map(\.span.end).max() else { return [] }
        return detected.filter { $0.end > a - 3600 && $0.start < b + 3600 }
    }
    func show(_ name: String, _ set: [WorkoutEndEvaluation.Reference]) {
        let r = WorkoutEndEvaluation.evaluate(set, detected: within(set))
        print("\(name): refs \(r.references) matched \(r.matched) missed \(r.missed) truncated \(r.truncated) extra \(r.unmatchedDetections) fragmented \(r.fragmented) merged \(r.merged)")
        print(String(format: "  median signed end %@ min, p90 %@ min, premature cuts %d/%d, within ±3 min %d, median |onset| %@ min",
                     r.medianSignedEndS.map { String(format: "%+.1f", $0 / 60) } ?? "—", r.p90SignedEndS.map { String(format: "%+.1f", $0 / 60) } ?? "—",
                     r.prematureCuts, r.signedEndErrorsS.count, r.withinAcceptable, r.medianAbsOnsetS.map { String(format: "%.1f", $0 / 60) } ?? "—"))
    }
    print("baseline \(CardioLoad.detectorVersion); unlabelled rows \(unlabelled)")
    show("tuning (confident)", split.tuning)
    show("recalled/proxy (not used to choose)", split.other)
    if args.contains("--holdout") {
        show("HOLDOUT (confident)", split.holdout)
        if split.holdout.count < WorkoutEndEvaluation.minHoldout { print("  insufficient evidence: < \(WorkoutEndEvaluation.minHoldout) holdout references") }
    } else {
        print("holdout: \(split.holdout.count) references, not scored (pass --holdout once per decision)")
    }

default: usage()
}
