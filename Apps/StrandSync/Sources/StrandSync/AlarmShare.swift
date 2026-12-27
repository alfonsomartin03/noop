import Foundation
import StrandAnalytics
import WhoopStore

// AlarmShare.swift — while the iPhone holds the strap link it runs the alarms (#78, #79). The Mac shows the same list,
// uses it for tonight's sleep plan and keeps the history. Each exchange carries the phone's whole list, so a missed one
// needs no repair. The first exchange only collects the alarms the Mac already had.

/// Phone → Mac.
public struct AlarmShare: Codable, Equatable, Sendable {
    /// False until the phone has taken over the Mac's alarms; the Mac keeps its own list until then.
    public let adopted: Bool
    public let alarms: [AlarmSpec]
    /// NOOP stored the alarm the strap holds.
    public let ownsStrapSlot: Bool
    /// Alarm history the Mac may not have yet; every row carries a dedupe key, so repeats are ignored.
    public let history: [AlarmEventRow]
    /// The phone collects from the strap. Not the same as `adopted`, which is also false while the Mac runs its own alarms.
    /// nil from an older phone.
    public let collecting: Bool?
    public init(adopted: Bool, alarms: [AlarmSpec], ownsStrapSlot: Bool, history: [AlarmEventRow], collecting: Bool? = nil) {
        self.adopted = adopted; self.alarms = alarms; self.ownsStrapSlot = ownsStrapSlot; self.history = history; self.collecting = collecting
    }
}

/// Mac → phone.
public struct AlarmShareReply: Codable, Equatable, Sendable {
    /// Companion mode is on: the Mac leaves the strap and its alarms to the phone. When off, nothing was taken over.
    public let companion: Bool
    /// The Mac's own alarms, for a phone that has not adopted them.
    public let alarms: [AlarmSpec]
    public let ownsStrapSlot: Bool
    public init(companion: Bool, alarms: [AlarmSpec], ownsStrapSlot: Bool) {
        self.companion = companion; self.alarms = alarms; self.ownsStrapSlot = ownsStrapSlot
    }
}

extension AlarmEventRow {
    /// A copy safe to send more than once. Rows without their own key get one from this phone's row id and time.
    public func forSharing() -> AlarmEventRow {
        AlarmEventRow(occurrenceId: occurrenceId, kind: kind, recordedAt: recordedAt, deviceTs: deviceTs, mappedHostTs: mappedHostTs,
                      receivedAt: receivedAt, provenance: provenance,
                      dedupeKey: dedupeKey ?? "phone:\(Int(recordedAt * 1000)):\(id ?? 0)", payload: payload)
    }
}
