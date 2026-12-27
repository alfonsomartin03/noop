import StrandDesign
import StrandSync
import SwiftUI
import WhoopStore

/// The kept days with their three scores, newest first; a tap opens the day. Shown at the end of Trends.
struct PhoneDayList: View {
    let index: ScoreIndex
    @EnvironmentObject private var nav: PhoneNav
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var dayWidth: CGFloat = 64

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Days").font(.headline).foregroundStyle(StrandPalette.textPrimary).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                if !typeSize.phoneStacks {
                    HStack(spacing: 8) {
                        Text("Day").frame(width: dayWidth, alignment: .leading)
                        ForEach(["Recovery", "Sleep", "Strain"], id: \.self) { Text($0).frame(maxWidth: .infinity, alignment: .trailing) }
                    }
                    .font(.caption).foregroundStyle(StrandPalette.textTertiary).padding(.vertical, 6).accessibilityHidden(true)
                }
                ForEach(index.days.reversed(), id: \.day) { s in
                    Divider()
                    Button { nav.pick(s.day); nav.tab = .today } label: { row(s) }.buttonStyle(PhonePressStyle())
                }
            }
            .phoneCard(padding: 12)
        }
    }

    private func row(_ s: DailySummary) -> some View {
        let v = s.values, stacks = typeSize.phoneStacks
        let layout = stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(ScoreHistory.noon(s.day, calendar: PhoneDays.cal)?.formatted(.dateTime.weekday(.abbreviated).day()) ?? s.day)
                .fontWeight(.semibold).foregroundStyle(StrandPalette.textPrimary).lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: stacks ? nil : dayWidth, alignment: .leading)
            value("Recovery", v["recovery"].map { "\(PhoneFormat.whole($0))%" }, v["recovery"].map { StrandPalette.recoveryColor($0) })
            value("Sleep", v["totalSleepMin"].map(PhoneFormat.hm), StrandPalette.sleepLight)
            value("Strain", v["strain"].map(PhoneFormat.one), v["strain"].map { StrandPalette.strainColor($0) })
        }
        .font(.subheadline).padding(.vertical, 11).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func value(_ name: String, _ text: String?, _ tint: Color?) -> some View {
        HStack(spacing: 5) {
            // Stacked rows have no column headings above them, so each value carries its name.
            if typeSize.phoneStacks { Text(name).foregroundStyle(StrandPalette.textSecondary); Spacer(minLength: 8) }
            if text != nil, let tint { Circle().fill(tint).frame(width: 7, height: 7) }
            Text(text ?? "—").fontWeight(.medium).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(text == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityLabel("\(name) \(text ?? "missing")")
    }
}
