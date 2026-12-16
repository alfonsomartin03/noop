import SwiftUI
import StrandDesign

/// Settings: a section list on the left (Strap, Profile, Sync & data, Check-ins, Advanced, About) and one section's
/// reading column on the right. The last section is remembered; a link with an anchor opens the section that holds it.
struct SettingsHub: View {
    @AppStorage("noop.settings.segment") private var raw = SettingsPage.strap.rawValue
    @EnvironmentObject var router: AppRouter
    private var page: SettingsPage { SettingsPage.stored(raw) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings").font(.system(size: 30, weight: .bold)).tracking(-0.4).foregroundStyle(StrandPalette.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, NoopMetrics.screenPadding).padding(.top, 20).padding(.bottom, 8)
            HStack(alignment: .top, spacing: 0) {
                sectionList
                    .frame(width: 180, alignment: .leading)
                    .padding(.leading, NoopMetrics.screenPadding).padding(.top, 8)
                Group {
                    switch page {
                    case .advanced: AdvancedSettings()
                    default: SettingsView(page: page, anchor: SettingsPage.forAnchor(router.location.anchor) == page ? router.location.anchor : nil)
                    }
                }
                .id(page)
                .environment(\.screenEmbedded, true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .onAppear { if let p = SettingsPage.forAnchor(router.location.anchor) { raw = p.rawValue } }
        // A link while Settings is already open (the battery badge from Profile) switches section too.
        .onChange(of: router.location.anchor) { a in if let p = SettingsPage.forAnchor(a) { raw = p.rawValue } }
    }

    private var sectionList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsPage.allCases) { p in
                let on = p == page
                Button { raw = p.rawValue } label: {
                    Label(p.rawValue, systemImage: p.icon)
                        .font(.system(size: 13, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? StrandPalette.accentInk : StrandPalette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).frame(height: 32)
                        .background(on ? StrandPalette.accentMuted : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings sections")
    }
}

/// Advanced: diagnostics and raw-data tools, one switch away from the everyday settings.
private struct AdvancedSettings: View {
    enum Tool: String, CaseIterable { case recovery = "Recovery diagnostics", explorer = "Data explorer" }
    @State private var tool = Tool.recovery
    @Environment(\.navigate) private var navigate

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Tool", selection: $tool) { ForEach(Tool.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.menu).fixedSize().labelsHidden()
                Button { navigate(.live) } label: { Label("Live strap", systemImage: "waveform.path.ecg") }
                    .buttonStyle(.strandSecondary)
                Spacer()
            }
            .padding(.horizontal, NoopMetrics.screenPadding).padding(.bottom, 6)
            switch tool {
            case .recovery: RecoveryDiagnosticsView()
            case .explorer: MetricExplorerView()
            }
        }
    }
}
