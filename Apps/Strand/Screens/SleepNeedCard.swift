import SwiftUI
import StrandDesign
import StrandAnalytics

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
        let estimate = SleepNeed.estimate(endingOn: date, asleepByDay: repo.sleepNeedNights,
                                          age: profile.sleepNeedAge)
        return NoopCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("Next sleep target").font(StrandFont.headline).foregroundStyle(StrandPalette.textPrimary)
                if let estimate {
                    Text(DayMath.hm(estimate.upcomingMin))
                        .font(StrandFont.bodyNumber).foregroundStyle(StrandPalette.textPrimary)
                    Text(baseline(estimate)).font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                    if let debt = estimate.debtMin {
                        Text("Estimated 7-night sleep debt · \(DayMath.hm(debt))")
                            .font(StrandFont.subhead).foregroundStyle(StrandPalette.textPrimary)
                    }
                    Text(coverage(estimate)).font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                } else {
                    Text("The sleep-need estimate is available for adult profiles.")
                        .font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func baseline(_ estimate: SleepNeed.Estimate) -> String {
        let base = "Adult baseline · \(DayMath.hm(estimate.baseMin))"
        guard estimate.catchUpMin > 0 else { return base }
        return "\(base) + \(DayMath.hm(estimate.catchUpMin)) catch-up"
    }

    private func coverage(_ estimate: SleepNeed.Estimate) -> String {
        let covered = "\(estimate.coveredNights) of \(SleepNeed.debtWindowNights) nights tracked"
        guard estimate.debtMin == nil else { return covered }
        return "\(covered) · Debt needs \(SleepNeed.minimumCoveredNights) nights"
    }
}
