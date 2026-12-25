import XCTest
import StrandAnalytics
import WhoopProtocol
import WhoopStore
@testable import NOOP

// MARK: doubles

@MainActor
private final class FakeLink: AlarmStrapLink {
    var alarmLinkReady = true
    var alarmClock: ClockEstimate? = ClockEstimate(offset: 0, uncertainty: 0.5, measuredAt: 0)
    private(set) var sent: [(cmd: AlarmStrapCommand, seq: UInt8)] = []
    private(set) var owners = Set<String>()
    private var seq: UInt8 = 0
    func sendAlarmCommand(_ c: AlarmStrapCommand) -> UInt8? {
        guard alarmLinkReady else { return nil }
        seq &+= 1; sent.append((c, seq)); return seq
    }
    func acquireRealtime(owner: String) { owners.insert(owner) }
    func releaseRealtime(owner: String) { owners.remove(owner) }
    var runs: Int { sent.filter { $0.cmd == .run }.count }
    var last: (cmd: AlarmStrapCommand, seq: UInt8)? { sent.last }
}

@MainActor
private final class FakeNotifier: AlarmNotifying {
    var posts = 0
    /// Identifiers currently pending or shown (submitted and not withdrawn).
    private(set) var shown: [String] = []
    private(set) var withdrawn: [String] = []
    /// When true, submissions suspend (like the system's authorization lookup) until `resume()`.
    var suspend = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var suspended: Int { waiters.count }
    func resume() { let w = waiters; waiters = []; w.forEach { $0.resume() } }
    func postWake(id: String, title: String, body: String, stillWanted: @MainActor () -> Bool) async -> AlarmNotificationOutcome {
        if suspend { await withCheckedContinuation { waiters.append($0) } }
        guard stillWanted() else { return .withdrawn }
        posts += 1; shown.append(id)
        return .submitted(critical: false)
    }
    func withdraw(ids: [String]) { withdrawn += ids; shown.removeAll { ids.contains($0) } }
}

private actor FakeSink: AlarmHistorySink {
    var rows: [AlarmEventRow] = []
    var fail = false
    func setFail(_ f: Bool) { fail = f }
    func appendAlarmEvents(_ r: [AlarmEventRow]) async throws -> Int {
        if fail { throw CocoaError(.fileWriteUnknown) }
        rows += r; return r.count
    }
    func alarmEvents(since: Double, limit: Int) async throws -> [AlarmEventRow] { rows }
    func setAlarmAnnotation(_ a: AlarmAnnotationRow) async throws {}
    func alarmAnnotations() async throws -> [AlarmAnnotationRow] { [] }
}

@MainActor
private final class Clock { var now: Date; init(_ d: Date) { now = d } }

@MainActor
final class AlarmControllerTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "AlarmControllerTests"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    /// An alarm `minutesAhead` minutes after `from` (whole minute), on `weekdays`.
    private func alarm(weekdays: Set<Int>, mode: AlarmSpec.Mode = .exact, from: Date = Date(), minutesAhead: Double = 5) -> AlarmSpec {
        let c = Calendar.current.dateComponents([.hour, .minute], from: from.addingTimeInterval(minutesAhead * 60))
        return AlarmSpec(hour: c.hour!, minute: c.minute!, weekdays: weekdays, mode: mode)
    }

    private func verifiedCapabilities() {
        defaults.set(try! JSONEncoder().encode(AlarmController.verified(firmware: "50.43.1.0")), forKey: "alarm.capabilities")
    }

    private func respond(_ a: AlarmController, _ cmd: UInt8, seq: UInt8, ok: Bool = true, body: [UInt8] = [4, 1]) {
        a.handle(response: Whoop5CommandResponse(command: cmd, appSeq: seq, strapSeq: 0, result: ok ? .success : .failure, body: body))
    }
    private func readBack(_ t: UInt32) -> [UInt8] { [4, 1, UInt8(t & 0xFF), UInt8(t >> 8 & 0xFF), UInt8(t >> 16 & 0xFF), UInt8(t >> 24 & 0xFF)] }
    private func event(_ n: Int, at: Date, body: [UInt8] = []) -> Whoop5Event {
        Whoop5Event(number: n, kind: Whoop5EventKind(n), unix: Int(at.timeIntervalSince1970), subseconds: 0, body: body)
    }

    /// Controller with fakes, a smart alarm 40 min ahead (window opens at +10 min), the deadline armed and read back.
    private func smartSetup(sink: FakeSink? = nil) -> (AlarmController, FakeLink, Clock, AlarmOccurrence) {
        verifiedCapabilities()
        let start = Calendar.current.date(bySetting: .second, value: 0, of: Date())!
        let clock = Clock(start)
        let link = FakeLink()
        let a = AlarmController(defaults: defaults, now: { clock.now }, notifier: FakeNotifier(), history: { sink })
        a.baseline = { WakeBaseline(bpm: 55, source: "test", asOf: clock.now.addingTimeInterval(-86_400)) }
        a.attach(link: link)
        a.save(alarm(weekdays: Set(1...7), mode: .smart(windowMin: 30), from: start, minutesAhead: 40))
        let o = a.next!
        // Deadline arm: SET, answered, then GET read-back.
        guard case .set(let target)? = link.last?.cmd else { XCTFail("deadline not armed"); return (a, link, clock, o) }
        respond(a, 66, seq: link.last!.seq)
        XCTAssertEqual(link.last?.cmd, .get)
        respond(a, 67, seq: link.last!.seq, body: readBack(target))
        XCTAssertEqual(a.states[o.alarmId], .confirmedOnDevice)
        return (a, link, clock, o)
    }

    /// Up to 3 min of HR well above the baseline inside the window, ticking every 5 s, stopping at the first tick that
    /// decides (the history gains a decision row).
    private func feedHighHR(_ a: AlarmController, _ clock: Clock, from: Date) {
        clock.now = from
        a.tick(now: clock.now)
        let decisions = { a.history.filter { $0.kind == AlarmHistoryKind.decision }.count }
        let before = decisions()
        for s in 0..<180 {
            clock.now = from.addingTimeInterval(Double(s))
            a.ingest(HRObservation(at: clock.now, bpm: 68, receivedAt: clock.now))
            if s % 5 == 0 { a.tick(now: clock.now); if decisions() > before { return } }
        }
    }

    // MARK: time zone changes

    func testZoneChangeKeepsTheWallClockTimeAndRearmsTheStrap() {
        let saved = NSTimeZone.default
        defer { NSTimeZone.default = saved }
        NSTimeZone.default = TimeZone(identifier: "America/New_York")!
        verifiedCapabilities()
        let clock = Clock(Date(timeIntervalSince1970: 1_792_497_600))   // 2026-10-20 12:00 UTC
        let link = FakeLink()
        let a = AlarmController(defaults: defaults, now: { clock.now }, notifier: FakeNotifier(), history: { nil })
        a.attach(link: link)
        a.save(AlarmSpec(hour: 7, minute: 0, weekdays: Set(1...7), mode: .exact))
        let home = a.next!.deadline
        XCTAssertEqual(home.timeIntervalSince1970, 1_792_497_600 + 23 * 3600)      // 07:00 EDT on the 21st
        let sent = link.last?.seq

        NSTimeZone.default = TimeZone(identifier: "Europe/Madrid")!
        a.timeZoneChanged()
        XCTAssertEqual(a.next!.deadline, home.addingTimeInterval(-6 * 3600))        // 07:00 CEST
        XCTAssertNotEqual(link.last?.seq, sent, "the strap's stored time moves too")
        guard case .set(let target)? = link.last?.cmd else { return XCTFail("expected a new stored time") }
        XCTAssertEqual(Double(target), a.next!.deadline.timeIntervalSince1970, accuracy: 2)
    }

    // MARK: existing behaviour

    func testOneOffAlarmSwitchesOffAfterRinging() throws {
        let alarms = AlarmController(defaults: defaults, notifier: FakeNotifier())
        alarms.save(alarm(weekdays: []))
        let first = try XCTUnwrap(alarms.next)
        alarms.tick(now: first.deadline.addingTimeInterval(1))
        XCTAssertEqual(alarms.alarms.first?.enabled, false)
        XCTAssertEqual(alarms.states[first.alarmId], .canceled)
        XCTAssertNil(alarms.next)
    }

    func testRungOccurrenceIsNotScheduledAgain() throws {
        let alarms = AlarmController(defaults: defaults, notifier: FakeNotifier())
        alarms.save(alarm(weekdays: Set(1...7)))
        let first = try XCTUnwrap(alarms.next)
        alarms.tick(now: first.deadline.addingTimeInterval(1))
        let second = try XCTUnwrap(alarms.next)
        XCTAssertGreaterThan(second.deadline, first.deadline.addingTimeInterval(23 * 3600))
        XCTAssertEqual(alarms.states[first.alarmId], .active)
        XCTAssertEqual(alarms.alarms.first?.enabled, true)
    }

    // MARK: delivery lifecycle

    /// SET → (answer) → RUN, never RUN first; repeated ticks never buzz twice; an unconfirmed buzz keeps the deadline
    /// fallback (re-armed on the strap) and the occurrence stays scheduled.
    func testEarlyDeliveryIsSerializedAndUnconfirmedKeepsFallback() throws {
        let (a, link, clock, o) = smartSetup()
        XCTAssertTrue(link.owners.contains(AlarmController.realtimeOwner) == false)   // not before the window
        feedHighHR(a, clock, from: o.windowStart.addingTimeInterval(60))
        guard case .set? = link.last?.cmd else { return XCTFail("early wake should SET the ring-now alarm first") }
        XCTAssertEqual(link.runs, 0)
        XCTAssertFalse(link.owners.contains(AlarmController.realtimeOwner))         // stream released on decision
        XCTAssertTrue(a.fallbackPending)
        let setSeq = link.last!.seq
        for i in 1...6 { clock.now = clock.now.addingTimeInterval(1); a.tick(now: clock.now); _ = i }
        XCTAssertEqual(link.sent.filter { if case .set = $0.cmd { return true }; return false }.count, 2)   // deadline + ring-now only
        // A stale or mismatched answer changes nothing.
        respond(a, 66, seq: setSeq &+ 9)
        XCTAssertEqual(link.runs, 0)
        respond(a, 66, seq: setSeq)
        XCTAssertEqual(link.last?.cmd, .run)
        respond(a, 68, seq: link.last!.seq)
        XCTAssertEqual(link.runs, 1)
        // No HAPTICS_FIRED within 30 s → unconfirmed → the deadline goes back on the strap.
        clock.now = clock.now.addingTimeInterval(31); a.tick(now: clock.now)
        guard case .set(let t)? = link.last?.cmd else { return XCTFail("deadline not re-armed after unconfirmed delivery") }
        XCTAssertEqual(Int(t), Int(o.deadline.timeIntervalSince1970))
        XCTAssertEqual(a.next, o)
        XCTAssertEqual(link.runs, 1)
        XCTAssertEqual(AlarmHistory.summarize(a.history).first?.status, .deliveryUnconfirmed)
        // The deadline still rings (by the re-armed strap alarm) and only then is the occurrence finished.
        respond(a, 66, seq: link.last!.seq); respond(a, 67, seq: link.last!.seq, body: readBack(t))
        clock.now = o.deadline.addingTimeInterval(1); a.tick(now: clock.now)
        XCTAssertEqual(link.runs, 1)                                                  // strap rings itself: no extra buzz
        XCTAssertNotEqual(a.next, o)
    }

    func testRejectedSetFailsAndRestoresDeadline() {
        let (a, link, clock, o) = smartSetup()
        feedHighHR(a, clock, from: o.windowStart.addingTimeInterval(60))
        respond(a, 66, seq: link.last!.seq, ok: false, body: [4, 10])
        XCTAssertEqual(link.runs, 0)
        guard case .set(let t)? = link.last?.cmd else { return XCTFail("deadline not restored") }
        XCTAssertEqual(Int(t), Int(o.deadline.timeIntervalSince1970))
        XCTAssertEqual(AlarmHistory.summarize(a.history).first?.status, .failed)
    }

    /// Live strap events complete the occurrence; a later replay of the same dismissal changes nothing more.
    func testLiveDismissalCompletesAndItsReplayIsHarmless() {
        let (a, link, clock, o) = smartSetup()
        feedHighHR(a, clock, from: o.windowStart.addingTimeInterval(60))
        respond(a, 66, seq: link.last!.seq); respond(a, 68, seq: link.last!.seq)
        clock.now = clock.now.addingTimeInterval(1)
        a.handle(event: event(60, at: clock.now), live: true)                        // HAPTICS_FIRED
        XCTAssertEqual(AlarmHistory.summarize(a.history).first?.status, .strapReportedVibration)
        a.handle(event: event(100, at: clock.now.addingTimeInterval(6), body: [0, 2]), live: true)
        XCTAssertFalse(a.fallbackPending)
        XCTAssertNotEqual(a.next, o)
        a.handle(event: event(100, at: clock.now.addingTimeInterval(6), body: [0, 2]), live: false)   // same event, replayed
        XCTAssertEqual(a.history.filter { $0.kind == AlarmHistoryKind.dismissal && $0.occurrenceId == AlarmController.key(o) }.count, 1)
        XCTAssertEqual(AlarmHistory.summarize(a.history).first { $0.id == AlarmController.key(o) }?.status, .dismissedOnStrap)
        let dupKeys = a.history.compactMap(\.dedupeKey).filter { $0.hasPrefix("strap:100") }
        XCTAssertEqual(Set(dupKeys).count, dupKeys.count)
    }

    /// 2026-12-02: the Mac slept between dark wakes, the link dropped seconds after the early buzz, and the double tap
    /// only came back in the next history pull. That replayed dismissal must finish the occurrence, so neither the
    /// strap's stored fallback nor the Mac rings again at the deadline.
    func testDismissalReplayedAfterTheLinkDroppedFinishesTheEarlyWake() {
        let (a, link, clock, o) = smartSetup()
        feedHighHR(a, clock, from: o.windowStart.addingTimeInterval(60))
        respond(a, 66, seq: link.last!.seq); respond(a, 68, seq: link.last!.seq)
        let rang = clock.now.addingTimeInterval(1)
        a.handle(event: event(60, at: rang), live: true)                             // buzzed…
        link.alarmLinkReady = false; a.linkDropped()                                  // …and the Mac went back to sleep
        XCTAssertTrue(a.fallbackPending)
        // Reconnect ten minutes later; the history pull replays the double tap.
        clock.now = rang.addingTimeInterval(600); link.alarmLinkReady = true; a.tick(now: clock.now)
        a.handle(event: event(14, at: rang.addingTimeInterval(8)), live: false)       // DOUBLE_TAP
        a.handle(event: event(100, at: rang.addingTimeInterval(8), body: [0, 2]), live: false)
        XCTAssertFalse(a.fallbackPending)
        XCTAssertNotEqual(a.next, o)
        XCTAssertEqual(AlarmHistory.summarize(a.history).first { $0.id == AlarmController.key(o) }?.status, .dismissedOnStrap)
        guard case .set(let t)? = link.last?.cmd else { return XCTFail("strap slot not moved to the next occurrence") }
        XCTAssertGreaterThan(Double(t), o.deadline.timeIntervalSince1970 + 3600)
        let runs = link.runs
        for k in 0...20 { at(a, clock, o.deadline.addingTimeInterval(Double(k) * 60)) }
        XCTAssertEqual(link.runs, runs, "no buzz at or after the deadline")
        XCTAssertFalse(a.followUpPending)
    }

    /// A replayed dismissal that no known ring of the occurrence explains (too long after it) changes nothing.
    func testUnattributableReplayedDismissalIsIgnored() {
        let (a, link, clock, o) = smartSetup()
        feedHighHR(a, clock, from: o.windowStart.addingTimeInterval(60))
        respond(a, 66, seq: link.last!.seq); respond(a, 68, seq: link.last!.seq)
        a.handle(event: event(60, at: clock.now), live: true)
        a.handle(event: event(100, at: clock.now.addingTimeInterval(AlarmDeliveryTransaction.dismissalWindow + 60), body: [0, 2]), live: false)
        XCTAssertTrue(a.fallbackPending)
        XCTAssertEqual(a.next, o)
    }

    func testDisconnectDuringDeliveryFailsAndKeepsFallback() {
        let (a, link, clock, o) = smartSetup()
        feedHighHR(a, clock, from: o.windowStart.addingTimeInterval(60))
        link.alarmLinkReady = false
        a.linkDropped()
        XCTAssertEqual(AlarmHistory.summarize(a.history).first?.status, .failed)
        XCTAssertTrue(a.fallbackPending)
        XCTAssertEqual(a.next, o)
    }

    // MARK: stream ownership, restart, persistence

    func testStreamOwnershipReleasedOnDeletion() {
        let (a, link, clock, o) = smartSetup()
        clock.now = o.windowStart.addingTimeInterval(30); a.tick(now: clock.now)
        XCTAssertTrue(link.owners.contains(AlarmController.realtimeOwner))
        a.delete(o.alarmId)
        XCTAssertFalse(link.owners.contains(AlarmController.realtimeOwner))
    }

    func testRestartAfterEarlyWakeDoesNotBuzzEarlyAgain() {
        let (a, link, clock, o) = smartSetup()
        feedHighHR(a, clock, from: o.windowStart.addingTimeInterval(60))
        XCTAssertTrue(a.fallbackPending)
        // Relaunch: same defaults, new controller and link.
        let link2 = FakeLink()
        let b = AlarmController(defaults: defaults, now: { clock.now }, notifier: FakeNotifier())
        b.baseline = { WakeBaseline(bpm: 55, source: "test", asOf: clock.now.addingTimeInterval(-86_400)) }
        b.attach(link: link2)
        XCTAssertEqual(b.next, o)
        XCTAssertTrue(b.fallbackPending)
        let before = link2.sent.count
        feedHighHR(b, clock, from: clock.now.addingTimeInterval(120))
        XCTAssertEqual(link2.sent.count, before)                                      // no second early buzz
        _ = link
    }

    func testHistoryFailureIsSurfacedAndNeverBlocksDelivery() async {
        let sink = FakeSink()
        await sink.setFail(true)
        let (a, link, clock, o) = smartSetup(sink: sink)
        feedHighHR(a, clock, from: o.windowStart.addingTimeInterval(60))
        guard case .set? = link.last?.cmd else { return XCTFail("delivery must not wait for history") }
        for _ in 0..<20 where a.historyWarning == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNotNil(a.historyWarning)
        await sink.setFail(false)
        a.tick(now: clock.now.addingTimeInterval(1))                                  // the next tick retries the queue
        for _ in 0..<20 where a.historyWarning != nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNil(a.historyWarning)
        let saved = await sink.rows
        XCTAssertTrue(saved.contains { $0.kind == AlarmHistoryKind.decision })
    }

    // MARK: deadline follow-up, backup buzz, missed

    /// An exact alarm 5 min ahead, the deadline stored on the strap and read back.
    private func exactSetup(linkReady: Bool = true) -> (AlarmController, FakeLink, Clock, AlarmOccurrence) {
        verifiedCapabilities()
        let start = Calendar.current.date(bySetting: .second, value: 0, of: Date())!
        let clock = Clock(start)
        let link = FakeLink()
        link.alarmLinkReady = linkReady
        let a = AlarmController(defaults: defaults, now: { clock.now }, notifier: FakeNotifier())
        a.attach(link: link)
        a.save(alarm(weekdays: Set(1...7), from: start, minutesAhead: 5))
        let o = a.next!
        if linkReady, case .set(let target)? = link.last?.cmd {
            respond(a, 66, seq: link.last!.seq)
            respond(a, 67, seq: link.last!.seq, body: readBack(target))
            XCTAssertEqual(a.states[o.alarmId], .confirmedOnDevice)
        }
        return (a, link, clock, o)
    }
    /// Ring-now SETs sent for the occurrence with this deadline (not the next day's deadline arm).
    private func ringNowSets(_ link: FakeLink, after deadline: Date) -> Int {
        link.sent.filter {
            if case .set(let t) = $0.cmd { let d = Double(t) - deadline.timeIntervalSince1970; return d > 30 && d < 2 * 3600 }
            return false
        }.count
    }
    private func at(_ a: AlarmController, _ clock: Clock, _ d: Date) { clock.now = d; a.tick(now: d) }

    func testStoredAlarmThatDoesNotReportRingingGetsABackupBuzz() {
        let (a, link, clock, o) = exactSetup()
        at(a, clock, o.deadline.addingTimeInterval(1))
        XCTAssertEqual(link.runs, 0, "the strap's own alarm is expected to ring first")
        XCTAssertTrue(a.followUpPending)
        at(a, clock, o.deadline.addingTimeInterval(60))
        XCTAssertEqual(ringNowSets(link, after: o.deadline), 0, "no buzz on top of a possibly ringing strap")
        at(a, clock, o.deadline.addingTimeInterval(AlarmController.storedAlarmGrace + 2))
        XCTAssertEqual(ringNowSets(link, after: o.deadline), 1, "nothing reported: backup buzz")
        XCTAssertTrue(a.history.contains { $0.kind == AlarmHistoryKind.followUp })
    }

    func testStrapDismissalOfTheStoredAlarmEndsTheFollowUp() {
        let (a, link, clock, o) = exactSetup()
        at(a, clock, o.deadline.addingTimeInterval(1))
        a.handle(event: event(57, at: o.deadline), live: true)                                  // STRAP_DRIVEN_ALARM_EXECUTED
        a.handle(event: event(100, at: o.deadline.addingTimeInterval(20), body: [0, 2]), live: true)   // dismissed
        XCTAssertFalse(a.followUpPending)
        for k in 1...10 { at(a, clock, o.deadline.addingTimeInterval(Double(k) * 120)) }
        XCTAssertEqual(ringNowSets(link, after: o.deadline), 0)
        XCTAssertEqual(AlarmHistory.summarize(a.history).first { $0.id == AlarmController.key(o) }?.status, .dismissedOnStrap)
    }

    func testUndismissedDeadlineBuzzesAgainThenStops() {
        let (a, link, clock, o) = exactSetup()
        at(a, clock, o.deadline.addingTimeInterval(1))
        a.handle(event: event(57, at: o.deadline), live: true)                                  // it rang…
        a.handle(event: event(100, at: o.deadline.addingTimeInterval(30), body: [0, 0]), live: true)   // …and expired
        for k in 1...40 {
            at(a, clock, o.deadline.addingTimeInterval(Double(k) * 30))
            // Answer each ring-now SET/RUN so the delivery can settle and the next follow-up can go out.
            if case .set? = link.last?.cmd, ringNowSets(link, after: o.deadline) > 0 { respond(a, 66, seq: link.last!.seq) }
            if link.last?.cmd == .run { respond(a, 68, seq: link.last!.seq) }
        }
        XCTAssertEqual(ringNowSets(link, after: o.deadline), AlarmController.maxFollowUps)
        XCTAssertFalse(a.followUpPending, "stops after its limit")
        XCTAssertEqual(AlarmHistory.summarize(a.history).first { $0.id == AlarmController.key(o) }?.followUpBuzzes, AlarmController.maxFollowUps)
    }

    func testHistoryReplayDismissalOfTheStoredAlarmEndsTheFollowUp() {
        let (a, link, clock, o) = exactSetup()
        at(a, clock, o.deadline.addingTimeInterval(1))
        a.handle(event: event(57, at: o.deadline), live: false)                                 // matched by stored time
        a.handle(event: event(100, at: o.deadline.addingTimeInterval(20), body: [0, 2]), live: false)
        XCTAssertFalse(a.followUpPending)
        for k in 1...10 { at(a, clock, o.deadline.addingTimeInterval(Double(k) * 120)) }
        XCTAssertEqual(ringNowSets(link, after: o.deadline), 0)
        XCTAssertEqual(AlarmHistory.summarize(a.history).first { $0.id == AlarmController.key(o) }?.status, .dismissedOnStrap)
    }

    /// The link dropped before the deadline and the Mac woke minutes late: the strap's stored alarm already rang by
    /// itself, so NOOP doesn't buzz on top of it, and doesn't follow up blind (a double tap could not be seen) unless
    /// the strap later reports that ring ended without a dismissal.
    func testLateMacAfterLinkLossNeitherDoubleRingsNorFollowsUpBlind() {
        let (a, link, clock, o) = exactSetup()
        at(a, clock, o.deadline.addingTimeInterval(-300))
        link.alarmLinkReady = false; a.linkDropped()
        clock.now = o.deadline.addingTimeInterval(174); link.alarmLinkReady = true; a.tick(now: clock.now)
        XCTAssertTrue(a.followUpPending)
        for k in 1...12 { at(a, clock, o.deadline.addingTimeInterval(174 + Double(k) * 30)) }
        XCTAssertEqual(ringNowSets(link, after: o.deadline), 0, "no buzz on top of the strap's own alarm, none blind")
        XCTAssertTrue(a.followUpPending)
        // The pull replays the stored alarm ringing and expiring undismissed: now a follow-up buzz is right.
        a.handle(event: event(57, at: o.deadline), live: false)
        a.handle(event: event(100, at: o.deadline.addingTimeInterval(60), body: [0, 0]), live: false)
        at(a, clock, clock.now.addingTimeInterval(30))
        XCTAssertEqual(ringNowSets(link, after: o.deadline), 1)
    }

    func testBlindFollowUpStopsAtTheHorizon() {
        let (a, link, clock, o) = exactSetup()
        link.alarmLinkReady = false; a.linkDropped()
        clock.now = o.deadline.addingTimeInterval(60); link.alarmLinkReady = true; a.tick(now: clock.now)
        for k in 1...50 { at(a, clock, o.deadline.addingTimeInterval(60 + Double(k) * 30)) }
        XCTAssertEqual(ringNowSets(link, after: o.deadline), 0)
        XCTAssertFalse(a.followUpPending)
    }

    func testInAppDismissalEndsTheFollowUp() {
        let (a, link, clock, o) = exactSetup()
        at(a, clock, o.deadline.addingTimeInterval(1))
        a.dismissPendingFallback()
        XCTAssertFalse(a.followUpPending)
        for k in 1...10 { at(a, clock, o.deadline.addingTimeInterval(Double(k) * 120)) }
        XCTAssertEqual(ringNowSets(link, after: o.deadline), 0)
        XCTAssertEqual(AlarmHistory.summarize(a.history).first { $0.id == AlarmController.key(o) }?.status, .dismissedInApp)
    }

    func testUnreachableStrapRecordsFollowUpsWithoutClaimingDelivery() {
        let (a, link, clock, o) = exactSetup(linkReady: false)
        for k in 0...12 { at(a, clock, o.deadline.addingTimeInterval(1 + Double(k) * 120)) }
        XCTAssertEqual(link.runs, 0)
        let s = AlarmHistory.summarize(a.history).first { $0.id == AlarmController.key(o) }
        XCTAssertEqual(s?.status, .ringingOnMac)
        XCTAssertNil(s?.vibrationReportedAt)
        XCTAssertFalse(a.followUpPending)
    }

    func testDeadlineSeenLongAfterIsMissedNotRung() {
        let (a, link, clock, o) = exactSetup()
        at(a, clock, o.deadline.addingTimeInterval(-60))
        a.hostPowerChanged(asleep: true)
        clock.now = o.deadline.addingTimeInterval(AlarmController.maxLateRing + 600)        // the Mac slept through it
        a.hostPowerChanged(asleep: false)                                                   // waking ticks at once
        XCTAssertEqual(link.runs, 0)
        XCTAssertEqual(ringNowSets(link, after: o.deadline), 0)
        XCTAssertNotEqual(a.next, o)
        let s = AlarmHistory.summarize(a.history).first { $0.id == AlarmController.key(o) }
        XCTAssertEqual(s?.status, .missed)
        XCTAssertEqual(s?.hostNotes, ["macSleep", "macWake"])
    }

    func testRelaunchAfterAPassedFallbackRecordsItMissed() {
        let (a, _, clock, o) = smartSetup()
        feedHighHR(a, clock, from: o.windowStart.addingTimeInterval(60))
        XCTAssertTrue(a.fallbackPending)
        clock.now = o.deadline.addingTimeInterval(3600)
        let b = AlarmController(defaults: defaults, now: { clock.now }, notifier: FakeNotifier())
        XCTAssertFalse(b.fallbackPending)
        XCTAssertEqual(AlarmHistory.summarize(b.history).first { $0.id == AlarmController.key(o) }?.status, .missed)
    }

    func testWindowRecordsLiveEvidenceSummaries() {
        let (a, _, clock, o) = smartSetup()
        at(a, clock, o.windowStart.addingTimeInterval(-300))
        XCTAssertEqual(a.history.filter { $0.kind == AlarmHistoryKind.evidence }.count, 1)
        let f = AlarmHistory.fields(a.history.first { $0.kind == AlarmHistoryKind.evidence }!.payload)
        XCTAssertEqual((f["liveSamples"] as? NSNumber)?.intValue, 0, "no live HR yet is recorded as zero, not assumed")
    }

    // MARK: already awake (issue #15)

    private func setTargets(_ link: FakeLink) -> [UInt32] {
        link.sent.compactMap { if case .set(let t) = $0.cmd { return t }; return nil }
    }

    func testSkipBeforeWindowMovesTheStrapDeadlineAndKeepsTheSchedule() {
        let (a, link, clock, o) = smartSetup()
        clock.now = o.windowStart.addingTimeInterval(-15 * 60)
        XCTAssertTrue(a.canSkipNext(at: clock.now))
        a.skipNextAsAwake()
        let n = try! XCTUnwrap(a.next)
        XCTAssertGreaterThan(n.deadline, o.deadline.addingTimeInterval(23 * 3600), "the following occurrence stays scheduled")
        XCTAssertEqual(a.alarms.first?.enabled, true)
        XCTAssertEqual(setTargets(link).last.map(Int.init), Int(n.deadline.timeIntervalSince1970), "strap slot moved to the next occurrence")
        let s = AlarmHistory.summarize(a.history).first { $0.id == AlarmController.key(o) }
        XCTAssertEqual(s?.status, .skippedAwake)
        XCTAssertEqual(s?.skipReason, "alreadyAwake")
        // Through the window and past the deadline: no ring, no buzz, no follow-up.
        let runs = link.runs, sets = setTargets(link).count
        feedHighHR(a, clock, from: o.windowStart.addingTimeInterval(60))
        for k in 0...10 { at(a, clock, o.deadline.addingTimeInterval(Double(k) * 60)) }
        XCTAssertEqual(link.runs, runs)
        XCTAssertEqual(setTargets(link).count, sets)
        XCTAssertFalse(a.followUpPending)
        XCTAssertFalse(a.history.contains { $0.occurrenceId == AlarmController.key(o) && $0.kind == AlarmHistoryKind.decision })
    }

    func testSkipInsideTheWindowReleasesTheStream() {
        let (a, link, clock, o) = smartSetup()
        at(a, clock, o.windowStart.addingTimeInterval(30))
        XCTAssertTrue(link.owners.contains(AlarmController.realtimeOwner))
        a.skipNextAsAwake()
        XCTAssertFalse(link.owners.contains(AlarmController.realtimeOwner))
        XCTAssertNotEqual(a.next, o)
        XCTAssertEqual(AlarmHistory.fields(a.history.first { $0.kind == AlarmHistoryKind.skipped }?.payload)["phase"] as? String, "inWindow")
    }

    func testSkipSurvivesRestart() {
        let (a, _, clock, o) = smartSetup()
        a.skipNextAsAwake()
        let b = AlarmController(defaults: defaults, now: { clock.now }, notifier: FakeNotifier())
        b.attach(link: FakeLink())
        XCTAssertNotEqual(b.next, o)
        XCTAssertEqual(b.next?.alarmId, o.alarmId)
        at(b, clock, o.deadline.addingTimeInterval(1))
        XCTAssertFalse(b.followUpPending)
    }

    func testSkipWithPendingEarlyWakeFallbackDismissesIt() {
        let (a, _, clock, o) = smartSetup()
        feedHighHR(a, clock, from: o.windowStart.addingTimeInterval(60))
        XCTAssertTrue(a.fallbackPending)
        XCTAssertFalse(a.canSkipNext(), "an occurrence that already rang is dismissed, not skipped")
        a.skipNextAsAwake()
        XCTAssertFalse(a.fallbackPending)
        XCTAssertNotEqual(a.next, o)
        XCTAssertEqual(AlarmHistory.summarize(a.history).first { $0.id == AlarmController.key(o) }?.status, .dismissedInApp)
    }

    func testSkipDuringFollowUpEndsIt() {
        let (a, link, clock, o) = exactSetup()
        at(a, clock, o.deadline.addingTimeInterval(1))
        XCTAssertTrue(a.followUpPending)
        a.skipNextAsAwake()
        XCTAssertFalse(a.followUpPending)
        for k in 1...10 { at(a, clock, o.deadline.addingTimeInterval(Double(k) * 120)) }
        XCTAssertEqual(ringNowSets(link, after: o.deadline), 0)
    }

    // MARK: dismissal racing the Mac notification (issue #15 review)

    /// Let queued main-actor tasks (notification submissions) run.
    private func drain() async { for _ in 0..<20 { await Task.yield() } }
    private func notificationOutcomes(_ a: AlarmController, _ key: String) -> [String] {
        a.history.filter { $0.occurrenceId == key && $0.kind == AlarmHistoryKind.notification }
            .compactMap { AlarmHistory.fields($0.payload)["outcome"] as? String }
    }
    private func exactSetup(notifier: FakeNotifier) -> (AlarmController, FakeLink, Clock, AlarmOccurrence) {
        verifiedCapabilities()
        let start = Calendar.current.date(bySetting: .second, value: 0, of: Date())!
        let clock = Clock(start)
        let link = FakeLink()
        let a = AlarmController(defaults: defaults, now: { clock.now }, notifier: notifier)
        a.attach(link: link)
        a.save(alarm(weekdays: Set(1...7), from: start, minutesAhead: 30))
        return (a, link, clock, a.next!)
    }

    func testDismissalWhileTheDeadlineNotificationIsSuspendedShowsNothing() async {
        let n = FakeNotifier(); n.suspend = true
        let (a, link, clock, o) = exactSetup(notifier: n)
        let key = AlarmController.key(o)
        at(a, clock, o.deadline.addingTimeInterval(1))
        await drain()
        XCTAssertEqual(n.suspended, 1, "the submission is waiting on the system")
        a.dismissPendingFallback()                                   // "I'm awake" while it waits
        n.resume()
        await drain()
        XCTAssertEqual(n.posts, 0, "no notification after the dismissal")
        XCTAssertTrue(n.shown.isEmpty)
        XCTAssertEqual(notificationOutcomes(a, key), ["withdrawn"])
        // And nothing follows for this occurrence: no follow-up buzz, no later notification.
        n.suspend = false
        let buzzes = ringNowSets(link, after: o.deadline)
        for k in 1...10 { at(a, clock, o.deadline.addingTimeInterval(Double(k) * 120)) }
        await drain()
        XCTAssertEqual(n.posts, 0)
        XCTAssertEqual(ringNowSets(link, after: o.deadline), buzzes, "no further buzz once dismissed")
        XCTAssertFalse(a.followUpPending)
        // The schedule is untouched, and a fresh launch still has the following occurrence.
        XCTAssertGreaterThan(try! XCTUnwrap(a.next).deadline, o.deadline.addingTimeInterval(23 * 3600))
        let b = AlarmController(defaults: defaults, now: { clock.now }, notifier: FakeNotifier())
        b.attach(link: FakeLink())
        XCTAssertEqual(b.next?.alarmId, o.alarmId)
        XCTAssertNotEqual(b.next, o)
        XCTAssertFalse(b.followUpPending)
    }

    func testDismissalWhileAFollowUpNotificationIsSuspendedShowsNothing() async {
        let n = FakeNotifier()
        let (a, _, clock, o) = exactSetup(notifier: n)
        let key = AlarmController.key(o)
        at(a, clock, o.deadline.addingTimeInterval(1))
        await drain()
        XCTAssertEqual(n.shown, [AlarmController.notificationId(key, .deadline)])
        n.suspend = true
        var t = o.deadline.addingTimeInterval(1)
        while n.suspended == 0, t < o.deadline.addingTimeInterval(15 * 60) {   // run on to the first follow-up buzz
            t = t.addingTimeInterval(30); at(a, clock, t); await drain()
        }
        XCTAssertEqual(n.suspended, 1)
        a.skipNextAsAwake()                                          // routes to the follow-up dismissal
        n.resume()
        await drain()
        XCTAssertEqual(n.posts, 1, "only the first ring was ever shown")
        XCTAssertTrue(n.shown.isEmpty, "the delivered ring is taken down with the dismissal")
        XCTAssertTrue(n.withdrawn.contains(AlarmController.notificationId(key, .followUp(1))))
        XCTAssertEqual(notificationOutcomes(a, key).sorted(), ["submitted", "withdrawn"])
    }

    func testDismissedEarlyWakeWithdrawsItsNotificationAndKeepsTheNextOccurrence() async {
        let n = FakeNotifier(); n.suspend = true
        verifiedCapabilities()
        let start = Calendar.current.date(bySetting: .second, value: 0, of: Date())!
        let clock = Clock(start)
        let a = AlarmController(defaults: defaults, now: { clock.now }, notifier: n)
        a.baseline = { WakeBaseline(bpm: 55, source: "test", asOf: clock.now.addingTimeInterval(-86_400)) }
        a.attach(link: FakeLink())
        a.save(alarm(weekdays: Set(1...7), mode: .smart(windowMin: 30), from: start, minutesAhead: 40))
        let o = a.next!
        feedHighHR(a, clock, from: o.windowStart.addingTimeInterval(60))
        XCTAssertTrue(a.fallbackPending)
        await drain()
        XCTAssertEqual(n.suspended, 1)
        a.dismissPendingFallback()
        n.resume()
        await drain()
        XCTAssertEqual(n.posts, 0)
        XCTAssertEqual(notificationOutcomes(a, AlarmController.key(o)), ["withdrawn"])
        at(a, clock, o.deadline.addingTimeInterval(1))               // the old deadline passes silently
        await drain()
        XCTAssertEqual(n.posts, 0)
        XCTAssertFalse(a.followUpPending)
        XCTAssertEqual(a.next?.alarmId, o.alarmId)
        XCTAssertNotEqual(a.next, o)
    }

    func testNotificationIdentifiersAreScopedToTheOccurrence() async {
        let n = FakeNotifier()
        let (a, _, clock, o) = exactSetup(notifier: n)
        at(a, clock, o.deadline.addingTimeInterval(1))
        await drain()
        let key = AlarmController.key(o)
        XCTAssertEqual(n.shown, ["noop.alarm.\(key).deadline"])
        XCTAssertEqual(Set(AlarmController.notificationIds(for: key)).count, 2 + AlarmController.maxFollowUps)
        XCTAssertTrue(AlarmController.notificationIds(for: key).allSatisfy { $0.contains(key) })
    }

    func testSkipIsOnlyOfferedWithinTheHorizonAndBeforeTheDeadline() {
        let (a, _, clock, o) = exactSetup()
        XCTAssertFalse(a.canSkipNext(at: o.deadline.addingTimeInterval(-AlarmController.skipHorizon - 60)))
        XCTAssertTrue(a.canSkipNext(at: o.deadline.addingTimeInterval(-60)))
        XCTAssertFalse(a.canSkipNext(at: o.deadline.addingTimeInterval(1)))
        _ = clock
    }

    func testSkipWhileStrapUnreachableSaysTheStrapMayStillBuzzThenReArmsOnReconnect() {
        let (a, link, clock, o) = exactSetup()
        link.alarmLinkReady = false
        a.skipNextAsAwake()
        XCTAssertTrue(a.status?.contains("may buzz") == true)
        let skipped = AlarmHistory.fields(a.history.first { $0.kind == AlarmHistoryKind.skipped }?.payload)
        XCTAssertEqual(skipped["strapAlarmStored"] as? Bool, true)
        XCTAssertEqual(skipped["strapReachable"] as? Bool, false)
        link.alarmLinkReady = true
        a.syncDeviceAlarm()                                                                    // what AppModel does on reconnect
        let n = try! XCTUnwrap(a.next)
        XCTAssertEqual(setTargets(link).last.map(Int.init), Int(n.deadline.timeIntervalSince1970))
        // If the old stored alarm still rang, it is recorded, never followed up.
        a.handle(event: event(57, at: o.deadline), live: true)
        at(a, clock, o.deadline.addingTimeInterval(AlarmController.storedAlarmGrace + 5))
        XCTAssertFalse(a.followUpPending)
        XCTAssertEqual(AlarmHistory.summarize(a.history).first { $0.id == AlarmController.key(o) }?.status, .skippedAwake)
    }
}


// MARK: read before write (issue #25: the slot was re-SET on every clock measurement)

@MainActor
extension AlarmControllerTests {
    private func sets(_ link: FakeLink) -> Int { link.sent.filter { if case .set = $0.cmd { return true }; return false }.count }

    func testRepeatedClockMeasurementsVerifyInsteadOfRewriting() {
        let (a, link, _, o) = exactSetup()
        let target = try! XCTUnwrap(setTargets(link).last)
        XCTAssertEqual(sets(link), 1)
        for _ in 0..<4 {                                       // what AppModel does on each connect / history pull
            a.syncDeviceAlarm()
            XCTAssertEqual(link.last?.cmd, .get, "a stored occurrence is checked with a read-only GET")
            respond(a, 67, seq: link.last!.seq, body: readBack(target))
            XCTAssertEqual(a.states[o.alarmId], .confirmedOnDevice)
        }
        XCTAssertEqual(sets(link), 1, "no further writes while the strap holds the stored time")
        let verify = a.history.filter { AlarmHistory.fields($0.payload)["purpose"] as? String == "verify" }
        XCTAssertFalse(verify.isEmpty)
    }

    func testVerifyFindingADifferentTimeWritesTheSlotAgain() {
        let (a, link, _, o) = exactSetup()
        let target = try! XCTUnwrap(setTargets(link).last)
        for stored: [UInt8] in [readBack(0), readBack(target &+ 600)] {   // emptied (reboot / rang) or overwritten by another app
            a.syncDeviceAlarm()
            XCTAssertEqual(link.last?.cmd, .get)
            respond(a, 67, seq: link.last!.seq, body: stored)
            XCTAssertEqual(link.last?.cmd, .set(strapSeconds: target), "different time on the strap: SET again")
            respond(a, 66, seq: link.last!.seq)
            XCTAssertEqual(link.last?.cmd, .get)
            respond(a, 67, seq: link.last!.seq, body: readBack(target))
            XCTAssertEqual(a.states[o.alarmId], .confirmedOnDevice)
        }
        // Verified again afterwards: back to read-only checks.
        a.syncDeviceAlarm()
        XCTAssertEqual(link.last?.cmd, .get)
    }

    func testFailedVerifyReplyWritesTheSlotAgain() {
        let (a, link, _, _) = exactSetup()
        let target = try! XCTUnwrap(setTargets(link).last)
        a.syncDeviceAlarm()
        respond(a, 67, seq: link.last!.seq, ok: false, body: [4, 0])
        XCTAssertEqual(link.last?.cmd, .set(strapSeconds: target))
    }

    func testReconnectVerifiesBeforeWriting() {
        let (a, link, _, o) = exactSetup()
        let target = try! XCTUnwrap(setTargets(link).last)
        a.linkDropped()
        a.syncDeviceAlarm()
        XCTAssertEqual(link.last?.cmd, .get)
        respond(a, 67, seq: link.last!.seq, body: readBack(target))
        XCTAssertEqual(a.states[o.alarmId], .confirmedOnDevice)
        XCTAssertEqual(sets(link), 1)
    }

    func testMovedClockEstimateWritesTheSlotAgain() {
        let (a, link, _, _) = exactSetup()
        let target = try! XCTUnwrap(setTargets(link).last)
        link.alarmClock = ClockEstimate(offset: 1, uncertainty: 0.5, measuredAt: 1)      // within tolerance
        a.syncDeviceAlarm()
        XCTAssertEqual(link.last?.cmd, .get)
        respond(a, 67, seq: link.last!.seq, body: readBack(target))
        link.alarmClock = ClockEstimate(offset: 10, uncertainty: 0.5, measuredAt: 2)     // strap target moved 10 s
        a.syncDeviceAlarm()
        XCTAssertEqual(link.last?.cmd, .set(strapSeconds: target - 10))
    }

    func testUnansweredVerifyTimesOutAndDoesNotBlockLaterChecks() {
        let (a, link, clock, _) = exactSetup()
        a.syncDeviceAlarm()
        XCTAssertEqual(link.last?.cmd, .get)
        let before = link.sent.count
        clock.now = clock.now.addingTimeInterval(AlarmDeliveryTransaction.responseTimeout + 1)
        a.tick(now: clock.now)
        XCTAssertTrue(a.history.contains { $0.kind == AlarmHistoryKind.commandTimedOut })
        a.syncDeviceAlarm()
        XCTAssertEqual(link.sent.count, before + 1)
        XCTAssertEqual(link.last?.cmd, .get)
    }

    // MARK: just the next alarm

    /// 05:00 today, a 07:00 every-day exact alarm, no strap.
    private func nextOnlySetup() -> (AlarmController, Clock, AlarmSpec) {
        let start = Calendar.current.date(bySettingHour: 5, minute: 0, second: 0, of: Date())!
        let clock = Clock(start)
        let a = AlarmController(defaults: defaults, now: { clock.now }, notifier: FakeNotifier())
        a.attach(link: FakeLink())
        let spec = AlarmSpec(hour: 7, minute: 0, weekdays: Set(1...7))
        a.save(spec)
        return (a, clock, spec)
    }
    private func decided(_ a: AlarmController, _ key: String) -> Bool {
        a.history.contains { $0.occurrenceId == key && $0.kind == AlarmHistoryKind.decision }
    }

    func testNextOnlyChangeRingsOnceThenTheScheduleCarriesOn() throws {
        let (a, clock, spec) = nextOnlySetup()
        let usual = try XCTUnwrap(a.next)
        var edited = spec; edited.hour = 6
        XCTAssertTrue(a.saveNextOnly(edited))
        XCTAssertEqual(a.alarms.first { $0.id == spec.id }, spec, "the schedule itself is unchanged")
        let once = try XCTUnwrap(a.next)
        XCTAssertNotEqual(once.alarmId, spec.id)
        XCTAssertEqual(once.deadline, usual.deadline.addingTimeInterval(-3600))
        at(a, clock, once.deadline.addingTimeInterval(1))
        XCTAssertTrue(decided(a, AlarmController.key(once)))
        XCTAssertEqual(a.alarms, [spec], "the one-off is removed once it rang")
        a.dismissPendingFallback()
        // The usual 07:00 that day stays silent; tomorrow's rings as scheduled.
        at(a, clock, usual.deadline.addingTimeInterval(1))
        XCTAssertFalse(decided(a, AlarmController.key(usual)))
        let n = try XCTUnwrap(a.next)
        XCTAssertEqual(n.alarmId, spec.id)
        XCTAssertGreaterThan(n.deadline, usual.deadline.addingTimeInterval(23 * 3600))
    }

    func testNextOnlyIsOfferedOnlyForASwitchedOnScheduleAndAFutureTime() {
        let (a, _, spec) = nextOnlySetup()
        var passed = spec; passed.hour = 4; passed.minute = 30
        XCTAssertTrue(a.offersNextOnly(passed))
        XCTAssertNil(a.nextOnlyOverride(for: passed), "04:30 has already passed on the next alarm's day")
        XCTAssertFalse(a.saveNextOnly(passed))
        var days = spec; days.weekdays = [2, 3]
        XCTAssertFalse(a.offersNextOnly(days), "a day change is a schedule change")
        XCTAssertFalse(a.offersNextOnly(AlarmSpec(hour: 6, minute: 0)), "a new alarm")
        let once = AlarmSpec(hour: 8, minute: 0); a.save(once)
        XCTAssertFalse(a.offersNextOnly(once), "a one-off alarm")
        var off = spec; off.enabled = false; a.save(off)
        XCTAssertFalse(a.offersNextOnly(off))
    }

    func testSavingNextOnlyAgainReplacesTheSameDay() throws {
        let (a, _, spec) = nextOnlySetup()
        var e = spec; e.hour = 6; a.saveNextOnly(e)
        let first = try XCTUnwrap(a.override(of: spec.id))
        e.hour = 6; e.minute = 30; a.saveNextOnly(e)
        XCTAssertEqual(a.alarms.count, 2)
        XCTAssertEqual(a.override(of: spec.id)?.id, first.id)
        XCTAssertEqual(a.override(of: spec.id)?.onlyOn, first.onlyOn)
        XCTAssertEqual(a.override(of: spec.id)?.minute, 30)
    }

    func testSwitchingOffOrDeletingTheOneOffBringsTheUsualAlarmBack() throws {
        let (a, _, spec) = nextOnlySetup()
        let usual = try XCTUnwrap(a.next)
        var e = spec; e.hour = 6; a.saveNextOnly(e)
        var o = try XCTUnwrap(a.override(of: spec.id))
        o.enabled = false; a.save(o)
        XCTAssertEqual(a.next, usual)
        a.delete(o.id)
        XCTAssertEqual(a.next, usual)
        a.saveNextOnly(e)
        a.delete(spec.id)
        XCTAssertTrue(a.alarms.isEmpty, "deleting the schedule removes its one-off")
        XCTAssertNil(a.next)
    }

    func testOneOffSurvivesRestartAndExpiresWithItsDay() throws {
        let (a, clock, spec) = nextOnlySetup()
        var e = spec; e.hour = 6; a.saveNextOnly(e)
        let once = try XCTUnwrap(a.next)
        let b = AlarmController(defaults: defaults, now: { clock.now }, notifier: FakeNotifier())
        b.attach(link: FakeLink())
        XCTAssertEqual(b.next, once)
        // NOOP not running until the next afternoon: the one-off is retired, the schedule carries on.
        clock.now = once.deadline.addingTimeInterval(30 * 3600)
        let c = AlarmController(defaults: defaults, now: { clock.now }, notifier: FakeNotifier())
        c.attach(link: FakeLink())
        XCTAssertEqual(c.alarms, [spec])
        XCTAssertEqual(c.next?.alarmId, spec.id)
    }

    // MARK: which device rings (iPhone holds the strap link)

    /// The Mac in companion mode: it shows the phone's alarms, and never rings or writes to the strap.
    func testOffDutyShowsTheOtherDevicesAlarmsAndStaysSilent() {
        let (a, link, clock, o) = smartSetup()
        var onDuty = true
        a.onDuty = { onDuty }
        onDuty = false
        a.dutyChanged()
        let sent = link.sent.count
        let phones = alarm(weekdays: Set(1...7), from: clock.now, minutesAhead: 20)
        a.mirror([phones], ownsStrapSlot: true)
        XCTAssertEqual(a.alarms, [phones])
        XCTAssertEqual(a.next?.alarmId, phones.id)
        for k in 0...60 { at(a, clock, o.windowStart.addingTimeInterval(Double(k) * 60)) }
        XCTAssertEqual(link.sent.count, sent, "nothing sent to the strap")
        XCTAssertTrue(link.owners.isEmpty)
        XCTAssertFalse(a.isRinging)
        XCTAssertGreaterThan(a.next!.deadline, clock.now.addingTimeInterval(-60), "next alarm stays current")
        XCTAssertTrue(a.warnings(battery: 5, connected: false).isEmpty)
        // The strap comes back to this device: the same alarms carry on here.
        onDuty = true
        a.dutyChanged()
        XCTAssertGreaterThan(link.sent.count, sent)
    }

    func testMirrorIsIgnoredOnTheDeviceThatRings() {
        let (a, _, _, o) = smartSetup()
        a.mirror([], ownsStrapSlot: false)
        XCTAssertEqual(a.next, o)
    }

    /// The phone's first contact with the Mac takes over its alarms once, without doubling ones already there.
    func testAdoptAddsOnlyAlarmsNotAlreadyHere() {
        let (a, _, _, _) = smartSetup()
        let mine = a.alarms[0]
        var sameTime = mine; sameTime.id = "mac-copy"
        let other = AlarmSpec(id: "mac-2", hour: (mine.hour + 5) % 24, minute: 0, weekdays: [7])
        a.adopt([mine, sameTime, other], ownsStrapSlot: true)
        XCTAssertEqual(a.alarms.map(\.id), [mine.id, "mac-2"])
        a.adopt([mine, sameTime, other], ownsStrapSlot: true)
        XCTAssertEqual(a.alarms.count, 2)
    }

    // MARK: iPhone: repeats and the double tap

    /// Exact alarm 20 min ahead on a phone that stays awake on the strap's stream; the strap rings by itself.
    private func phoneRing() -> (AlarmController, FakeLink, Clock, AlarmOccurrence) {
        let (a, link, clock, _) = smartSetup()
        a.keepsAwakeOnStream = true
        var spec = a.alarms[0]; spec.mode = .exact
        a.save(spec)
        let o = a.next!
        // Same time: NOOP only reads the slot back.
        XCTAssertEqual(link.last?.cmd, .get)
        respond(a, 67, seq: link.last!.seq, body: readBack(UInt32(o.deadline.timeIntervalSince1970)))
        XCTAssertEqual(a.states[o.alarmId], .confirmedOnDevice)
        at(a, clock, o.deadline.addingTimeInterval(-660))
        XCTAssertFalse(link.owners.isEmpty, "stream starts before the alarm so iOS keeps NOOP running")
        at(a, clock, o.deadline.addingTimeInterval(1))
        a.handle(event: event(57, at: o.deadline), live: true)
        XCTAssertTrue(a.isRinging)
        return (a, link, clock, o)
    }

    func testUndismissedAlarmRepeatsAndTheStreamLastsUntilItEnds() {
        let (a, link, clock, o) = phoneRing()
        a.handle(event: event(100, at: o.deadline.addingTimeInterval(30), body: [0, 1]), live: true)   // buzz ended by itself
        XCTAssertTrue(a.isRinging)
        for k in 1...25 {
            at(a, clock, o.deadline.addingTimeInterval(Double(k) * 60))
            if case .set? = link.last?.cmd, a.isRinging { respond(a, 66, seq: link.last!.seq) }
            if link.last?.cmd == .run {
                respond(a, 68, seq: link.last!.seq)
                a.handle(event: event(60, at: clock.now), live: true)
            }
            if a.isRinging { XCTAssertFalse(link.owners.isEmpty) }
        }
        XCTAssertGreaterThanOrEqual(link.runs, 1, "it buzzed again")
        XCTAssertLessThanOrEqual(link.runs, AlarmController.maxFollowUps)
        XCTAssertFalse(a.isRinging)
        XCTAssertTrue(link.owners.isEmpty, "stream released afterwards")
    }

    /// The tap can come after the buzz ended, when the strap reports no user dismissal of it.
    func testDoubleTapAfterTheBuzzEndedStopsRepeats() {
        let (a, link, clock, o) = phoneRing()
        a.handle(event: event(100, at: o.deadline.addingTimeInterval(30), body: [0, 1]), live: true)
        clock.now = o.deadline.addingTimeInterval(60)
        a.handle(event: event(14, at: clock.now), live: true)
        XCTAssertFalse(a.isRinging)
        XCTAssertTrue(link.owners.isEmpty)
        for k in 2...25 { at(a, clock, o.deadline.addingTimeInterval(Double(k) * 60)) }
        XCTAssertEqual(link.runs, 0, "no repeat after the double tap")
        XCTAssertEqual(AlarmHistory.summarize(a.history).first { $0.id == AlarmController.key(o) }?.status, .dismissedOnStrap)
    }

    /// A double tap hours away from any alarm is not a dismissal.
    func testDoubleTapWithNothingRingingChangesNothing() {
        let (a, _, clock, o) = smartSetup()
        a.handle(event: event(14, at: clock.now), live: true)
        XCTAssertEqual(a.next, o)
        XCTAssertFalse(a.history.contains { $0.kind == AlarmHistoryKind.dismissal })
    }

    /// iOS ended NOOP overnight and relaunched it because the strap rang: the repeats must still happen.
    func testRelaunchByTheStrapsOwnRingTakesUpTheRepeats() {
        let (_, _, clock, o) = smartSetup()
        clock.now = o.deadline.addingTimeInterval(2)
        let link = FakeLink()
        let b = AlarmController(defaults: defaults, now: { clock.now }, notifier: FakeNotifier(), history: { nil })
        b.keepsAwakeOnStream = true
        b.attach(link: link)
        XCTAssertNotEqual(b.next, o)
        b.handle(event: event(57, at: o.deadline), live: true)
        XCTAssertTrue(b.isRinging)
        XCTAssertEqual(b.followUpKey, AlarmController.key(o))
        b.dismiss(key: AlarmController.key(o))
        XCTAssertFalse(b.isRinging)
    }

    /// Notifications left with iOS use the engine's identifiers, so a ring replaces them and a dismissal removes them.
    func testBackupNoticesFollowTheEnginesIdentifiers() {
        let (_, _, clock, o) = smartSetup()
        let key = AlarmController.key(o)
        let n = AlarmController.backupNotices(for: o, now: clock.now)
        XCTAssertEqual(n.count, 1 + AlarmController.maxFollowUps)
        XCTAssertTrue(Set(n.map(\.id)).isSubset(of: Set(AlarmController.notificationIds(for: key))))
        XCTAssertTrue(n.allSatisfy { $0.at > o.deadline && AlarmController.key(ofNotification: $0.id) == key })
        XCTAssertNil(AlarmController.key(ofNotification: "whoop.battery.low"))
        XCTAssertEqual(AlarmController.backupNotices(for: o, now: o.deadline.addingTimeInterval(60)).count, AlarmController.maxFollowUps)
    }

    /// Answering the notification before NOOP handled the deadline finishes the alarm instead of ringing it.
    func testAnsweringTheNotificationOfAnUnhandledDeadlineFinishesIt() {
        let (a, link, clock, o) = smartSetup()
        a.dismiss(key: AlarmController.key(o))
        XCTAssertEqual(a.next, o, "nothing to dismiss before the deadline")
        clock.now = o.deadline.addingTimeInterval(30)
        a.dismiss(key: AlarmController.key(o))
        XCTAssertNotEqual(a.next, o)
        at(a, clock, o.deadline.addingTimeInterval(200))
        XCTAssertEqual(link.runs, 0)
        XCTAssertFalse(a.isRinging)
    }
}
