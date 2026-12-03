import SwiftUI
import WhoopStore
import StrandSync
import StrandDesign

extension PhoneDetailView {
    // MARK: Recovery

    var recovery: some View {
        let score = v["recovery"]
        let tint = score.map { StrandPalette.recoveryColor($0) } ?? StrandPalette.scoreMissing
        return VStack(alignment: .leading, spacing: 14) {
            StrandWidget("Recovery", symbol: "circle.dotted.circle", tint: tint) {
                VStack(spacing: 10) {
                    ProgressRing(fraction: (score ?? 0) / 100, tint: tint, lineWidth: 14) {
                        Text(score.map { "\(Int($0.rounded()))%" } ?? "—")
                            .font(.system(size: 40, weight: .bold).monospacedDigit())
                            .foregroundStyle(score == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                    }
                    .frame(width: 150, height: 150)
                    Text(score.map { StrandPalette.recoveryState($0).capitalized } ?? "No data")
                        .font(.system(size: 22, weight: .bold)).foregroundStyle(StrandPalette.scoreInk(tint))
                    Text("How ready your body is today, from last night's heart-rate variability, resting heart rate and sleep.")
                        .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
            }
            card("Vitals", note: "Compared with your average over the previous 30 days.") {
                compareRow("Heart rate variability", "avgHrv", unit: "ms", digits: 0, higherIsBetter: true)
                compareRow("Resting heart rate", "restingHr", unit: "bpm", digits: 0, higherIsBetter: false)
                compareRow("Respiratory rate", "respRateBpm", unit: "rpm", digits: 1, higherIsBetter: nil)
                compareRow("Blood oxygen", "spo2Pct", unit: "%", digits: 1, higherIsBetter: nil)
                row("Skin temperature", v["skinTempDevC"].map { String(format: "%+.1f °C vs your baseline", $0) })
            }
            // The night this score was measured on (same day label), pushed with Back to Recovery, as on the Mac.
            card("Sleep") {
                NavigationLink(value: PhoneDetailKind.sleep) {
                    HStack(spacing: 8) {
                        row("Asleep", v["totalSleepMin"].map(PhoneHomeView.hm))
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens this night's sleep")
            }
        }
    }

    /// Average of `key` over the 30 days before this one (days without a value left out).
    private func baseline(_ key: String) -> Double? {
        guard let start = ScoreHistory.shift(summary.day, by: -30), let end = ScoreHistory.shift(summary.day, by: -1) else { return nil }
        let days = ScoreHistory.lastDays(30, through: end)
        guard days.first.map({ $0 >= start }) ?? false else { return nil }
        return ScoreHistory.average(ScoreHistory.series(key, days: days, in: history))?.value
    }

    /// Today's value, the 30-day average, and the direction (green when better, when there is a "better").
    private func compareRow(_ label: String, _ key: String, unit: String, digits: Int, higherIsBetter: Bool?) -> some View {
        let today = v[key], base = baseline(key)
        let fmt = "%.\(digits)f"
        let arrow: (String, Color)? = {
            guard let t = today, let b = base, abs(t - b) >= (digits == 0 ? 1 : 0.1) else { return nil }
            let up = t > b
            let good = higherIsBetter.map { $0 == up }
            return (up ? "arrow.up" : "arrow.down",
                    good.map { $0 ? StrandPalette.statusPositive : StrandPalette.statusWarningInk } ?? StrandPalette.textTertiary)
        }()
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 14)).foregroundStyle(StrandPalette.textSecondary)
                Text(base.map { "30-day average \(String(format: fmt, $0)) \(unit)" } ?? "No 30-day average yet")
                    .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
            }
            Spacer()
            if let arrow { Image(systemName: arrow.0).font(.system(size: 11, weight: .bold)).foregroundStyle(arrow.1) }
            Text(today.map { "\(String(format: fmt, $0)) \(unit)" } ?? "—")
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(today == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

}
