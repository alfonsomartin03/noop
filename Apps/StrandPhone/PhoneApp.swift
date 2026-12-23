import SwiftUI
import CoreBluetooth
import Network
import WhoopProtocol
import WhoopStore
import StrandAnalytics
import StrandSync
import StrandDesign

/// NOOP iPhone app (#76–#79): pairs with the user's Mac, sends whatever the outbox holds, and shows the scores the Mac
/// sends back (cached for offline). It collects from the strap only after the user taps Collect (#78).
@main
struct PhoneApp: App {
    @StateObject private var sync = PhoneSyncModel()
    @StateObject private var collector = PhoneCollector()
    var body: some Scene {
        WindowGroup {
            PhoneHomeView().environmentObject(sync).environmentObject(collector)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                    ZoneTimeline.companion.refreshFromSystem()
                }
                .onAppear {
                    collector.onDataSaved = { sync.loadSoon() }
                    // After each strap download, hand the data to the Mac if one is paired (and reachable).
                    collector.onDownloadFinished = { Task { if !sync.macs.isEmpty { await sync.syncNow() } } }
                }
        }
    }
}

@MainActor
final class PhoneSyncModel: ObservableObject {
    @AppStorage("noop.sync.macHost") var host = ""
    @AppStorage("noop.sync.macPort") var port = Int(MacSyncListener.defaultPort)
    @Published var macs: [TrustedPeer] = []
    @Published var busy = false
    @Published var message: String?
    @Published var scores: [DailySummary] = []
    @Published var pending = OutboxPending(batches: 0, rows: 0, oldestTs: nil)
    /// Last pass in which everything was sent and scores were fetched; kept across launches.
    @Published var lastSync: Date? { didSet { UserDefaults.standard.set(lastSync, forKey: Self.lastSyncKey) } }
    /// Why the latest pass did not finish; nil after a good one.
    @Published var syncError: String?
    static let lastSyncKey = "noop.sync.lastSyncAt"
    private var syncAgain = false
    @Published var storage: PhoneStorage?
    /// Free space on the phone (bytes), for the low-space warning.
    @Published var freeBytes: Int64?
    static let lowSpaceBytes: Int64 = 500_000_000
    /// Set while pairing: the code to compare with the Mac's screen.
    @Published var pairingCode: String?
    private var decision: CheckedContinuation<Bool, Never>?

    let trust = KeychainTrustStore()
    private var store: WhoopStore?
    private var client: PhoneSyncClient?

    init() {
        ZoneTimeline.companion.startTracking()   // where the wearer is, for the Mac to date their days
        macs = (try? trust.peers()) ?? []
        lastSync = UserDefaults.standard.object(forKey: Self.lastSyncKey) as? Date
    }

    private var loadScheduled = false
    /// A download saves many chunks a second: refresh the status at most every two seconds.
    func loadSoon() {
        guard !loadScheduled else { return }
        loadScheduled = true
        Task { try? await Task.sleep(nanoseconds: 2_000_000_000); loadScheduled = false; await load() }
    }

    func load() async {
        do {
            let s = try await openStore()
            scores = try await s.cachedSummaries().reversed()
            pending = try await s.outboxPending()
            storage = try await s.phoneStorage()
            freeBytes = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        } catch { syncError = "Could not open local storage: \(error.localizedDescription)" }
    }

    func pair() async {
        guard let c = makeClient() else { return }
        busy = true; defer { busy = false }
        syncError = nil
        do {
            let mac = try await c.pair(phoneName: UIDevice.current.name) { code in await self.ask(code) }
            macs = (try? trust.peers()) ?? []
            message = "Paired with \(mac.name)."
            syncError = nil
        } catch {
            message = "Pairing didn't finish. Turn on “Pair iPhone” on the Mac and try again. (\(ChannelError.describe(error)))"
        }
        pairingCode = nil
    }

    func syncNow() async {
        // One pass at a time. Data saved meanwhile (a download that just finished) goes in the next one.
        guard !busy else { syncAgain = true; return }
        repeat { syncAgain = false; await syncPass() } while syncAgain && syncError == nil
    }

    private func syncPass() async {
        guard let c = makeClient() else { syncError = message; return }
        busy = true; defer { busy = false }
        do {
            let s = try await openStore()
            try await UndecodedForwarder.forward(into: s)
            let outbox = PhoneOutbox(store: s)
            let r = try await outbox.sync(over: c)
            if r.stoppedAt != nil {
                syncError = "Couldn't send everything; it stays on this iPhone (\(r.stopReason ?? "no reply"))"
            }
            // Scores are worth fetching even when an upload was refused, unless the Mac can't be reached at all.
            ZoneTimeline.companion.refreshFromSystem()
            let zones = ZoneTimeline.companion.snapshot.suffix(200).map { ZoneSighting(since: $0.since, id: $0.id) }
            let changed = try await c.refreshScores(into: s, zones: zones)
            if r.stoppedAt == nil {
                syncError = nil
                lastSync = Date()
                message = r.requeued > 0
                    ? "Your Mac's archive was restored or replaced; \(r.requeued) batch\(r.requeued == 1 ? " was" : "es were") sent again."
                    : "Up to date. \(changed) day\(changed == 1 ? "" : "s") updated."
            } else {
                message = syncError
            }
            // Free space held by data the Mac confirmed more than two days ago (#81). Not a sync failure if it can't.
            do { try await outbox.cleanUp() } catch { message = "Sent, but old data couldn't be deleted yet (\(error.localizedDescription))" }
        } catch let error as ChannelError {
            fail("Couldn't reach your Mac. Is NOOP open with “Receive from iPhone” on? (\(ChannelError.describe(error)))")
        } catch let error as NWError {
            fail("Couldn't reach your Mac. Is NOOP open with “Receive from iPhone” on? (\(error.localizedDescription))")
        } catch {
            fail("Sync stopped: \(error.localizedDescription)")
        }
        c.disconnect()
        await load()
    }

    /// Pairing messages must not hide behind an older sync error.
    var notice: String? { syncError ?? message }

    private func fail(_ text: String) { syncError = text; message = text }

    func forget(_ mac: TrustedPeer) {
        try? trust.revoke(publicKey: mac.publicKey)
        macs = (try? trust.peers()) ?? []
    }

    func answer(_ match: Bool) { pairingCode = nil; decision?.resume(returning: match); decision = nil }

    private func ask(_ code: String) async -> Bool {
        pairingCode = code
        return await withCheckedContinuation { decision = $0 }
    }

    private func makeClient() -> PhoneSyncClient? {
        let h = host.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty, let p = UInt16(exactly: port) else { message = "Enter your Mac's address first."; return nil }
        do {
            let id = try trust.identity()
            return PhoneSyncClient(identity: id, trust: trust) { try await NWByteStream.connect(host: h, port: p) }
        } catch { message = "Keychain unavailable: \(error.localizedDescription)"; return nil }
    }

    /// Strap data and scores stay on this iPhone and the Mac: no iCloud or Finder backup. It also keeps a restored iPhone
    /// from resuming an old outbox, whose batch numbers the Mac has already seen with other contents.
    static func excludeFromBackup() {
        guard var dir = try? URL(fileURLWithPath: StorePaths.defaultDatabasePath()).deletingLastPathComponent() else { return }
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        try? dir.setResourceValues(v)
    }

    private func openStore() async throws -> WhoopStore {
        if let store { return store }
        Self.excludeFromBackup()
        // The same file the strap collector writes (StorePaths); it is this phone's outbox.
        let s = try await WhoopStore(path: try StorePaths.defaultDatabasePath())
        store = s
        return s
    }
}

struct PhoneHomeView: View {
    @EnvironmentObject var sync: PhoneSyncModel
    @EnvironmentObject var collector: PhoneCollector
    @State private var selectedDay: String?
    @State private var showSettings = false
    @State private var confirmCollect = false
    @State private var showHistory = false
    @State private var detail: PhoneDetailKind?

    private var byDay: [String: DailySummary] { Dictionary(sync.scores.map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a }) }
    private var activeDay: String { selectedDay ?? sync.scores.first?.day ?? PhoneWeekStrip.string(Date()) }
    private var active: DailySummary? { byDay[activeDay] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                // A paired, idle phone needs no sync card: its status moves under the scores (pull down still syncs).
                if syncNeedsAttention { syncStrip }
                strapStrip
                PhoneWeekStrip(activeDay: activeDay, byDay: byDay) { selectedDay = $0 }
                if sync.scores.isEmpty {
                    StrandNotice(symbol: "sparkles", title: "No scores yet",
                                 message: sync.macs.isEmpty ? "Pair with your Mac to see the scores it calculates."
                                                            : "They appear here after your Mac has scored a day. Pull down to sync.")
                } else {
                    if let n = dayNote {
                        Text(n).font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                    }
                    recoveryCard
                    sleepCard
                    strainCard
                    if let a = active {
                        Text("Scored on your Mac \(Date(timeIntervalSince1970: TimeInterval(a.changedAt)).formatted(date: .abbreviated, time: .shortened)). Shown offline too.")
                            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                if !syncNeedsAttention { syncFooter }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .background(StrandPalette.surfaceBase.ignoresSafeArea())
        .refreshable { if !sync.macs.isEmpty { await sync.syncNow() } }
        .task { await sync.load() }
        .sheet(isPresented: $showSettings) { PhoneSettingsView().environmentObject(sync) }
        .sheet(item: $detail) { kind in
            if let a = active { PhoneDetailView(kind: kind, summary: a, history: sync.scores) }
        }
        .sheet(isPresented: $showHistory) {
            PhoneHistoryView(scores: sync.scores) { day in selectedDay = day; showHistory = false }
        }
        // The pairing alert lives only in Settings, where pairing starts: two alerts on one binding closed the sheet
        // and declined the pairing.
    }

    // MARK: header + sync

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                // Same heading as the Mac's Today: the page name, then the day the cards show.
                Text("Today").font(.system(size: 30, weight: .bold)).foregroundStyle(StrandPalette.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(headerDate).font(.system(size: 15)).foregroundStyle(StrandPalette.textSecondary)
            }
            Spacer()
            if !sync.scores.isEmpty {
                Button { showHistory = true } label: {
                    Image(systemName: "calendar").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(StrandPalette.accentInk)
                        .frame(width: 38, height: 38).background(StrandPalette.surfaceRaised, in: Circle())
                }
                .accessibilityLabel("History")
            }
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(StrandPalette.textSecondary)
                    .frame(width: 38, height: 38).background(StrandPalette.surfaceRaised, in: Circle())
            }
            .accessibilityLabel("Settings")
        }
        .padding(.top, 8)
    }

    private var syncStrip: some View {
        HStack(spacing: 12) {
            Image(systemName: sync.macs.isEmpty ? "laptopcomputer.slash" : "laptopcomputer")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(StrandPalette.accentInk)
                .frame(width: 32, height: 32).background(StrandPalette.accentMuted, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(sync.macs.first.map { $0.name } ?? "Not paired with a Mac")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(StrandPalette.textPrimary).lineLimit(1)
                Text(syncDetail).font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button(sync.macs.isEmpty ? "Pair" : (sync.busy ? "Syncing…" : "Sync")) {
                if sync.macs.isEmpty { showSettings = true } else { Task { await sync.syncNow() } }
            }
            .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(LinearGradient(colors: [StrandPalette.accentHover, StrandPalette.accent], startPoint: .top, endPoint: .bottom),
                        in: Capsule())
            .disabled(sync.busy)
        }
        .padding(14)
        .strandSurface()
    }

    private var strapStrip: some View {
        HStack(spacing: 12) {
            Image(systemName: collector.live.connected ? "applewatch.radiowaves.left.and.right" : "applewatch.slash")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(collector.live.connected ? StrandPalette.statusPositive : StrandPalette.textSecondary)
                .frame(width: 32, height: 32).background(StrandPalette.surfaceInset, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("Strap").font(.system(size: 15, weight: .semibold)).foregroundStyle(StrandPalette.textPrimary)
                Text(collector.statusLine).font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button(collector.active ? "Stop" : "Collect") {
                if collector.active { collector.stop() } else { confirmCollect = true }
            }
            .font(.system(size: 14, weight: .semibold)).foregroundStyle(StrandPalette.accentInk)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(StrandPalette.accentMuted, in: Capsule())
        }
        .padding(14)
        .strandSurface()
        .confirmationDialog("Collect from your strap on this iPhone?", isPresented: $confirmCollect, titleVisibility: .visible) {
            Button("Collect from strap") { collector.start() }
        } message: {
            Text("Turn on companion mode on your Mac first (Settings ▸ Sync & data ▸ iPhone sync), then pair the strap with this iPhone when asked. The strap talks to one device at a time.")
        }
    }

    /// The sync card stays up while there is something to do or know: not paired, syncing, a failed try, data waiting
    /// for the Mac, possibly missing data or a nearly full iPhone.
    private var syncNeedsAttention: Bool {
        if sync.macs.isEmpty || sync.busy || sync.syncError != nil { return true }
        if let free = sync.freeBytes, free < PhoneSyncModel.lowSpaceBytes { return true }
        if let lost = sync.storage?.possiblyLost, !lost.isEmpty { return true }
        return Self.waiting(sync.pending) != nil
    }

    /// Paired and idle: one quiet line with the Mac's name, the last sync and a Sync button.
    private var syncFooter: some View {
        HStack(spacing: 8) {
            Image(systemName: "laptopcomputer").foregroundStyle(StrandPalette.textTertiary)
            Text([sync.macs.first?.name, sync.lastSync.map { "Synced \(Self.when($0))" }].compactMap { $0 }.joined(separator: " · "))
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Sync") { Task { await sync.syncNow() } }.fontWeight(.semibold).foregroundStyle(StrandPalette.accentInk)
        }
        .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
        .padding(.top, 4)
    }

    private var syncDetail: String {
        if let free = sync.freeBytes, free < PhoneSyncModel.lowSpaceBytes {
            return "iPhone almost full: collection is at risk until your Mac takes the data"
        }
        if sync.macs.isEmpty { return "Tap Pair to connect" }
        if let lost = sync.storage?.possiblyLost, !lost.isEmpty { return "Some data may be missing on your Mac — see Settings" }
        var parts: [String] = []
        if sync.syncError != nil, !sync.busy { parts.append("Last try failed — see Settings") }
        if let last = sync.lastSync { parts.append("Synced \(Self.when(last))") }
        if let w = Self.waiting(sync.pending) { parts.append("\(w) waiting") }
        return parts.isEmpty ? "Pull down or tap Sync" : parts.joined(separator: " · ")
    }

    /// "3:10 PM" today, "Nov 25, 3:10 PM" before: an old sync must not look like today's.
    static func when(_ d: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(d, inSameDayAs: now) ? d.formatted(date: .omitted, time: .shortened)
            : d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    /// What the Mac has not confirmed, as a size; nil when nothing waits.
    static func waiting(_ p: OutboxPending) -> String? {
        guard p.rows > 0 else { return nil }
        return "about \(ByteCountFormatter.string(fromByteCount: Int64(p.estimatedBytes), countStyle: .file))"
    }

    /// The picked day, said plainly when it is not today (as on the Mac).
    private var headerDate: String {
        let long = ScoreHistory.noon(activeDay).map { $0.formatted(.dateTime.weekday(.wide).day().month(.wide)) } ?? activeDay
        return activeDay == PhoneWeekStrip.string(Date()) ? long : "Showing \(long)"
    }

    /// Names the day on screen whenever it isn't a finished, current day: older, in progress, or without scores.
    private var dayNote: String? {
        let today = PhoneWeekStrip.string(Date())
        let name = ScoreHistory.noon(activeDay).map { $0.formatted(.dateTime.weekday(.wide).day().month(.wide)) } ?? activeDay
        if active == nil { return "\(name): not scored by your Mac yet" }
        if activeDay == today { return "Today so far, as of the Mac's last scoring" }
        if selectedDay == nil { return "Latest scored day" }
        return nil   // the heading already names a picked day
    }

    // MARK: score cards (same layout language as the Mac's Overview)

    private var recoveryCard: some View {
        let score = active?.values["recovery"]
        let tint = score.map { StrandPalette.recoveryColor($0) } ?? StrandPalette.scoreMissing
        return StrandWidget("Recovery", symbol: "circle.dotted.circle", tint: tint, action: { detail = .recovery }) {
            HStack(spacing: 18) {
                ProgressRing(fraction: (score ?? 0) / 100, tint: tint, lineWidth: 12) {
                    VStack(spacing: 0) {
                        Text(score.map { "\(Int($0.rounded()))" } ?? "—")
                            .font(.system(size: 38, weight: .bold).monospacedDigit())
                            .foregroundStyle(score == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                        if score != nil { Text("%").font(.system(size: 11, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary) }
                    }
                }
                .frame(width: 124, height: 124)
                VStack(alignment: .leading, spacing: 8) {
                    Text(score.map { StrandPalette.recoveryState($0).capitalized } ?? "No data")
                        .font(.system(size: 22, weight: .bold)).foregroundStyle(StrandPalette.scoreInk(tint))
                    chip("HRV", active?.values["avgHrv"].map { "\(Int($0.rounded())) ms" }, StrandPalette.metricPurple)
                    chip("Resting HR", active?.values["restingHr"].map { "\(Int($0.rounded())) bpm" }, StrandPalette.metricRose)
                }
            }
        }
    }

    private var sleepCard: some View {
        let v = active?.values ?? [:]
        let total = v["totalSleepMin"]
        return StrandWidget("Sleep", symbol: "bed.double.fill", tint: StrandPalette.sleepLight, action: { detail = .sleep }) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(total.map(Self.hm) ?? "—")
                        .font(.system(size: 40, weight: .bold).monospacedDigit())
                        .foregroundStyle(total == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                    Text(total == nil ? "No sleep recorded for this day" : "asleep")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(StrandPalette.textSecondary)
                }
                if total != nil, v["deepMin"] != nil || v["remMin"] != nil || v["lightMin"] != nil {
                    SleepStageBar(deep: v["deepMin"], rem: v["remMin"], light: v["lightMin"])
                }
                chip("Efficiency", v["efficiency"].map { String(format: "%.0f%%", $0) }, StrandPalette.statusPositive)
                chip("Restorative", total == nil ? nil : Self.hm((v["deepMin"] ?? 0) + (v["remMin"] ?? 0)), StrandPalette.sleepDeep)
            }
        }
    }

    private var strainCard: some View {
        let v = active?.values["strain"]
        let tint = v.map { StrandPalette.strainColor($0) } ?? StrandPalette.scoreMissing
        return StrandWidget("Strain", symbol: "flame.fill", tint: tint, action: { detail = .strain }) {
            HStack(spacing: 18) {
                ProgressRing(fraction: (v ?? 0) / 21, tint: tint, lineWidth: 12) {
                    VStack(spacing: 0) {
                        Text(v.map { String(format: "%.1f", $0) } ?? "—")
                            .font(.system(size: 36, weight: .bold).monospacedDigit())
                            .foregroundStyle(v == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                        Text("of 21").font(.system(size: 11, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary)
                    }
                }
                .frame(width: 124, height: 124)
                VStack(alignment: .leading, spacing: 8) {
                    Text(v.map(Self.strainWord) ?? "No data")
                        .font(.system(size: 22, weight: .bold)).foregroundStyle(StrandPalette.scoreInk(tint))
                    // The Mac card's two chips: active time (Zone 2+) and energy, from the Mac's day summary.
                    chip("Active", active?.values["activeMin"].map(Self.hm), StrandPalette.statusPositive)
                    chip("Energy", active?.values["kcal"].map { "\(Int($0.rounded())) kcal" }, StrandPalette.metricAmber)
                }
            }
        }
    }

    /// Full-width rounded label + value pill, as under the Mac's score cards.
    private func chip(_ label: String, _ value: String?, _ tint: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(tint).frame(width: 8, height: 8).shadow(color: tint.opacity(0.8), radius: 3)
            Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(StrandPalette.textSecondary)
            Spacer(minLength: 4)
            Text(value ?? "—").font(.system(size: 14, weight: .bold).monospacedDigit()).foregroundStyle(StrandPalette.textPrimary)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(StrandPalette.surfaceInset, in: Capsule())
        .accessibilityElement(children: .combine)
    }

    /// "7h 36m", or "30m" under an hour, as on the Mac.
    static func hm(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }

    static func strainWord(_ v: Double) -> String {
        switch v {
        case ..<6:  return "Light load"
        case ..<10: return "Moderate load"
        case ..<14: return "Strenuous"
        default:    return "All out"
        }
    }

    static var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }
}

/// The Mac's week strip, sized for a phone: Monday…Sunday tiles with a recovery dot; the selected day glows.
struct PhoneWeekStrip: View {
    let activeDay: String
    let byDay: [String: DailySummary]
    let pick: (String) -> Void

    // Day arithmetic is shared and DST-tested (`ScoreHistory`); days are the Mac's labels, never re-zoned.
    // Built on use: a stored calendar would keep the zone the app launched in.
    private static var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .current; c.firstWeekday = 2; return c }
    static func date(_ day: String) -> Date? { ScoreHistory.noon(day, calendar: cal) }
    static func string(_ d: Date) -> String { ScoreHistory.day(d, calendar: cal) }

    private var week: [String] { ScoreHistory.week(containing: activeDay, calendar: Self.cal) }
    private var today: String { Self.string(Date()) }

    private func shift(_ delta: Int) {
        guard let t = ScoreHistory.shift(activeDay, by: 7 * delta, calendar: Self.cal) else { return }
        pick(t > today ? today : t)
    }

    var body: some View {
        HStack(spacing: 4) {
            arrow("chevron.left") { shift(-1) }
            ForEach(week, id: \.self) { tile($0) }
            arrow("chevron.right") { shift(1) }
                .opacity((week.last ?? "") >= today ? 0.3 : 1).disabled((week.last ?? "") >= today)
        }
    }

    private func arrow(_ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold))
                .foregroundStyle(StrandPalette.accentInk).frame(width: 18, height: 44)
        }
        .buttonStyle(.plain)
    }

    private func tile(_ day: String) -> some View {
        let date = Self.date(day)
        let selected = day == activeDay
        let future = day > today
        let rec = byDay[day]?.values["recovery"]
        let label = date.map { Self.cal.veryShortWeekdaySymbols[Self.cal.component(.weekday, from: $0) - 1] } ?? ""
        let num = date.map { Self.cal.component(.day, from: $0) } ?? 0
        return Button { pick(day) } label: {
            VStack(spacing: 3) {
                Text(label).font(.system(size: 10, weight: .bold))
                    .foregroundStyle(selected ? Color.white.opacity(0.85) : StrandPalette.textTertiary)
                Text("\(num)").font(.system(size: 17, weight: .bold).monospacedDigit())
                    .foregroundStyle(selected ? Color.white : StrandPalette.textPrimary)
                Circle().fill(rec.map { StrandPalette.recoveryColor($0) } ?? (byDay[day] != nil ? StrandPalette.textTertiary : .clear))
                    .frame(width: 5, height: 5)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? AnyShapeStyle(LinearGradient(colors: [StrandPalette.accentHover, StrandPalette.accent],
                                                                   startPoint: .top, endPoint: .bottom))
                                   : AnyShapeStyle(StrandPalette.surfaceRaised))
            }
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? Color.white.opacity(0.25) : StrandPalette.hairline, lineWidth: 0.5))
            .shadow(color: selected ? StrandPalette.accent.opacity(0.5) : .clear, radius: 10, y: 3)
            .opacity(future ? 0.35 : 1)
        }
        .buttonStyle(.plain)
        .disabled(future)
        .accessibilityLabel(date.map { $0.formatted(date: .complete, time: .omitted) } ?? day)
        .accessibilityValue(rec.map { "recovery \(Int($0.rounded())) percent" } ?? "no score")
    }
}

/// Pairing, the Mac's address and device checks, out of the way of the scores.
struct PhoneSettingsView: View {
    @EnvironmentObject var sync: PhoneSyncModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var bluetooth = BluetoothProbe()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Mac address (e.g. 192.168.1.20)", text: $sync.host)
                        .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Port", value: $sync.port, format: .number.grouping(.never)).keyboardType(.numberPad)
                    if sync.macs.isEmpty {
                        Button("Pair with Mac") { Task { await sync.pair() } }.disabled(sync.busy)
                    }
                    ForEach(sync.macs, id: \.publicKey) { mac in
                        LabeledContent(mac.name, value: "key \(DeviceIdentity.fingerprint(mac.publicKey))")
                            .swipeActions { Button("Forget", role: .destructive) { sync.forget(mac) } }
                    }
                    if let m = sync.notice { Text(m).font(.footnote).foregroundStyle(.secondary) }
                } header: {
                    Text("Your Mac")
                } footer: {
                    Text("On the Mac: Settings ▸ Sync & data ▸ iPhone sync ▸ Receive from iPhone, then Pair iPhone. Both devices must be on the same network. Swipe a paired Mac to forget it.")
                }
                Section {
                    if let st = sync.storage {
                        LabeledContent("NOOP data on this iPhone", value: ByteCountFormatter.string(fromByteCount: Int64(st.databaseBytes), countStyle: .file))
                        LabeledContent("Waiting for your Mac", value: sync.pending.rows == 0 ? "Nothing"
                            : "\(sync.pending.rows.formatted()) records, \(PhoneHomeView.waiting(sync.pending) ?? "")")
                        if let t = sync.pending.oldestTs {
                            LabeledContent("Oldest waiting", value: Date(timeIntervalSince1970: TimeInterval(t)).formatted(date: .abbreviated, time: .shortened))
                        }
                        LabeledContent("Confirmed, deleted after 2 days", value: "\(st.waitingToDelete)")
                        if let last = st.lastReceiptAt {
                            LabeledContent("Mac last confirmed", value: Date(timeIntervalSince1970: TimeInterval(last)).formatted(date: .abbreviated, time: .shortened))
                        }
                        ForEach(Array(st.possiblyLost.enumerated()), id: \.offset) { _, span in
                            Text("May be missing on your Mac: \(Date(timeIntervalSince1970: TimeInterval(span.lowerBound)).formatted(date: .abbreviated, time: .shortened)) – \(Date(timeIntervalSince1970: TimeInterval(span.upperBound)).formatted(date: .abbreviated, time: .shortened)). This iPhone had already deleted it when the Mac's archive was restored or replaced.")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                    }
                    if let free = sync.freeBytes {
                        LabeledContent("Free space", value: ByteCountFormatter.string(fromByteCount: free, countStyle: .file))
                            .foregroundStyle(free < PhoneSyncModel.lowSpaceBytes ? .orange : .primary)
                    }
                } header: {
                    Text("Storage")
                } footer: {
                    Text("Strap data stays here until your Mac confirms it has it, then is deleted two days later. If the Mac is away, data waits here; it is never deleted unconfirmed.")
                }
                Section("This iPhone") {
                    LabeledContent("Bluetooth", value: bluetooth.state)
                    Button("Check Bluetooth") { bluetooth.check() }
                    LabeledContent("App version", value: PhoneHomeView.version)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Pair with this Mac?", isPresented: Binding(get: { sync.pairingCode != nil },
                                                              set: { if !$0 { sync.answer(false) } })) {
                Button("Codes match") { sync.answer(true) }
                Button("Don't match", role: .cancel) { sync.answer(false) }
            } message: {
                Text("Check that your Mac shows \(sync.pairingCode ?? "").")
            }
        }
    }
}

/// Creates a central only when asked, so the permission prompt appears on a tap, never at launch. Never scans.
@MainActor
final class BluetoothProbe: NSObject, ObservableObject, CBCentralManagerDelegate {
    @Published var state = "Not checked"
    private var central: CBCentralManager?

    func check() {
        if central == nil { central = CBCentralManager(delegate: self, queue: nil) } else { update() }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in self.update() }
    }

    private func update() {
        switch central?.state {
        case .poweredOn: state = "Ready"
        case .poweredOff: state = "Off"
        case .unauthorized: state = "Not allowed"
        case .unsupported: state = "Unsupported"
        case .resetting: state = "Resetting"
        default: state = "Unknown"
        }
    }
}
