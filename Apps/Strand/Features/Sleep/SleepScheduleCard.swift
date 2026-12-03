import SwiftUI
import StrandDesign
import StrandAnalytics

/// "Tonight" card (Today and Sleep ▸ Tonight): the recommended bedtime and wake time (`SleepSchedule`) above the next
/// alarm. On Today the times open Sleep at Tonight; the alarm row opens the alarm manager. Numbers and short labels only.
struct TonightSleepCard: View {
    @EnvironmentObject var model: AppModel
    /// Opens the Sleep page at its Tonight section; nil on the Sleep page itself (the times are then not a link).
    var openSleep: (() -> Void)? = nil
    var body: some View { TonightSleepCardSource(alarms: model.alarms, openSleep: openSleep) }
}

private struct TonightSleepCardSource: View {
    @ObservedObject var alarms: AlarmController
    @EnvironmentObject var repo: Repository
    @EnvironmentObject var profile: ProfileStore
    @Environment(\.navigate) private var navigate
    let openSleep: (() -> Void)?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            // Not before the first refresh: the target would briefly be the bare baseline.
            let r = repo.loaded ? repo.sleepSchedule(now: context.date, age: profile.sleepNeedAge, alarmDeadline: alarms.next?.deadline) : nil
            TonightSleepCardContent(recommendation: r, alarm: alarms.next?.deadline,
                                    openSleep: openSleep, openAlarms: { navigate(.alarms) })
        }
    }
}

/// Pure view: optional recommendation, optional alarm deadline.
struct TonightSleepCardContent: View {
    let recommendation: SleepSchedule.Recommendation?
    let alarm: Date?
    var openSleep: (() -> Void)? = nil
    var openAlarms: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let r = recommendation {
                if let openSleep {
                    Button(action: openSleep) { schedule(r, link: true) }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(spoken(r))
                        .accessibilityHint("Opens Sleep at Tonight")
                } else {
                    schedule(r, link: false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(spoken(r))
                }
                Rectangle().fill(StrandPalette.hairline).frame(height: 1).padding(.horizontal, 14)
            }
            Button(action: openAlarms) { alarmRow }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the alarm manager")
        }
        .strandSurface(cornerRadius: 16)
        .id("tonight-sleep")
    }

    private func schedule(_ r: SleepSchedule.Recommendation, link: Bool) -> some View {
        HStack(spacing: 14) {
            icon("bed.double.fill", StrandPalette.sleepNeedBase)
            time("Bed", r.bedMin, symbol: "moon.fill")
            time("Wake", r.wakeMin, symbol: r.wakeSource == .alarm ? "alarm.fill" : "sunrise.fill")
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(DayMath.hm(Double(r.inBedMin))) in bed")
                    .font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(StrandPalette.textPrimary)
                Text(detail(r))
                    .font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(StrandPalette.textSecondary)
            }
            .monospacedDigit()
            if link { chevron }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private var alarmRow: some View {
        HStack(spacing: 14) {
            icon(alarm == nil ? "alarm" : "alarm.fill", StrandPalette.lavender)
            if let alarm {
                Text("Alarm \(alarm.formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
                    .font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(StrandPalette.textPrimary)
            } else {
                Text("No alarm set").font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(StrandPalette.textPrimary)
            }
            Spacer()
            Text(alarm == nil ? "Set an alarm" : "Manage")
                .font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(StrandPalette.accentInk)
            chevron
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func icon(_ name: String, _ tint: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(StrandPalette.ink(tint))
            .frame(width: 28, height: 28)
            .background(tint.opacity(0.16), in: Circle())
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(StrandPalette.textTertiary)
    }

    private func time(_ label: String, _ minutes: Int, symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(StrandPalette.textTertiary)
            Text(label).font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(StrandPalette.textSecondary)
            Text(Self.clock(minutes)).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(StrandPalette.textPrimary)
        }
    }

    /// "Short 30m" when the target does not fit tonight; else the regularity of the anchor time.
    private func detail(_ r: SleepSchedule.Recommendation) -> String {
        if r.unmetMin >= 1 { return "Short \(DayMath.hm(Double(r.unmetMin)))" }
        if r.wakeSource == .alarm { return "Alarm wake" }
        return r.wakeSpreadMin.map { "Usual wake ±\(DayMath.hm(Double($0)))" } ?? "Usual wake"
    }

    private func spoken(_ r: SleepSchedule.Recommendation) -> String {
        var s = "Recommended bedtime \(Self.clock(r.bedMin)), wake \(Self.clock(r.wakeMin))"
        if r.wakeSource == .alarm { s += " for your alarm" }
        if r.unmetMin >= 1 { s += ", \(r.unmetMin) minutes short of the target" }
        return s
    }

    /// Wall-clock minutes as "10:40 PM" / "22:40" per the user's locale.
    static func clock(_ minutes: Int) -> String {
        var c = DateComponents()
        c.hour = minutes / 60; c.minute = minutes % 60
        let date = Calendar(identifier: .gregorian).date(from: c) ?? Date()
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.dateStyle = .none; f.timeStyle = .short
        return f.string(from: date)
    }
}
