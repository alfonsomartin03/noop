import Foundation

// What the iPhone's setup, Strap, Alarms and Profile screens decide, without any screen: tested here, shown in Apps/StrandPhone.

/// The first run, one decision per step, in this order.
public enum SetupStep: String, CaseIterable, Sendable {
    case welcome, strap, connect, profile, notifications, mac, done

    public var number: Int { Self.allCases.firstIndex(of: self)! + 1 }
    public var next: SetupStep? { Self.allCases.dropFirst(number).first }
    public var previous: SetupStep? { number > 1 ? Self.allCases[number - 2] : nil }
}

public enum SetupFlow {
    public enum Decision: Equatable, Sendable {
        /// The scores aren't read yet, so a new user can't be told from one who already has some.
        case wait
        case show(SetupStep)
        case hide
    }

    /// Whether the first run should show, and at which step. `saved` is the step it stopped at; `strapDecided` = the user
    /// connected a strap to this iPhone at some time, or turned it off again.
    public static func decide(finished: Bool, saved: SetupStep?, strapDecided: Bool, scoresKnown: Bool, hasScores: Bool) -> Decision {
        if finished { return .hide }
        // Started here: the strap and scores it brought are no reason to stop halfway.
        if let saved { return .show(saved) }
        if strapDecided || hasScores { return .hide }
        return scoresKnown ? .show(.welcome) : .wait
    }
}

/// What is going on with the strap link: one state at a time, the one that needs the user first.
public enum StrapSituation: Equatable, Sendable {
    case notSetUp, bluetoothDenied, bluetoothOff, pairingLost
    /// Looking for a strap this iPhone never had.
    case finding
    /// Its strap is out of reach; it comes back by itself.
    case away
    /// Linked, still agreeing on the pairing.
    case pairing
    /// Has newer records but hands none over.
    case stuck
    case lowBattery
    case ready

    public static let lowBatteryPercent = 15.0

    /// `bluetoothOn` nil = not known.
    public init(active: Bool, denied: Bool, bluetoothOn: Bool?, pairingLost: Bool, connected: Bool, bonded: Bool, known: Bool,
                stuck: Bool, battery: Double?, charging: Bool) {
        self = !active ? .notSetUp
            : denied ? .bluetoothDenied
            : pairingLost ? .pairingLost
            : !connected ? (bluetoothOn == false ? .bluetoothOff : known ? .away : .finding)
            : !bonded ? .pairing
            : stuck ? .stuck
            : !charging && (battery ?? 100) <= Self.lowBatteryPercent ? .lowBattery
            : .ready
    }

    /// Being out of reach is normal; these don't pass by themselves.
    public var needsUser: Bool {
        switch self {
        case .bluetoothDenied, .bluetoothOff, .pairingLost, .stuck, .lowBattery: return true
        case .notSetUp, .finding, .away, .pairing, .ready: return false
        }
    }
}

/// Where the next alarm really rings, as far as NOOP has verified.
public enum AlarmReach: Equatable, Sendable {
    public enum Strap: Equatable, Sendable { case stored, sending, refused, notYet }
    case strapAndPhone, strapOnly
    /// Only this iPhone sounds, because of what the strap says.
    case phoneOnly(Strap)
    /// Neither the strap nor a notification.
    case silent
    /// The strap isn't connected to this iPhone, which then schedules nothing.
    case notHere

    public init(collecting: Bool, strap: Strap, noticesAllowed: Bool) {
        self = !collecting ? .notHere
            : strap == .stored ? (noticesAllowed ? .strapAndPhone : .strapOnly)
            : noticesAllowed ? .phoneOnly(strap) : .silent
    }

    public var rings: Bool { self != .silent && self != .notHere }

    /// Advice for the night (strap battery, connection) is only of use in the hours before it.
    public static func isNear(_ deadline: Date, now: Date) -> Bool { deadline.timeIntervalSince(now) <= 14 * 3600 }

    /// Days for a new alarm: weekdays first, then those no alarm covers yet. Empty = once.
    public static func suggestedDays(covered: Set<Int>) -> Set<Int> {
        let work: Set<Int> = [2, 3, 4, 5, 6]
        return covered.isDisjoint(with: work) ? work : Set(1...7).subtracting(covered)
    }
}

/// A body value typed as text.
public enum BodyValue: Sendable {
    case age, weight, height

    public var range: ClosedRange<Double> {
        switch self { case .age: return 13...100; case .weight: return 30...250; case .height: return 120...230 }
    }

    /// nil unless it is a number in range; age and height are whole. Takes a decimal comma too.
    public func parse(_ text: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(t), range.contains(v), self == .weight || v == v.rounded() else { return nil }
        return v
    }
}
