import StrandSync
import WhoopStore
import XCTest
@testable import NOOP

/// The test host runs in the app's sandbox, which must allow what the iPhone needs to find this Mac.
final class MacDiscoveryTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil, "not sandboxed in this build")
    }

    func testTheSandboxedAppCanReadItsLocalName() throws {
        let name = try XCTUnwrap(MacSyncService.localHostName())
        XCTAssertTrue(name.hasSuffix(".local"), name)
    }

    func testTheSandboxedAppAnswersWhenAsked() async throws {
        let ep = MacSyncEndpoint(identity: DeviceIdentity(), trust: InMemoryTrustStore(),
                                 ingestor: MacArchiveIngestor(store: try await WhoopStore.inMemory()) { _, _ in }, macName: "Test") { _ in false }
        // The real type: macOS refuses any that Info.plist doesn't declare. An installed NOOP may answer to it as well.
        let before = try await MacDiscovery.find(timeout: 1).count
        let l = MacSyncListener(endpoint: ep, port: 0, serviceType: MacDiscovery.serviceType)
        _ = try await l.start()
        defer { l.stop() }
        // Bonjour takes a moment to rename a second "NOOP", and `find` returns soon after the first answer.
        var found = 0
        for _ in 0..<10 where found <= before { found = try await MacDiscovery.find(timeout: 1).count }
        XCTAssertGreaterThan(found, before)
    }

    func testBothSidesDeclareTheService() throws {
        let declared = Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String]
        XCTAssertEqual(declared, [MacDiscovery.serviceType])
    }
}
