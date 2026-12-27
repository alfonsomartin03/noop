import StrandDesign
import SwiftUI

/// Live heart rate and zone from the strap. The strap streams only while this page is on screen, to save its battery.
struct PhoneLiveView: View {
    @EnvironmentObject private var collector: PhoneCollector
    @Environment(\.dismiss) private var dismiss
    static let owner = "live"

    var body: some View {
        let live = collector.live
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PhoneLiveHeart(heart: collector.heart, waiting: live.bonded ? "Waiting for the first beats…" : "The strap isn't connected.")
                    if !live.bonded {
                        StrandNotice(symbol: "antenna.radiowaves.left.and.right.slash", title: collector.statusLine,
                                     message: collector.active ? "Keep your WHOOP nearby to see live heart rate."
                                         : "Connect your strap under Strap to see live heart rate.")
                    }
                    PhoneTile(label: "Battery", value: live.batteryPct.map(PhoneFormat.whole), unit: "%",
                              note: live.bonded ? "Connected to your WHOOP" : "Last reading", tint: StrandPalette.statusPositive)
                    Text("Streams only while this page is open.").font(.caption).foregroundStyle(StrandPalette.textTertiary)
                }
                .padding(16)
            }
            .background(PhoneBackdrop(tint: StrandPalette.metricRose))
            .navigationTitle("Live").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear { collector.startRealtime(owner: Self.owner) }
        .onDisappear { collector.stopRealtime(owner: Self.owner) }
    }
}

/// The number and its zone, alone, so a beat redraws only this.
private struct PhoneLiveHeart: View {
    @ObservedObject var heart: LiveHeartRate
    let waiting: String
    @EnvironmentObject private var profile: ProfileStore
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 88

    var body: some View {
        let bpm = heart.bpm
        let zone = bpm.map { LiveHeartRate.zone(bpm: $0, maxHR: profile.hrMax, scheme: profile.zoneScheme) }
        VStack(alignment: .leading, spacing: 14) {
            PhoneCardHeader(title: "Heart rate", symbol: "heart.fill", tint: StrandPalette.metricRose)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(bpm.map(String.init) ?? "—").font(.system(size: size, weight: .semibold).monospacedDigit())
                    .foregroundStyle(bpm == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                    .contentTransition(.numericText()).animation(StrandMotion.respecting(.snappy), value: bpm)
                    .lineLimit(1).minimumScaleFactor(0.5)
                if bpm != nil { Text("bpm").font(.title3).foregroundStyle(StrandPalette.textSecondary) }
            }
            HStack(spacing: 4) {
                ForEach(1...5, id: \.self) { z in
                    Capsule().fill(StrandPalette.hrZoneColor(z).opacity(zone == z ? 1 : 0.2)).frame(height: 10)
                }
            }
            .accessibilityHidden(true)
            Text(bpm.map { "\(LiveHeartRate.zoneLabel(zone ?? 0)) · \(Int((Double($0) / Double(max(profile.hrMax, 1)) * 100).rounded()))% of max" } ?? waiting)
                .font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
        }
        .phoneCard()
        .accessibilityElement(children: .combine)
    }
}
