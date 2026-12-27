import XCTest
import WhoopStore
@testable import NOOP

/// #78: companion mode switches the Mac's strap link off; undecoded history reaches the phone's outbox whole and once.
@MainActor
final class PhoneCollectionTests: XCTestCase {
    /// `CompanionMode.set` writes to the test host's own suite here, never to the installed app's settings.
    override func tearDown() { CompanionMode.set(false) }

    func testCompanionModeTurnsTheMacsStrapLinkOff() {
        CompanionMode.set(false)
        XCTAssertTrue(LaunchMode.bluetoothEnabled)
        CompanionMode.set(true)
        XCTAssertFalse(LaunchMode.bluetoothEnabled, "no central, scan, reconnect or command while the iPhone collects")
        CompanionMode.set(false)
        XCTAssertTrue(LaunchMode.bluetoothEnabled)
    }

    func testUndecodedLinesMoveWholeAndOnce() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try await WhoopStore.inMemory()
        let file = dir.appendingPathComponent("2026-11-27.jsonl")
        try Data("{\"a\":1}\n{\"a\":2}\n{\"a\":3".utf8).write(to: file)          // last line still being written
        try await UndecodedForwarder.forward(into: store, directory: dir)
        var batch = try await store.cutOutboxBatch(deviceId: "my-whoop")
        var lines = try await store.outboxBatch(sequence: batch!.sequence).undecoded
        XCTAssertEqual(lines, ["{\"a\":1}", "{\"a\":2}"], "a partial line waits")
        let h = try FileHandle(forWritingTo: file); try h.seekToEnd(); try h.write(contentsOf: Data("}\n".utf8)); try h.close()
        try await UndecodedForwarder.forward(into: store, directory: dir)
        try await UndecodedForwarder.forward(into: store, directory: dir)   // nothing new
        batch = try await store.cutOutboxBatch(deviceId: "my-whoop")
        lines = try await store.outboxBatch(sequence: batch!.sequence).undecoded
        XCTAssertEqual(lines, ["{\"a\":3}"])
    }

    func testAFinishedFileIsDeletedOnlyAfterAllItsLinesAreQueued() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try await WhoopStore.inMemory()
        let old = dir.appendingPathComponent("2026-11-20.jsonl"), cut = dir.appendingPathComponent("2026-11-21.jsonl")
        let today = dir.appendingPathComponent("2026-11-28.jsonl")
        try Data("{\"a\":1}\n".utf8).write(to: old)
        try Data("{\"a\":2}\n{\"a".utf8).write(to: cut)                      // ends in a fragment: never deleted
        try Data("{\"a\":3}\n".utf8).write(to: today)
        let now = ISO8601DateFormatter().date(from: "2026-11-28T12:00:00Z")!
        try await UndecodedForwarder.forward(into: store, directory: dir, now: now)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path), "queued in this pass, removed in the next")
        try await UndecodedForwarder.forward(into: store, directory: dir, now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cut.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: today.path))
        let batch = try await store.cutOutboxBatch(deviceId: "my-whoop")
        let lines = try await store.outboxBatch(sequence: batch!.sequence).undecoded
        XCTAssertEqual(lines, ["{\"a\":1}", "{\"a\":2}", "{\"a\":3}"])
        // A shorter file under a known name (clock moved, app reinstalled) is read from the top.
        try Data("{}\n".utf8).write(to: today)
        try await UndecodedForwarder.forward(into: store, directory: dir, now: now)
        let next = try await store.cutOutboxBatch(deviceId: "my-whoop")
        let again = try await store.outboxBatch(sequence: next!.sequence).undecoded
        XCTAssertEqual(again, ["{}"])
    }
}
