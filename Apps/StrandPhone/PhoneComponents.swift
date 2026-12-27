import StrandAnalytics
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
    func phoneCard(padding: CGFloat = 16, fills: Bool = false) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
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
    /// The chevron right after the title, for a header that shares its line with another button.
    var chevronByTitle = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.footnote.weight(.semibold)).foregroundStyle(StrandPalette.ink(tint))
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
            if opens, chevronByTitle { chevron }
            Spacer(minLength: 8)
            if let trailing { Text(trailing).font(.footnote).foregroundStyle(StrandPalette.textSecondary) }
            if opens, !chevronByTitle { chevron }
        }
    }

    private var chevron: some View { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.textTertiary) }
}

/// One thing in one row: what it is, its state in words, and an optional small mark. The card around it is the caller's.
struct PhoneCompactRow<Mark: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let value: String
    var valueTint: Color = StrandPalette.textPrimary
    var detail: String?
    var opens = true
    @ViewBuilder var mark: () -> Mark
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            if !typeSize.phoneStacks {
                Image(systemName: symbol).font(.footnote.weight(.semibold)).foregroundStyle(StrandPalette.ink(tint))
                    .frame(width: 36, height: 36).background(tint.opacity(0.16), in: Circle()).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption).foregroundStyle(StrandPalette.textSecondary)
                Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(valueTint)
                if let detail { Text(detail).font(.caption).foregroundStyle(StrandPalette.textSecondary) }
                if typeSize.phoneStacks { mark().padding(.top, 6) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 4)
            if !typeSize.phoneStacks { mark() }
            if opens { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.textTertiary).accessibilityHidden(true) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

extension PhoneCompactRow where Mark == EmptyView {
    init(symbol: String, tint: Color, title: String, value: String, detail: String? = nil, opens: Bool = true) {
        self.init(symbol: symbol, tint: tint, title: title, value: value, detail: detail, opens: opens) { EmptyView() }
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

/// One score as a ring with its name, a word on it and the one or two numbers behind it. At very large text sizes the ring
/// stands beside the words instead of above them.
struct PhoneScoreRing: View {
    struct Fact {
        let label: String, value: String?
        /// The label in full, for VoiceOver.
        var spoken: String?
    }
    let title: String
    let value: String?
    let fraction: Double
    let caption: String
    let tint: Color
    let facts: [Fact]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stacks = typeSize.phoneStacks
        let layout = stacks ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 10))
        layout {
            PhoneRing(fraction: value == nil ? nil : fraction, tint: tint, lineWidth: 9) {
                Text(value ?? "—").font(.system(size: stacks ? 33 : 27, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 10)
            }
            .frame(maxWidth: stacks ? 124 : 104).aspectRatio(1, contentMode: .fit)
            VStack(alignment: stacks ? .leading : .center, spacing: 8) {
                VStack(alignment: stacks ? .leading : .center, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(StrandPalette.textPrimary)
                        Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(StrandPalette.textTertiary)
                    }
                    Text(caption).font(.footnote).foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.scoreInk(tint))
                }
                VStack(alignment: stacks ? .leading : .center, spacing: 3) {
                    ForEach(facts, id: \.label) { f in
                        Text("\(f.label) ").foregroundStyle(StrandPalette.textSecondary)
                            + Text(f.value ?? "—").fontWeight(.semibold).foregroundStyle(f.value == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                    }
                    .font(.footnote.monospacedDigit())
                }
            }
            .lineLimit(stacks ? 2 : 1).minimumScaleFactor(0.75)
            if stacks { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(([value ?? "no score", caption] + facts.map { "\($0.spoken ?? $0.label) \($0.value ?? "missing")" }).joined(separator: ", "))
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
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.phoneStacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(spacing: 18))
        layout {
            PhoneRing(fraction: value == nil ? nil : fraction, tint: tint, lineWidth: 13) {
                VStack(spacing: 0) {
                    Text(value ?? "—").font(.system(size: 36, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    if let unit, value != nil { Text(unit).font(.caption).foregroundStyle(StrandPalette.textSecondary).dynamicTypeSize(...DynamicTypeSize.xxLarge) }
                }
                .padding(.horizontal, 14)
            }
            .frame(width: 136, height: 136)
            VStack(alignment: .leading, spacing: 6) {
                Text(word).font(.title2.bold()).foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.scoreInk(tint))
                Text(sentence).font(.subheadline).foregroundStyle(StrandPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !typeSize.phoneStacks { Spacer(minLength: 0) }
        }
        .phoneCard()
        .accessibilityElement(children: .combine)
    }
}

/// A number worth a glance: label, value, what it is compared with, and a small trend (the Mac's detail tile).
struct PhoneTile: View {
    let label: String
    let value: String?
    var unit: String?
    var note: String?
    var noteTint: Color = StrandPalette.textSecondary
    /// Second line under the note: the Health Monitor's verdict or range.
    var details: [String] = []
    var tint: Color?
    var spark: [Double] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Text(label).font(.footnote.weight(.semibold)).foregroundStyle(StrandPalette.textSecondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let tint { Circle().fill(tint).frame(width: 8, height: 8).padding(.top, 4) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value ?? "—").font(.title2.bold().monospacedDigit())
                    .foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                if let unit, value != nil { Text(unit).font(.footnote).foregroundStyle(StrandPalette.textSecondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            if let note { Text(note).font(.caption).foregroundStyle(noteTint).fixedSize(horizontal: false, vertical: true) }
            ForEach(details, id: \.self) {
                Text($0).font(.caption).foregroundStyle(StrandPalette.textTertiary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if spark.count > 1, let tint { WidgetSpark(spark, tint: tint).frame(height: 24).accessibilityHidden(true) }
        }
        .phoneCard(padding: 14, fills: true)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

extension DynamicTypeSize {
    /// Text so large that side-by-side numbers no longer fit: stack them instead of cutting them off.
    var phoneStacks: Bool { self >= .xxxLarge }
}

/// Two tiles per row, or one at very large text sizes. Tiles of a row share the taller one's height.
struct PhoneTiles<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: () -> Content
    var body: some View { PhoneTileLayout(columns: typeSize.phoneStacks ? 1 : 2, spacing: 12) { content() } }
}

private struct PhoneTileLayout: Layout {
    let columns: Int
    let spacing: CGFloat

    private func rows(_ width: CGFloat, _ s: Subviews) -> (cell: CGFloat, heights: [CGFloat]) {
        let cell = (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        return (cell, stride(from: 0, to: s.count, by: columns).map { i in
            s[i..<min(i + columns, s.count)].map { $0.sizeThatFits(.init(width: cell, height: nil)).height }.max() ?? 0
        })
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 360, r = rows(w, subviews)
        return CGSize(width: w, height: r.heights.reduce(0, +) + spacing * CGFloat(max(0, r.heights.count - 1)))
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = rows(b.width, subviews)
        var y = b.minY
        for (row, h) in r.heights.enumerated() {
            for i in row * columns..<min((row + 1) * columns, subviews.count) {
                subviews[i].place(at: CGPoint(x: b.minX + CGFloat(i % columns) * (r.cell + spacing), y: y), proposal: .init(width: r.cell, height: h))
            }
            y += h + spacing
        }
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
