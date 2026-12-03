import SwiftUI
import StrandDesign
import StrandAnalytics
import WhoopStore
import WhoopProtocol

// MARK: - Today detail pages
//
// Tapping Recovery, Sleep or Strain on Today opens one of these in place (the week strip stays above, so the
// picked day can change while reading). Everything is computed from stored data for that day; a number we cannot
// measure shows "—" with a plain note instead of an invented value.

enum TodayDetail: Hashable { case recovery, sleep, strain }

// MARK: Day helpers

enum DayMath {
    /// Unix-second span of a calendar day (yyyy-MM-dd) on the wearer's clock, in the zone in force that date
    /// (the same keying `Repository.dayString` uses; 23/25 h on DST days).
    static func range(_ day: String) -> (from: Int, to: Int)? { ZoneTimeline.shared.dayRange(day) }

    /// Last `count` values of a metric up to and including `day`, oldest first (days are sorted ascending).
    static func series(_ days: [DailyMetric], upTo day: String, count: Int = 14,
                       _ pick: (DailyMetric) -> Double?) -> [Double] {
        Array(days.filter { $0.day <= day }.compactMap(pick).suffix(count))
    }

    /// Mean of the previous `count` recorded values before `day`; nil with fewer than 3 points.
    static func baseline(_ days: [DailyMetric], before day: String, count: Int = 30,
                         _ pick: (DailyMetric) -> Double?) -> Double? {
        let v = Array(days.filter { $0.day < day }.compactMap(pick).suffix(count))
        return v.count >= 3 ? v.reduce(0, +) / Double(v.count) : nil
    }

    static func hm(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        // Non-breaking: "24h 0m" must not wrap into a caption that reads "0m".
        return m >= 60 ? "\(m / 60)h\u{00A0}\(m % 60)m" : "\(m)m"
    }

    /// Wall-clock time of `ts` in the zone the wearer was in then.
    static func clock(_ ts: Int) -> String { ZoneTimeline.shared.clock(ts) }
    /// Same, but in an explicit zone, so both ends of one night read on one clock.
    static func clock(_ ts: Int, in zone: TimeZone) -> String { ZoneTimeline.shared.clock(ts, in: zone) }
}

// MARK: Building blocks

/// Back button + title row at the top of a detail page.
struct DetailHeader: View {
    let title: String
    let tint: Color
    let back: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Button(action: back) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
                    Text("Today").font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(StrandPalette.accentInk)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(StrandPalette.accentMuted, in: Capsule())
            }
            .buttonStyle(.plain)
            Text(title).font(.system(size: 22, weight: .bold)).foregroundStyle(StrandPalette.textPrimary)
            Circle().fill(tint).frame(width: 9, height: 9).shadow(color: tint.opacity(0.8), radius: 5)
            Spacer()
        }
    }
}

/// One metric tile: label, big value, optional comparison line and a small trend.
struct DetailTile: View {
    let title: String
    let value: String?
    var unit: String? = nil
    var caption: String? = nil
    var captionColor: Color = StrandPalette.textSecondary
    var tint: Color
    var spark: [Double]? = nil
    /// Context lines under the caption that must stay readable in full (never truncated; they wrap).
    var details: [String] = []
    /// What VoiceOver reads instead of the visible text, when that text uses symbols or abbreviations ("≥ 20m" would be
    /// read as "greater than or equal to 20 meters"). Title first, then these lines; nil = the visible text, combined.
    var spoken: [String]? = nil

    /// The single VoiceOver label of a tile with `spoken` text.
    var spokenLabel: String? { spoken.map { ([title] + $0).joined(separator: ", ") } }

    var body: some View {
        if let spokenLabel {
            content.accessibilityElement(children: .ignore).accessibilityLabel(spokenLabel)
        } else {
            // One VoiceOver element per tile, read in visual order: title, value + unit, caption, every detail line.
            content.accessibilityElement(children: .combine)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary)
            WidgetValue(value, unit: unit, size: 28)
            if let caption {
                Text(caption).font(.system(size: 11, weight: .medium)).foregroundStyle(captionColor)
                    .lineLimit(details.isEmpty ? 2 : nil)
                    .fixedSize(horizontal: false, vertical: !details.isEmpty)
            }
            if !details.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(details, id: \.self) { line in
                        Text(line).font(.system(size: 11)).foregroundStyle(StrandPalette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 0)
            if let spark, spark.count > 1 { WidgetSpark(spark, tint: tint).frame(height: 26).accessibilityHidden(true) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
        .strandSurface(cornerRadius: 18)
        .overlay(alignment: .topTrailing) {
            Circle().fill(tint).frame(width: 8, height: 8).shadow(color: tint.opacity(0.8), radius: 4).padding(14)
                .accessibilityHidden(true)
        }
        // The sparkline is decorative here (its values are the tile's history, already summarised by the caption).
    }
}

/// Responsive grid of `DetailTile`s.
struct DetailGrid<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: NoopMetrics.gap)], spacing: NoopMetrics.gap, content: content)
    }
}

struct HeroCard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack(alignment: .center, spacing: 28) { content() }
            .padding(NoopMetrics.cardPadding + 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .strandSurface()
    }
}
