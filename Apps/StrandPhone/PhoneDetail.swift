import SwiftUI
import WhoopStore
import StrandSync
import StrandDesign

/// Recovery / Sleep / Strain detail pages (like the WHOOP app's), built only from static daily summaries the Mac sent:
/// numbers per day, the day's workouts, and averages of earlier days computed on the phone. No samples or curves
/// (owner display rule, 2026-11-27). Missing values show "—", never 0.
/// Same names and order as the Mac's domains.
enum PhoneDetailKind: String, Identifiable, Hashable { case recovery, sleep, strain; var id: String { rawValue } }

struct PhoneDetailView: View {
    let kind: PhoneDetailKind
    let summary: DailySummary
    let history: [DailySummary]
    @Environment(\.dismiss) private var dismiss

    var v: [String: Double] { summary.values }

    var body: some View {
        NavigationStack {
            page(kind)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                // Same day, another domain (Recovery → its night's Sleep): pushed, so Back returns to the same day.
                .navigationDestination(for: PhoneDetailKind.self) { page($0) }
        }
    }

    private func page(_ k: PhoneDetailKind) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch k {
                case .recovery: recovery
                case .sleep: sleep
                case .strain: strain
                }
                Text("Scored on your Mac \(Date(timeIntervalSince1970: TimeInterval(summary.changedAt)).formatted(date: .abbreviated, time: .shortened)).")
                    .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                    .frame(maxWidth: .infinity)
            }
            .padding(16)
        }
        .background(StrandPalette.surfaceBase.ignoresSafeArea())
        .navigationTitle(title(k))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func title(_ k: PhoneDetailKind) -> String {
        let d = ScoreHistory.noon(summary.day).map { $0.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)) } ?? summary.day
        switch k {
        case .recovery: return "Recovery · \(d)"
        case .sleep: return "Sleep · \(d)"
        case .strain: return "Strain · \(d)"
        }
    }

    // MARK: pieces

    func card<C: View>(_ title: String, note: String? = nil, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(StrandFont.overline).tracking(StrandFont.overlineTracking)
                .foregroundStyle(StrandPalette.textTertiary).padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, 14).padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .strandSurface()
            if let note { Text(note).font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary).padding(.leading, 4) }
        }
    }

    func row(_ label: String, _ value: String?) -> some View {
        HStack {
            Text(label).font(.system(size: 14)).foregroundStyle(StrandPalette.textSecondary)
            Spacer()
            Text(value ?? "—").font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    func hm(_ minutes: Double) -> String { PhoneHomeView.hm(minutes) }
    /// Clock time on that day's display clock (`utcOffsetMin` from the Mac); this iPhone's zone for older summaries.
    func time(_ ts: Double, utcOffsetMin: Double? = nil) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        if let m = utcOffsetMin, let z = TimeZone(secondsFromGMT: Int(m) * 60) { style.timeZone = z }
        return Date(timeIntervalSince1970: ts).formatted(style)
    }
}
