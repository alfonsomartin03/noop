import Foundation
import CryptoKit
import Security

// PeerTrust.swift — device identities, pinned peers and code-confirmed pairing (#79).
//
// Pairing (numeric comparison, as in Bluetooth LE Secure Connections): the user opens a short pairing window on the Mac
// and connects from the phone. Both screens show a 6-digit code derived from the session's handshake transcript
// (`SecureSession.pairingCode`); the user confirms on both that the codes match. A device in the middle would hold two
// different sessions with independent codes (the commit-first handshake stops it from steering them), so a match has a
// one-in-a-million chance. Only after both confirmations does each side pin the other's public key. The window closes
// after one attempt. Nothing else is trusted: an unpinned or revoked key is refused at the first message.

public struct DeviceIdentity {
    let privateKey: Curve25519.KeyAgreement.PrivateKey
    public var publicKey: Data { privateKey.publicKey.rawRepresentation }

    public init() { privateKey = Curve25519.KeyAgreement.PrivateKey() }
    public init(rawPrivateKey: Data) throws {
        privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: rawPrivateKey)
    }
    public var rawPrivateKey: Data { privateKey.rawRepresentation }

    /// Short, human-comparable fingerprint of a public key (Settings: "this Mac is …").
    public static func fingerprint(_ publicKey: Data) -> String {
        SHA256.hash(data: publicKey).prefix(4).map { String(format: "%02X", $0) }.joined(separator: "-")
    }
}

public struct TrustedPeer: Equatable, Codable, Sendable {
    public let publicKey: Data
    public let name: String
    public let pairedAt: Int
    public init(publicKey: Data, name: String, pairedAt: Int) {
        self.publicKey = publicKey; self.name = name; self.pairedAt = pairedAt
    }
}

/// Where this device's key and its pinned peers live. The apps use `KeychainTrustStore`; tests use `InMemoryTrustStore`.
/// A store that can't be read throws. That is never the same as "no peers": callers must not show, or act on, an empty list.
public protocol TrustStore: AnyObject {
    /// This device's key, created on first use only.
    func identity() throws -> DeviceIdentity
    func peers() throws -> [TrustedPeer]
    func pin(_ peer: TrustedPeer) throws
    func revoke(publicKey: Data) throws
}

extension TrustStore {
    /// False when unpaired and also when the list can't be read. Use `trusts` where the two need different answers.
    public func isTrusted(_ publicKey: Data) -> Bool { (try? trusts(publicKey)) ?? false }

    public func trusts(_ publicKey: Data) throws -> Bool { try peers().contains { $0.publicKey == publicKey } }
}

public final class InMemoryTrustStore: TrustStore {
    private var list: [TrustedPeer] = []
    private let id = DeviceIdentity()
    public init() {}
    public func identity() throws -> DeviceIdentity { id }
    public func peers() throws -> [TrustedPeer] { list }
    public func pin(_ peer: TrustedPeer) throws { list.removeAll { $0.publicKey == peer.publicKey }; list.append(peer) }
    public func revoke(publicKey: Data) throws { list.removeAll { $0.publicKey == publicKey } }
}

/// Named secrets. The app keeps them in the Keychain; tests put failing ones here.
protocol SecretItems {
    /// nil only when the item doesn't exist.
    func read(_ account: String) throws -> Data?
    func write(_ account: String, _ data: Data) throws
}

/// Keychain-backed identity and trust list (generic-password items, this device only, never synced to iCloud).
///
/// On the Mac an item opens only for the app signature that wrote it. An ad-hoc signed update has another one, so macOS
/// asks the user, and refuses the read if they don't allow it. The items stay where they are.
public final class KeychainTrustStore: TrustStore {
    private let items: SecretItems
    private let service: String?

    public init(service: String = "com.noopapp.noop.sync") {
        self.service = service; items = KeychainItems(service: service)
    }
    init(items: SecretItems) { service = nil; self.items = items }

    public func identity() throws -> DeviceIdentity {
        if let raw = try items.read("identity") { return try DeviceIdentity(rawPrivateKey: raw) }
        // Paired devices know this one by its key: a new key would silently cut them off.
        guard try peers().isEmpty else { throw IdentityMissing() }
        let id = DeviceIdentity()
        try items.write("identity", id.rawPrivateKey)
        return id
    }

    public func peers() throws -> [TrustedPeer] {
        guard let d = try items.read("peers") else { return [] }
        return try JSONDecoder().decode([TrustedPeer].self, from: d)
    }

    public func pin(_ peer: TrustedPeer) throws {
        var list = try peers().filter { $0.publicKey != peer.publicKey }
        list.append(peer)
        try items.write("peers", try JSONEncoder().encode(list))
    }

    public func revoke(publicKey: Data) throws {
        try items.write("peers", try JSONEncoder().encode(try peers().filter { $0.publicKey != publicKey }))
    }

    /// The Keychain refused; the items are still there.
    public struct KeychainError: LocalizedError {
        public let status: OSStatus
        public init(status: OSStatus) { self.status = status }
        public var errorDescription: String? {
            let why = SecCopyErrorMessageString(status, nil).map { $0 as String } ?? "unknown error"
            return "the Keychain didn't open NOOP's pairing keys (\(why) \(status))"
        }
    }

    /// Peers are pinned, but the key they know this device by is gone.
    public struct IdentityMissing: LocalizedError {
        public var errorDescription: String? { "this device's pairing key is missing from the Keychain; forget the paired devices and pair again" }
    }

    /// Removes this service's items (tests, and "forget all pairings").
    public func deleteAllForTests() {
        guard let service else { return }
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }
}

private struct KeychainItems: SecretItems {
    let service: String

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func read(_ account: String) throws -> Data? {
        var q = base(account); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        if st == errSecItemNotFound { return nil }
        guard st == errSecSuccess else { throw KeychainTrustStore.KeychainError(status: st) }
        // Found without its data is a failed read, not a missing item.
        guard let data = out as? Data else { throw KeychainTrustStore.KeychainError(status: errSecDecode) }
        return data
    }

    func write(_ account: String, _ data: Data) throws {
        let st = SecItemUpdate(base(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if st == errSecSuccess { return }
        guard st == errSecItemNotFound else { throw KeychainTrustStore.KeychainError(status: st) }
        var add = base(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let st2 = SecItemAdd(add as CFDictionary, nil)
        guard st2 == errSecSuccess else { throw KeychainTrustStore.KeychainError(status: st2) }
    }
}

/// The Mac's pairing window: open for a short time, for one attempt. While it is open an unknown phone may complete
/// the handshake; it is pinned only after the user confirms on both devices that their codes match.
public final class PairingWindow {
    public let expiresAt: Date
    private(set) var used = false
    private let lock = NSLock()

    public init(lifetime: TimeInterval = 120, now: Date = Date()) { expiresAt = now.addingTimeInterval(lifetime) }

    public func isOpen(now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !used && now < expiresAt
    }

    /// Takes the window for one pairing attempt (right or wrong). false if closed or already taken.
    func take(now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !used, now < expiresAt else { return false }
        used = true
        return true
    }
}
