import GRDB
import XCTest
import WhoopProtocol
@testable import WhoopStore

final class StressWindowStoreTests: XCTestCase {
    private func row(_ start: Int, _ state: String = "measured", context: String? = nil) -> StressWindowRow {
        StressWindowRow(start: start, state: state, context: context, hr: state == "measured" ? 60 : nil, lnRMSSD: state == "measured" ? 3.5 : nil)
    }

    func testReplaceKeepsOtherWindowsPrunesOldOnesAndMovesTheCursor() async throws {
        let s = try await WhoopStore.inMemory()
        try await s.replaceStressWindows([row(0), row(300), row(600)], deviceId: "a", from: 0, to: 900, keepFrom: 0, cursor: ("c", 900))
        try await s.replaceStressWindows([row(0)], deviceId: "b", from: 0, to: 900, keepFrom: 0, cursor: ("d", 900))
        try await s.replaceStressWindows([row(600, "moving"), row(900)], deviceId: "a", from: 600, to: 1200, keepFrom: 300, cursor: ("c", 1200))
        let a = try await s.stressWindows(deviceId: "a", from: 0, to: 9999), b = try await s.stressWindows(deviceId: "b", from: 0, to: 9999)
        XCTAssertEqual(a, [row(300), row(600, "moving"), row(900)])
        XCTAssertNil(a[1].hr, "missing stays missing")
        XCTAssertEqual(b, [row(0)])
        let cursor = try await s.cursor("c")
        XCTAssertEqual(cursor, 1200)
    }

    func testContextUpdate() async throws {
        let s = try await WhoopStore.inMemory()
        try await s.replaceStressWindows([row(0)], deviceId: "a", from: 0, to: 300, keepFrom: 0, cursor: ("c", 300))
        try await s.updateStressWindows([row(0, context: "sleep")], deviceId: "a")
        let a = try await s.stressWindows(deviceId: "a", from: 0, to: 300)
        XCTAssertEqual(a, [row(0, context: "sleep")])
    }

    func testInputSpanNeedsBothStreamsAndIgnoresTheFuture() async throws {
        let s = try await WhoopStore.inMemory()
        var streams = Streams()
        streams.hr = [10, 20, 9000].map { HRSample(ts: $0, bpm: 60) }
        try await s.insert(streams, deviceId: "a")
        let none = try await s.stressInputSpan(deviceId: "a", now: 100)
        XCTAssertNil(none)
        streams = Streams(); streams.gravity = [12, 18].map { GravitySample(ts: $0, x: 0, y: 0, z: 1) }
        try await s.insert(streams, deviceId: "a")
        let span = try await s.stressInputSpan(deviceId: "a", now: 100)
        XCTAssertEqual(span?.first, 12); XCTAssertEqual(span?.last, 18)
    }

    /// Made-up rows in every table of a v26 store: the upgrade adds one empty table and leaves all else as it was.
    func testUpgradeFromV26AddsAnEmptyTableAndKeepsEveryRow() throws {
        var config = Configuration()
        config.foreignKeysEnabled = false   // the rows needn't refer to each other
        let q = try DatabaseQueue(configuration: config), m = WhoopStore.makeMigrator()
        try m.migrate(q, upTo: "v26")

        func names(_ db: Database) throws -> [String] {
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name <> 'grdb_migrations' ORDER BY name")
        }
        func contents(_ db: Database, _ tables: [String]) throws -> [String: [Row]] {
            try Dictionary(uniqueKeysWithValues: tables.map { ($0, try Row.fetchAll(db, sql: "SELECT * FROM \"\($0)\"")) })
        }
        func schema(_ db: Database) throws -> [Row] {
            try Row.fetchAll(db, sql: "SELECT type, name, sql FROM sqlite_master WHERE tbl_name NOT IN ('stressWindow', 'grdb_migrations') ORDER BY type, name")
        }
        let tables = try q.write { db -> [String] in
            let tables = try names(db)
            for t in tables {
                // Some tables hold one row by design: CHECK (id = 1).
                let sql = try String.fetchOne(db, sql: "SELECT sql FROM sqlite_master WHERE name = ?", arguments: [t]) ?? ""
                for n in 1...(sql.contains("CHECK (\"id\" = 1)") ? 1 : 3) {
                    let columns = try Row.fetchAll(db, sql: "PRAGMA table_info(\"\(t)\")")
                    let values = columns.map { c -> DatabaseValue in
                        let type = (c["type"] as String).uppercased()
                        if type.contains("TEXT") { return "made up \(n)".databaseValue }
                        if type.contains("BLOB") { return Data([UInt8(n), 0, 255]).databaseValue }
                        return type.contains("DOUBLE") || type.contains("REAL") ? (Double(n) + 0.25).databaseValue : n.databaseValue
                    }
                    let list = columns.map { "\"\($0["name"] as String)\"" }.joined(separator: ", ")
                    try db.execute(sql: "INSERT OR REPLACE INTO \"\(t)\" (\(list)) VALUES (\(columns.map { _ in "?" }.joined(separator: ", ")))",
                                   arguments: StatementArguments(values))
                }
            }
            return tables
        }
        let (before, schemaBefore) = try q.read { (try contents($0, tables), try schema($0)) }
        XCTAssertTrue(tables.contains("hrSample"))
        for t in tables { XCTAssertFalse(before[t]!.isEmpty, "no made-up row in \(t)") }

        try m.migrate(q)
        try q.read { db in
            XCTAssertEqual(try names(db), (tables + ["stressWindow"]).sorted())
            XCTAssertEqual(try schema(db), schemaBefore)
            let after = try contents(db, tables)
            for t in tables { XCTAssertEqual(after[t], before[t], t) }
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM stressWindow"), 0)
        }
    }
}
