import StrandDesign
import StrandSync
import SwiftUI
import WhoopStore

/// A soft wash of the page's color behind the cards. One gradient, no blur, so scrolling stays cheap.
struct PhoneBackdrop: View {
    let tint: Color
    var body: some View {
        StrandPalette.surfaceBase
            .overlay(alignment: .top) {
                LinearGradient(colors: [tint.opacity(0.20), .clear], startPoint: .top, endPoint: .bottom).frame(height: 360)
            }
            .ignoresSafeArea()
    }
}

extension View {
    /// The phone's card. The shadow belongs to the plain shape behind the content, so text and rings are not redrawn
    /// off screen for it while scrolling.
    func phoneCard(padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous).fill(StrandPalette.surfaceRaised)
                    .shadow(color: StrandPalette.shadow.opacity(0.5), radius: 8, y: 3)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(StrandPalette.hairline, lineWidth: 0.5)
            }
    }
}

struct PhonePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Icon, title and an optional "go there" chevron, above a card's content.
struct PhoneCardHeader: View {
    let title: String
    let symbol: String
    let tint: Color
    var trailing: String?
    var opens = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.footnote.weight(.semibold)).foregroundStyle(StrandPalette.ink(tint))
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
            Spacer(minLength: 8)
            if let trailing { Text(trailing).font(.footnote).foregroundStyle(StrandPalette.textSecondary) }
            if opens { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.textTertiary) }
        }
    }
}

/// A score ring; just the empty track when there is no score, so it can't read as a very low one.
struct PhoneRing<Center: View>: View {
    let fraction: Double?
    let tint: Color
    let lineWidth: CGFloat
    @ViewBuilder let center: () -> Center

    var body: some View {
        if let fraction {
            ProgressRing(fraction: fraction, tint: tint, lineWidth: lineWidth, center: center)
        } else {
            ZStack { Circle().stroke(StrandPalette.scoreMissing.opacity(0.22), lineWidth: lineWidth); center() }.padding(lineWidth / 2)
        }
    }
}

/// One score as a ring with its name and a word or two under it.
struct PhoneScoreRing: View {
    let title: String
    let value: String?
    let fraction: Double
    let caption: String
    let tint: Color

    var body: some View {
        VStack(spacing: 8) {
            PhoneRing(fraction: value == nil ? nil : fraction, tint: tint, lineWidth: 9) {
                Text(value ?? "—").font(.system(size: 25, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 10)
            }
            .frame(maxWidth: 104).aspectRatio(1, contentMode: .fit)
            VStack(spacing: 1) {
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
                Text(caption).font(.footnote).foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.scoreInk(tint))
            }
            .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title).accessibilityValue("\(value ?? "no score"), \(caption)")
    }
}

/// The large ring at the top of a page, with one sentence that says what it means.
struct PhoneHero: View {
    let value: String?
    var unit: String?
    let fraction: Double
    let word: String
    let sentence: String
    let tint: Color

    var body: some View {
        HStack(spacing: 18) {
            PhoneRing(fraction: value == nil ? nil : fraction, tint: tint, lineWidth: 13) {
                VStack(spacing: 0) {
                    Text(value ?? "—").font(.system(size: 36, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    if let unit, value != nil { Text(unit).font(.caption).foregroundStyle(StrandPalette.textSecondary) }
                }
                .padding(.horizontal, 14)
            }
            .frame(width: 136, height: 136)
            VStack(alignment: .leading, spacing: 6) {
                Text(word).font(.title2.bold()).foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.scoreInk(tint))
                Text(sentence).font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .phoneCard()
        .accessibilityElement(children: .combine)
    }
}

/// A number worth a glance: label, value, and what it is compared with.
struct PhoneTile: View {
    let label: String
    let value: String?
    var unit: String?
    var note: String?
    var noteSymbol: String?
    var noteTint: Color = StrandPalette.textSecondary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.footnote).foregroundStyle(StrandPalette.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value ?? "—").font(.system(.title2, design: .rounded).bold().monospacedDigit())
                    .foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                if let unit, value != nil { Text(unit).font(.footnote).foregroundStyle(StrandPalette.textSecondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            HStack(spacing: 3) {
                if let noteSymbol { Image(systemName: noteSymbol).font(.caption2.bold()) }
                Text(note ?? " ").font(.caption)
            }
            .foregroundStyle(noteTint).lineLimit(1).minimumScaleFactor(0.8)
        }
        .phoneCard(padding: 14)
        .accessibilityElement(children: .combine)
    }
}

extension DynamicTypeSize {
    /// Text so large that side-by-side numbers no longer fit: stack them instead of cutting them off.
    var phoneStacks: Bool { self >= .xxxLarge }
}

/// Two tiles per row, or one at very large text sizes.
struct PhoneTiles<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: () -> Content
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: typeSize.phoneStacks ? 1 : 2), spacing: 12, content: content)
    }
}

/// A nightly vital against the 30 days before it. An arrow is colored only where up or down is known to be better.
struct PhoneVitalTile: View {
    enum Vital { case hrv, restingHr, respiration, oxygen }
    let vital: Vital
    let day: DailySummary
    let index: ScoreIndex

    private var spec: (label: String, key: String, unit: String, digits: Int, higherIsBetter: Bool?) {
        switch vital {
        case .hrv: return ("Heart rate variability", "avgHrv", "ms", 0, true)
        case .restingHr: return ("Resting heart rate", "restingHr", "bpm", 0, false)
        case .respiration: return ("Breathing rate", "respRateBpm", "/min", 1, nil)
        case .oxygen: return ("Blood oxygen", "spo2Pct", "%", 1, nil)
        }
    }

    var body: some View {
        let s = spec
        let text = { (v: Double) in String(format: "%.\(s.digits)f", v) }
        let now = day.values[s.key], usual = index.usual(s.key, before: day.day)
        let diff = now.flatMap { n in usual.map { n - $0 } } ?? 0
        // Compare what is shown: two values that read the same get no arrow.
        let moved = now != nil && usual != nil && now.map(text) != usual.map(text)
        let good = moved ? s.higherIsBetter.map { $0 == (diff > 0) } : nil
        PhoneTile(label: s.label, value: now.map(text), unit: s.unit,
                  note: usual.map { "usual \(text($0))" } ?? (now == nil ? nil : "no average yet"),
                  noteSymbol: moved ? (diff > 0 ? "arrow.up" : "arrow.down") : nil,
                  noteTint: good.map { $0 ? StrandPalette.statusPositiveInk : StrandPalette.statusWarningInk } ?? StrandPalette.textSecondary)
    }
}

struct PhoneSkinTempTile: View {
    let day: DailySummary
    var body: some View {
        PhoneTile(label: "Skin temperature", value: day.values["skinTempDevC"].map { String(format: "%+.1f", $0) }, unit: "°C",
                  note: "vs your baseline")
    }
}

/// The less-used numbers, one tap away so the page stays short.
struct PhoneMore<Content: View>: View {
    var title = "More details"
    @ViewBuilder let content: () -> Content
    @State private var open = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(spacing: 0) { content() }.padding(.top, 6)
        } label: {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
        }
        .tint(StrandPalette.textSecondary)
        .phoneCard()
    }
}

struct PhoneRow: View {
    let label: String
    let value: String?
    var dot: Color?
    init(_ label: String, _ value: String?, dot: Color? = nil) { self.label = label; self.value = value; self.dot = dot }

    var body: some View {
        HStack(spacing: 8) {
            if let dot { Circle().fill(dot).frame(width: 8, height: 8) }
            Text(label).foregroundStyle(StrandPalette.textSecondary)
            Spacer(minLength: 12)
            Text(value ?? "—").fontWeight(.semibold).monospacedDigit()
                .foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
        }
        .font(.subheadline)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}
