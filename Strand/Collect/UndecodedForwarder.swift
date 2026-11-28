import Foundation
import WhoopStore

/// Moves undecoded-history lines (written durably by the shared `RawHistoryArchive` before each ack) into the outbox
/// table so they travel to the Mac. The byte offset per file is a store cursor saved with the lines, so each line is
/// queued once. Only whole lines move. A file of a finished UTC day whose lines are all queued (as of an earlier pass)
/// is deleted: the outbox now holds them until the Mac confirms (#81).
enum UndecodedForwarder {
    static func cursorName(_ file: String) -> String { "sync.undecoded." + file }

    static func forward(into store: WhoopStore, directory: URL? = nil, now: Date = Date()) async throws {
        guard let dir = directory ?? (try? RawHistoryArchive.standard())?.directory,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return }
        // Yesterday stays too: a day's file is only final once no append can still be under way.
        let keepFrom = dayName(now.addingTimeInterval(-86_400))
        for url in files.filter({ $0.pathExtension == "jsonl" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = cursorName(url.lastPathComponent)
            guard let h = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? h.close() }
            let size = Int(try h.seekToEnd())
            var start = try await store.cursor(name) ?? 0
            if start > size { start = 0 }                  // the file was replaced: queue it again rather than skip lines
            if start == size, size > 0, url.deletingPathExtension().lastPathComponent < keepFrom {
                try await store.setCursor(name, 0)         // first, so a same-named file would be read from the top
                try? FileManager.default.removeItem(at: url)
                continue
            }
            try h.seek(toOffset: UInt64(start))
            guard let data = try h.readToEnd(), let lastNewline = data.lastIndex(of: 0x0A) else { continue }
            let whole = data[data.startIndex...lastNewline]
            let lines = String(decoding: whole, as: UTF8.self).split(separator: "\n").map(String.init)
            try await store.appendSyncUndecoded(lines, cursor: name, start + whole.count)
        }
    }

    private static func dayName(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "UTC"); f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: d)
    }
}
