import XCTest
import StrandSync
import WhoopStore
@testable import NOOP

/// The Mac's settings for an iPhone that collects: kept across launches, never lost to a failed start or Keychain read,
/// and never those of the installed app while tests run.
@MainActor
final class CompanionSettingsTests: XCTestCase {
    private let suite = "CompanionSettingsTests"
    private var defaults: UserDefaults!
    private let phone = TrustedPeer(publicKey: Data(repeating: 7, count: 32), name: "iPhone", pairedAt: 1)

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    /// A launch: nothing carried over but the settings and the trust store. Any free port, unannounced.
    private func launch(_ trust: TrustStore, store: WhoopStore?) -> MacSyncService {
        MacSyncService(store: { store }, defaults: defaults, trust: trust, port: 0, serviceType: nil, onDataReceived: {})
    }

    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(done(), what)
    }

    func testTestsCannotReachTheInstalledAppsSettings() {
        XCTAssertTrue(LaunchMode.testHost)
        XCTAssertFalse(LaunchMode.syncSettings === UserDefaults.standard)
        let before = UserDefaults.standard.object(forKey: CompanionMode.key) as? Bool
        CompanionMode.set(before != true)
        defer { CompanionMode.set(false) }
        XCTAssertEqual(UserDefaults.standard.object(forKey: CompanionMode.key) as? Bool, before)
        XCTAssertNotEqual(Bundle.main.bundleIdentifier, "com.noopapp.noop", "tests run with their own container (project.yml)")
    }

    func testARelaunchKeepsCompanionModeReceivingAndPhones() async throws {
        let store = try await WhoopStore.inMemory(), trust = FakeTrust([phone])
        let first = launch(trust, store: store)
        XCTAssertFalse(first.companionMode); XCTAssertFalse(first.wantsReceiving)
        first.setCompanionMode(true)
        await first.setReceiving(true)
        XCTAssertTrue(first.receiving, first.status)

        let second = launch(trust, store: store)
        XCTAssertTrue(second.companionMode)
        XCTAssertTrue(second.wantsReceiving, "the switch shows the choice before the receiver runs")
        XCTAssertEqual(second.phones, [phone])
        second.restore()
        try await wait("receiving again: \(second.status)") { second.receiving }

        second.setCompanionMode(false)
        await second.setReceiving(false)
        let third = launch(trust, store: store)
        XCTAssertFalse(third.companionMode, "turning it off is remembered too"); XCTAssertFalse(third.wantsReceiving)
        await first.setReceiving(false)
    }

    func testAFailedStartKeepsTheChoice() async throws {
        let mac = launch(FakeTrust([phone]), store: nil)
        await mac.setReceiving(true)
        XCTAssertFalse(mac.receiving)
        XCTAssertTrue(mac.wantsReceiving)
        XCTAssertTrue(launch(FakeTrust([phone]), store: nil).wantsReceiving)
        await mac.setReceiving(false)
    }

    func testAnUnreadableKeychainIsReportedAndForgetsNothing() async throws {
        let store = try await WhoopStore.inMemory(), trust = FakeTrust([phone])
        trust.failure = KeychainTrustStore.KeychainError(status: errSecAuthFailed)
        defaults.set(true, forKey: MacSyncService.receivingKey)
        let mac = launch(trust, store: store)
        XCTAssertNotNil(mac.trustProblem, "said, not shown as no phones")
        await mac.setReceiving(true)
        XCTAssertFalse(mac.receiving); XCTAssertTrue(mac.wantsReceiving)
        mac.forget(phone)
        XCTAssertEqual(trust.list, [phone])

        trust.failure = nil                        // the user allowed access
        await mac.retry()
        XCTAssertNil(mac.trustProblem)
        XCTAssertEqual(mac.phones, [phone])
        XCTAssertTrue(mac.receiving, mac.status)

        trust.failure = KeychainTrustStore.KeychainError(status: errSecAuthFailed)
        mac.forget(phone)
        XCTAssertEqual(mac.phones, [phone], "still paired, still listed")
        await mac.setReceiving(false)
    }

    func testAPhoneOnTheStrapOffersCompanionModeWithoutTurningItOn() async throws {
        let mac = launch(FakeTrust([phone]), store: nil)
        var onStrap = false
        mac.strapConnected = { onStrap }
        func share(_ adopted: Bool, collecting: Bool? = nil) {
            mac.note(AlarmShare(adopted: adopted, alarms: [], ownsStrapSlot: false, history: [], collecting: collecting))
        }
        share(false); XCTAssertFalse(mac.phoneHoldsStrap)
        onStrap = true; share(true); XCTAssertFalse(mac.phoneHoldsStrap, "this Mac has the strap")
        onStrap = false; share(true); XCTAssertTrue(mac.phoneHoldsStrap)
        XCTAssertFalse(mac.companionMode, "the user decides")
        mac.strapReached(); XCTAssertFalse(mac.phoneHoldsStrap)
        share(false, collecting: true); XCTAssertTrue(mac.phoneHoldsStrap, "collects, though this Mac kept its alarms")
        share(false); XCTAssertTrue(mac.phoneHoldsStrap, "an older phone doesn't say")
        share(false, collecting: false); XCTAssertFalse(mac.phoneHoldsStrap, "the phone let go of the strap")
        share(true); mac.setCompanionMode(true)
        XCTAssertFalse(mac.phoneHoldsStrap)
        share(true); XCTAssertFalse(mac.phoneHoldsStrap, "nothing left to offer")
    }

    func testOnlyRecentReadingsOfItsOwnMeanThePhoneIsOnTheStrap() {
        let mac = launch(FakeTrust([phone]), store: nil), ts = 1_800_000_000
        mac.noteUpload(newest: ts, now: Date(timeIntervalSince1970: Double(ts) + 7200)); XCTAssertFalse(mac.phoneHoldsStrap, "old data")
        mac.noteUpload(newest: ts, now: Date(timeIntervalSince1970: Double(ts) + 60)); XCTAssertTrue(mac.phoneHoldsStrap)
    }
}

private final class FakeTrust: TrustStore {
    var list: [TrustedPeer], failure: Error?
    private let id = DeviceIdentity()
    init(_ list: [TrustedPeer]) { self.list = list }
    func identity() throws -> DeviceIdentity { if let failure { throw failure }; return id }
    func peers() throws -> [TrustedPeer] { if let failure { throw failure }; return list }
    func pin(_ peer: TrustedPeer) throws { list.append(peer) }
    func revoke(publicKey: Data) throws { if let failure { throw failure }; list.removeAll { $0.publicKey == publicKey } }
}
