import XCTest
@testable import NOOP

final class MacHostNameTests: XCTestCase {
    /// The iPhone falls back to this name when the Mac's address changes. The test host runs in the app's sandbox, which
    /// must allow reading it.
    func testTheSandboxedAppCanReadItsLocalName() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil, "not sandboxed in this build")
        let name = try XCTUnwrap(MacSyncService.localHostName())
        XCTAssertTrue(name.hasSuffix(".local"), name)
    }
}
