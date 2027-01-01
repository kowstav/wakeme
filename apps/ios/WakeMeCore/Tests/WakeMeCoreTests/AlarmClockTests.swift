import Foundation
import XCTest
@testable import WakeMeCore

final class AlarmClockTests: XCTestCase {
    private let seven = Date(timeIntervalSince1970: 1_790_000_000)

    private func alarm(_ plan: String, _ role: AlarmRole = .main, _ offset: TimeInterval = 0, day: String = "2026-10-19") -> ClockAlarm {
        ClockAlarm(id: stableUUID("\(plan):\(day):\(role.rawValue)"), planId: plan, occurrenceKey: day, role: role, fireAt: seven.addingTimeInterval(offset),
                   title: plan, soundId: "bundled:rise.gentle", ringSeconds: 60, hasChallenge: true)
    }

    func testNothingRingsEarly() {
        let d = dueAlarms([alarm("a")], now: seven.addingTimeInterval(-0.001))
        XCTAssertNil(d.ring)
        XCTAssertEqual(d.waiting.count, 1)
        XCTAssertTrue(d.missed.isEmpty)
        XCTAssertEqual(dueAlarms([], now: seven), DueAlarms())
    }

    func testRingsOnTimeAndKeepsTheFollowUpWaiting() {
        let d = dueAlarms([alarm("a"), alarm("a", .followUp, 180)], now: seven)
        XCTAssertEqual(d.ring?.role, .main)
        XCTAssertEqual(d.waiting.map(\.role), [.followUp])
    }

    func testAMacThatWokeLateStillRingsInsideTheGraceAndNotAfter() {
        XCTAssertEqual(dueAlarms([alarm("a")], now: seven.addingTimeInterval(lateRingGrace)).ring?.planId, "a")
        let late = dueAlarms([alarm("a")], now: seven.addingTimeInterval(lateRingGrace + 1))
        XCTAssertNil(late.ring)
        XCTAssertEqual(late.missed.map(\.planId), ["a"])
        XCTAssertTrue(late.waiting.isEmpty)
    }

    func testAfterSleepingThroughBothTheFollowUpRingsOnceForBoth() {
        let both = [alarm("a"), alarm("a", .followUp, 180)]
        let d = dueAlarms(both, now: seven.addingTimeInterval(240))
        XCTAssertEqual(d.ring?.role, .followUp)
        XCTAssertTrue(d.waiting.isEmpty, "the main alarm doesn't ring afterwards")
        XCTAssertTrue(d.missed.isEmpty, "the wake-up did ring, late")
        // The main alarm is past the grace but the follow-up is inside it: still one ring, nothing missed.
        let edge = dueAlarms(both, now: seven.addingTimeInterval(lateRingGrace + 60))
        XCTAssertEqual(edge.ring?.role, .followUp)
        XCTAssertTrue(edge.missed.isEmpty)
    }

    func testAMissedWakeUpIsReportedOnce() {
        let d = dueAlarms([alarm("a", .followUp, 180), alarm("a")], now: seven.addingTimeInterval(3600))
        XCTAssertEqual(d.missed.map(\.role), [.main])
    }

    func testTwoWakeUpsAtTheSameMinuteRingOneAfterTheOther() {
        let all = [alarm("a"), alarm("b"), alarm("a", .main, 86_400, day: "2026-10-20")]
        let first = dueAlarms(all, now: seven)
        let second = dueAlarms(first.waiting, now: seven.addingTimeInterval(30))
        XCTAssertEqual(Set([first.ring?.planId, second.ring?.planId]), ["a", "b"])
        XCTAssertEqual(second.waiting.map(\.occurrenceKey), ["2026-10-20"])
        XCTAssertEqual(dueAlarms(all.reversed(), now: seven).ring, first.ring, "the order they were stored in doesn't matter")
    }

    func testKeepsTheMacAwakeOnlyWhenAskedAndOnlyForANearAlarm() {
        let now = seven
        XCTAssertFalse(keepsAwake(enabled: false, nextAlarm: now.addingTimeInterval(60), now: now))
        XCTAssertTrue(keepsAwake(enabled: true, nextAlarm: now.addingTimeInterval(12 * 3600), now: now))
        XCTAssertFalse(keepsAwake(enabled: true, nextAlarm: now.addingTimeInterval(12 * 3600 + 1), now: now))
        XCTAssertFalse(keepsAwake(enabled: true, nextAlarm: nil, now: now))
        XCTAssertFalse(keepsAwake(enabled: true, nextAlarm: now, now: now))
    }

    /// The clock has only one timer. Set for the alarm alone, it would never start keeping the Mac awake.
    func testLooksAgainInTimeToStartKeepingTheMacAwake() throws {
        let now = seven, alarm = now.addingTimeInterval(20 * 3600)
        let look = try XCTUnwrap(nextLook(keepAwake: true, nextAlarm: alarm, now: now))
        XCTAssertEqual(look, now.addingTimeInterval(8 * 3600))
        XCTAssertTrue(keepsAwake(enabled: true, nextAlarm: alarm, now: look), "the look has to be late enough to act on")
        XCTAssertEqual(nextLook(keepAwake: true, nextAlarm: alarm, now: look), alarm, "and it doesn't look again and again")
        XCTAssertEqual(nextLook(keepAwake: false, nextAlarm: alarm, now: now), alarm)
        XCTAssertEqual(nextLook(keepAwake: true, nextAlarm: now.addingTimeInterval(60), now: now), now.addingTimeInterval(60))
        XCTAssertNil(nextLook(keepAwake: true, nextAlarm: nil, now: now))
    }

    func testSaysWhyAnAlarmIsLate() {
        let opened = seven.addingTimeInterval(-3600)
        func why(_ late: TimeInterval, opened: Date, rang: ClosedRange<Date>? = nil) -> LateReason? {
            lateReason(fireAt: seven, now: seven.addingTimeInterval(late), openedAt: opened, rang: rang)
        }
        XCTAssertNil(why(59, opened: opened))
        XCTAssertEqual(why(60, opened: opened), .asleep)
        XCTAssertEqual(why(60, opened: seven.addingTimeInterval(30)), .notOpen)
        let other = seven.addingTimeInterval(-120)...seven.addingTimeInterval(180)
        XCTAssertEqual(why(180, opened: opened, rang: other), .anotherRang)
        XCTAssertEqual(why(180, opened: opened, rang: seven.addingTimeInterval(0.05)...seven.addingTimeInterval(180)), .anotherRang, "set for the same minute")
        XCTAssertEqual(why(600, opened: opened, rang: seven.addingTimeInterval(540)...seven.addingTimeInterval(600)), .asleep, "asleep through both, then rung one after the other")
        XCTAssertEqual(why(600, opened: opened, rang: seven.addingTimeInterval(-600)...seven.addingTimeInterval(-300)), .asleep)
    }

    func testAMacRingsRoutinesOnlyByChoiceOrWhenNoPhoneWould() {
        XCTAssertTrue(macRingsRoutines(choice: nil, primaryDeviceId: nil))
        XCTAssertFalse(macRingsRoutines(choice: nil, primaryDeviceId: "phone"))
        XCTAssertTrue(macRingsRoutines(choice: true, primaryDeviceId: "phone"))
        XCTAssertFalse(macRingsRoutines(choice: false, primaryDeviceId: nil))
    }
}
