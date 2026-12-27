import Foundation

/// What prompted a sync attempt. Mirrors WHOOP (15-min periodic floor + event-triggered "process now"
/// syncs + the strap's own prompt events + manual), adapted to iOS.
enum BackfillTrigger {
    case periodic    // the repeating timer while connected+bonded
    case connect     // a (re)connect / bond confirmation
    case foreground  // the app became active (scenePhase .active)
    case manual      // the user tapped "Sync now"
    case strap       // an incoming strap EVENT packet (WHOOP's HighFreqSyncPrompt analog)
}

/// Pure rate-limiter for historical-offload kicks. No BLE/store deps. Floors match WHOOP
/// (observed: ~15-min periodic + expedited event syncs).
enum BackfillPolicy {
    // Floors prevent hammering the strap: timers sync at most every 15 min, event-driven triggers at most every 90 s, manual always runs.
    static let periodicFloorSeconds: TimeInterval = 900   // 15 min
    static let eventFloorSeconds: TimeInterval = 90       // absorbs reconnect-flaps / event bursts
    static let periodicJitterSeconds: TimeInterval = 30

    /// The strap's regular report (every ~10 min) wakes a suspended iPhone, where the 15-min timer stands still.
    static let reportFloorSeconds: TimeInterval = 540

    /// Whether that report should fetch history. Only for a device that needs fresh data (`wanted`), and never while an
    /// alarm's wake window reads the live stream, which a download would interrupt.
    static func reportAsksForSync(wanted: Bool, wakeWindow: Bool, now: TimeInterval, lastBackfillAt: TimeInterval?) -> Bool {
        guard wanted, !wakeWindow else { return false }
        // A clock set back must not block it until the old time comes round again.
        return lastBackfillAt.map { $0 > now || now - $0 >= reportFloorSeconds } ?? true
    }

    static func shouldRun(trigger: BackfillTrigger, now: TimeInterval,
                          lastBackfillAt: TimeInterval?) -> Bool {
        guard let last = lastBackfillAt else { return true }
        let elapsed = now - last
        switch trigger {
        case .manual:                        return true
        case .connect, .foreground, .strap:  return elapsed >= eventFloorSeconds
        // The 900 s timer and the recorded attempt time are a few ms apart, so an exact 900 s floor skipped every
        // other tick (observed: "skipped … last 899s ago" → a 30-min cadence). Allow the timer's own jitter.
        case .periodic:                      return elapsed >= periodicFloorSeconds - periodicJitterSeconds
        }
    }
}
