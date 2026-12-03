import SwiftUI
import StrandDesign
import StrandAnalytics

/// Overview strip: tonight's recommended bedtime and wake time (`SleepSchedule`). Numbers and short labels only.
struct SleepScheduleStrip: View {
    @EnvironmentObject var model: AppModel
    var open: () -> Void = {}
    var body: some View { SleepScheduleStripContent(alarms: model.alarms, open: open) }
}

private struct SleepScheduleStripContent: View {
    @ObservedObject var alarms: AlarmController
    @EnvironmentObject var repo: Repository
    @EnvironmentObject var profile: ProfileStore
    let open: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            // Not before the first refresh: the target would briefly be the bare baseline.
            if repo.loaded, let r = repo.sleepSchedule(now: context.date, age: profile.sleepNeedAge, alarmDeadline: alarms.next?.deadline) {
                SleepScheduleRow(recommendation: r, open: open)
            }
        }
    }
}

/// Pure view over one recommendation.
struct SleepScheduleRow: View {
    let recommendation: SleepSchedule.Recommendation
    var open: () -> Void = {}

    var body: some View {
        let r = recommendation
        Button(action: open) {
            HStack(spacing: 14) {
                Image(systemName: "bed.double.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(StrandPalette.sleepNeedBase)
                    .frame(width: 28, height: 28)
                    .background(StrandPalette.sleepNeedBase.opacity(0.16), in: Circle())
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
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(StrandPalette.textTertiary)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .contentShape(Rectangle())
            .strandSurface(cornerRadius: 16)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(r))
        .accessibilityHint("Opens sleep detail")
        .id("sleep-schedule")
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
