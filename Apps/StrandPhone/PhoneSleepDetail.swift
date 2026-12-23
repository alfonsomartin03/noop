import SwiftUI
import WhoopStore
import StrandSync
import StrandDesign

extension PhoneDetailView {
    // MARK: Sleep

    var sleep: some View {
        let asleep = v["totalSleepMin"], need = v["sleepNeedMin"], perf = v["sleepPerformance"]
        let tint = StrandPalette.sleepLight
        let stageTotal = [v["lightMin"], v["deepMin"], v["remMin"], v["awakeMin"]].compactMap { $0 }.reduce(0, +)
        return VStack(alignment: .leading, spacing: 14) {
            StrandWidget("Sleep vs your usual", symbol: "bed.double.fill", tint: tint) {
                VStack(spacing: 10) {
                    ProgressRing(fraction: (perf ?? 0) / 100, tint: tint, lineWidth: 14) {
                        Text(perf.map { "\(Int($0.rounded()))%" } ?? "—")
                            .font(.system(size: 40, weight: .bold).monospacedDigit())
                            .foregroundStyle(perf == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                    }
                    .frame(width: 150, height: 150)
                    Text(asleep.map { a in need.map { "\(hm(a)) asleep · your usual \(hm($0))" } ?? "\(hm(a)) asleep" } ?? "No sleep recorded")
                        .font(.system(size: 17, weight: .semibold)).foregroundStyle(StrandPalette.textPrimary)
                }
                .frame(maxWidth: .infinity)
            }
            if let target = v["sleepTargetMin"] {
                let tracked = v["sleepDebtCoveredNights"].map { "\(Int($0)) of 7 nights tracked" }
                card("Next sleep target", note: tracked) {
                    row("Target", hm(target))
                    row("Baseline", v["sleepBaselineMin"].map(hm))
                    let partial = v["sleepExertionCoverage"].map { $0 < 0.8 } ?? false
                    row("Exertion", v["sleepExertionMin"].map { (partial ? "≥ +" : "+") + hm($0) })
                    row("Catch-up", v["sleepCatchUpMin"].map { "+" + hm($0) })
                    row("Sleep debt", v["sleepDebtMin"].map(hm))
                    row("Debt after", v["sleepDebtAfterTargetMin"].map(hm))
                }
            }
            card("Night") {
                row("Fell asleep around", v["sleepStartTs"].map { time($0, utcOffsetMin: v["sleepUtcOffsetMin"]) })
                row("Woke up", v["sleepEndTs"].map { time($0, utcOffsetMin: v["sleepUtcOffsetMin"]) })
                row("Time in bed", v["timeInBedMin"].map(hm))
                row("Hours of sleep", asleep.map(hm))
                row("Awake", v["awakeMin"].map(hm))
            }
            card("Stages") {
                if v["deepMin"] != nil || v["remMin"] != nil || v["lightMin"] != nil {
                    SleepStageBar(deep: v["deepMin"], rem: v["remMin"], light: v["lightMin"], awake: v["awakeMin"])
                        .padding(.vertical, 8)
                }
                stageRow("Light", v["lightMin"], stageTotal, StrandPalette.sleepLight)
                stageRow("Deep (SWS)", v["deepMin"], stageTotal, StrandPalette.sleepDeep)
                stageRow("REM", v["remMin"], stageTotal, StrandPalette.sleepREM)
                stageRow("Awake", v["awakeMin"], stageTotal, StrandPalette.sleepAwake)
            }
            card("Quality") {
                row("Efficiency", v["efficiency"].map { String(format: "%.0f%%", $0) })
                row("Disturbances", v["disturbances"].map { "\(Int($0))" })
                row("Respiratory rate", v["respRateBpm"].map { String(format: "%.1f rpm", $0) })
            }
        }
    }

    private func stageRow(_ label: String, _ minutes: Double?, _ total: Double, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label).font(.system(size: 14)).foregroundStyle(StrandPalette.textSecondary)
            Spacer()
            Text(minutes.map { m in total > 0 ? "\(hm(m)) · \(Int((m / total * 100).rounded()))%" : hm(m) } ?? "—")
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(minutes == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

}
