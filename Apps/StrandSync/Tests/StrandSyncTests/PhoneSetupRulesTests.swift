import XCTest
@testable import StrandSync

final class PhoneSetupRulesTests: XCTestCase {
    private func decide(finished: Bool = false, saved: SetupStep? = nil, strap: Bool = false, known: Bool = true, scores: Bool = false) -> SetupFlow.Decision {
        SetupFlow.decide(finished: finished, saved: saved, strapDecided: strap, scoresKnown: known, hasScores: scores)
    }

    func testSetupShowsOnlyToNewUsers() {
        XCTAssertEqual(decide(), .show(.welcome))
        XCTAssertEqual(decide(known: false), .wait, "never flashes before the scores are read")
        XCTAssertEqual(decide(strap: true), .hide)
        XCTAssertEqual(decide(strap: true, known: false), .hide, "a strap user doesn't wait for the scores")
        XCTAssertEqual(decide(scores: true), .hide)
    }

    func testSetupResumesUntilFinished() {
        // Connecting the strap halfway must not end it.
        XCTAssertEqual(decide(saved: .profile, strap: true, known: false, scores: true), .show(.profile))
        XCTAssertEqual(decide(finished: true, saved: .done), .hide)
        XCTAssertEqual(decide(finished: true), .hide)
    }

    func testStepsAreLinear() {
        var s: SetupStep? = .welcome, seen: [SetupStep] = []
        while let x = s { seen.append(x); XCTAssertEqual(x.next?.previous ?? x, x); s = x.next }
        XCTAssertEqual(seen, SetupStep.allCases)
        XCTAssertNil(SetupStep.welcome.previous)
        XCTAssertEqual(SetupStep.done.number, SetupStep.allCases.count)
    }

    private func strap(active: Bool = true, denied: Bool = false, on: Bool? = true, lost: Bool = false, connected: Bool = true, bonded: Bool = true,
                       known: Bool = true, stuck: Bool = false, battery: Double? = 80, charging: Bool = false) -> StrapSituation {
        .init(active: active, denied: denied, bluetoothOn: on, pairingLost: lost, connected: connected, bonded: bonded, known: known,
              stuck: stuck, battery: battery, charging: charging)
    }

    func testStrapSituation() {
        XCTAssertEqual(strap(), .ready)
        XCTAssertEqual(strap(active: false, denied: true), .notSetUp)
        XCTAssertEqual(strap(denied: true, lost: true, connected: false), .bluetoothDenied)
        XCTAssertEqual(strap(lost: true, connected: false), .pairingLost)
        XCTAssertEqual(strap(on: false, connected: false), .bluetoothOff)
        XCTAssertEqual(strap(on: nil, connected: false), .away)
        XCTAssertEqual(strap(connected: false, known: false), .finding)
        XCTAssertEqual(strap(bonded: false), .pairing)
        XCTAssertEqual(strap(stuck: true, battery: 5), .stuck)
        XCTAssertEqual(strap(battery: 15), .lowBattery)
        XCTAssertEqual(strap(battery: 5, charging: true), .ready)
        XCTAssertEqual(strap(battery: nil), .ready, "an unknown battery isn't a low one")
        XCTAssertFalse(StrapSituation.away.needsUser)
        XCTAssertTrue(StrapSituation.lowBattery.needsUser)
    }

    func testAlarmReach() {
        XCTAssertEqual(AlarmReach(collecting: true, strap: .stored, noticesAllowed: true), .strapAndPhone)
        XCTAssertEqual(AlarmReach(collecting: true, strap: .stored, noticesAllowed: false), .strapOnly)
        XCTAssertEqual(AlarmReach(collecting: true, strap: .refused, noticesAllowed: true), .phoneOnly(.refused))
        XCTAssertEqual(AlarmReach(collecting: true, strap: .sending, noticesAllowed: false), .silent)
        XCTAssertEqual(AlarmReach(collecting: false, strap: .stored, noticesAllowed: true), .notHere)
        XCTAssertFalse(AlarmReach.notHere.rings)
        XCTAssertTrue(AlarmReach.strapOnly.rings)
        let now = Date(timeIntervalSince1970: 0)
        XCTAssertTrue(AlarmReach.isNear(now.addingTimeInterval(8 * 3600), now: now))
        XCTAssertFalse(AlarmReach.isNear(now.addingTimeInterval(20 * 3600), now: now))
    }

    func testSuggestedAlarmDays() {
        XCTAssertEqual(AlarmReach.suggestedDays(covered: []), [2, 3, 4, 5, 6])
        XCTAssertEqual(AlarmReach.suggestedDays(covered: [1, 7]), [2, 3, 4, 5, 6])
        XCTAssertEqual(AlarmReach.suggestedDays(covered: [2, 3, 4, 5, 6]), [1, 7])
        XCTAssertEqual(AlarmReach.suggestedDays(covered: Set(1...7)), [])
    }

    func testBodyValues() {
        XCTAssertEqual(BodyValue.weight.parse("72,5"), 72.5)
        XCTAssertEqual(BodyValue.weight.parse(" 72.5 "), 72.5)
        XCTAssertEqual(BodyValue.age.parse("34"), 34)
        for bad in ["", "12", "101", "34.5", "abc", "nan"] { XCTAssertNil(BodyValue.age.parse(bad), bad) }
        XCTAssertNil(BodyValue.height.parse("17"), "half-typed")
        XCTAssertNil(BodyValue.weight.parse("305"))
    }
}
