import StrandDesign
import SwiftUI

/// Live heart rate and zone from the strap. The strap streams only while this page is on screen, to save its battery.
struct PhoneLiveView: View {
    @EnvironmentObject private var collector: PhoneCollector
    @Environment(\.dismiss) private var dismiss
    static let owner = "live"

    var body: some View {
        let f = collector.facts
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if f.ready {
                        PhoneLiveHeart(heart: collector.heart, waiting: collector.live.worn ? "Waiting for the first beats…" : "Put the strap on to see your heart rate.")
                    } else {
                        // Nothing to measure: say what the strap needs instead of an empty number.
                        PhoneStrapStatus().phoneCard()
                    }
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
