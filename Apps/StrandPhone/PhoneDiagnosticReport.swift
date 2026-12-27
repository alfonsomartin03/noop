import CoreTransferable
import Foundation

/// The text the user can share when something is wrong. Built from the checks, counts and the journal, never from the
/// database's contents: no readings, scores, names, keys or addresses.
enum PhoneDiagnosticReport {
    struct Run: Sendable { let at: Date; let seconds: Double; let days: Int; let reasons: [String: Int]; let failed: String? }

    static let contents = "App and iOS version, the checks on this page, record counts and sizes, times of recent runs and syncs, and the event log. No heart rate or other readings, scores, names, keys or addresses."
    static let maxEvents = 1000

    /// `names`: what to blank out wherever it turns up (the paired Mac, its address, this iPhone).
    static func text(app: String, system: String, snapshot s: PhoneHealthSnapshot, checks: [PhoneCheck], runs: [Run], events: [DiagEvent], names: [String]) -> String {
        func clean(_ t: String) -> String { t.split(separator: "\n").map { PhoneDiagnostics.clean(String($0), names: names, limit: 600) }.joined(separator: "\n    ") }
        func time(_ d: Date) -> String { d.formatted(.iso8601) }
        var out = ["NOOP iPhone diagnostics", "Made \(time(s.now)), time zone UTC\(s.now.formatted(Date.VerbatimFormatStyle(format: "\(timeZone: .iso8601(.short))", timeZone: .current, calendar: .current)))",
                   "App \(app), \(system)", "Contains: \(contents)", ""]
        let v = PhoneHealthChecks.verdict(checks)
        out += ["== \(v.title) ==", v.detail]
        for section in PhoneCheck.Section.allCases {
            out += ["", "== \(section.rawValue) =="]
            for c in checks where c.section == section { out.append("[\(c.status.word)] \(c.title): \(clean(c.detail))") }
        }
        out += ["", "== Records on this iPhone =="]
        if let rows = s.rowsByTable { out += rows.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" } } else { out.append("not known") }
        out += ["", "== Scoring runs =="]
        out += runs.isEmpty ? ["none since NOOP started"] : runs.map { r in
            let why = r.reasons.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            return "\(time(r.at)) \(String(format: "%.1f", r.seconds)) s, \(r.days) days" + (why.isEmpty ? "" : " (\(clean(why)))") + (r.failed.map { ", FAILED: \(clean($0))" } ?? "")
        }
        out += ["", "== App starts =="]
        out += s.launches.suffix(30).map { "\(time($0.at)) \($0.background ? "background" : "opened")\($0.forStrap ? ", for the strap" : "")" }
        out += ["", "== Events, newest last\(events.count > maxEvents ? " (last \(maxEvents) of \(events.count))" : "") =="]
        out += events.suffix(maxEvents).map { e in
            "\(time(e.at)) \(e.area.rawValue) \(e.level.rawValue): \(clean(e.text))" + (e.count > 1 ? " (x\(e.count), last \(time(e.latest)))" : "")
        }
        return out.joined(separator: "\n") + "\n"
    }
}

/// Hands ShareLink a promise: the report is written only when the user picks where to send it.
struct PhoneReportFile: Transferable {
    let make: @Sendable () async -> String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { report in
            let day = Date().formatted(.iso8601.year().month().day())
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("NOOP-diagnostics-\(day).txt")
            try Data(await report.make().utf8).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}
