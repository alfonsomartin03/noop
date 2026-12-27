import Foundation
import StrandDesign
import StrandSync
import WhoopStore

/// Wording and number formats shared by every phone screen. Missing values stay nil ("—"), never 0.
enum PhoneFormat {
    /// "7h 36m", or "30m" under an hour, as on the Mac.
    static func hm(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }

    static func whole(_ v: Double) -> String { "\(Int(v.rounded()))" }
    static func one(_ v: Double) -> String { String(format: "%.1f", v) }

    /// Clock time on that day's display clock (`utcOffsetMin`); this iPhone's zone when it wasn't recorded.
    static func time(_ ts: Double, utcOffsetMin: Double?) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        if let m = utcOffsetMin, let z = TimeZone(secondsFromGMT: Int(m) * 60) { style.timeZone = z }
        return Date(timeIntervalSince1970: ts).formatted(style)
    }

    static func recoveryWord(_ v: Double) -> String { StrandPalette.recoveryState(v).capitalized }

    /// The word's sentence, from the same bands, so the two can't disagree.
    static func recoveryLead(_ v: Double) -> String {
        switch StrandPalette.recoveryState(v) {
        case "DEPLETED": return "Recovery is very low"
        case "LOW": return "Recovery is low"
        case "MODERATE": return "Recovery is moderate"
        case "PRIMED": return "Your body is well recovered"
        default: return "Your body is very well recovered"
        }
    }

    static func strainWord(_ v: Double) -> String {
        switch v {
        case ..<6:  return "Light load"
        case ..<10: return "Moderate load"
        case ..<14: return "Strenuous"
        default:    return "All out"
        }
    }

    /// "Today", "Yesterday", or "Thu 3 Dec".
    static func dayTitle(_ day: String) -> String {
        let today = PhoneDays.today
        if day == today { return "Today" }
        if day == ScoreHistory.shift(today, by: -1, calendar: PhoneDays.cal) { return "Yesterday" }
        return ScoreHistory.noon(day, calendar: PhoneDays.cal)?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) ?? day
    }

    /// "Today", "Yesterday" or "Wednesday", above the full date.
    static func dayHeading(_ day: String) -> String {
        let short = dayTitle(day)
        guard short != "Today", short != "Yesterday" else { return short }
        return ScoreHistory.noon(day, calendar: PhoneDays.cal)?.formatted(.dateTime.weekday(.wide)) ?? day
    }

    /// The date under that heading, without repeating a weekday the heading already says.
    static func daySubheading(_ day: String) -> String {
        if day == PhoneDays.today { return "\(dayLong(day)), so far" }
        if dayHeading(day) == "Yesterday" { return dayLong(day) }
        return ScoreHistory.noon(day, calendar: PhoneDays.cal)?.formatted(.dateTime.day().month(.wide).year()) ?? day
    }

    /// A night belongs to the day it ends on: "Mon 30 Nov → Tue 1 Dec".
    static func nightName(_ day: String) -> String {
        guard let end = ScoreHistory.noon(day, calendar: PhoneDays.cal), let start = PhoneDays.cal.date(byAdding: .day, value: -1, to: end) else { return day }
        let f = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated)
        return "\(start.formatted(f)) → \(end.formatted(f))"
    }

    /// Minutes after midnight as a clock time.
    static func clock(_ minutes: Int) -> String {
        PhoneDays.cal.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: minutes / 60, minute: minutes % 60))?
            .formatted(date: .omitted, time: .shortened) ?? "—"
    }

    /// "None" rather than "0m" of debt.
    static func debt(_ minutes: Double) -> String { minutes.rounded() < 1 ? "None" : hm(minutes) }

    static func dayLong(_ day: String) -> String {
        ScoreHistory.noon(day, calendar: PhoneDays.cal)?.formatted(.dateTime.weekday(.wide).day().month(.wide)) ?? day
    }

    /// "3:10 PM" today, "Nov 25, 3:10 PM" before: an old sync must not look like today's.
    static func when(_ d: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(d, inSameDayAs: now) ? d.formatted(date: .omitted, time: .shortened)
            : d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    /// What the Mac has not confirmed, as a size; nil when nothing waits.
    static func waiting(_ p: OutboxPending) -> String? {
        guard p.rows > 0 else { return nil }
        return "about \(ByteCountFormatter.string(fromByteCount: Int64(p.estimatedBytes), countStyle: .file))"
    }

    static var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }
}

/// The phone's calendar: days are the labels they were scored under, never re-zoned. Built on use, since a stored one would keep the zone
/// the app launched in.
enum PhoneDays {
    static var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .current; c.firstWeekday = 2; return c }
    static var today: String { ScoreHistory.day(Date(), calendar: cal) }
}
