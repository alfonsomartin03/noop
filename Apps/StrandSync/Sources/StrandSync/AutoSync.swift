import Foundation
import Network

/// When the phone syncs without being asked.
public enum AutoSync {
    public enum Cause: Sendable {
        case opened            // NOOP came on screen
        case joinedWiFi        // the phone joined a Wi-Fi network
        case dataSaved         // a strap download saved another part
        case downloadFinished
        case changed           // the user changed something the Mac should know (alarms, strap connected here)
        case strapWoke         // the strap's regular report, about every 10 minutes, also wakes a suspended app
    }

    /// While a long download runs, send what has arrived this often.
    public static let progressInterval: TimeInterval = 10
    /// After a failed sync, try again at the next strap report at least this long after it.
    public static let retryInterval: TimeInterval = 9 * 60

    /// While NOOP is on screen, how long to wait before trying an unfinished sync again (`attempt` counts from 0).
    public static func retryDelay(attempt: Int) -> TimeInterval {
        let steps: [TimeInterval] = [2, 5, 10, 20, 30]
        return attempt < steps.count ? steps[max(0, attempt)] : 60
    }

    /// `lastTry` is when the latest sync started or ended; `failed` is how it ended.
    public static func shouldRun(_ cause: Cause, now: Date, lastTry: Date?, failed: Bool, busy: Bool) -> Bool {
        let since = lastTry.map { now.timeIntervalSince($0) } ?? .infinity
        switch cause {
        case .opened, .joinedWiFi, .downloadFinished, .changed: return true
        // Not after a failure: the Mac is away, and this fires many times a second.
        case .dataSaved: return !busy && !failed && since >= progressInterval
        case .strapWoke: return !busy && failed && since >= retryInterval
        }
    }
}

/// Reports each time the phone joins a Wi-Fi network, the one it is on at launch included. iOS does not wake a suspended
/// app for this; it is then reported the next time the app runs.
public final class WiFiWatcher {
    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private var joined = JoinDetector()

    public init() {}
    deinit { monitor.cancel() }

    /// `onJoin` runs on the main queue.
    public func start(onJoin: @escaping () -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            if self.joined.update(connected: path.status == .satisfied, network: path.gateways.map { "\($0)" }.sorted()) { onJoin() }
        }
        monitor.start(queue: .main)
    }

    /// Tells joining a network from the other updates iOS sends about the one the phone is on.
    struct JoinDetector {
        private var network: [String]?
        mutating func update(connected: Bool, network new: [String]) -> Bool {
            guard connected else { network = nil; return false }
            defer { network = new }
            return network != new
        }
    }
}
