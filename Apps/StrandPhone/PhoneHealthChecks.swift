import Foundation

/// Everything the checks look at, as plain values. nil = not known yet, which is never the same as fine.
struct PhoneHealthSnapshot: Sendable {
    enum Bluetooth: Sendable { case allowed, denied, notAsked }
    enum Notices: Sendable { case allowed, denied, notAsked }
    struct Parity: Equatable, Sendable { let day: String; let metrics: [String] }

    var now = Date()
    // Strap
    var collecting = false
    var bluetooth: Bluetooth = .notAsked
    var bluetoothOn: Bool?
    var connected = false, ready = false, pairingStale = false, needsReboot = false, downloading = false
    var battery: Double?
    var lastDownload: Date?
    /// Newest heart rate on this phone, and the newest record the strap said it holds.
    var newestData: Date?, strapNewest: Date?
    /// Seconds the strap clock is behind this phone, and when that was measured.
    var clockOffset: Double?, clockMeasured: Date?
    // Scoring
    var scoring = false
    var lastScored: Date?, scoringSeconds: Double?, scoringError: String?
    var openDays = 0
    var derivedDays: Int?, baselineNights: Int?
    var profileEntered: Bool?
    // Storage
    var databaseBytes: Int?, freeBytes: Int64?, rowsByTable: [String: Int]?
    var rawFrom: Date?
    /// The database could not be read.
    var storageError: String?
    // Sync
    var paired = false
    var syncing = false
    var lastSync: Date?, syncError: String?
    /// The Mac just can't be reached, which is normal.
    var macAway = false
    var waitingRows: Int?, waitingBytes: Int?, oldestWaiting: Date?
    var possiblyLost = 0
    var inventory: DiagInventory?
    // Scores vs Mac: days both devices scored; differing ones name their metrics.
    var parity: [Parity]?
    // System
    var algorithmKey: String?, macAlgorithmKey: String?
    var notices: Notices?
    var alarmsOn = 0
    var launches: [DiagLaunch] = []
    var lowPower = false
    var backgroundRefresh: Bool?
}

struct PhoneCheck: Identifiable, Equatable, Sendable {
    enum Status: Int, Comparable, Sendable {
        case ok, unknown, attention, problem
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        var word: String { ["OK", "Not known yet", "Worth a look", "Problem"][rawValue] }
    }
    enum Section: String, CaseIterable, Sendable {
        case strap = "Strap", scoring = "Scoring", storage = "Storage", sync = "Sync", parity = "Scores vs Mac", system = "System"
    }
    let section: Section
    let title: String
    let status: Status
    let detail: String
    /// What the user can do; nil when nothing helps or is needed.
    var fix: String?
    var id: String { section.rawValue + title }
}

/// The verdict on each part of the app, from a snapshot alone. Texts never contain readings or scores.
enum PhoneHealthChecks {
    static let keptDays = 10
    /// Raw data a kept day needs from before it starts (docs/sprints/PHONE_FIRST_SCORING.md).
    static let contextHours = 16.0
    static let bytesPerDay = 19_000_000
    static let lowSpace: Int64 = 500_000_000, scarceSpace: Int64 = 150_000_000

    static func all(_ s: PhoneHealthSnapshot) -> [PhoneCheck] {
        strap(s) + scoring(s) + storage(s) + sync(s) + [parity(s)] + system(s)
    }

    static func verdict(_ checks: [PhoneCheck]) -> (status: PhoneCheck.Status, title: String, detail: String) {
        let problems = checks.filter { $0.status == .problem }, attention = checks.filter { $0.status == .attention }
        let unknown = checks.filter { $0.status == .unknown }.count
        func names(_ c: [PhoneCheck]) -> String { c.prefix(3).map(\.title).joined(separator: ", ") + (c.count > 3 ? " and \(c.count - 3) more" : "") }
        if !problems.isEmpty { return (.problem, problems.count == 1 ? "1 problem" : "\(problems.count) problems", names(problems)) }
        if !attention.isEmpty { return (.attention, attention.count == 1 ? "1 thing to look at" : "\(attention.count) things to look at", names(attention)) }
        if checks.isEmpty || unknown == checks.count { return (.unknown, "Checking…", "Nothing is known yet.") }
        if unknown > 0 { return (.unknown, "No problems found", "\(unknown) check\(unknown == 1 ? " isn't" : "s aren't") known yet.") }
        return (.ok, "Everything works", "Strap, scoring, storage and sync are fine.")
    }

    // MARK: Strap

    private static func strap(_ s: PhoneHealthSnapshot) -> [PhoneCheck] {
        func c(_ t: String, _ st: PhoneCheck.Status, _ d: String, _ fix: String? = nil) -> PhoneCheck { .init(section: .strap, title: t, status: st, detail: d, fix: fix) }
        var out: [PhoneCheck] = []
        switch s.bluetooth {
        case .denied: out.append(c("Bluetooth", .problem, "NOOP isn't allowed to use Bluetooth, so it can't reach your strap.", "Allow it in iOS Settings ▸ Apps ▸ NOOP ▸ Bluetooth."))
        case .notAsked: out.append(c("Bluetooth", .unknown, "iOS hasn't asked you about Bluetooth yet.", "Connect your strap on the Strap screen."))
        case .allowed:
            switch s.bluetoothOn {
            case false?: out.append(c("Bluetooth", .problem, "Bluetooth is off on this iPhone.", "Turn it on in iOS Settings ▸ Bluetooth."))
            case true?: out.append(c("Bluetooth", .ok, "On and allowed."))
            case nil: out.append(c("Bluetooth", s.connected ? .ok : .unknown, s.connected ? "On and allowed." : "Allowed. Whether it is on isn't known yet.", s.connected ? nil : "Tap Check Bluetooth below."))
            }
        }
        guard s.collecting else {
            return out + [c("Strap connection", .attention, "Your strap isn't connected to this iPhone, so no new data arrives here.", "Connect it on the Strap screen."),
                          dataReach(s)]
        }
        if s.pairingStale {
            out.append(c("Strap connection", .problem, "The strap no longer recognises this iPhone.",
                         "In iOS Settings ▸ Bluetooth, tap ⓘ next to your WHOOP and forget it. Then tap Look for the strap again on the Strap screen."))
        } else if s.ready {
            out.append(c("Strap connection", .ok, "Connected."))
        } else if s.connected {
            out.append(c("Strap connection", .unknown, "Connected, and still agreeing on the pairing.", "If this stays, restart the strap link below."))
        } else {
            let quiet = s.lastDownload.map { s.now.timeIntervalSince($0) }
            let long = quiet.map { $0 > 12 * 3600 } ?? false
            out.append(c("Strap connection", long ? .problem : .attention,
                         "Not connected right now." + (quiet.map { " Last data \(ago($0))." } ?? " This iPhone has no download from it yet."),
                         "Bring the strap close and check that the WHOOP app or your Mac isn't using it. Then restart the strap link below."))
        }
        if let b = s.battery {
            out.append(b <= 5 ? c("Strap battery", .problem, "Nearly empty. Without power the strap records nothing.", "Charge it now.")
                       : b <= 15 ? c("Strap battery", .attention, "Low.", "Charge it soon.") : c("Strap battery", .ok, "Enough charge."))
        } else { out.append(c("Strap battery", .unknown, "The strap hasn't reported it since NOOP started.")) }

        if s.needsReboot {
            out.append(c("Strap download", .problem, "The strap has newer records but doesn't hand them over.", "Restart the strap link below. If that doesn't help, restart the strap itself."))
        } else if s.downloading {
            out.append(c("Strap download", .ok, "Downloading now."))
        } else if let d = s.lastDownload {
            let t = s.now.timeIntervalSince(d)
            out.append(t > 12 * 3600 ? c("Strap download", .attention, "The last complete download was \(ago(t)). The strap keeps newer records for some days.", "Keep the strap close and tap Get strap data.")
                       : c("Strap download", .ok, "Last complete download \(ago(t))."))
        } else { out.append(c("Strap download", .unknown, "No complete download yet on this iPhone.", "Keep the strap close; the first one can take a while.")) }
        out.append(dataReach(s))

        if let o = s.clockOffset {
            let when = s.clockMeasured.map { ", measured \(ago(s.now.timeIntervalSince($0)))" } ?? ""
            let a = abs(o)
            let text = a < 1.5 ? "Agrees with this iPhone\(when)." : "\(duration(a)) \(o > 0 ? "behind" : "ahead of") this iPhone\(when). NOOP allows for this and corrects it about once a day."
            out.append(c("Strap clock", a >= 300 ? .problem : a >= 30 ? .attention : .ok, text,
                         a >= 30 ? "Keep the strap connected until the next download has finished. If it stays like this, sleep and workout times will be off." : nil))
        } else { out.append(c("Strap clock", .unknown, "Not measured yet. It is read at each connection.")) }
        return out
    }

    private static func dataReach(_ s: PhoneHealthSnapshot) -> PhoneCheck {
        func c(_ st: PhoneCheck.Status, _ d: String, _ fix: String? = nil) -> PhoneCheck { .init(section: .strap, title: "Data up to", status: st, detail: d, fix: fix) }
        guard let n = s.newestData else { return c(.unknown, "No heart-rate data found on this iPhone yet.") }
        let behind = s.now.timeIntervalSince(n)
        if behind < -600 { return c(.problem, "The newest data is dated \(duration(-behind)) in the future, so the strap clock or this iPhone's clock is wrong.", "Check iOS Settings ▸ General ▸ Date & Time ▸ Set Automatically.") }
        let text = "Heart rate reaches \(stamp(n)), \(ago(max(0, behind)))."
        if let top = s.strapNewest, top.timeIntervalSince(n) > 3600, !s.downloading {
            return c(.attention, text + " The strap holds \(duration(top.timeIntervalSince(n))) more.", "Tap Get strap data.")
        }
        // Not wearing the strap looks the same from here.
        return behind > 24 * 3600 ? c(.attention, text, "If you wore the strap since, keep it close and tap Get strap data.") : c(.ok, text)
    }

    // MARK: Scoring

    private static func scoring(_ s: PhoneHealthSnapshot) -> [PhoneCheck] {
        func c(_ t: String, _ st: PhoneCheck.Status, _ d: String, _ fix: String? = nil) -> PhoneCheck { .init(section: .scoring, title: t, status: st, detail: d, fix: fix) }
        var out: [PhoneCheck] = []
        let last = s.lastScored.map { s.now.timeIntervalSince($0) }
        if let e = s.scoringError {
            out.append(c("Calculating scores", .problem, "The last run failed\(last.map { " \(ago($0))" } ?? ""): \(PhoneDiagnostics.clean(e))",
                         "Tap Score now. If it fails again, share the report. Your data is safe."))
        } else if s.scoring {
            out.append(c("Calculating scores", .ok, "Working on it now."))
        } else if let last {
            let took = s.scoringSeconds.map { " and took \(duration($0))" } ?? ""
            let slow = (s.scoringSeconds ?? 0) > 120
            out.append(c("Calculating scores", slow ? .attention : .ok, "The last run was \(ago(last))\(took)." + (slow ? " That is slow, and iOS may cut it off in the background." : ""),
                         slow ? "Open NOOP for a few minutes and tap Score now." : nil))
        } else { out.append(c("Calculating scores", .unknown, "Nothing has been scored since this was installed.", "Tap Score now.")) }

        // Anything measured or downloaded well after the last run hasn't been counted.
        let newest = [s.lastDownload, s.newestData].compactMap { $0 }.max()
        if let newest, let at = s.lastScored {
            let late = newest.timeIntervalSince(at)
            out.append(late > 1800 && !s.scoring
                       ? c("Waiting to be scored", .attention, "Data that arrived up to \(duration(late)) after the last run isn't in your scores yet.", "Tap Score now.")
                       : c("Waiting to be scored", .ok, "Nothing."))
        } else if newest != nil { out.append(c("Waiting to be scored", .attention, "There is strap data, but no scoring run yet.", "Tap Score now.")) }
        else { out.append(c("Waiting to be scored", .unknown, "There is no strap data to look at yet.")) }

        if let d = s.derivedDays {
            let settled = max(0, d - s.openDays)
            out.append(c("Days on this iPhone", .ok, "\(days(s.openDays)) can still change here. \(settled == 0 ? "None is settled yet." : "\(days(settled)) settled: their raw data is gone, so their scores stay.")"
                         + (s.baselineNights.map { " \($0) older nights are kept for comparison." } ?? "")))
        } else { out.append(c("Days on this iPhone", .unknown, "Not counted yet.")) }

        switch s.profileEntered {
        case true?: out.append(c("Your profile", .ok, "Entered. It is shared with your Mac."))
        case false?: out.append(c("Your profile", .attention, "Your age isn't entered, so scores and zones assume average values and sleep need can't be worked out.", "Fill it in under Settings ▸ Profile."))
        case nil: out.append(c("Your profile", .unknown, "Not read yet."))
        }
        return out
    }

    // MARK: Storage

    private static func storage(_ s: PhoneHealthSnapshot) -> [PhoneCheck] {
        func c(_ t: String, _ st: PhoneCheck.Status, _ d: String, _ fix: String? = nil) -> PhoneCheck { .init(section: .storage, title: t, status: st, detail: d, fix: fix) }
        if let e = s.storageError {
            return [c("Database", .problem, "It can't be read: \(PhoneDiagnostics.clean(e))", "Close and reopen NOOP. If it stays, restart the iPhone and share the report. Don't delete the app: that deletes data your Mac doesn't have yet.")]
        }
        var out: [PhoneCheck] = []
        if let b = s.databaseBytes {
            // The kept days plus whatever waits for the Mac; twice that means that cleaning up isn't working.
            let expected = bytesPerDay * (keptDays + 1) + (s.waitingBytes ?? 0)
            let big = b > expected * 2 + 100_000_000
            out.append(c("Database", big ? .attention : .ok, "\(bytes(Int64(b)))\(big ? ", more than 10 days need" : "").",
                         big ? "Sync with your Mac, so that confirmed old data can be deleted. If it stays this large, share the report." : nil))
        } else { out.append(c("Database", .unknown, "Not measured yet.")) }

        if let n = s.newestData, let from = s.rawFrom {
            let span = n.timeIntervalSince(from) / 86400
            let want = Double(keptDays) + contextHours / 24
            out.append(c("Raw data kept", .ok, "Complete from \(stamp(from)) on, \(days(max(0, Int(span.rounded())))). \(keptDays) days are kept, plus the hours before that the first one needs."
                         + (span > want + 2 ? " Older data stays until your Mac confirms it." : "")))
        } else { out.append(c("Raw data kept", .unknown, s.newestData == nil ? "There is none yet." : "Nothing has been deleted from this iPhone yet.")) }

        if let f = s.freeBytes {
            out.append(c("Free space", f < scarceSpace ? .problem : f < lowSpace ? .attention : .ok, "\(bytes(f)) free on this iPhone.",
                         f < lowSpace ? "Free some space in iOS Settings ▸ General ▸ iPhone Storage. When it is full, NOOP can't save strap data (the strap keeps it for a while)." : nil))
        } else { out.append(c("Free space", .unknown, "Not measured yet.")) }
        return out
    }

    // MARK: Sync

    private static func sync(_ s: PhoneHealthSnapshot) -> [PhoneCheck] {
        func c(_ t: String, _ st: PhoneCheck.Status, _ d: String, _ fix: String? = nil) -> PhoneCheck { .init(section: .sync, title: t, status: st, detail: d, fix: fix) }
        var out: [PhoneCheck] = []
        guard s.paired else {
            out.append(c("Your Mac", .attention, "Not paired. Scores work without it, but this iPhone holds the only copy of your data and can't delete old data.", "Pair in Settings."))
            return out + [waiting(s)]
        }
        let since = s.lastSync.map { s.now.timeIntervalSince($0) }
        let ago = since.map { "Last sync \(Self.ago($0))." } ?? "It has not synced yet."
        // A week and a half is as long as this iPhone keeps scores: beyond that the Mac is missed.
        let long = (since ?? 0) > Double(keptDays) * 86400
        if s.syncing { out.append(c("Your Mac", .ok, "Syncing now. \(ago)")) }
        else if let e = s.syncError ?? (s.macAway ? "away" : nil), let k = kind(e, away: s.macAway) {
            switch k {
            case .away: out.append(c("Your Mac", long ? .attention : since == nil ? .unknown : .ok, "Not reachable right now, which is fine: scores don't need it. \(ago)",
                                     long ? "Open NOOP on your Mac with Receive from iPhone on, on the same network." : nil))
            case .localNetwork: out.append(c("Your Mac", .problem, "iOS doesn't let NOOP use your local network. \(ago)", "Allow it in iOS Settings ▸ Privacy & Security ▸ Local Network."))
            case .notPaired: out.append(c("Your Mac", .attention, "The Mac that answered doesn't know this iPhone. \(ago)", "If it is your Mac, forget it in Settings and pair again. Your data stays."))
            case .other: out.append(c("Your Mac", .attention, "\(ago) The last try didn't finish: \(PhoneDiagnostics.clean(e.replacingOccurrences(of: "Sync stopped: ", with: "")))", "Tap Sync now. If it stops again, share the report."))
            }
        } else if since == nil { out.append(c("Your Mac", .unknown, "Paired. \(ago)", "Tap Sync now with NOOP open on your Mac.")) }
        else { out.append(c("Your Mac", long ? .attention : .ok, "Paired. \(ago)", long ? "Open NOOP on your Mac with Receive from iPhone on, on the same network." : nil)) }
        out.append(waiting(s))
        out.append(s.possiblyLost > 0
                   ? c("Missing data", .attention, "\(s.possiblyLost) stretch\(s.possiblyLost == 1 ? "" : "es") of data may be missing on your Mac. This iPhone had already deleted it when the Mac's archive was restored or replaced.",
                       "If you have a newer backup of the Mac's archive, restore it. Settings shows which times.")
                   : c("Missing data", s.lastSync == nil ? .unknown : .ok, s.lastSync == nil ? "Known after the first sync." : "None known."))
        out.append(reach(s))
        return out
    }

    private static func waiting(_ s: PhoneHealthSnapshot) -> PhoneCheck {
        func c(_ st: PhoneCheck.Status, _ d: String, _ fix: String? = nil) -> PhoneCheck { .init(section: .sync, title: "Waiting for your Mac", status: st, detail: d, fix: fix) }
        guard let rows = s.waitingRows else { return c(.unknown, "Not counted yet.") }
        guard rows > 0 else { return c(.ok, s.lastSync == nil ? "Nothing." : "Nothing. Your Mac has confirmed everything.") }
        let size = s.waitingBytes.map { ", about \(bytes(Int64($0)))" } ?? ""
        let text = "\(rows.formatted()) records\(size)" + (s.oldestWaiting.map { ", the oldest from \(stamp($0))" } ?? "") + ". They stay here until your Mac has them."
        // Waiting is normal; it only matters once it takes the space that new data needs.
        let tight = (s.freeBytes ?? .max) < lowSpace
        return c(tight ? .attention : .ok, text, tight ? "Sync with your Mac soon: this iPhone is nearly full." : nil)
    }

    private static func reach(_ s: PhoneHealthSnapshot) -> PhoneCheck {
        func c(_ st: PhoneCheck.Status, _ d: String, _ fix: String? = nil) -> PhoneCheck { .init(section: .sync, title: "What the Mac holds", status: st, detail: d, fix: fix) }
        guard let i = s.inventory else { return c(.unknown, "The Mac hasn't been asked yet. It is at the start of each sync.") }
        guard i.answered else { return c(.unknown, "Your Mac's NOOP is too old to say what it holds.", "Update NOOP on your Mac.") }
        let asked = "Checked \(ago(s.now.timeIntervalSince(i.at)))"
        guard let t = i.macNewestHR else { return c(.ok, "\(asked): it had no heart-rate data yet, so everything is sent.") }
        let mac = Date(timeIntervalSince1970: TimeInterval(t))
        let fixes = (i.requeued > 0 ? " \(i.requeued) batches it lacked were queued again." : "") + (i.alreadyThere > 0 ? " \(i.alreadyThere) were already there and not sent twice." : "")
        guard let n = s.newestData else { return c(.ok, "\(asked): its data reached \(stamp(mac)).\(fixes)") }
        let ahead = mac.timeIntervalSince(n)
        if ahead > 900 {
            return c(.attention, "\(asked): its data reached \(stamp(mac)), \(duration(ahead)) past this iPhone's.\(fixes)", "Your Mac may be connected to the strap itself. Turn on companion mode there, so that only this iPhone collects.")
        }
        // The question comes before the upload, so a gap matters only if nothing waits and no sync finished since.
        if ahead < -3600, s.waitingRows == 0, s.lastSync.map({ $0 < i.at }) ?? true, !s.syncing {
            return c(.attention, "\(asked): its data ends \(duration(-ahead)) before this iPhone's, although nothing is waiting.\(fixes)", "Tap Sync now. If it stays, share the report.")
        }
        return c(.ok, "\(asked), before sending: its data reached \(stamp(mac)).\(fixes)")
    }

    enum SyncStop { case away, localNetwork, notPaired, other }
    /// The model keeps a sentence for the user; the cause decides whether it is a problem at all.
    static func kind(_ error: String, away: Bool) -> SyncStop? {
        let e = error.lowercased()
        if e.isEmpty { return nil }
        if e.contains("local network") { return .localNetwork }
        if e.contains("isn't paired") || e.contains("isn’t paired") { return .notPaired }
        return away || e.contains("couldn't reach your mac") ? .away : .other
    }

    // MARK: Scores vs Mac

    private static func parity(_ s: PhoneHealthSnapshot) -> PhoneCheck {
        func c(_ st: PhoneCheck.Status, _ d: String, _ fix: String? = nil) -> PhoneCheck { .init(section: .parity, title: "Same results", status: st, detail: d, fix: fix) }
        guard s.paired else { return c(.unknown, "There is no Mac to compare with.") }
        guard let all = s.parity, !all.isEmpty else { return c(.unknown, "No day has been scored by both devices yet.") }
        let off = all.filter { !$0.metrics.isEmpty }
        guard !off.isEmpty else { return c(.ok, "\(days(all.count)) scored by both, with the same results.") }
        let list = off.prefix(4).map { "\(day($0.day)): \($0.metrics.prefix(5).map(metric).joined(separator: ", "))\($0.metrics.count > 5 ? " and \($0.metrics.count - 5) more" : "")" }
            .joined(separator: "\n") + (off.count > 4 ? "\nand \(off.count - 4) more days" : "")
        // The Mac can't agree on data that it doesn't have.
        if (s.waitingRows ?? 0) > 0 || s.syncing {
            return c(.unknown, "\(off.count) of \(days(all.count)) differ\(off.count == 1 ? "s" : ""), but your Mac doesn't have all the data yet.\n\(list)", "Sync, then look again once your Mac has scored it.")
        }
        let older = differ(s) ? " One of the apps is older, which explains it." : ""
        return c(.attention, "\(off.count) of \(days(all.count)) differ\(off.count == 1 ? "s" : "").\(older)\n\(list)",
                 older.isEmpty ? "Check that the profile is the same on both and sync again. If it stays, share the report." : "Update NOOP on both devices.")
    }

    private static func differ(_ s: PhoneHealthSnapshot) -> Bool {
        guard let a = s.algorithmKey, let b = s.macAlgorithmKey, !a.isEmpty, !b.isEmpty else { return false }
        return a != b
    }

    private static let metricNames = [
        "recovery": "recovery", "strain": "strain", "avgHrv": "heart rate variability", "restingHr": "resting heart rate",
        "respRateBpm": "breathing rate", "spo2Pct": "blood oxygen", "skinTempDevC": "skin temperature", "totalSleepMin": "sleep time",
        "sleepPerformance": "sleep score", "efficiency": "sleep efficiency", "deepMin": "deep sleep", "remMin": "REM sleep",
        "lightMin": "light sleep", "disturbances": "disturbances", "sleepStartTs": "sleep start", "sleepEndTs": "sleep end",
        "sleepNeedMin": "sleep need", "sleepDebtMin": "sleep debt", "steps": "steps", "kcal": "calories", "avgHr": "average heart rate", "maxHr": "highest heart rate",
        "activeMin": "active minutes", "timeInBedMin": "time in bed",
    ]
    /// "sleepTargetMin" → "sleep target min" for one without a name.
    static func metric(_ key: String) -> String {
        metricNames[key] ?? PhoneDiagnostics.clean(key.reduce(into: "") { $0 += $1.isUppercase ? " " + $1.lowercased() : String($1) })
    }

    // MARK: System

    private static func system(_ s: PhoneHealthSnapshot) -> [PhoneCheck] {
        func c(_ t: String, _ st: PhoneCheck.Status, _ d: String, _ fix: String? = nil) -> PhoneCheck { .init(section: .system, title: t, status: st, detail: d, fix: fix) }
        var out: [PhoneCheck] = []
        if !s.paired { out.append(c("App versions", .unknown, "There is no Mac to compare with.")) }
        else if (s.algorithmKey ?? "").isEmpty || (s.macAlgorithmKey ?? "").isEmpty { out.append(c("App versions", .unknown, "Compared once both devices have scored and synced.")) }
        else { out.append(differ(s) ? c("App versions", .attention, "This iPhone and your Mac calculate with different versions, so scores can differ.", "Update NOOP on both devices.")
                          : c("App versions", .ok, "This iPhone and your Mac calculate the same way.")) }

        let alarms = s.alarmsOn > 0
        switch s.notices {
        case .allowed?: out.append(c("Notifications", .ok, "Allowed."))
        case .denied?: out.append(c("Notifications", alarms ? .problem : .attention, alarms ? "Not allowed. Alarms still buzz the strap, but this iPhone stays silent if the strap can't." : "Not allowed, so there are no battery alerts or alarm backups.",
                                     "Allow them in iOS Settings ▸ Notifications ▸ NOOP."))
        case .notAsked?: out.append(c("Notifications", alarms ? .attention : .unknown, "iOS hasn't asked you yet.", alarms ? "Open the Alarms screen and allow notifications." : nil))
        case nil: out.append(c("Notifications", .unknown, "Not checked yet."))
        }

        let day = s.launches.filter { s.now.timeIntervalSince($0.at) < 86400 && $0.at <= s.now }, woken = day.filter(\.background).count
        if s.launches.isEmpty { out.append(c("Running in the background", .unknown, "Nothing recorded yet.")) }
        else {
            let often = woken >= 12
            out.append(c("Running in the background", often ? .attention : .ok, woken == 0 ? "iOS didn't have to restart NOOP in the last 24 hours."
                         : "iOS closed NOOP and started it again for you \(woken) time\(woken == 1 ? "" : "s") in the last 24 hours." + (often ? " That is a lot." : " That is normal."),
                         often ? "Don't swipe NOOP away in the app switcher. If you don't, share the report." : nil))
        }
        switch s.backgroundRefresh {
        case true?: out.append(c("Background App Refresh", .ok, "On."))
        case false?: out.append(c("Background App Refresh", .attention, "Off. iOS may not wake NOOP to collect, score and sync.", "Turn it on in iOS Settings ▸ General ▸ Background App Refresh."))
        case nil: out.append(c("Background App Refresh", .unknown, "Not checked yet."))
        }
        out.append(s.lowPower ? c("Low Power Mode", .attention, "On. iOS slows background work, so scores and syncs can come later.", "It turns off by itself once the iPhone is charged.")
                   : c("Low Power Mode", .ok, "Off."))
        return out
    }

    // MARK: Words

    static func duration(_ seconds: Double) -> String {
        let s = max(0, seconds)
        if s < 1 { return "under a second" }
        if s < 90 { return plural(Int(s.rounded()), "second") }
        if s < 90 * 60 { return plural(Int((s / 60).rounded()), "minute") }
        if s < 48 * 3600 { return plural(Int((s / 3600).rounded()), "hour") }
        return plural(Int((s / 86400).rounded()), "day")
    }
    static func ago(_ seconds: Double) -> String { seconds < 60 ? "just now" : duration(seconds) + " ago" }
    private static func plural(_ n: Int, _ w: String) -> String { "\(n) \(w)\(n == 1 ? "" : "s")" }
    private static func days(_ n: Int) -> String { plural(n, "day") }
    static func stamp(_ d: Date) -> String { d.formatted(.dateTime.month(.abbreviated).day().hour().minute()) }
    static func bytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    /// "2026-12-24" → "Dec 24", read as a plain label.
    private static func day(_ d: String) -> String {
        let p = d.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, (1...12).contains(p[1]) else { return PhoneDiagnostics.clean(d) }
        return "\(Calendar.current.shortMonthSymbols[p[1] - 1]) \(p[2])"
    }
}
