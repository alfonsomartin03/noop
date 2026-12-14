import SwiftUI
import StrandDesign
import StrandAnalytics

/// Sleep target and sleep debt, side by side (stacked when narrow).
struct SleepPlanRow: View {
    var day: String? = nil
    var body: some View {
        EqualRowLayout(minWidth: 320, fallbackColumns: 1, spacing: NoopMetrics.gap) {
            SleepNeedCard(day: day)
            SleepDebtCard(day: day)
        }
        .id("sleep-plan")
    }
}

/// Tonight's target and sleep debt in one line, linking to Sleep ▸ Tonight where both are shown in full (the Alarms
/// sheet uses it so the cards live in one place). Same estimates as `SleepNeedCard` and `SleepDebtCard`.
struct SleepPlanSummaryLine: View {
    @EnvironmentObject var repo: Repository
    @EnvironmentObject var profile: ProfileStore
    @Environment(\.navigate) private var navigate

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let day = Repository.dayString(context.date)
            let estimate = repo.sleepEstimate(on: day, age: profile.sleepNeedAge)
            let partial = repo.sleepExertion.upcoming[day]?.isPartial ?? false
            let debt = SleepNeed.debtHistory(endingOn: day, days: SleepDebtCard.trendDays, asleepByDay: repo.sleepNeedNights,
                                             age: profile.sleepNeedAge, historicalExertion: repo.sleepExertion.historicalMinutes).last?.debtMin
            let target = estimate.map { (partial ? "≥ " : "") + DayMath.hm($0.upcomingMin) } ?? "—"
            let spokenTarget = estimate.map { (partial ? "at least " : "") + DayMath.hm($0.upcomingMin) } ?? "unavailable"
            Button { navigate(.sleepTonight) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "bed.double.fill").foregroundStyle(StrandPalette.sleepLight)
                    (Text("Tonight's target ").foregroundColor(StrandPalette.textSecondary)
                     + Text(target).foregroundColor(StrandPalette.textPrimary).fontWeight(.semibold)
                     + Text("  ·  Sleep debt ").foregroundColor(StrandPalette.textSecondary)
                     + Text(debt.map(SleepDebtGraph.debtText) ?? "—").foregroundColor(StrandPalette.textPrimary).fontWeight(.semibold))
                        .font(StrandFont.subhead.monospacedDigit())
                    Spacer(minLength: 8)
                    Text("Open in Sleep").font(StrandFont.subhead.weight(.semibold)).foregroundStyle(StrandPalette.accentInk)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(StrandPalette.textTertiary)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .strandSurface()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Tonight's target \(spokenTarget), sleep debt \(debt.map(SleepDebtGraph.debtText) ?? "unavailable")")
            .accessibilityHint("Opens Tonight in Sleep")
        }
    }
}

/// The next sleep target and its parts.
struct SleepNeedCard: View {
    @EnvironmentObject var repo: Repository
    @EnvironmentObject var profile: ProfileStore
    var day: String? = nil

    var body: some View {
        if let day {
            card(on: day)
        } else {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                card(on: Repository.dayString(context.date))
            }
        }
    }

    private func card(on date: String) -> some View {
        SleepTargetCard(title: date == Repository.dayString(Date()) ? "Tonight's target" : "Next target",
                        estimate: repo.sleepEstimate(on: date, age: profile.sleepNeedAge), effort: repo.sleepExertion.upcoming[date])
    }
}

/// Pure view over one estimate.
struct SleepTargetCard: View {
    let title: String
    let estimate: SleepNeed.Estimate?
    var effort: SleepNeed.Effort? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(StrandFont.headline).foregroundStyle(StrandPalette.textPrimary)
            Text(estimate.map { atLeast + DayMath.hm($0.upcomingMin) } ?? "—")
                .font(StrandFont.number(34, weight: .bold))
                .foregroundStyle(estimate == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                .accessibilityLabel(estimate.map { (partial ? "At least " : "") + DayMath.hm($0.upcomingMin) } ?? "Unavailable")
            if let e = estimate {
                composition(e)
                VStack(spacing: 6) {
                    row("Baseline", DayMath.hm(e.baseMin), StrandPalette.sleepNeedBase)
                    row("Exertion", "\(atLeast)+\(DayMath.hm(e.exertionMin))", StrandPalette.sleepNeedExertion)
                    row("Catch-up", "+\(DayMath.hm(e.catchUpMin))", StrandPalette.sleepNeedCatchUp)
                    if let left = e.debtAfterTargetMin, let debt = e.debtMin, debt >= 1 {
                        Divider()
                        row("Debt after", SleepDebtGraph.debtText(left), nil)
                    }
                }
            }
        }
        .padding(NoopMetrics.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .strandSurface(cornerRadius: NoopMetrics.cardRadius)
    }

    private var partial: Bool { effort?.isPartial ?? false }
    private var atLeast: String { partial ? "≥ " : "" }

    private func composition(_ e: SleepNeed.Estimate) -> some View {
        GeometryReader { geo in
            let parts = [(e.baseMin, StrandPalette.sleepNeedBase), (e.exertionMin, StrandPalette.sleepNeedExertion),
                         (e.catchUpMin, StrandPalette.sleepNeedCatchUp)].filter { $0.0 >= 1 }
            let width = geo.size.width - CGFloat(parts.count - 1) * 2
            HStack(spacing: 2) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(p.1)
                        .frame(width: max(3, width * p.0 / max(e.upcomingMin, 1)))
                }
            }
        }
        .frame(height: 12)
        .accessibilityHidden(true)
    }

    private func row(_ label: String, _ value: String, _ color: Color?) -> some View {
        HStack(spacing: 8) {
            if let color { RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9) }
            Text(label).foregroundStyle(StrandPalette.textSecondary)
            Spacer(minLength: 12)
            Text(value).monospacedDigit().foregroundStyle(StrandPalette.textPrimary)
        }
        .font(StrandFont.subhead)
        .accessibilityElement(children: .combine)
    }
}
