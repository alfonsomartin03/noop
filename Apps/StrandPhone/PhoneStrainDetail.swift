import SwiftUI
import WhoopStore
import StrandSync
import StrandDesign

extension PhoneDetailView {
    // MARK: Strain

    var strain: some View {
        let s = v["strain"]
        let tint = s.map { StrandPalette.strainColor($0) } ?? StrandPalette.scoreMissing
        let zones = (1...5).map { v["zone\($0)Min"] }
        let zoneMax = max(1, zones.compactMap { $0 }.max() ?? 1)
        return VStack(alignment: .leading, spacing: 14) {
            StrandWidget("Day strain", symbol: "flame.fill", tint: tint) {
                VStack(spacing: 10) {
                    ProgressRing(fraction: (s ?? 0) / 21, tint: tint, lineWidth: 14) {
                        VStack(spacing: 0) {
                            Text(s.map { String(format: "%.1f", $0) } ?? "—")
                                .font(.system(size: 40, weight: .bold).monospacedDigit())
                                .foregroundStyle(s == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                            Text("of 21").font(.system(size: 11, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary)
                        }
                    }
                    .frame(width: 150, height: 150)
                    Text(s.map(PhoneHomeView.strainWord) ?? "No data")
                        .font(.system(size: 22, weight: .bold)).foregroundStyle(StrandPalette.scoreInk(tint))
                }
                .frame(maxWidth: .infinity)
            }
            card("Day") {
                row("Calories", v["kcal"].map { "\(Int($0).formatted()) kcal" })
                row("Average heart rate", v["avgHr"].map { "\(Int($0)) bpm" })
                row("Max heart rate", v["maxHr"].map { "\(Int($0)) bpm" })
                row("Active time (zone 2+)", v["activeMin"].map(hm))
            }
            card("Heart-rate zones") {
                ForEach(1...5, id: \.self) { z in
                    let m = zones[z - 1]
                    HStack(spacing: 10) {
                        Text("Zone \(z)").font(.system(size: 13, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary)
                            .frame(width: 56, alignment: .leading)
                        GeometryReader { g in
                            Capsule().fill(zoneColor(z))
                                .frame(width: max(4, g.size.width * CGFloat((m ?? 0) / zoneMax)), height: 8)
                                .frame(maxHeight: .infinity, alignment: .center)
                        }
                        .frame(height: 16)
                        Text(m.map(hm) ?? "—").font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(StrandPalette.textPrimary).frame(width: 64, alignment: .trailing)
                    }
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .combine)
                }
            }
            card("Activities") {
                if let ws = summary.workouts, !ws.isEmpty {
                    ForEach(Array(ws.enumerated()), id: \.offset) { _, w in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(w.sport.capitalized).font(.system(size: 15, weight: .semibold)).foregroundStyle(StrandPalette.textPrimary)
                                Spacer()
                                Text(w.strain.map { String(format: "%.1f", $0) } ?? "—")
                                    .font(.system(size: 15, weight: .bold).monospacedDigit())
                                    .foregroundStyle(w.strain.map { StrandPalette.scoreInk(StrandPalette.strainColor($0)) } ?? StrandPalette.textTertiary)
                            }
                            Text([time(Double(w.startTs), utcOffsetMin: w.utcOffsetMin.map(Double.init)), hm(w.durationMin),
                                  w.avgHr.map { "avg \($0) bpm" }, w.maxHr.map { "max \($0) bpm" },
                                  w.kcal.map { "\(Int($0)) kcal" }].compactMap { $0 }.joined(separator: " · "))
                                .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                        }
                        .padding(.vertical, 8)
                    }
                } else {
                    Text(summary.workouts == nil ? "Activity details appear after your Mac sends them." : "No activities this day.")
                        .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary).padding(.vertical, 8)
                }
            }
        }
    }

    private func zoneColor(_ z: Int) -> Color {
        [StrandPalette.zone1, StrandPalette.zone2, StrandPalette.zone3, StrandPalette.zone4, StrandPalette.zone5][z - 1]
    }

}
