import StrandAnalytics
import StrandDesign
import SwiftUI

// The day's heart rate with the activation strip under it on one time axis, as on the Mac's Today page. Touch reads a
// moment instead of hover.

enum PhoneActivation {
    static let order: [DayTimeAxis.SpanKind] = [.observed(.sleep), .observed(.low), .observed(.moderate), .observed(.high),
                                                .observed(.exercise), .missing, .upcoming]

    /// Every state a day can show; only today has time still to come.
    static func kinds(today: Bool) -> [DayTimeAxis.SpanKind] { order.filter { today || $0 != .upcoming } }

    static func color(_ k: DayTimeAxis.SpanKind) -> Color {
        switch k {
        case .observed(.sleep): return StrandPalette.sleepDeep
        case .observed(.low): return StrandPalette.statusPositive
        case .observed(.moderate): return StrandPalette.metricAmber
        case .observed(.high): return StrandPalette.statusCritical
        case .observed(.exercise): return StrandPalette.accent
        case .observed(.noData), .missing: return StrandPalette.surfaceInset
        case .upcoming: return .clear
        }
    }

    static func label(_ k: DayTimeAxis.SpanKind) -> String {
        switch k {
        case .observed(let l): return l.label
        case .missing: return HRActivation.Level.noData.label
        case .upcoming: return "Upcoming"
        }
    }

    static func draw(_ k: DayTimeAxis.SpanKind, in r: CGRect, _ ctx: GraphicsContext) {
        switch k {
        case .upcoming:
            ctx.stroke(Path(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 3), with: .color(StrandPalette.hairlineStrong),
                       style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        case .missing, .observed(.noData):
            // Hatched, so missing time never reads as a state.
            ctx.fill(Path(r), with: .color(StrandPalette.surfaceInset))
            var hatch = Path(), c = ctx
            for x in stride(from: r.minX - r.height, to: r.maxX, by: 4) {
                hatch.move(to: CGPoint(x: x, y: r.maxY)); hatch.addLine(to: CGPoint(x: x + r.height, y: r.minY))
            }
            c.clip(to: Path(r))
            c.stroke(hatch, with: .color(StrandPalette.textTertiary.opacity(0.45)), lineWidth: 1)
        case .observed:
            ctx.fill(Path(r), with: .color(color(k)))
        }
    }
}

struct PhoneActivationStrip: View {
    let axis: DayTimeAxis
    let spans: [DayTimeAxis.Span]
    var height: CGFloat = 14

    var body: some View {
        Canvas { ctx, size in
            for s in spans {
                let x0 = axis.fraction(s.start) * size.width, x1 = axis.fraction(s.end) * size.width
                PhoneActivation.draw(s.kind, in: CGRect(x: x0, y: 0, width: max(x1 - x0, 0.5), height: size.height), ctx)
                if s.kind == .observed(.exercise), x1 - x0 >= height {
                    ctx.draw(Text(Image(systemName: "figure.run")).font(.system(size: height * 0.62, weight: .bold)).foregroundColor(.white),
                             at: CGPoint(x: (x0 + x1) / 2, y: size.height / 2))
                }
            }
        }
        .frame(height: height)
        .background(StrandPalette.surfaceInset.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: height > 16 ? 8 : 4, style: .continuous))
    }
}

/// Clock labels at their true places on the axis.
struct PhoneAxisLabels: View {
    let axis: DayTimeAxis
    var body: some View {
        GeometryReader { g in
            ForEach(axis.ticks(zones: .shared), id: \.self) { t in
                Text(Self.label(t, ZoneTimeline.shared.displayZone(at: t == axis.end ? t - 1 : t)))
                    .font(.caption2.monospacedDigit()).foregroundStyle(StrandPalette.textTertiary).fixedSize()
                    .position(x: min(max(axis.fraction(t) * g.size.width, 16), g.size.width - 16), y: g.size.height / 2)
            }
        }
        .frame(height: 14).dynamicTypeSize(...DynamicTypeSize.xxLarge).accessibilityHidden(true)
    }

    private static func label(_ ts: Int, _ zone: TimeZone) -> String {
        var s = Date.FormatStyle.dateTime.hour(); s.timeZone = zone
        return Date(timeIntervalSince1970: TimeInterval(ts)).formatted(s)
    }
}

/// Swatch and words for every state the strip can show.
struct PhoneActivationLegend: View {
    var kinds = PhoneActivation.order
    /// Seconds per state, when the legend also carries totals.
    var totals: [HRActivation.Level: Int]?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(kinds, id: \.self) { k in
                HStack(spacing: 6) {
                    Canvas { ctx, size in PhoneActivation.draw(k, in: CGRect(origin: .zero, size: size), ctx) }
                        .frame(width: 11, height: 11).clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    Text(PhoneActivation.label(k)).foregroundStyle(StrandPalette.textSecondary)
                    if let t = total(k) { Text(PhoneFormat.hm(Double(t) / 60)).monospacedDigit().foregroundStyle(StrandPalette.textPrimary) }
                }
                .font(.caption)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func total(_ k: DayTimeAxis.SpanKind) -> Int? {
        guard let totals else { return nil }
        switch k {
        case .observed(let l): return totals[l] ?? 0
        case .missing: return totals[.noData] ?? 0
        case .upcoming: return nil
        }
    }
}

/// The heart-rate curve on the real length of the day, with sleep and workouts shaded behind it and the strip below.
struct PhoneHeartRateChart: View {
    let facts: PhoneDayFacts
    let now: Date
    var height: CGFloat = 150
    /// Only this span (a workout), instead of the whole day.
    var span: (from: Int, to: Int)?
    /// The activation strip under a day's curve.
    var showsStrip = true
    @State private var x: CGFloat?

    private static let gradient = Gradient(colors: [StrandPalette.metricCyan, StrandPalette.metricRose, StrandPalette.statusCritical])
    private static let strip: CGFloat = 14, gap: CGFloat = 6

    var body: some View {
        let axis = span.map { DayTimeAxis(start: $0.from, end: $0.to, now: $0.to) } ?? facts.axis(now: now)
        let runs = span == nil ? facts.runs : facts.runs.map { $0.filter { $0.ts >= axis.start && $0.ts <= axis.end } }.filter { !$0.isEmpty }
        let spans = span == nil ? facts.activation.map(axis.activationSpans) : nil
        let all = runs.joined().map(\.bpm)
        let lo = (all.min() ?? 44) - 4, hi = max((all.max() ?? 116) + 4, lo + 30)
        VStack(spacing: Self.gap) {
            VStack(spacing: Self.gap) {
                plot(axis, runs, lo, hi).frame(height: height)
                if span == nil, showsStrip { PhoneActivationStrip(axis: axis, spans: spans ?? [], height: Self.strip) }
            }
            .overlay { reader(axis, runs, spans, lo, hi) }
            if span == nil { PhoneAxisLabels(axis: axis) } else { ends(axis) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(span == nil ? "Heart rate, \(PhoneFormat.dayTitle(facts.day))" : "Heart rate during the workout")
        .accessibilityValue(spoken(runs, spans))
    }

    private func ends(_ axis: DayTimeAxis) -> some View {
        HStack { Text(ZoneTimeline.shared.clock(axis.start)); Spacer(); Text(ZoneTimeline.shared.clock(axis.end)) }
            .font(.caption2.monospacedDigit()).foregroundStyle(StrandPalette.textTertiary)
    }

    private func plot(_ axis: DayTimeAxis, _ runs: [[DayTimeAxis.Point]], _ lo: Double, _ hi: Double) -> some View {
        let ticks = span == nil ? axis.ticks(zones: .shared).dropFirst().dropLast() : []
        return Canvas { ctx, size in
            let w = size.width, h = size.height
            func px(_ ts: Int) -> CGFloat { axis.fraction(ts) * w }
            func py(_ v: Double) -> CGFloat { h - (v - lo) / (hi - lo) * h }
            if span == nil {
                for (list, color) in [(facts.sleepSpans, StrandPalette.sleepDeep), (facts.workoutSpans, StrandPalette.accent)] {
                    for s in list where s.1 > axis.start && s.0 < axis.end {
                        ctx.fill(Path(CGRect(x: px(s.0), y: 0, width: max(2, px(s.1) - px(s.0)), height: h)), with: .color(color.opacity(0.13)))
                    }
                }
                // Time still to come is a quiet panel, never missing or calm.
                if axis.hasUpcoming {
                    ctx.fill(Path(roundedRect: CGRect(x: px(axis.cutoff), y: 0, width: w - px(axis.cutoff), height: h), cornerRadius: 6),
                             with: .color(StrandPalette.surfaceInset.opacity(0.55)))
                }
            }
            for t in ticks {
                var p = Path(); p.move(to: CGPoint(x: px(t), y: 0)); p.addLine(to: CGPoint(x: px(t), y: h))
                ctx.stroke(p, with: .color(StrandPalette.hairline), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
            var base = Path(); base.move(to: CGPoint(x: 0, y: h - 0.5)); base.addLine(to: CGPoint(x: w, y: h - 0.5))
            ctx.stroke(base, with: .color(StrandPalette.hairline), lineWidth: 1)
            let shade = GraphicsContext.Shading.linearGradient(Self.gradient, startPoint: CGPoint(x: 0, y: h), endPoint: .zero)
            for run in runs {
                guard let first = run.first, let last = run.last else { continue }
                if run.count == 1 {
                    ctx.fill(Path(ellipseIn: CGRect(x: px(first.ts) - 2, y: py(first.bpm) - 2, width: 4, height: 4)), with: shade)
                    continue
                }
                var line = Path()
                line.addLines(run.map { CGPoint(x: px($0.ts), y: py($0.bpm)) })
                var area = line
                area.addLine(to: CGPoint(x: px(last.ts), y: h)); area.addLine(to: CGPoint(x: px(first.ts), y: h)); area.closeSubpath()
                var a = ctx; a.opacity = 0.16
                a.fill(area, with: shade)
                ctx.stroke(line, with: shade, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if span == nil, axis.hasUpcoming, axis.cutoff > axis.start {
                var p = Path(); p.move(to: CGPoint(x: px(axis.cutoff), y: 0)); p.addLine(to: CGPoint(x: px(axis.cutoff), y: h))
                ctx.stroke(p, with: .color(StrandPalette.textTertiary), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
        }
        .overlay {
            if runs.isEmpty {
                VStack(spacing: 4) {
                    Image(systemName: "heart.slash").foregroundStyle(StrandPalette.textTertiary)
                    Text(span == nil ? "No heart-rate readings for this day yet" : "No heart-rate readings for this session")
                        .font(.footnote).foregroundStyle(StrandPalette.textSecondary).multilineTextAlignment(.center)
                }
                .padding(8)
            }
        }
    }

    private func reader(_ axis: DayTimeAxis, _ runs: [[DayTimeAxis.Point]], _ spans: [DayTimeAxis.Span]?, _ lo: Double, _ hi: Double) -> some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle())
                    .modifier(TouchScrub(enabled: !runs.isEmpty) { p in x = p.map { min(max($0.x, 0), g.size.width) } })
                if let x, g.size.width > 0 {
                    let ts = axis.timestamp(atFraction: x / g.size.width), point = DayTimeAxis.nearest(ts, in: runs)
                    let state = spans.flatMap { DayTimeAxis.span(at: ts, in: $0) }
                    Rectangle().fill(StrandPalette.textTertiary.opacity(0.7)).frame(width: 1, height: g.size.height)
                        .position(x: x, y: g.size.height / 2).allowsHitTesting(false)
                    if let point {
                        Circle().fill(StrandPalette.textPrimary).frame(width: 8, height: 8)
                            .overlay(Circle().stroke(StrandPalette.surfaceRaised, lineWidth: 1.5))
                            .position(x: axis.fraction(point.ts) * g.size.width, y: height - (point.bpm - lo) / (hi - lo) * height)
                            .allowsHitTesting(false)
                    }
                    ChartTooltip(value: point.map { "\(Int($0.bpm.rounded())) bpm" } ?? (ts >= axis.cutoff ? "Upcoming" : "No reading"),
                                 label: ZoneTimeline.shared.clock(point?.ts ?? ts)
                                    + (state.map { $0.kind == .upcoming ? "" : " · \(PhoneActivation.label($0.kind))" } ?? ""),
                                 accent: state.flatMap { $0.kind == .missing || $0.kind == .upcoming ? nil : PhoneActivation.color($0.kind) })
                        .position(ChartTooltipPlacement.position(anchor: CGPoint(x: x, y: 14), tooltipSize: CGSize(width: 190, height: 40), in: g.size))
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func spoken(_ runs: [[DayTimeAxis.Point]], _ spans: [DayTimeAxis.Span]?) -> String {
        guard let f = runs.first?.first, let l = runs.last?.last, let lo = runs.joined().map(\.bpm).min(), let hi = runs.joined().map(\.bpm).max()
        else { return "No heart-rate readings" }
        let clock = { ZoneTimeline.shared.clock($0) }, gaps = runs.count - 1
        var out = "\(Int(lo.rounded())) to \(Int(hi.rounded())) beats per minute from \(clock(f.ts)) to \(clock(l.ts))"
        if gaps > 0 { out += ", with \(gaps) gap\(gaps == 1 ? "" : "s")" }
        for s in spans ?? [] where s.kind == .observed(.sleep) || s.kind == .observed(.exercise) {
            out += ". \(PhoneActivation.label(s.kind)) \(clock(s.start)) to \(clock(s.end))"
        }
        return out
    }
}

/// The day's heart rate: average, low, peak and the curve. Strain adds the activation strip and what the numbers mean; Today
/// links there.
struct PhoneHeartRateCard: View {
    let facts: PhoneDayFacts
    var usualResting: Double?
    /// Today's short form: no strip or explanations; the title opens Strain and, on today, a button opens the live page.
    var links: (strain: () -> Void, live: () -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var profile: ProfileStore

    private var isToday: Bool { facts.day == PhoneDays.today }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                if let links {
                    Button(action: links.strain) {
                        PhoneCardHeader(title: "Heart rate", symbol: "heart.fill", tint: StrandPalette.metricRose, opens: true, chevronByTitle: true)
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(PhonePressStyle()).accessibilityHint("Opens Strain")
                    if isToday { live(links.live) }
                } else {
                    PhoneCardHeader(title: "Heart rate", symbol: "heart.fill", tint: StrandPalette.metricRose)
                }
            }
            .padding(.vertical, links == nil ? 0 : -8)
            numbers
            // The now line and upcoming time follow the clock on today.
            if isToday {
                TimelineView(.everyMinute) { PhoneHeartRateChart(facts: facts, now: $0.date, showsStrip: links == nil) }
            } else {
                PhoneHeartRateChart(facts: facts, now: Date(timeIntervalSince1970: TimeInterval(facts.to)), showsStrip: links == nil)
            }
            if links != nil {
                // Only what the curve's shading marks.
                let marks: [DayTimeAxis.SpanKind] = (facts.sleepSpans.isEmpty ? [] : [.observed(.sleep)]) + (facts.workoutSpans.isEmpty ? [] : [.observed(.exercise)])
                if !marks.isEmpty { PhoneActivationLegend(kinds: marks) }
            } else {
                if facts.activation == nil {
                    Text("Activation appears after one scored night, once your resting heart rate is known.")
                        .font(.caption).foregroundStyle(StrandPalette.textTertiary)
                } else {
                    PhoneActivationLegend(kinds: PhoneActivation.kinds(today: isToday))
                }
                lines
            }
        }
        .phoneCard()
    }

    private func live(_ open: @escaping () -> Void) -> some View {
        Button(action: open) {
            Label("Live", systemImage: "dot.radiowaves.left.and.right").font(.footnote.weight(.semibold))
                .foregroundStyle(StrandPalette.ink(StrandPalette.metricRose))
                .padding(.horizontal, 12).frame(minHeight: 32).background(StrandPalette.metricRose.opacity(0.14), in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityHint("Shows live heart rate")
    }

    private var numbers: some View {
        let v = facts.values
        let layout = typeSize.phoneStacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return layout {
            number(isToday ? "Average so far" : "Average", v["avgHr"], nil, StrandPalette.textPrimary)
            number("Low", v["minHr"] ?? facts.low?.bpm, facts.low?.ts, StrandPalette.ink(StrandPalette.metricCyan))
            number("Peak", v["maxHr"] ?? facts.peak?.bpm, facts.peak?.ts, StrandPalette.statusCriticalInk)
        }
    }

    private func number(_ label: String, _ value: Double?, _ ts: Int?, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(StrandPalette.textSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value.map(PhoneFormat.whole) ?? "—").font(.title2.bold().monospacedDigit())
                    .foregroundStyle(value == nil ? StrandPalette.textTertiary : tint)
                if value != nil { Text("bpm").font(.caption).foregroundStyle(StrandPalette.textTertiary) }
            }
            if let ts, value != nil { Text(ZoneTimeline.shared.clock(ts)).font(.caption.monospacedDigit()).foregroundStyle(StrandPalette.textTertiary) }
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var lines: some View {
        let v = facts.values
        if v["restingHr"] != nil || v["maxHr"] != nil {
            VStack(alignment: .leading, spacing: 9) {
                Divider()
                if let r = v["restingHr"] {
                    let d = usualResting.map { r - $0 }
                    line("moon.zzz.fill", StrandPalette.lavenderInk, "Resting \(PhoneFormat.whole(r)) bpm" + (d.map {
                        abs($0) < 1 ? ", in line with your 30-day average."
                            : ", \(Int(abs($0).rounded())) bpm \($0 < 0 ? "below" : "above") your 30-day average."
                    } ?? "."))
                }
                if let p = v["maxHr"] {
                    line("bolt.heart.fill", StrandPalette.statusCriticalInk, "Peak reached \(PhoneFormat.whole(p / Double(max(profile.hrMax, 1)) * 100)) % of your max (\(profile.hrMax) bpm).")
                }
                if let z = v["zone3Min"], let y = v["zone4Min"], let x = v["zone5Min"] {
                    line("flame.fill", StrandPalette.statusWarningInk, x + y + z >= 1 ? "\(PhoneFormat.hm(x + y + z)) in Zone 3 or higher." : "No time in Zone 3 or higher.")
                }
            }
        }
    }

    private func line(_ symbol: String, _ tint: Color, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: symbol).font(.caption.bold()).foregroundStyle(tint).frame(width: 20)
            Text(text).font(.footnote).foregroundStyle(StrandPalette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
