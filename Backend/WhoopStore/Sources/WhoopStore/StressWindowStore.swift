import Foundation
import GRDB

/// Five minutes of strap data reduced for the body-stress estimate (docs/STRESS.md). The meaning of `state` and `context`
/// belongs to StrandAnalytics' `StressAnalyzer`; here they are only stored.
public struct StressWindowRow: Equatable, Sendable {
    /// Unix second the window starts at.
    public let start: Int
    public var state: String
    /// Sleep or a workout during or shortly before the window; nil = neither.
    public var context: String?
    /// Only for a measurable window, never zero for "unknown".
    public var hr: Double?
    public var lnRMSSD: Double?
    public init(start: Int, state: String, context: String? = nil, hr: Double? = nil, lnRMSSD: Double? = nil) {
        self.start = start; self.state = state; self.context = context; self.hr = hr; self.lnRMSSD = lnRMSSD
    }
}

extension WhoopStore {
    /// Replaces the windows starting in [from, to) with `rows`, deletes those before `keepFrom` and moves the cursor, in
    /// one transaction: an interrupted pass is simply done again.
    public func replaceStressWindows(_ rows: [StressWindowRow], deviceId: String, from: Int, to: Int, keepFrom: Int,
                                     cursor: (name: String, value: Int)) async throws {
        try syncWrite { db in
            try db.execute(sql: "DELETE FROM stressWindow WHERE deviceId = ? AND ((start >= ? AND start < ?) OR start < ?)",
                           arguments: [deviceId, from, to, keepFrom])
            for r in rows where r.start >= max(from, keepFrom) && r.start < to { try Self.upsertStress(db, r, deviceId) }
            try db.execute(sql: "INSERT OR REPLACE INTO cursors (name, value) VALUES (?, ?)", arguments: [cursor.name, cursor.value])
        }
    }

    /// Rewrites windows whose context changed (a night or workout was found, moved or removed).
    public func updateStressWindows(_ rows: [StressWindowRow], deviceId: String) async throws {
        guard !rows.isEmpty else { return }
        try syncWrite { db in for r in rows { try Self.upsertStress(db, r, deviceId) } }
    }

    public func stressWindows(deviceId: String, from: Int, to: Int) async throws -> [StressWindowRow] {
        try syncRead { db in
            try Row.fetchAll(db, sql: "SELECT * FROM stressWindow WHERE deviceId = ? AND start >= ? AND start < ? ORDER BY start",
                             arguments: [deviceId, from, to])
                .map { StressWindowRow(start: $0["start"], state: $0["state"], context: $0["context"], hr: $0["hr"], lnRMSSD: $0["lnRmssd"]) }
        }
    }

    /// The span with both heart rate and motion up to `now`; nil without either. Rows a wrong strap clock dated ahead
    /// don't count.
    public func stressInputSpan(deviceId: String, now: Int) async throws -> (first: Int, last: Int)? {
        try syncRead { db in
            func edge(_ f: String, _ table: String) throws -> Int? {
                try Int.fetchOne(db, sql: "SELECT \(f)(ts) FROM \(table) WHERE deviceId = ? AND ts <= ?", arguments: [deviceId, now])
            }
            guard let a = try edge("MIN", "hrSample"), let b = try edge("MIN", "gravitySample"),
                  let c = try edge("MAX", "hrSample"), let d = try edge("MAX", "gravitySample"), max(a, b) <= min(c, d) else { return nil }
            return (max(a, b), min(c, d))
        }
    }

    private static func upsertStress(_ db: Database, _ r: StressWindowRow, _ deviceId: String) throws {
        try db.execute(sql: "INSERT OR REPLACE INTO stressWindow (deviceId, start, state, context, hr, lnRmssd) VALUES (?, ?, ?, ?, ?, ?)",
                       arguments: [deviceId, r.start, r.state, r.context, r.hr, r.lnRMSSD])
    }
}
