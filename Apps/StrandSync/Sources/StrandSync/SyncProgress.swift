import Foundation

/// The two bars the phone shows while it syncs. Each only moves forward within a run.
public struct SyncProgress: Equatable, Sendable {
    public enum Source: Sendable { case strap, mac }

    /// 0…1 of what this phone sends to the Mac.
    public private(set) var sending = 0.0
    /// 0…1 of what arrives from `source`.
    public private(set) var receiving = 0.0
    public private(set) var source = Source.mac

    public init() {}

    /// `fraction` of what waits on the phone has gone out. While the strap is still handing over its history
    /// (`strap`, 0…1), more will follow: all sent then means only as far as the strap has got.
    public mutating func sent(_ fraction: Double, strap: Double? = nil) {
        sending = max(sending, Self.unit(fraction) * Self.unit(strap ?? 1))
    }

    public mutating func received(_ fraction: Double, from new: Source) {
        if new != source { source = new; receiving = 0 }
        receiving = max(receiving, Self.unit(fraction))
    }

    private static func unit(_ v: Double) -> Double { v.isFinite ? min(1, max(0, v)) : 0 }
}
