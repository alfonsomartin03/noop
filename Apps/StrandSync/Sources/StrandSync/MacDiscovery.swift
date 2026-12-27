import dnssd
import Foundation
import Network

/// Finds NOOP on the local network (Bonjour): the Mac answers for `serviceType` while it receives, the phone asks. An
/// answer is only a place to try. The handshake decides whether it is the paired Mac.
public enum MacDiscovery {
    /// Also listed in both apps' Info.plist (`NSBonjourServices`, project.yml): iOS refuses to look for anything else.
    public static let serviceType = "_noop-sync._tcp"

    /// Macs that answered, or an empty list after `timeout`. Throws `.localNetworkDenied` when iOS blocks NOOP.
    public static func find(type: String = serviceType, timeout: TimeInterval = 3) async throws -> [NWEndpoint] {
        let browser = NWBrowser(for: .bonjour(type: type, domain: nil), using: NWParameters())
        defer { browser.cancel() }
        return try await withCheckedThrowingContinuation { (k: CheckedContinuation<[NWEndpoint], Error>) in
            let once = Once(), queue = DispatchQueue(label: "noop.discovery")
            browser.stateUpdateHandler = { state in
                switch state {
                case .waiting(let e), .failed(let e):
                    if denied(e) { once.run { k.resume(throwing: ChannelError.localNetworkDenied) } }
                    else if case .failed = state { once.run { k.resume(returning: []) } }
                default: break
                }
            }
            browser.browseResultsChangedHandler = { results, _ in
                guard !results.isEmpty else { return }
                // A moment for a second Mac to answer too.
                queue.asyncAfter(deadline: .now() + 0.3) {
                    once.run { k.resume(returning: browser.browseResults.map(\.endpoint)) }
                }
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { once.run { k.resume(returning: browser.browseResults.map(\.endpoint)) } }
        }
    }

    static func denied(_ e: NWError) -> Bool {
        if case .dns(let code) = e { return code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) }
        return false
    }
}

/// Answers phones that run `MacDiscovery.find`. Separate from the listener on purpose: when macOS refuses it (no Local
/// Network permission), receiving at a known address goes on. After an error it tries again every `retryAfter` seconds.
final class MacAnnouncer {
    private let type: String, port: UInt16, retryAfter: TimeInterval
    private let queue = DispatchQueue(label: "noop.announcer")
    private var ref: DNSServiceRef?
    private var stopped = false

    /// It gives only the name "NOOP": nothing about the wearer.
    init(type: String, port: UInt16, retryAfter: TimeInterval = 30) {
        self.type = type; self.port = port; self.retryAfter = retryAfter
    }

    deinit { if let ref { DNSServiceRefDeallocate(ref) } }

    func start() { queue.async { self.register() } }

    /// Returns once no callback can run any more.
    func stop() { queue.sync { stopped = true; release() } }

    private func release() {
        if let ref { DNSServiceRefDeallocate(ref) }
        ref = nil
    }

    private func register() {
        guard !stopped, ref == nil else { return }
        let error = DNSServiceRegister(&ref, 0, 0, "NOOP", type, nil, nil, port.bigEndian, 0, nil, { _, _, error, _, _, _, context in
            guard error != kDNSServiceErr_NoError, let context else { return }
            Unmanaged<MacAnnouncer>.fromOpaque(context).takeUnretainedValue().retry()
        }, Unmanaged.passUnretained(self).toOpaque())
        guard error == kDNSServiceErr_NoError, let ref, DNSServiceSetDispatchQueue(ref, queue) == kDNSServiceErr_NoError else { return retry() }
    }

    private func retry() {
        release()
        queue.asyncAfter(deadline: .now() + retryAfter) { [weak self] in self?.register() }
    }
}
