import Foundation

/// Mac companion mode (#78): the iPhone collects from the strap, so this Mac creates no Bluetooth central, scans,
/// reconnects or sends any command (clock, alarm, battery) to the strap. The iPhone also runs the alarms (`AlarmController.onDuty`).
/// History, scoring and iPhone sync keep working.
/// Stored per device; the iPhone never sets it on the Mac. Turning it off lets the Mac collect again, which needs the
/// strap re-paired to the Mac.
enum CompanionMode {
    static let key = "noop.companionMode"
    static var isOn: Bool {
        #if os(macOS)
        stored()
        #else
        false
        #endif
    }
    static func stored(_ d: UserDefaults = LaunchMode.syncSettings) -> Bool { d.bool(forKey: key) }
    static func set(_ on: Bool, _ d: UserDefaults = LaunchMode.syncSettings) { d.set(on, forKey: key) }
}
