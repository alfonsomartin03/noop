import Foundation

/// When this iPhone scores, apart from doing it.
public enum ScoringSchedule {
    public enum Cause: String, Sendable {
        case dataSaved          // a strap download saved another part
        case downloadFinished
        case opened             // NOOP came on screen
        case dayChanged, zoneChanged, profileChanged
        case handoff            // the Mac's corrections, days or baseline nights were installed
        case user
    }
    public enum Decision: Equatable, Sendable {
        case now
        /// One more run after the one under way, however many ask.
        case afterThisRun
        case later(Date)
    }

    /// While data keeps arriving, score this often. In the background each run spends the little time iOS gives.
    public static func interval(onScreen: Bool) -> TimeInterval { onScreen ? 60 : 15 * 60 }

    /// `lastEnd` is when the latest run ended, whether it worked or not.
    public static func decide(_ cause: Cause, now: Date, lastEnd: Date?, running: Bool, onScreen: Bool) -> Decision {
        guard cause == .dataSaved else { return running ? .afterThisRun : .now }
        // Fires many times a second during a download: it only ever books the next slot.
        if running { return .later(now.addingTimeInterval(interval(onScreen: onScreen))) }
        // A clock set back must not postpone scoring.
        guard let lastEnd, lastEnd <= now else { return .now }
        let due = lastEnd.addingTimeInterval(interval(onScreen: onScreen))
        return due <= now ? .now : .later(due)
    }

    /// With the same inputs as the last good run there is nothing to do, unless the user asks or the Mac's rows changed.
    public static func needsRun(_ cause: Cause, inputsChanged: Bool) -> Bool { inputsChanged || cause == .user || cause == .handoff }
}
