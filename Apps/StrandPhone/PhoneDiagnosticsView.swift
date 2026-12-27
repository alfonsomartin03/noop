import CoreBluetooth
import StrandAnalytics
import StrandDesign
import SwiftUI
import UserNotifications
import WhoopStore

/// Diagnostics on its own; Settings pushes `PhoneDiagnosticsView` instead.
struct PhoneDiagnosticsSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            PhoneDiagnosticsView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// What works, what doesn't and why. Only hands the models on: they publish many times a second during a download, and the
/// page behind compares equal then.
struct PhoneDiagnosticsView: View {
    @EnvironmentObject private var sync: PhoneSyncModel
    @EnvironmentObject private var scoring: PhoneScoringModel
    @EnvironmentObject private var collector: PhoneCollector
    @EnvironmentObject private var alarms: AlarmController
    @EnvironmentObject private var profile: ProfileStore

    var body: some View {
        DiagnosticsPage(parts: PhoneParts(sync: sync, scoring: scoring, collector: collector, alarms: alarms, profile: profile)).equatable()
    }
}

/// The app's long-lived parts, as references.
@MainActor
struct PhoneParts: Equatable {
    let sync: PhoneSyncModel
    let scoring: PhoneScoringModel
    let collector: PhoneCollector
    let alarms: AlarmController
    let profile: ProfileStore

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.sync === b.sync && a.scoring === b.scoring && a.collector === b.collector && a.alarms === b.alarms && a.profile === b.profile
    }
}

/// Gathers the snapshot: what is in memory every two seconds, the database's part when something changed or every two minutes.
@MainActor
final class PhoneDiagnosticsModel: ObservableObject {
    @Published private(set) var checks: [PhoneCheck] = []
    @Published private(set) var snapshot = PhoneHealthSnapshot()
    @Published private(set) var events: [DiagEvent] = []
    @Published var note: String?
    @Published private(set) var restarting = false
    let bluetooth = BluetoothProbe()

    /// Read from the database; the rest comes from memory.
    private struct Stored {
        var status: PhoneRawStatus?, storage: PhoneStorage?, pending: OutboxPending?
        var parity: [PhoneHealthSnapshot.Parity]?
        var clockOffset: Double?, clockMeasured: Date?
        var error: String?
    }
    private var stored = Stored()
    private var storedAt = Date.distantPast, storedFor = ""
    private var notices: PhoneHealthSnapshot.Notices?
    private var revision = -1

    func run(_ p: PhoneParts) async {
        // Only when allowed already: asking is for the Strap screen.
        if CBCentralManager.authorization == .allowedAlways { bluetooth.check() }
        while !Task.isCancelled {
            await refresh(p)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    func refresh(_ p: PhoneParts, force: Bool = false) async {
        show(p)   // what memory knows, at once
        let r = await PhoneDiagnostics.shared.revision()
        if r != revision { revision = r; events = await PhoneDiagnostics.shared.events() }
        notices = switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .denied: .denied
        case .notDetermined: .notAsked
        default: .allowed
        }
        let mark = "\(p.scoring.lastRun?.at.timeIntervalSince1970 ?? 0) \(p.sync.lastSync?.timeIntervalSince1970 ?? 0) \(p.sync.busy) \(p.collector.live.historyBusy)"
        if force || mark != storedFor || Date().timeIntervalSince(storedAt) > 120 {
            storedFor = mark; storedAt = Date()
            await read(p)
        }
        show(p)
    }

    /// The store is an actor: none of this runs on the main thread. One failed part leaves the others.
    private func read(_ p: PhoneParts) async {
        var new = Stored()
        do {
            let s = try await p.sync.openStore()
            func part<T>(_ f: () async throws -> T) async -> T? {
                do { return try await f() } catch { new.error = new.error ?? error.localizedDescription; return nil }
            }
            new.pending = await part { try await s.outboxPending() }
            new.storage = await part { try await s.phoneStorage() }
            new.status = await part { try await s.phoneRawStatus(deviceId: PhoneScoringModel.computedId) }
            let from = ScoreHistoryDay.back(PhoneRetention.days - 1)
            new.parity = await part { try await s.scoreParity(deviceId: PhoneScoringModel.computedId, fromDay: from) }?
                .map { .init(day: $0.day, metrics: $0.differences.map(\.key)) }
            if let ms = await part({ try await s.cursor(BLEManager.clockOffsetCursor) }) ?? nil { new.clockOffset = Double(ms) / 1000 }
            if let at = await part({ try await s.cursor(BLEManager.clockMeasuredCursor) }) ?? nil { new.clockMeasured = Date(timeIntervalSince1970: Double(at)) }
        } catch { new.error = error.localizedDescription }
        stored = new
    }

    private func show(_ p: PhoneParts) {
        let live = p.collector.live, last = p.scoring.lastRun
        func date(_ t: Int?) -> Date? { t.flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil } }
        var s = PhoneHealthSnapshot()
        s.collecting = p.collector.active
        s.bluetooth = switch CBCentralManager.authorization {
        case .allowedAlways: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
        s.bluetoothOn = live.connected ? true : bluetooth.on
        s.connected = live.connected; s.ready = live.connected && live.bonded; s.pairingStale = live.pairingStale
        s.needsReboot = live.strapNeedsReboot; s.downloading = live.historyBusy
        s.battery = live.batteryPct
        s.lastDownload = live.lastSyncedAt.map { Date(timeIntervalSince1970: $0) }
        s.newestData = date(stored.status?.newestHR); s.strapNewest = date(live.syncRangeHi)
        s.clockOffset = live.clock?.offset ?? stored.clockOffset
        s.clockMeasured = live.clock.map { Date(timeIntervalSince1970: $0.measuredAt) } ?? stored.clockMeasured
        s.scoring = p.scoring.scoring
        s.lastScored = last?.at; s.scoringSeconds = last?.seconds; s.scoringError = last?.error
        s.openDays = p.scoring.openDays.count
        s.derivedDays = stored.status?.derivedDays; s.baselineNights = stored.status?.baselineNights
        s.profileEntered = p.profile.sleepNeedAge != nil
        s.databaseBytes = stored.storage?.databaseBytes; s.freeBytes = p.sync.freeBytes; s.rowsByTable = stored.status?.rowsByTable
        s.rawFrom = date(stored.status?.rawFloor); s.storageError = stored.error
        s.paired = !p.sync.macs.isEmpty; s.syncing = p.sync.busy
        s.lastSync = p.sync.lastSync; s.syncError = p.sync.syncError ?? p.sync.awayReason; s.macAway = p.sync.macAway
        s.waitingRows = stored.pending?.rows; s.waitingBytes = stored.pending?.estimatedBytes; s.oldestWaiting = date(stored.pending?.oldestTs)
        s.possiblyLost = stored.storage?.possiblyLost.count ?? 0
        s.inventory = PhoneDiagnostics.shared.inventory
        s.parity = stored.parity
        s.algorithmKey = p.scoring.algorithmKey; s.macAlgorithmKey = p.scoring.macAlgorithmKey
        s.notices = notices
        s.alarmsOn = p.alarms.alarms.filter(\.enabled).count
        s.launches = PhoneDiagnostics.shared.launches
        s.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        s.backgroundRefresh = UIApplication.shared.backgroundRefreshStatus == .available
        snapshot = s
        let new = PhoneHealthChecks.all(s)
        if new != checks { checks = new }
    }

    // MARK: Actions. None of them deletes anything.

    func scoreNow(_ p: PhoneParts) {
        note = "Calculating…"
        PhoneDiagnostics.shared.log(.scoring, .info, "asked for from Diagnostics")
        Task {
            await p.scoring.scoreNow()
            note = p.scoring.lastRun?.error == nil ? "Scores are up to date." : "Scoring didn't finish; see below."
            await refresh(p, force: true)
        }
    }

    func syncNow(_ p: PhoneParts) {
        note = "Syncing with your Mac…"
        PhoneDiagnostics.shared.log(.sync, .info, "asked for from Diagnostics")
        Task {
            await p.sync.syncNow()
            note = p.sync.macAway ? "Your Mac can't be reached right now. Your data waits here." : p.sync.syncError == nil ? "Synced." : "The sync didn't finish; see below."
            await refresh(p, force: true)
        }
    }

    func getStrapData(_ p: PhoneParts) {
        guard let ble = p.collector.ble else { return }
        PhoneDiagnostics.shared.log(.strap, .info, "download asked for from Diagnostics")
        // The rate limit of automatic downloads is not for someone who taps.
        if p.collector.live.family == "whoop5" { ble.pullWhoop5History(automatic: true) } else { ble.requestSync(.foreground) }
        note = "Asked your strap for its data."
    }

    func checkBluetooth() {
        bluetooth.check()
        Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            note = "Bluetooth: \(bluetooth.state)"
            PhoneDiagnostics.shared.log(.strap, .info, "Bluetooth checked: \(bluetooth.state)")
        }
    }

    /// Drops the connection and asks for it again. The pairing, the alarms and all data stay.
    func restartLink(_ p: PhoneParts) {
        guard let ble = p.collector.ble, !restarting else { return }
        restarting = true; note = "Reconnecting to your strap…"
        PhoneDiagnostics.shared.log(.strap, .info, "link restart asked for from Diagnostics")
        // Without a connection the strap can't wake NOOP: if the user leaves now, iOS must let this finish.
        let task = UIApplication.shared.beginBackgroundTask(withName: "Reconnect strap")
        ble.disconnect()
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if p.collector.active { ble.connect() }
            for _ in 0..<15 where !p.collector.live.connected { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            note = p.collector.live.connected ? "Connected again." : "Still looking for your strap. Keep it close."
            restarting = false
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
    }

    func report(_ p: PhoneParts) -> PhoneReportFile {
        PhoneReportFile {
            let (s, checks, runs, names) = await MainActor.run {
                self.show(p)
                return (self.snapshot, self.checks, p.scoring.runs.map { r in
                    PhoneDiagnosticReport.Run(at: r.at, seconds: r.seconds, days: r.recomputed.count,
                                              reasons: Dictionary(r.reasons.values.map { ($0, 1) }, uniquingKeysWith: +), failed: r.error)
                }, p.sync.macs.map(\.name) + [p.sync.host, UIDevice.current.name])
            }
            let (app, system) = await MainActor.run { (PhoneFormat.version, "iOS \(UIDevice.current.systemVersion), \(Self.model)") }
            return PhoneDiagnosticReport.text(app: app, system: system, snapshot: s, checks: checks, runs: runs,
                                              events: await PhoneDiagnostics.shared.events(), names: names)
        }
    }

    /// "iPhone17,1": the kind of iPhone, not this one.
    private static var model: String {
        var u = utsname(); uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

/// Day labels counted back from today.
private enum ScoreHistoryDay {
    @MainActor static func back(_ n: Int) -> String {
        let f = DateFormatter(); f.calendar = PhoneDays.cal; f.timeZone = .current; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: PhoneDays.cal.date(byAdding: .day, value: -n, to: Date()) ?? Date())
    }
}

private struct DiagnosticsPage: View, Equatable {
    let parts: PhoneParts
    @StateObject private var model = PhoneDiagnosticsModel()
    @State private var confirmRestart = false

    nonisolated static func == (a: Self, b: Self) -> Bool { a.parts == b.parts }

    var body: some View {
        let checks = model.checks, bad = checks.filter { $0.status >= .attention }.sorted { $0.status > $1.status }
        List {
            Section { verdict(checks) }
            if !bad.isEmpty { Section("Look at these first") { ForEach(bad) { CheckRow(check: $0, open: true) } } }
            actions
            Section {
                NavigationLink { CheckList(model: model, parts: parts) } label: { LabeledContent("All checks", value: "\(checks.filter { $0.status == .ok }.count) of \(checks.count) fine") }
                NavigationLink { EventLog(model: model) } label: { LabeledContent("Event log", value: model.events.count.formatted()) }
                ShareLink(item: model.report(parts), preview: SharePreview("NOOP diagnostics", image: Image(systemName: "stethoscope"))) {
                    Label("Share report", systemImage: "square.and.arrow.up")
                }
            } header: { Text("Details") } footer: {
                Text("The report is a text file that is made when you share it and goes only where you send it. It contains: \(PhoneDiagnosticReport.contents)")
            }
        }
        .navigationTitle("Diagnostics").navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh(parts, force: true) }
        .task { await model.run(parts) }
    }

    private func verdict(_ checks: [PhoneCheck]) -> some View {
        let v = PhoneHealthChecks.verdict(checks)
        return HStack(spacing: 14) {
            Image(systemName: v.status.symbol).font(.largeTitle).foregroundStyle(v.status.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(v.title).font(.title3.bold())
                Text(v.detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private var actions: some View {
        let s = model.snapshot
        return Section {
            Button("Score now") { model.scoreNow(parts) }.disabled(s.scoring)
            Button("Sync now") { model.syncNow(parts) }.disabled(!s.paired || s.syncing)
            Button("Get strap data") { model.getStrapData(parts) }.disabled(!s.ready || s.downloading)
            Button("Check Bluetooth") { model.checkBluetooth() }
            Button("Restart strap link") { confirmRestart = true }.disabled(!s.collecting || model.restarting)
                .confirmationDialog("Restart the strap link?", isPresented: $confirmRestart, titleVisibility: .visible) {
                    Button("Restart") { model.restartLink(parts) }
                } message: {
                    Text("The strap disconnects for a few seconds, and a download under way starts again. Don't do this when an alarm is about to ring. No data is lost.")
                }
        } header: { Text("Try something") } footer: {
            Text(model.note ?? "None of these deletes data.")
        }
    }
}

/// Every check by area, fine or not, with the numbers behind them.
private struct CheckList: View {
    @ObservedObject var model: PhoneDiagnosticsModel
    let parts: PhoneParts

    var body: some View {
        List {
            ForEach(PhoneCheck.Section.allCases, id: \.self) { section in
                Section(section.rawValue) {
                    ForEach(model.checks.filter { $0.section == section }) { CheckRow(check: $0, open: false) }
                    if section == .scoring, !parts.scoring.runs.isEmpty {
                        NavigationLink("Recent runs") { RunList(runs: parts.scoring.runs) }
                    }
                    if section == .storage, let rows = model.snapshot.rowsByTable, !rows.isEmpty {
                        NavigationLink("Records on this iPhone") { RowCounts(rows: rows) }
                    }
                }
            }
        }
        .navigationTitle("All checks").navigationBarTitleDisplayMode(.inline)
        .task { await model.run(parts) }   // the page behind stops its own while covered
    }
}

extension PhoneCheck.Status {
    var symbol: String { ["checkmark.circle.fill", "questionmark.circle", "exclamationmark.circle.fill", "xmark.octagon.fill"][rawValue] }
    var tint: Color {
        switch self {
        case .ok: return StrandPalette.statusPositiveInk
        case .unknown: return StrandPalette.textTertiary
        case .attention: return StrandPalette.statusWarningInk
        case .problem: return StrandPalette.statusCriticalInk
        }
    }
}

private struct CheckRow: View {
    let check: PhoneCheck
    /// The list at the top also says what to do.
    let open: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: check.status.symbol).foregroundStyle(check.status.tint).accessibilityLabel(check.status.word)
            VStack(alignment: .leading, spacing: 3) {
                Text(check.title).font(.subheadline.weight(.semibold))
                Text(check.detail).font(.footnote).foregroundStyle(.secondary)
                if let fix = check.fix, open || check.status == .unknown {
                    // The buttons a fix names are on the first page.
                    Text(open ? fix : fix.replacingOccurrences(of: " below.", with: " in Diagnostics.")).font(.footnote)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct RunList: View {
    let runs: [PhoneScoringModel.Run]
    var body: some View {
        List(Array(runs.enumerated()), id: \.offset) { _, r in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(PhoneHealthChecks.stamp(r.at)).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(PhoneHealthChecks.duration(r.seconds)).font(.footnote).foregroundStyle(.secondary)
                }
                if let e = r.error { Text(PhoneDiagnostics.clean(e)).font(.footnote).foregroundStyle(StrandPalette.statusCriticalInk) }
                else { Text(r.recomputed.isEmpty ? "Nothing had changed." : "Calculated \(r.recomputed.map(PhoneFormat.dayTitle).joined(separator: ", ")).").font(.footnote).foregroundStyle(.secondary) }
                let why = Set(r.reasons.values).map(Self.reason).sorted()
                if !why.isEmpty { Text("Because of \(why.joined(separator: ", ")).").font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Recent runs")
    }

    static func reason(_ r: String) -> String {
        switch RecomputeReason(rawValue: r) {
        case .notScored: return "a new day"
        case .algorithm: return "an app update"
        case .range: return "a changed day boundary"
        case .input: return "new strap data"
        case .knownSessions: return "changed workouts or sleep corrections"
        case .config: return "a changed profile"
        case .baselines: return "changed earlier nights"
        case nil: return r
        }
    }
}

private struct RowCounts: View {
    let rows: [String: Int]
    var body: some View {
        List(rows.sorted { $0.value > $1.value }, id: \.key) { LabeledContent($0.key, value: $0.value.formatted()) }
            .navigationTitle("Records")
    }
}

private struct EventLog: View {
    @ObservedObject var model: PhoneDiagnosticsModel
    @State private var area: DiagEvent.Area?
    @State private var level: DiagEvent.Level?
    @State private var search = ""
    @State private var shown = 200

    var body: some View {
        let all = model.events.filter { e in
            (area == nil || e.area == area) && (level == nil || e.level == level || (level == .warning && e.level == .error))
                && (search.isEmpty || e.text.localizedCaseInsensitiveContains(search))
        }.sorted { ($0.latest, $0.id) > ($1.latest, $1.id) }
        List {
            Section {
                Picker("Area", selection: $area) {
                    Text("All").tag(DiagEvent.Area?.none)
                    ForEach(DiagEvent.Area.allCases, id: \.self) { Text($0.word).tag(DiagEvent.Area?.some($0)) }
                }
                Picker("Show", selection: $level) {
                    Text("Everything").tag(DiagEvent.Level?.none)
                    Text("Warnings and errors").tag(DiagEvent.Level?.some(.warning))
                    Text("Errors").tag(DiagEvent.Level?.some(.error))
                }
            }
            Section {
                ForEach(all.prefix(shown)) { EventRow(event: $0) }
                if all.isEmpty { Text(model.events.isEmpty ? "Nothing recorded yet." : "No matches.").foregroundStyle(.secondary) }
                if all.count > shown { Button("Show more") { shown += 500 } }
            }
        }
        .searchable(text: $search, prompt: "Search events")
        .navigationTitle("Event log")
        .onChange(of: area) { shown = 200 }.onChange(of: level) { shown = 200 }.onChange(of: search) { shown = 200 }
    }
}

private struct EventRow: View {
    let event: DiagEvent
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if event.level != .info {
                    let s: PhoneCheck.Status = event.level == .error ? .problem : .attention
                    Image(systemName: s.symbol).foregroundStyle(s.tint).accessibilityLabel(event.level == .error ? "Error" : "Warning")
                }
                Text(event.area.word)
                Text(event.latest.formatted(.dateTime.month(.abbreviated).day().hour().minute().second()))
                if event.count > 1 { Text("\(event.count) times") }
            }
            .font(.caption).foregroundStyle(.secondary)
            Text(event.text).font(.footnote).textSelection(.enabled)
        }
    }
}

private extension DiagEvent.Area {
    var word: String {
        switch self {
        case .app: "App"
        case .strap: "Strap"
        case .scoring: "Scoring"
        case .sync: "Sync"
        case .storage: "Storage"
        case .alarm: "Alarms"
        }
    }
}

/// Bluetooth's own answer, independent of the strap link. Creates a central only when asked, so the permission prompt
/// appears on a tap, never at launch. Never scans.
@MainActor
final class BluetoothProbe: NSObject, ObservableObject, CBCentralManagerDelegate {
    @Published var state = "Not checked"
    /// nil = not known.
    @Published private(set) var on: Bool?
    private var central: CBCentralManager?

    func check() {
        guard !PhoneOffline.on else { state = "Off in the demo"; return }
        // No system alert: the page says that Bluetooth is off.
        if central == nil { central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false]) } else { update() }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in self.update() }
    }

    private func update() {
        let was = on
        switch central?.state {
        case .poweredOn: state = "Ready"; on = true
        case .poweredOff: state = "Off"; on = false
        case .unauthorized: state = "Not allowed"; on = nil
        case .unsupported: state = "Unsupported"; on = nil
        case .resetting: state = "Resetting"; on = nil
        default: state = "Unknown"; on = nil
        }
        if let was, let on, was != on { PhoneDiagnostics.shared.log(.strap, on ? .info : .warning, "Bluetooth turned \(on ? "on" : "off")") }
    }
}
