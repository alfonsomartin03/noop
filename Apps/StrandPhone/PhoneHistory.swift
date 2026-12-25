import StrandDesign
import StrandSync
import SwiftUI
import WhoopStore

/// #80: every score the Mac has sent, browsable offline: averages for a range (days without a value are left out, never
/// counted as 0) against the range before, then the days. No charts or raw readings (owner rule, 2026-11-27).
struct PhoneHistoryPage: View {
    @EnvironmentObject private var nav: PhoneNav
    @EnvironmentObject private var board: PhoneScoreboard
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var dayWidth: CGFloat = 64

    enum Range: String, CaseIterable, Hashable { case month = "30 days", quarter = "90 days", all = "All" }
    @State private var range: Range = .month

    var body: some View {
        let index = board.index
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text("History").font(.largeTitle.bold()).foregroundStyle(StrandPalette.textPrimary).accessibilityAddTraits(.isHeader)
                if let newest = index.newest, let oldest = index.oldest {
                    let count = days(oldest, newest)
                    Picker("Range", selection: $range) { ForEach(Range.allCases, id: \.self) { Text($0.rawValue) } }
                        .pickerStyle(.segmented)
                    averages(index, count, newest)
                    ForEach(ScoreHistory.months(Array(index.window(count, through: newest, calendar: PhoneDays.cal))), id: \.month) { m in
                        month(m.month, m.days)
                    }
                } else if board.loaded {
                    PhoneNoScore(day: PhoneDays.today, hasAny: false)
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .background(PhoneBackdrop(tint: StrandPalette.accent))
    }

    private func days(_ oldest: String, _ newest: String) -> Int {
        switch range {
        case .month: return 30
        case .quarter: return 90
        case .all:
            let cal = PhoneDays.cal
            guard let a = ScoreHistory.noon(oldest, calendar: cal), let b = ScoreHistory.noon(newest, calendar: cal) else { return 0 }
            return (cal.dateComponents([.day], from: a, to: b).day ?? 0) + 1
        }
    }

    private func averages(_ index: ScoreIndex, _ count: Int, _ newest: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            PhoneCardHeader(title: "Your average", symbol: "equal.circle.fill", tint: StrandPalette.accent,
                            trailing: range == .all ? nil : "vs the \(count) days before")
            let layout = typeSize.phoneStacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
            layout {
                average("Recovery", "recovery", index, count, newest) { "\(PhoneFormat.whole($0))%" }
                average("Sleep", "totalSleepMin", index, count, newest, PhoneFormat.hm)
                average("Strain", "strain", index, count, newest, PhoneFormat.one)
            }
        }
        .phoneCard()
    }

    private func average(_ title: String, _ key: String, _ index: ScoreIndex, _ count: Int, _ newest: String,
                         _ format: @escaping (Double) -> String) -> some View {
        let cal = PhoneDays.cal, now = index.average(key, days: count, through: newest, calendar: cal)
        let before = range == .all ? nil : ScoreHistory.shift(newest, by: -count, calendar: cal)
            .flatMap { index.average(key, days: count, through: $0, calendar: cal) }
        return VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.footnote).foregroundStyle(StrandPalette.textSecondary)
            Text(now.map { format($0.value) } ?? "—").font(.system(.title2, design: .rounded).bold().monospacedDigit())
                .foregroundStyle(now == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.7)
            if let before { Text("was \(format(before.value))").font(.caption).foregroundStyle(StrandPalette.textSecondary) }
            if let now { Text("\(now.daysWithValue) of \(now.daysAsked) days").font(.caption).foregroundStyle(StrandPalette.textTertiary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func month(_ month: String, _ days: [DailySummary]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(ScoreHistory.noon(month + "-01", calendar: PhoneDays.cal)?.formatted(.dateTime.month(.wide).year()) ?? month)
                    .font(.headline).foregroundStyle(StrandPalette.textPrimary).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 4)
            VStack(spacing: 0) {
                if !typeSize.phoneStacks {
                    HStack(spacing: 8) {
                        Text("Day").frame(width: dayWidth, alignment: .leading)
                        ForEach(["Recovery", "Sleep", "Strain"], id: \.self) { Text($0).frame(maxWidth: .infinity, alignment: .trailing) }
                    }
                    .font(.caption).foregroundStyle(StrandPalette.textTertiary).padding(.vertical, 6).accessibilityHidden(true)
                }
                ForEach(days, id: \.day) { s in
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
