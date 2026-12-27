import Foundation
#if canImport(UIKit)
import UIKit
import WhoopStore
#endif

/// One line of what the app did, for troubleshooting. Never heart rate, scores or other readings.
struct DiagEvent: Codable, Equatable, Identifiable, Sendable {
    enum Area: String, Codable, CaseIterable, Sendable { case app, strap, scoring, sync, storage, alarm }
    enum Level: String, Codable, Sendable { case info, warning, error }
    let id: Int
    let at: Date
    let area: Area
    let level: Level
    let text: String
    /// The same event again and again is one entry: how often, and when last.
    var count = 1
    var last: Date?
    var latest: Date { last ?? at }
}

/// When iOS or the user started the app; kept so that Diagnostics can say how often iOS had to bring it back.
struct DiagLaunch: Codable, Equatable, Sendable {
    let at: Date
    let background: Bool
    let forStrap: Bool
}

/// The latest answer to "what do you hold from this phone?".
struct DiagInventory: Codable, Equatable, Sendable {
    let at: Date
    /// False: the Mac's NOOP is too old to say.
    let answered: Bool
    let macNewestHR: Int?
    var requeued = 0, alreadyThere = 0, newlyPossiblyLost = 0
}

/// The phone's diagnostic journal: one line of JSON per entry, appended, and rewritten only when it has grown past its
/// limit. An entry that repeats is appended again under its id, and the last line of an id counts.
final class PhoneDiagnostics: @unchecked Sendable {
    static let shared = PhoneDiagnostics(url: URL.applicationSupportDirectory.appendingPathComponent("diagnostics.jsonl"))

    static let limit = 3000, maxBytes = 900_000, maxText = 200
    /// A repeat later than this starts a new entry, so the log still shows when things happened.
    static let repeatWindow: TimeInterval = 3600

    private let url: URL
    private let defaults: UserDefaults
    private let delay: TimeInterval
    /// Everything below is touched only on this queue.
    private let queue = DispatchQueue(label: "noop.diagnostics", qos: .utility)
    private var entries: [DiagEvent] = []
    private var newest: [DiagEvent.Area: Int] = [:]   // id of each area's latest entry
    private var dirty = Set<Int>()
    private var nextId = 0
    private var fileBytes = 0
    private var loaded = false, rewrite = false, flushScheduled = false
    /// In the background iOS may suspend or end the app at any moment: write at once.
    private var quick = true
    private var changes = 0

    init(url: URL, defaults: UserDefaults = .standard, flushDelay: TimeInterval = 2) {
        self.url = url; self.defaults = defaults; delay = flushDelay
        queue.async { self.nextId = Int(Date().timeIntervalSince1970); self.load() }
        #if canImport(UIKit)
        let c = NotificationCenter.default
        c.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in self?.setQuick(false) }
        for n in [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            c.addObserver(forName: n, object: nil, queue: nil) { [weak self] _ in self?.setQuick(true); self?.flush() }
        }
        #endif
    }

    /// Cheap and callable from any thread.
    func log(_ area: DiagEvent.Area, _ level: DiagEvent.Level = .info, _ text: String) { log(area, level, text, at: Date()) }
    func log(_ area: DiagEvent.Area, _ text: String) { log(area, .info, text) }

    func log(_ area: DiagEvent.Area, _ level: DiagEvent.Level, _ text: String, at now: Date) {
        // Cut before anything else, so a huge string costs nothing.
        let raw = String(text.prefix(Self.maxText * 2))
        queue.async { [self] in
            let text = Self.clean(raw)
            changes += 1
            if let id = newest[area], let i = index(of: id), entries[i].level == level, entries[i].text == text,
               abs(now.timeIntervalSince(entries[i].at)) < Self.repeatWindow {
                entries[i].count += 1; entries[i].last = now
                dirty.insert(id)
            } else {
                entries.append(DiagEvent(id: nextId, at: now, area: area, level: level, text: text))
                newest[area] = nextId; dirty.insert(nextId); nextId += 1
                // Drop in larger steps: removing from the front moves every entry.
                if entries.count > Self.limit + 200 { entries.removeFirst(entries.count - Self.limit); rewrite = true }
            }
            if quick || level == .error { save() } else { scheduleSave() }
        }
    }

    /// Oldest first.
    func events() async -> [DiagEvent] { await withCheckedContinuation { c in queue.async { c.resume(returning: self.entries) } } }
    /// Changes whenever the journal does.
    func revision() async -> Int { await withCheckedContinuation { c in queue.async { c.resume(returning: self.changes) } } }

    /// Writes what is waiting, and returns once it is on disk.
    func flush() { queue.sync { save() } }
    private func setQuick(_ on: Bool) { queue.async { self.quick = on } }

    // MARK: Text

    /// One short line without control characters, and without anything that looks like an address, a key, a heart rate or
    /// one of `names`. Callers must not pass those in the first place; system error texts sometimes do.
    static func clean(_ text: String, names: [String] = [], limit: Int = maxText) -> String {
        var t = text
        for n in names where n.count > 2 { t = t.replacingOccurrences(of: n, with: "[name]", options: .caseInsensitive) }
        t = t.unicodeScalars.reduce(into: "") { s, u in
            switch u.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: s.append(" ")
            default: s.unicodeScalars.append(u)
            }
        }
        for (re, with) in masks {
            t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: with)
        }
        t = t.split(separator: " ").joined(separator: " ")
        // By bytes too: a few characters can carry thousands of combining marks.
        var out = "", bytes = 0, n = 0
        for c in t {
            bytes += c.utf8.count; n += 1
            guard n <= limit, bytes <= limit * 2 else { return out + "…" }
            out.append(c)
        }
        return out
    }

    private static let masks: [(NSRegularExpression, String)] = [
        (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "[address]"),
        (#"[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.(local|lan|home|arpa)\b\.?"#, "[address]"),
        (#"\b\d{1,3}(\.\d{1,3}){3}(:\d+)?\b"#, "[address]"),
        (#"\b[0-9A-Fa-f]{2}([:-][0-9A-Fa-f]{2}){5}\b"#, "[address]"),
        (#"(?<![\w:])(?:[0-9A-Fa-f]{0,4}:){3,7}[0-9A-Fa-f]{0,4}(%\w+)?"#, "[address]"),
        (#"\b[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\b"#, "[id]"),
        (#"\b(?=[A-Fa-f]*\d)[0-9A-Fa-f]{16,}\b"#, "[key]"),
        (#"(?<![\w+/])(?=[A-Za-z+/]*\d)[A-Za-z0-9+/]{32,}={0,2}"#, "[key]"),
        (#"/(Users|private|var)/\S+"#, "[file]"),
        (#"\b\d+(\.\d+)?\s?bpm\b"#, "[reading]"),
    ].map { (try! NSRegularExpression(pattern: $0.0, options: .caseInsensitive), $0.1) }

    // MARK: File

    private func index(of id: Int) -> Int? {
        // Ids only grow, and repeats concern the last few entries.
        entries.lastIndex { $0.id <= id }.flatMap { entries[$0].id == id ? $0 : nil }
    }

    /// The file can't be read before the first unlock after a restart: then keep collecting, and try again at each save.
    private func load() {
        guard !loaded else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            loaded = true
            return
        }
        guard let data = try? Data(contentsOf: url) else { return }
        loaded = true; fileBytes = data.count
        let lines = data.split(separator: UInt8(ascii: "\n"))
        let decoder = JSONDecoder()
        var old: [DiagEvent]
        // All at once is far quicker than line by line; a line cut off by a crash needs the slow way.
        if let all = try? decoder.decode([DiagEvent].self, from: Data("[".utf8) + lines.joined(separator: Data(",".utf8)) + Data("]".utf8)) {
            old = all
        } else {
            old = lines.compactMap { try? decoder.decode(DiagEvent.self, from: $0) }
            rewrite = true
        }
        if let end = data.last, end != UInt8(ascii: "\n") { rewrite = true }
        var at: [Int: Int] = [:], kept: [DiagEvent] = []
        for e in old { if let i = at[e.id] { kept[i] = e } else { at[e.id] = kept.count; kept.append(e) } }
        // What was logged before the file could be read follows, under ids after the old ones.
        let floor = (kept.map(\.id).max() ?? 0) + 1
        if let first = entries.first?.id, first < floor {
            entries = entries.map { DiagEvent(id: $0.id - first + floor, at: $0.at, area: $0.area, level: $0.level, text: $0.text, count: $0.count, last: $0.last) }
            dirty = Set(entries.map(\.id))
        }
        entries = Array((kept + entries).suffix(Self.limit))
        nextId = max(nextId, (entries.last?.id ?? 0) + 1)
        for e in entries { newest[e.area] = e.id }
        changes += 1
    }

    private func scheduleSave() {
        guard !flushScheduled else { return }
        flushScheduled = true
        queue.asyncAfter(deadline: .now() + delay) { self.save() }
    }

    private func save() {
        flushScheduled = false
        load()
        guard loaded, !dirty.isEmpty || rewrite else { return }
        let encoder = JSONEncoder()
        func lines(_ list: [DiagEvent]) -> Data {
            list.reduce(into: Data()) { d, e in if let l = try? encoder.encode(e) { d.append(l); d.append(UInt8(ascii: "\n")) } }
        }
        if !rewrite {
            let new = lines(dirty.sorted().compactMap { index(of: $0).map { entries[$0] } })
            if fileBytes + new.count <= Self.maxBytes, let h = try? FileHandle(forWritingTo: url) {
                defer { try? h.close() }
                do {
                    try h.seekToEnd(); try h.write(contentsOf: new)
                    fileBytes += new.count; dirty = []
                    return
                } catch {}   // fall through: write it whole
            }
        }
        var all = lines(entries)
        // Leave room to append, or each new entry near the limit would rewrite everything.
        while all.count > Self.maxBytes * 3 / 4, entries.count > 1 { entries.removeFirst((entries.count + 3) / 4); all = lines(entries) }
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]   // runs while locked
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        if (try? all.write(to: url, options: options)) != nil { fileBytes = all.count; dirty = []; rewrite = false }
    }

    // MARK: Launches and the Mac's inventory

    private static let launchKey = "noop.diag.launches", inventoryKey = "noop.diag.inventory"

    /// Once per launch. `forStrap`: iOS started NOOP because of the strap.
    func noteLaunch(background: Bool, forStrap: Bool, at: Date = Date()) {
        let all = Array((launches + [DiagLaunch(at: at, background: background, forStrap: forStrap)]).suffix(100))
        defaults.set(try? JSONEncoder().encode(all), forKey: Self.launchKey)
        log(.app, .info, background ? "NOOP started in the background\(forStrap ? " for the strap" : "")" : "NOOP opened", at: at)
    }
    var launches: [DiagLaunch] { read(Self.launchKey) ?? [] }
    var inventory: DiagInventory? { read(Self.inventoryKey) }

    func noteInventory(_ i: DiagInventory) {
        defaults.set(try? JSONEncoder().encode(i), forKey: Self.inventoryKey)
        guard i.answered else { return log(.sync, .info, "The Mac can't say what it holds (older version)") }
        log(.sync, i.newlyPossiblyLost > 0 ? .warning : .info,
            "Checked the Mac's archive: \(i.requeued) batches to send again, \(i.alreadyThere) already there, \(i.newlyPossiblyLost) possibly missing")
    }

    private func read<T: Decodable>(_ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}

#if canImport(UIKit)
extension PhoneDiagnostics {
    /// After the check that starts each sync; `answered` is false when the Mac is too old for it.
    func noteInventory(answered: Bool, macNewestHR: Int?, outcome: InventoryOutcome?) {
        noteInventory(DiagInventory(at: Date(), answered: answered, macNewestHR: macNewestHR, requeued: outcome?.requeued ?? 0,
                                    alreadyThere: outcome?.alreadyThere ?? 0, newlyPossiblyLost: outcome?.newlyPossiblyLost ?? 0))
    }
}
#endif
