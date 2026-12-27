import StrandAnalytics
import XCTest
import WhoopProtocol
@testable import WhoopStore
@testable import StrandSync

/// In-memory duplex pipe; `tamper` alters bytes written in one direction (to test record authentication).
final class MemoryPipe: ByteStream {
    private var buffer = Data()
    private var closed = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let lock = NSLock()
    weak var peer: MemoryPipe?
    var tamper: ((Data) -> Data)?

    static func pair() -> (MemoryPipe, MemoryPipe) {
        let a = MemoryPipe(), b = MemoryPipe(); a.peer = b; b.peer = a; return (a, b)
    }

    fileprivate func deliver(_ d: Data) {
        lock.lock(); buffer += d; let w = waiters; waiters = []; lock.unlock()
        w.forEach { $0.resume() }
    }

    fileprivate func shut() {
        lock.lock(); closed = true; let w = waiters; waiters = []; lock.unlock()
        w.forEach { $0.resume() }
    }

    func write(_ data: Data) async throws {
        guard let peer, !closed else { throw ChannelError.closed }
        peer.deliver(tamper?(data) ?? data)
    }

    func read(_ count: Int) async throws -> Data {
        while true {
            lock.lock()
            if buffer.count >= count {
                let out = buffer.prefix(count); buffer.removeFirst(count); lock.unlock(); return Data(out)
            }
            if closed { lock.unlock(); throw ChannelError.closed }
            lock.unlock()
            await withCheckedContinuation { k in
                lock.lock()
                if buffer.count >= count || closed { lock.unlock(); k.resume() } else { waiters.append(k); lock.unlock() }
            }
        }
    }

    func close() { shut(); peer?.shut() }
}

/// Secrets in memory that can refuse to be read, like a Keychain item after an update with another signature.
private final class FlakyItems: SecretItems {
    var stored: [String: Data] = [:], failure: Error?
    func read(_ account: String) throws -> Data? { if let failure { throw failure }; return stored[account] }
    func write(_ account: String, _ data: Data) throws { stored[account] = data }
}

final class TransportTests: XCTestCase {
    var macStore: WhoopStore!
    var phoneStore: WhoopStore!
    let macID = DeviceIdentity(), phoneID = DeviceIdentity()
    var macTrust: InMemoryTrustStore!, phoneTrust: InMemoryTrustStore!
    var macConfirms = true, phoneConfirms = true
    var shownOnMac: String?, shownOnPhone: String?

    override func setUp() async throws {
        macStore = try await WhoopStore.inMemory(); phoneStore = try await WhoopStore.inMemory()
        macTrust = InMemoryTrustStore(); phoneTrust = InMemoryTrustStore()
        macConfirms = true; phoneConfirms = true; shownOnMac = nil; shownOnPhone = nil
    }

    func makeMac() -> MacSyncEndpoint {
        MacSyncEndpoint(identity: macID, trust: macTrust, ingestor: MacArchiveIngestor(store: macStore) { _, _ in },
                        macName: "Test Mac") { [unowned self] code in shownOnMac = code; return macConfirms }
    }

    /// A phone client whose every connection is served by `mac` over a fresh in-memory pipe.
    func makePhone(_ mac: MacSyncEndpoint, tamper: ((Data) -> Data)? = nil) -> PhoneSyncClient {
        PhoneSyncClient(identity: phoneID, trust: phoneTrust) {
            let (p, m) = MemoryPipe.pair()
            p.tamper = tamper
            Task { await mac.serve(m) }
            return p
        }
    }

    func pairBoth(_ mac: MacSyncEndpoint, _ phone: PhoneSyncClient) async throws {
        mac.openPairingWindow()
        _ = try await phone.pair(phoneName: "Test iPhone") { [unowned self] code in shownOnPhone = code; return phoneConfirms }
    }

    func collect(_ n: Int) async throws {
        try await phoneStore.insert(Streams(hr: (1...n).map { HRSample(ts: $0, bpm: 60) }), deviceId: "my-whoop")
    }

    // MARK: pairing

    func testPairingShowsTheSameCodeAndPinsBothSides() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        try await pairBoth(mac, phone)
        XCTAssertNotNil(shownOnMac)
        XCTAssertEqual(shownOnMac, shownOnPhone)
        XCTAssertEqual(shownOnMac?.count, 6)
        XCTAssertTrue(macTrust.isTrusted(phoneID.publicKey))
        XCTAssertTrue(phoneTrust.isTrusted(macID.publicKey))
        XCTAssertEqual(try macTrust.peers().first?.name, "Test iPhone")
        XCTAssertEqual(try phoneTrust.peers().first?.name, "Test Mac")
    }

    func testUnknownPhoneIsRefusedWithoutAPairingWindow() async throws {
        let mac = makeMac()
        try phoneTrust.pin(TrustedPeer(publicKey: macID.publicKey, name: "Mac", pairedAt: 0))   // phone trusts the Mac
        try await collect(3)
        let r = try await PhoneOutbox(store: phoneStore).sync(over: makePhone(mac))
        XCTAssertEqual(r.stoppedAt, 1)
        let counts = try await macStore.storageStats_rowCountsForTest()
        XCTAssertEqual(counts.hr, 0)
    }

    func testPhoneRefusesAMacItHasNotPaired() async throws {
        let mac = makeMac()
        try macTrust.pin(TrustedPeer(publicKey: phoneID.publicKey, name: "iPhone", pairedAt: 0))   // only the Mac trusts
        try await collect(3)
        let r = try await PhoneOutbox(store: phoneStore).sync(over: makePhone(mac))
        XCTAssertEqual(r.stoppedAt, 1)
        let counts = try await macStore.storageStats_rowCountsForTest()
        XCTAssertEqual(counts.hr, 0)
    }

    func testDecliningOnEitherDevicePinsNothing() async throws {
        for (macSays, phoneSays) in [(false, true), (true, false)] {
            try await setUp()
            macConfirms = macSays; phoneConfirms = phoneSays
            let mac = makeMac(), phone = makePhone(mac)
            do { try await pairBoth(mac, phone); XCTFail("pairing should fail") } catch {}
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertFalse(macTrust.isTrusted(phoneID.publicKey), "mac \(macSays) phone \(phoneSays)")
            XCTAssertFalse(phoneTrust.isTrusted(macID.publicKey), "mac \(macSays) phone \(phoneSays)")
        }
    }

    func testPairingWindowAllowsOneAttemptOnly() async throws {
        let mac = makeMac()
        let window = mac.openPairingWindow()
        macConfirms = false
        do { _ = try await makePhone(mac).pair(phoneName: "x") { _ in true }; XCTFail() } catch {}
        XCTAssertFalse(window.isOpen())
        macConfirms = true
        do { _ = try await makePhone(mac).pair(phoneName: "x") { _ in true }; XCTFail("window is used up") } catch {
            XCTAssertEqual(error as? ChannelError, .unknownPeer)
        }
    }

    func testExpiredPairingWindowRefuses() async throws {
        let mac = makeMac()
        mac.openPairingWindow(lifetime: -1)
        do { _ = try await makePhone(mac).pair(phoneName: "x") { _ in true }; XCTFail() } catch {
            XCTAssertEqual(error as? ChannelError, .unknownPeer)
        }
    }

    func testDifferentSessionsShowDifferentCodes() async throws {
        var codes: Set<String> = []
        for _ in 0..<5 {
            try await setUp()
            let mac = makeMac(); try await pairBoth(mac, makePhone(mac))
            codes.insert(shownOnMac!)
        }
        XCTAssertGreaterThan(codes.count, 1)
    }

    // MARK: uploads

    func testPairedPhoneUploadsEverythingOnce() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        try await pairBoth(mac, phone)
        try await collect(10)
        let r = try await PhoneOutbox(store: phoneStore, maxRowsPerTable: 4).sync(over: phone)
        XCTAssertEqual(r.confirmed, [1, 2, 3])
        let counts = try await macStore.storageStats_rowCountsForTest()
        XCTAssertEqual(counts.hr, 10)
    }

    func testRevokedPhoneIsRefused() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        try await pairBoth(mac, phone)
        try macTrust.revoke(publicKey: phoneID.publicKey)
        try await collect(2)
        let r = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        XCTAssertEqual(r.stoppedAt, 1)
        let counts = try await macStore.storageStats_rowCountsForTest()
        XCTAssertEqual(counts.hr, 0)
    }

    func testAlteredBytesEndTheSessionAndNothingIsStored() async throws {
        let mac = makeMac()
        try await pairBoth(mac, makePhone(mac))
        // Flip one byte in every large frame the phone sends (the encrypted upload).
        let phone = makePhone(mac, tamper: { d in
            guard d.count > 200 else { return d }
            var m = d; m[m.startIndex + 100] ^= 0x01; return m
        })
        try await collect(3)
        let r = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        XCTAssertEqual(r.stoppedAt, 1)
        let counts = try await macStore.storageStats_rowCountsForTest()
        XCTAssertEqual(counts.hr, 0)
    }

    func testRecordsCannotBeReadWithoutTheKeys() async throws {
        let mac = makeMac()
        try await pairBoth(mac, makePhone(mac))
        var wire = Data()
        let phone = makePhone(mac, tamper: { d in wire += d; return d })
        try await phoneStore.insert(Streams(hr: [HRSample(ts: 1, bpm: 173)]), deviceId: "my-whoop")
        _ = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        XCTAssertNil(wire.range(of: Data("\"bpm\"".utf8)), "row content never appears in clear on the wire")
        XCTAssertNil(wire.range(of: Data("my-whoop".utf8)))
    }

    // MARK: real TCP on loopback

    func testPairAndUploadOverLoopbackTCP() async throws {
        let mac = makeMac()
        let listener = MacSyncListener(endpoint: mac, port: 0)
        let port = try await listener.start()
        defer { listener.stop() }
        let phone = PhoneSyncClient(identity: phoneID, trust: phoneTrust) {
            try await NWByteStream.connect(host: "127.0.0.1", port: port)
        }
        try await pairBoth(mac, phone)
        try await collect(5)
        let r = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        XCTAssertEqual(r.confirmed, [1])
        let counts = try await macStore.storageStats_rowCountsForTest()
        XCTAssertEqual(counts.hr, 5)
        phone.disconnect()
    }

    // MARK: a Mac whose address changed

    /// A phone that knows `hosts`; only the ones in `macs` answer.
    private func phone(hosts: [String], macs: [String: MacSyncEndpoint], tried: @escaping (String) -> Void = { _ in }) -> PhoneSyncClient {
        PhoneSyncClient(identity: phoneID, trust: phoneTrust, hosts: hosts) { h in
            tried(h)
            guard let mac = macs[h] else { throw ChannelError.closed }
            let (p, m) = MemoryPipe.pair()
            Task { await mac.serve(m) }
            return p
        }
    }

    func testSyncFindsTheMacByNameWhenItsAddressChanged() async throws {
        let mac = makeMac()
        mac.hostName = { "Test-Mac.local" }
        try await pairBoth(mac, makePhone(mac))
        try await collect(3)
        var tried: [String] = []
        let p = phone(hosts: ["192.168.1.20", "Test-Mac.local"], macs: ["Test-Mac.local": mac]) { tried.append($0) }
        let r = try await PhoneOutbox(store: phoneStore).sync(over: p)
        XCTAssertEqual(r.confirmed, [1])
        try await p.refreshScores(into: phoneStore)
        XCTAssertEqual(tried, ["192.168.1.20", "Test-Mac.local"], "one session, saved address first")
        XCTAssertEqual(p.reachedHost, "Test-Mac.local")
        XCTAssertEqual(p.macHostName, "Test-Mac.local")
    }

    func testAnotherMacAtTheOldAddressGetsNothing() async throws {
        let mac = makeMac()
        try await pairBoth(mac, makePhone(mac))
        let otherStore = try await WhoopStore.inMemory(), otherTrust = InMemoryTrustStore()
        try otherTrust.pin(TrustedPeer(publicKey: phoneID.publicKey, name: "iPhone", pairedAt: 0))
        let other = MacSyncEndpoint(identity: DeviceIdentity(), trust: otherTrust,
                                    ingestor: MacArchiveIngestor(store: otherStore) { _, _ in }, macName: "Other") { _ in true }
        try await collect(3)
        let p = phone(hosts: ["192.168.1.20", "Test-Mac.local"], macs: ["192.168.1.20": other, "Test-Mac.local": mac])
        let r = try await PhoneOutbox(store: phoneStore).sync(over: p)
        XCTAssertEqual(r.confirmed, [1])
        let there = try await otherStore.storageStats_rowCountsForTest(), here = try await macStore.storageStats_rowCountsForTest()
        XCTAssertEqual(there.hr, 0)
        XCTAssertEqual(here.hr, 3)
    }

    func testPairingUsesOnlyTheAddressTheUserEntered() async throws {
        let mac = makeMac(); mac.openPairingWindow()
        let p = phone(hosts: ["192.168.1.20", "Test-Mac.local"], macs: ["Test-Mac.local": mac])
        do { _ = try await p.pair(phoneName: "x") { _ in true }; XCTFail("must not pair by fallback") } catch {}
        XCTAssertTrue(try phoneTrust.peers().isEmpty)
    }

    // MARK: discovery

    /// A listener that answers for its own service type, so a real NOOP on the network can't join the test.
    private func advertise(_ mac: MacSyncEndpoint) async throws -> (listener: MacSyncListener, type: String) {
        let type = "_nooptest\(Int.random(in: 10_000...99_999))._tcp"
        let l = MacSyncListener(endpoint: mac, port: 0, serviceType: type)
        _ = try await l.start()
        return (l, type)
    }

    private func finder(_ type: String) -> () async throws -> [() async throws -> ByteStream] {
        { try await MacDiscovery.find(type: type).map { mac in { try await NWByteStream.connect(to: mac) } } }
    }

    func testPairsAndSyncsWithAMacFoundOnTheNetwork() async throws {
        let mac = makeMac()
        mac.addresses = { ["192.168.1.20", "8.8.8.8"] }
        let (l, type) = try await advertise(mac)
        defer { l.stop() }
        let p = PhoneSyncClient(identity: phoneID, trust: phoneTrust, hosts: [], discover: finder(type)) { _ in throw ChannelError.closed }
        try await pairBoth(mac, p)
        try await collect(3)
        let r = try await PhoneOutbox(store: phoneStore).sync(over: p)
        XCTAssertEqual(r.confirmed, [1])
        try await p.refreshScores(into: phoneStore)
        XCTAssertNil(p.reachedHost, "found, so no saved address was used")
        XCTAssertEqual(p.macAddresses, ["192.168.1.20"], "only addresses inside a private network are kept")
        p.disconnect()
    }

    func testReceivesEvenWhenItCannotAnnounceItself() async throws {
        let mac = makeMac()
        let l = MacSyncListener(endpoint: mac, port: 0, serviceType: "not a service type")
        let port = try await l.start()
        defer { l.stop() }
        try await pairBoth(mac, PhoneSyncClient(identity: phoneID, trust: phoneTrust) {
            try await NWByteStream.connect(host: "127.0.0.1", port: port)
        })
    }

    func testStopsAnsweringWhenItStopsReceiving() async throws {
        let (l, type) = try await advertise(makeMac())
        let before = try await MacDiscovery.find(type: type)
        XCTAssertEqual(before.count, 1)
        l.stop()
        try await Task.sleep(nanoseconds: 500_000_000)
        let after = try await MacDiscovery.find(type: type, timeout: 1)
        XCTAssertTrue(after.isEmpty)
    }

    func testAMacThatIsFoundButNotPairedIsSkipped() async throws {
        let mac = makeMac(), stranger = MacSyncEndpoint(identity: DeviceIdentity(), trust: InMemoryTrustStore(),
            ingestor: MacArchiveIngestor(store: macStore) { _, _ in }, macName: "Other") { _ in true }
        try await pairBoth(mac, makePhone(mac))
        try await collect(3)
        func to(_ m: MacSyncEndpoint) -> () async throws -> ByteStream {
            { let (p, q) = MemoryPipe.pair(); Task { await m.serve(q) }; return p }
        }
        let p = PhoneSyncClient(identity: phoneID, trust: phoneTrust, hosts: ["x"], discover: { [to(stranger)] }) { _ in try await to(mac)() }
        let r = try await PhoneOutbox(store: phoneStore).sync(over: p)
        XCTAssertEqual(r.confirmed, [1])
        XCTAssertEqual(p.reachedHost, "x")
    }

    func testSavedAddressStillWorksWhenDiscoveryIsBlockedAndTheReasonIsKept() async throws {
        let mac = makeMac()
        try await pairBoth(mac, makePhone(mac))
        let blocked: () async throws -> [() async throws -> ByteStream] = { throw ChannelError.localNetworkDenied }
        let ok = PhoneSyncClient(identity: phoneID, trust: phoneTrust, hosts: ["x"], discover: blocked) { _ in
            let (p, m) = MemoryPipe.pair(); Task { await mac.serve(m) }; return p
        }
        try await ok.refreshScores(into: phoneStore)
        let no = PhoneSyncClient(identity: phoneID, trust: phoneTrust, hosts: ["x"], discover: blocked) { _ in throw ChannelError.closed }
        do { try await no.refreshScores(into: phoneStore); XCTFail("unreachable") } catch {
            XCTAssertEqual(error as? ChannelError, .localNetworkDenied)
        }
        let none = PhoneSyncClient(identity: phoneID, trust: phoneTrust, hosts: [], discover: { [] }) { _ in throw ChannelError.closed }
        do { try await none.refreshScores(into: phoneStore); XCTFail("unreachable") } catch {
            XCTAssertEqual(error as? ChannelError, .macNotFound)
        }
    }

    func testHostsToTry() {
        XCTAssertEqual(MacHosts.candidates(saved: "a.local", learned: nil, pairedNames: [], addresses: ["10.0.0.2", "1.1.1.1", "x"]),
                       ["a.local", "10.0.0.2"])
        for ok in ["192.168.1.1", "172.16.0.1", "10.1.2.3"] { XCTAssertTrue(MacHosts.isPrivateIPv4(ok), ok) }
        for bad in ["172.32.0.1", "192.168.1", "192.168.1.256", "127.0.0.1", ""] { XCTAssertFalse(MacHosts.isPrivateIPv4(bad), bad) }
        XCTAssertEqual(MacHosts.candidates(saved: " 192.168.1.20 ", learned: "", pairedNames: ["Sam’s MacBook Pro"]),
                       ["192.168.1.20", "Sams-MacBook-Pro.local"])
        XCTAssertEqual(MacHosts.candidates(saved: "studio-2.local", learned: "Studio-2.local", pairedNames: ["Studio"]),
                       ["studio-2.local", "Studio.local"])
        XCTAssertEqual(MacHosts.candidates(saved: "", learned: nil, pairedNames: []), [])
        XCTAssertEqual(MacHosts.localName("Zoë's iMac (2)"), "Zoes-iMac-2.local")
        XCTAssertNil(MacHosts.localName("工作室"))
        for bad in ["evil.example.com", "a.b.local", ".local", "-x.local", "x y.local"] { XCTAssertNil(MacHosts.valid(bad), bad) }
    }

    func testScorePageFromAnOlderMacStillReads() throws {
        let old = Data(#"{"archiveId":"a","generation":1,"reset":false,"summaries":[]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(SummaryPage.self, from: old).hostName)
    }

    // MARK: Keychain

    func testKeychainKeepsIdentityAndPeers() throws {
        let store = KeychainTrustStore(service: "com.noopapp.noop.sync.test.\(UUID().uuidString)")
        defer { store.deleteAllForTests() }
        let id: DeviceIdentity
        do { id = try store.identity() } catch let e as KeychainTrustStore.KeychainError {
            throw XCTSkip("no Keychain access in this test runner (status \(e.status))")
        }
        XCTAssertEqual(try store.identity().publicKey, id.publicKey, "the same identity comes back")
        let peer = TrustedPeer(publicKey: Data(repeating: 7, count: 32), name: "Mac", pairedAt: 1)
        try store.pin(peer)
        XCTAssertTrue(store.isTrusted(peer.publicKey))
        try store.revoke(publicKey: peer.publicKey)
        XCTAssertFalse(store.isTrusted(peer.publicKey))
    }

    func testAFailedReadNeverForgetsPeersOrReplacesTheIdentity() throws {
        let items = FlakyItems(), store = KeychainTrustStore(items: items)
        let id = try store.identity()
        let peer = TrustedPeer(publicKey: Data(repeating: 7, count: 32), name: "iPhone", pairedAt: 1)
        try store.pin(peer)
        let before = items.stored
        items.failure = KeychainTrustStore.KeychainError(status: errSecAuthFailed)
        XCTAssertThrowsError(try store.peers(), "an error, not an empty list")
        XCTAssertThrowsError(try store.identity())
        XCTAssertThrowsError(try store.trusts(peer.publicKey))
        XCTAssertThrowsError(try store.pin(TrustedPeer(publicKey: Data(repeating: 8, count: 32), name: "x", pairedAt: 2)))
        XCTAssertThrowsError(try store.revoke(publicKey: peer.publicKey))
        XCTAssertEqual(items.stored, before, "nothing written over what can't be read")
        items.failure = nil
        XCTAssertEqual(try store.identity().publicKey, id.publicKey)
        XCTAssertEqual(try store.peers(), [peer])
    }

    func testAMissingIdentityIsNotReplacedWhilePhonesArePaired() throws {
        let items = FlakyItems(), store = KeychainTrustStore(items: items)
        let peer = TrustedPeer(publicKey: Data(repeating: 7, count: 32), name: "iPhone", pairedAt: 1)
        try store.pin(peer)
        XCTAssertThrowsError(try store.identity()) { XCTAssertTrue($0 is KeychainTrustStore.IdentityMissing) }
        XCTAssertNil(items.stored["identity"])
        try store.revoke(publicKey: peer.publicKey)
        XCTAssertNoThrow(try store.identity(), "with nothing paired a new key harms nobody")
    }

    /// The phone must not hear "unknown device" from a Mac that merely can't read its list.
    func testAnUnreadableListHangsUpInsteadOfDenyingThePhone() async throws {
        let items = FlakyItems(), store = KeychainTrustStore(items: items)
        try store.pin(TrustedPeer(publicKey: phoneID.publicKey, name: "iPhone", pairedAt: 0))
        try phoneTrust.pin(TrustedPeer(publicKey: macID.publicKey, name: "Mac", pairedAt: 0))
        let mac = MacSyncEndpoint(identity: macID, trust: store, ingestor: MacArchiveIngestor(store: macStore) { _, _ in },
                                  macName: "Mac") { _ in XCTFail("no pairing"); return true }
        mac.openPairingWindow()
        items.failure = KeychainTrustStore.KeychainError(status: errSecAuthFailed)
        do { _ = try await makePhone(mac).refreshScores(into: phoneStore); XCTFail("not served") } catch {
            XCTAssertNotEqual(error as? ChannelError, .unknownPeer)
        }
        items.failure = nil
        _ = try await makePhone(mac).refreshScores(into: phoneStore)
    }

    // MARK: scores sent back (#79)

    private func score(_ days: [String], recovery: Double) async throws {
        _ = try await macStore.upsertDailyMetrics(days.map {
            DailyMetric(day: $0, totalSleepMin: 430, efficiency: nil, deepMin: nil, remMin: nil, lightMin: nil,
                        disturbances: nil, restingHr: 54, avgHrv: nil, recovery: recovery, strain: 11.2, exerciseCount: nil)
        }, deviceId: "my-whoop-noop")
    }

    func testPhoneGetsTheMacsScoresAndThenOnlyChanges() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        try await pairBoth(mac, phone)
        try await collect(5)
        _ = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        var changed = try await phone.refreshScores(into: phoneStore)
        XCTAssertEqual(changed, 0, "nothing scored yet: the phone shows no score, not zero")
        try await score(["2026-11-25", "2026-11-26"], recovery: 66)          // the Mac's scheduled scoring ran
        changed = try await phone.refreshScores(into: phoneStore)
        XCTAssertEqual(changed, 2)
        changed = try await phone.refreshScores(into: phoneStore)
        XCTAssertEqual(changed, 0)
        try await score(["2026-11-26"], recovery: 71)                         // a late batch re-scored one day
        changed = try await phone.refreshScores(into: phoneStore)
        XCTAssertEqual(changed, 1)
        let shown = try await phoneStore.cachedSummaries()
        XCTAssertEqual(shown.map(\.day), ["2026-11-25", "2026-11-26"])
        XCTAssertEqual(shown.last?.values["recovery"], 71)
        XCTAssertEqual(shown.last?.values["strain"], 11.2)
    }

    func testMacGetsThePhonesTimeZoneLogOnceWithTheScoreRequest() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        try await pairBoth(mac, phone)
        var got: [[ZoneSighting]] = [], from: [Data] = []
        mac.onZones = { got.append($0); from.append($1) }
        let log = [ZoneSighting(since: 1000, id: "America/New_York"), ZoneSighting(since: 5000, id: "Europe/Madrid")]
        try await phone.refreshScores(into: phoneStore, zones: log)
        try await phone.refreshScores(into: phoneStore)
        XCTAssertEqual(got, [log])
        XCTAssertEqual(from, [phoneID.publicKey])
    }

    func testScoreRequestWithoutAZoneLogStillReads() throws {
        let old = Data(#"{"since":3}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(SummaryRequest.self, from: old).zones)
    }

    func testScoresStayOnThePhoneWhenTheMacIsGone() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        try await pairBoth(mac, phone)
        try await score(["2026-11-25"], recovery: 66)
        try await phone.refreshScores(into: phoneStore)
        try macTrust.revoke(publicKey: phoneID.publicKey)      // the Mac is unreachable / no longer answers
        phone.disconnect()
        do { try await phone.refreshScores(into: phoneStore); XCTFail("expected failure") } catch {}
        let shown = try await phoneStore.cachedSummaries()
        XCTAssertEqual(shown.first?.values["recovery"], 66, "the cached score is still shown")
    }

    func testUnpairedPhoneGetsNoScores() async throws {
        let mac = makeMac()
        try phoneTrust.pin(TrustedPeer(publicKey: macID.publicKey, name: "Mac", pairedAt: 0))
        try await score(["2026-11-25"], recovery: 66)
        do { try await makePhone(mac).refreshScores(into: phoneStore); XCTFail("expected refusal") } catch {}
        let shown = try await phoneStore.cachedSummaries()
        XCTAssertTrue(shown.isEmpty)
    }

    func testManyDaysArriveAcrossPages() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        try await pairBoth(mac, phone)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "UTC")
        let days = (0..<450).map { f.string(from: Date(timeIntervalSince1970: 1_700_000_000 + Double($0) * 86_400)) }
        try await score(days, recovery: 50)
        let changed = try await phone.refreshScores(into: phoneStore)
        XCTAssertEqual(changed, 450)
    }

    func testAnotherMacArchiveReplacesTheScoreCacheInsteadOfLookingCurrent() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        try await pairBoth(mac, phone)
        try await score(["2026-11-25", "2026-11-26"], recovery: 66)
        try await phone.refreshScores(into: phoneStore)
        // The Mac's archive is restored from a backup: revisions restart and its identity changes.
        _ = try await macStore.bumpSyncArchiveGeneration()
        try await macStore.setSummaryDetail(deviceId: "my-whoop-noop", day: "2026-11-26",
                                            detail: SummaryDetail(values: ["kcal": 2100], workouts: []))
        let changed = try await phone.refreshScores(into: phoneStore)
        XCTAssertEqual(changed, 2, "the whole cache is refilled from the restored archive")
        let shown = try await phoneStore.cachedSummaries()
        XCTAssertEqual(shown.last?.values["kcal"], 2100)
    }

    // MARK: interruptions (#79)

    /// A Mac that accepts the connection and never answers: the phone gives up instead of hanging, keeps its data, and
    /// a later pass delivers it.
    func testASilentMacTimesOutAndTheDataGoesNextTime() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        try await pairBoth(mac, phone)
        try await collect(5)
        var kept: [MemoryPipe] = []
        let stuck = PhoneSyncClient(identity: phoneID, trust: phoneTrust, handshakeTimeout: 0.2) {
            let (p, m) = MemoryPipe.pair(); kept.append(m); return p
        }
        let first = try await PhoneOutbox(store: phoneStore).sync(over: stuck)
        XCTAssertEqual(first.stoppedAt, 1)
        XCTAssertEqual(first.stopReason, ChannelError.describe(ChannelError.timedOut))
        let second = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        XCTAssertEqual(second.confirmed, [1])
        let counts = try await macStore.storageStats_rowCountsForTest()
        XCTAssertEqual(counts.hr, 5)
    }

    /// The Mac goes quiet after the handshake (e.g. sleeps while receiving).
    func testAMacThatStopsAnsweringMidSessionTimesOut() async throws {
        try phoneTrust.pin(TrustedPeer(publicKey: macID.publicKey, name: "Mac", pairedAt: 0))
        let macID = self.macID
        let client = PhoneSyncClient(identity: phoneID, trust: phoneTrust, requestTimeout: 0.2) {
            let (p, m) = MemoryPipe.pair()
            _ = Task {
                let s = try await Handshake.respond(on: m, identity: macID, accept: { _ in true })
                _ = try? await s.receive()          // takes the upload, never replies
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            return p
        }
        do { _ = try await client.send(Data("x".utf8)); XCTFail("must time out") }
        catch { XCTAssertEqual(error as? ChannelError, .timedOut) }
    }

    /// The link drops halfway through an upload: nothing is stored, and the retry stores it once.
    func testAnUploadCutOffPartWayIsStoredOnceOnRetry() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        try await pairBoth(mac, phone)
        try await collect(2_000)
        let cut = PhoneSyncClient(identity: phoneID, trust: phoneTrust) {
            let (p, m) = MemoryPipe.pair()
            p.tamper = { [weak p] d in
                guard d.count > 10_000 else { return d }          // the upload record
                defer { p?.close() }
                return d.prefix(d.count / 2)
            }
            Task { await mac.serve(m) }
            return p
        }
        let first = try await PhoneOutbox(store: phoneStore).sync(over: cut)
        XCTAssertEqual(first.stoppedAt, 1)
        var counts = try await macStore.storageStats_rowCountsForTest()
        XCTAssertEqual(counts.hr, 0)
        let second = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        XCTAssertEqual(second.confirmed, [1])
        counts = try await macStore.storageStats_rowCountsForTest()
        XCTAssertEqual(counts.hr, 2_000)
    }

    func testAStrangersOversizedOrStalledHelloIsDropped() async throws {
        let mac = makeMac()
        mac.handshakeTimeout = 0.2
        mac.openPairingWindow()
        let (a, am) = MemoryPipe.pair()
        var len = UInt32(32 << 20).bigEndian                       // claims 32 MB before any authentication
        try await a.write(Data(bytes: &len, count: 4))
        await mac.serve(am)
        let (b, bm) = MemoryPipe.pair()                            // never sends anything
        await mac.serve(bm)
        do { _ = try await b.read(1); XCTFail("must be closed") } catch {}
    }

    /// The Mac cannot write (disk full): the phone keeps the batch and is told why; it goes through once there is space.
    func testAFullMacDiskLeavesTheBatchOnThePhone() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        macStore = try await WhoopStore(path: dir.appendingPathComponent("m.sqlite").path)
        let mac = makeMac(), phone = makePhone(mac)
        try await pairBoth(mac, phone)
        try await collect(15_000)
        try await macStore.limitPagesForTest(toCurrent: true)
        let first = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        XCTAssertEqual(first.stoppedAt, 1)
        XCTAssertTrue(first.stopReason?.contains("full") == true, first.stopReason ?? "nil")
        var counts = try await macStore.storageStats_rowCountsForTest()
        XCTAssertEqual(counts.hr, 0, "rows and receipt roll back together")
        try await macStore.limitPagesForTest(toCurrent: false)
        let second = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        XCTAssertEqual(second.confirmed, [1])
        counts = try await macStore.storageStats_rowCountsForTest()
        XCTAssertEqual(counts.hr, 15_000)
    }

    /// Reinstalled phone: new source, sequences restart at 1; the Mac takes it without a clash or duplicates.
    func testAReinstalledPhoneStartsOverWithoutClashing() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        try await pairBoth(mac, phone)
        try await collect(5)
        _ = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        phoneStore = try await WhoopStore.inMemory()
        try await collect(8)                                        // the strap still holds the first five
        let r = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        XCTAssertEqual(r.confirmed, [1])
        let counts = try await macStore.storageStats_rowCountsForTest()
        XCTAssertEqual(counts.hr, 8)
    }

    // MARK: alarms

    private var share: AlarmShare {
        AlarmShare(adopted: true, alarms: [AlarmSpec(id: "a", hour: 7, minute: 0, weekdays: [2, 3], mode: .smart(windowMin: 30))],
                   ownsStrapSlot: true,
                   history: [AlarmEventRow(id: 4, occurrenceId: "a@1", kind: "dismissal", recordedAt: 1.5, provenance: "host").forSharing()])
    }

    func testAlarmsGoUpAndTheMacsAnswerComesBack() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        let reply = AlarmShareReply(companion: true, alarms: [], ownsStrapSlot: false)
        var got: [AlarmShare] = []
        mac.onAlarms = { [macStore] s in got.append(s); _ = try await macStore!.appendAlarmEvents(s.history); return reply }
        try await pairBoth(mac, phone)
        let first = try await phone.shareAlarms(share)
        _ = try await phone.shareAlarms(share)
        XCTAssertEqual(first, reply)
        XCTAssertEqual(got, [share, share])
        let rows = try await macStore.alarmEvents()
        XCTAssertEqual(rows.count, 1, "history sent twice is stored once")
    }

    func testAnOlderPhoneDoesNotSayWhetherItCollects() throws {
        XCTAssertNil(try JSONDecoder().decode(AlarmShare.self, from: Data(#"{"adopted":true,"alarms":[],"ownsStrapSlot":false,"history":[]}"#.utf8)).collecting)
        let new = AlarmShare(adopted: false, alarms: [], ownsStrapSlot: false, history: [], collecting: true)
        XCTAssertEqual(try JSONDecoder().decode(AlarmShare.self, from: JSONEncoder().encode(new)), new)
    }

    func testAnUnpairedPhoneCannotShareAlarms() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        var asked = 0
        mac.onAlarms = { _ in asked += 1; return AlarmShareReply(companion: true, alarms: [], ownsStrapSlot: false) }
        try phoneTrust.pin(TrustedPeer(publicKey: macID.publicKey, name: "Mac", pairedAt: 0))   // only the phone trusts
        do { _ = try await phone.shareAlarms(share); XCTFail("must be refused") } catch {}
        XCTAssertEqual(asked, 0)
    }

    /// A Mac that can't take the message must not break uploads or scores on the next request.
    func testARefusedShareLeavesUploadsWorking() async throws {
        let mac = makeMac(), phone = makePhone(mac)             // no `onAlarms`
        try await pairBoth(mac, phone)
        do { _ = try await phone.shareAlarms(share); XCTFail("must be refused") } catch {}
        try await collect(5)
        let r = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        XCTAssertEqual(r.confirmed, [1])
    }

    // MARK: one connection, lost connections, scores that follow

    /// Counts connections; `current` is the phone's end of the latest one.
    private final class Dialer {
        var count = 0
        var current: MemoryPipe?
        func client(_ t: TransportTests, _ mac: MacSyncEndpoint) -> PhoneSyncClient {
            PhoneSyncClient(identity: t.phoneID, trust: t.phoneTrust) {
                let (p, m) = MemoryPipe.pair()
                self.count += 1; self.current = p
                Task { await mac.serve(m) }
                return p
            }
        }
    }

    func testAConnectionThatDiedBetweenRequestsIsReplacedAtOnce() async throws {
        let mac = makeMac()
        try await pairBoth(mac, makePhone(mac))
        let d = Dialer(), phone = d.client(self, mac)
        try await collect(3)
        _ = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        try await phone.refreshScores(into: phoneStore)
        XCTAssertEqual(d.count, 1, "one connection for the whole sync")
        d.current?.close()
        try await phoneStore.insert(Streams(hr: [HRSample(ts: 100, bpm: 60)]), deviceId: "my-whoop")
        let r = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        XCTAssertNil(r.stoppedAt)
        XCTAssertEqual(d.count, 2)
        let counts = try await macStore.storageStats_rowCountsForTest()
        XCTAssertEqual(counts.hr, 4)
    }

    func testACancelledClientStopsAndDoesNotReconnect() async throws {
        let mac = makeMac()
        try await pairBoth(mac, makePhone(mac))
        let d = Dialer(), phone = d.client(self, mac)
        try await phone.refreshScores(into: phoneStore)
        phone.cancel()
        do { try await phone.refreshScores(into: phoneStore); XCTFail("must stop") } catch {}
        XCTAssertEqual(d.count, 1)
    }

    func testARefusalKeepsTheConnection() async throws {
        let mac = makeMac()
        try await pairBoth(mac, makePhone(mac))
        let d = Dialer(), phone = d.client(self, mac)
        do { _ = try await phone.shareAlarms(AlarmShare(adopted: false, alarms: [], ownsStrapSlot: false, history: [])); XCTFail("not available") }
        catch { guard case ChannelError.remote = error else { return XCTFail("\(error)") } }
        try await phone.refreshScores(into: phoneStore)
        XCTAssertEqual(d.count, 1)
    }

    func testThePhoneIsToldWhenScoresAreStillToCome() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        var asked = 0
        mac.onScoresWanted = { asked += 1 }
        try await pairBoth(mac, phone)
        try await phone.refreshScores(into: phoneStore)
        XCTAssertFalse(phone.scoresPending); XCTAssertEqual(asked, 0)
        try await collect(3)
        _ = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        try await phone.refreshScores(into: phoneStore)
        XCTAssertTrue(phone.scoresPending); XCTAssertEqual(asked, 1)
        // Another batch arrives while the first is being scored: not ready until that one is scored too.
        let first = mac.uploadCount
        try await phoneStore.insert(Streams(hr: [HRSample(ts: 100, bpm: 60)]), deviceId: "my-whoop")
        _ = try await PhoneOutbox(store: phoneStore).sync(over: phone)
        mac.markScored(through: first)
        try await phone.refreshScores(into: phoneStore)
        XCTAssertTrue(phone.scoresPending)
        try await score(["2026-12-27"], recovery: 70)
        mac.markScored(through: mac.uploadCount)
        let changed = try await phone.refreshScores(into: phoneStore)
        XCTAssertEqual(changed, 1); XCTAssertFalse(phone.scoresPending)
    }

    func testProgressReachesTheEndOnlyWhenEverythingIsConfirmed() async throws {
        let mac = makeMac(), phone = makePhone(mac)
        try await pairBoth(mac, phone)
        try await collect(20_000)
        let lock = NSLock(); var seen: [Double] = []
        let r = try await PhoneOutbox(store: phoneStore, maxRowsPerTable: 10_000).sync(over: phone) { f in
            lock.lock(); seen.append(f); lock.unlock()
        }
        XCTAssertEqual(r.confirmed, [1, 2])
        XCTAssertGreaterThan(seen.count, 3)
        XCTAssertEqual(seen, seen.sorted())
        XCTAssertEqual(seen.last, 1); XCTAssertEqual(seen.filter { $0 == 1 }.count, 1)
    }

    func testReceiverReportsConnectedPhones() async throws {
        // Pinned directly: a pairing connection would count too.
        try macTrust.pin(TrustedPeer(publicKey: phoneID.publicKey, name: "Phone", pairedAt: 0))
        try phoneTrust.pin(TrustedPeer(publicKey: macID.publicKey, name: "Mac", pairedAt: 0))
        let mac = makeMac(), phone = makePhone(mac)
        let gone = expectation(description: "phone left")
        mac.onSessions = { [unowned mac] in if mac.sessionCount == 0 { gone.fulfill() } }
        try await phone.refreshScores(into: phoneStore)
        XCTAssertEqual(mac.sessionCount, 1)
        phone.disconnect()
        await fulfillment(of: [gone], timeout: 5)
        XCTAssertEqual(mac.sessionCount, 0)
    }

    // MARK: the phone's log

    func testThePhonesLogReachesTheMacOnceAndWaitsUntilItIsSaved() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let mac = makeMac(), phone = makePhone(mac), log = SyncLog(url: dir.appendingPathComponent("phone.json"))
        try await pairBoth(mac, phone)
        phone.log = log
        log.add("failed: line one\nline two")
        try await phone.refreshScores(into: phoneStore)          // a Mac that doesn't take logs
        XCTAssertTrue(log.waiting.contains { $0.event.hasPrefix("failed") })
        struct DiskFull: Error {}
        mac.onLog = { _ in throw DiskFull() }
        try await phone.refreshScores(into: phoneStore)
        XCTAssertFalse(log.waiting.isEmpty)
        let file = SyncLogFile(url: dir.appendingPathComponent("mac/iphone-sync.log"))
        mac.onLog = { try file.append($0) }
        try await phone.refreshScores(into: phoneStore)
        XCTAssertTrue(log.waiting.isEmpty)
        let lines = try String(contentsOf: file.url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.filter { $0.hasSuffix("failed: line one line two") }.count, 1)
        // Kept across launches, with ids that never repeat.
        let last = lines.count
        log.add("later")
        let again = SyncLog(url: dir.appendingPathComponent("phone.json"))
        XCTAssertEqual(again.waiting.map(\.event), ["later"])
        XCTAssertGreaterThan(last, 0)
    }

    func testLogsStayBounded() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = SyncLog(url: dir.appendingPathComponent("p.json"))
        for i in 0..<(SyncLog.limit + 5) { log.add("\(i)") }
        XCTAssertEqual(log.waiting.first?.event, "5"); XCTAssertEqual(log.waiting.count, SyncLog.perRequest)
        let file = SyncLogFile(url: dir.appendingPathComponent("m.log"), maxBytes: 100)
        for _ in 0..<5 { try file.append(log.waiting) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), ["m.log", "m.log.old", "p.json"])
    }
}
