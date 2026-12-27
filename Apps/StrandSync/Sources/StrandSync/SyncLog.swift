import Foundation

/// One line of the phone's sync log: what a sync attempt did or why it stopped. Never strap data or scores.
public struct SyncLogEntry: Codable, Equatable, Sendable {
    public let id: Int
    /// Unix seconds on the phone.
    public let at: Double
    public let event: String
    public init(id: Int, at: Double, event: String) { self.id = id; self.at = at; self.event = String(event.prefix(300)) }

    /// One plain line, whatever the sender put in it.
    var line: String {
        let text = String(event.prefix(300)).components(separatedBy: .controlCharacters).joined(separator: " ")
        let when = at.isFinite && abs(at) < 1e11 ? at : 0
        return "\(Date(timeIntervalSince1970: when).formatted(.iso8601)) #\(id) \(text)\n"
    }
}

/// The phone's side: keeps the newest entries in a file until the Mac has them.
public final class SyncLog: @unchecked Sendable {
    /// Most entries kept, and most sent with one request.
    static let limit = 1000, perRequest = 300
    private let url: URL
    private let lock = NSLock()
    private var entries: [SyncLogEntry]
    private var nextId: Int

    public init(url: URL) {
        self.url = url
        entries = (try? JSONDecoder().decode([SyncLogEntry].self, from: Data(contentsOf: url))) ?? []
        // Later than any id used before, even after the Mac took every entry.
        nextId = max((entries.last?.id ?? 0) + 1, Int(Date().timeIntervalSince1970))
    }

    public func add(_ event: String, at: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        entries.append(SyncLogEntry(id: nextId, at: at.timeIntervalSince1970, event: event))
        nextId += 1
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        save()
    }

    /// The oldest entries the Mac doesn't have.
    public var waiting: [SyncLogEntry] { lock.lock(); defer { lock.unlock() }; return Array(entries.prefix(Self.perRequest)) }

    public func delivered(through id: Int) {
        lock.lock(); defer { lock.unlock() }
        entries.removeAll { $0.id <= id }
        save()
    }

    // Readable while the phone is locked: syncs run then too.
    private func save() {
        try? JSONEncoder().encode(entries).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// The Mac's side: a text file, with the one before it kept when it gets long.
public struct SyncLogFile: Sendable {
    public let url: URL
    let maxBytes: Int
    public init(url: URL, maxBytes: Int = 1_000_000) { self.url = url; self.maxBytes = maxBytes }

    public func append(_ entries: [SyncLogEntry]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = try? fm.attributesOfItem(atPath: url.path)[.size] as? Int, size > maxBytes {
            let old = url.appendingPathExtension("old")
            try? fm.removeItem(at: old)
            try fm.moveItem(at: url, to: old)
        }
        if !fm.fileExists(atPath: url.path) { try Data().write(to: url) }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: Data(entries.prefix(SyncLog.perRequest).map(\.line).joined().utf8))
    }
}
