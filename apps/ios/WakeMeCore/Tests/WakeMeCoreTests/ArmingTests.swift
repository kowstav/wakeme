import Foundation
import XCTest
@testable import WakeMeCore

final class ArmingTests: XCTestCase {
    private let daily = InstalledRoutine(
        planId: "p1", version: 3, label: "Gym", localTime: "07:00", timeZone: "America/New_York", timeZonePolicy: "device",
        recurrence: .weekly([1, 2, 3, 4, 5, 6, 7]), soundId: "bundled:rise.gentle", ringSeconds: 90,
        challengeRevisionId: "c1", followUpDelaySeconds: 180, paused: false
    )
    private let newYork = TimeZone(identifier: "America/New_York")!
    private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    private let london = TimeZone(identifier: "Europe/London")!

    private func at(_ s: String) throws -> Date { try Instant.parse(s) }
    private func armed(_ routine: InstalledRoutine, at now: Date, zone: TimeZone, finished: [String] = []) throws -> ArmedRoutine {
        ArmedRoutine(routine: routine, label: routine.label, errorCode: nil, alarms: try scheduleFor(routine, now: now, deviceZone: zone).map(ArmedRoutine.Alarm.init), finished: finished)
    }
    /// What would be armed after applying the changes, soonest first.
    private func applied(_ c: ArmingChanges, to e: ArmedRoutine) -> [ArmedRoutine.Alarm] {
        let replaced = Set(c.cancel + c.schedule.map(\.alarmUUID))
        return (e.alarms.filter { !replaced.contains($0.id) } + c.schedule.map(ArmedRoutine.Alarm.init)).sorted { $0.fireAt < $1.fireAt }
    }

    func testNothingChangesWhileTheClockAndZoneStayPut() throws {
        let now = try at("2026-10-19T12:00:00Z")
        let e = try armed(daily, at: now, zone: newYork)
        XCTAssertTrue(try armingChanges(e, now: now, deviceZone: newYork).isEmpty)
        XCTAssertTrue(try armingChanges(e, now: now, deviceZone: newYork, present: Set(e.alarms.map(\.id))).isEmpty)
    }

    func testAfterTravelEveryArmedAlarmMovesToTheSameClockTime() throws {
        let now = try at("2026-10-19T12:00:00Z") // 08:00 in New York, after today's ring
        let e = try armed(daily, at: now, zone: newYork)
        let c = try armingChanges(e, now: now, deviceZone: losAngeles)
        XCTAssertEqual(c.cancel, [])
        let after = applied(c, to: e).filter { $0.fireAt > now }
        // Tomorrow 07:00 in Los Angeles, not 04:00 there (07:00 New York).
        XCTAssertEqual(after.first { $0.role == .main && $0.occurrenceKey == "2026-10-20" }?.fireAt, try at("2026-10-20T14:00:00Z"))
        for a in after {
            let clock = Calendar.gregorian(in: losAngeles).dateComponents([.hour, .minute], from: a.fireAt)
            XCTAssertEqual([clock.hour, clock.minute], a.role == .main ? [7, 0] : [7, 3], a.occurrenceKey)
        }
        XCTAssertEqual(Set(after.map(\.id)).count, after.count)
        XCTAssertTrue(try armingChanges(ArmedRoutine(routine: daily, label: "", errorCode: nil, alarms: after), now: now, deviceZone: losAngeles).isEmpty, "stable once applied")
    }

    func testAFixedRoutineKeepsItsInstantWhereverTheDeviceIs() throws {
        var fixed = daily
        fixed.timeZonePolicy = "fixed"
        let now = try at("2026-10-19T12:00:00Z")
        let e = try armed(fixed, at: now, zone: newYork)
        XCTAssertTrue(try armingChanges(e, now: now, deviceZone: losAngeles).isEmpty)
    }

    func testFlyingEastPastTheTimeCancelsInsteadOfRingingHoursLate() throws {
        // 06:00 in New York; the plane lands in London, where it is already 11:00.
        let now = try at("2026-10-19T10:00:00Z")
        let e = try armed(daily, at: now, zone: newYork)
        let c = try armingChanges(e, now: now, deviceZone: london)
        let today = e.alarms.filter { $0.occurrenceKey == "2026-10-19" }.map(\.id)
        XCTAssertEqual(today.count, 2)
        XCTAssertEqual(Set(c.cancel), Set(today), "today's main alarm and its follow-up")
        XCTAssertEqual(applied(c, to: e).first?.fireAt, try at("2026-10-20T06:00:00Z"), "tomorrow 07:00 in London (BST)")
    }

    func testFlyingWestDoesNotRingTheSameMorningTwice() throws {
        let before = try at("2026-10-19T10:00:00Z")
        let e = try armed(daily, at: before, zone: newYork)
        let now = try at("2026-10-19T11:30:00Z") // rang at 11:00Z; in Los Angeles it is 04:30, with 07:00 still ahead
        let after = applied(try armingChanges(e, now: now, deviceZone: losAngeles), to: e).filter { $0.fireAt > now }
        XCTAssertFalse(after.contains { $0.occurrenceKey == "2026-10-19" })
        XCTAssertEqual(after.first?.fireAt, try at("2026-10-20T14:00:00Z"))
    }

    func testAPendingFollowUpStaysWithTheRingThatHappened() throws {
        let e = try armed(daily, at: at("2026-10-19T10:00:00Z"), zone: newYork)
        let now = try at("2026-10-19T11:01:00Z") // rang a minute ago; follow-up due at 11:03
        let followUp = try XCTUnwrap(e.alarms.first { $0.occurrenceKey == "2026-10-19" && $0.role == .followUp })
        for zone in [newYork, losAngeles, london] {
            let c = try armingChanges(e, now: now, deviceZone: zone, present: Set(e.alarms.map(\.id)))
            XCTAssertFalse(c.cancel.contains(followUp.id), zone.identifier)
            XCTAssertFalse(c.schedule.contains { $0.alarmUUID == followUp.id }, zone.identifier)
        }
    }

    func testTopUpAddsWhatEnteredTheWindowButNeverAFinishedFollowUp() throws {
        let start = try at("2026-10-19T12:00:00Z")
        let e = try armed(daily, at: start, zone: newYork)
        let later = start.addingTimeInterval(86_400)
        let c = try armingChanges(e, now: later, deviceZone: newYork)
        XCTAssertEqual(c.cancel, [])
        XCTAssertEqual(c.schedule.map(\.occurrenceKey), ["2026-10-28", "2026-10-28"], "one new day, main and follow-up")
        var finished = e
        finished.finished = ["2026-10-28"]
        XCTAssertEqual(try armingChanges(finished, now: later, deviceZone: newYork).schedule.map(\.role), [.main])
    }

    func testAlarmsTheSystemLostAreScheduledAgainWhenThatIsKnown() throws {
        let now = try at("2026-10-19T12:00:00Z")
        let e = try armed(daily, at: now, zone: newYork)
        let lost = e.alarms[0]
        let present = Set(e.alarms.dropFirst().map(\.id))
        let c = try armingChanges(e, now: now, deviceZone: newYork, present: present)
        XCTAssertEqual(c.schedule, [ScheduledAlarm(planId: "p1", version: 3, occurrenceKey: lost.occurrenceKey, role: lost.role, fireAt: lost.fireAt)])
        XCTAssertTrue(try armingChanges(e, now: now, deviceZone: newYork, present: nil).isEmpty, "unknown is not lost")
    }

    func testMovesAcrossADaylightSavingChange() throws {
        var once = daily
        once.recurrence = .once("2026-11-01") // clocks go back that night in New York
        once.followUpDelaySeconds = nil
        let now = try at("2026-10-31T12:00:00Z")
        let e = try armed(once, at: now, zone: london)
        XCTAssertEqual(e.alarms.map(\.fireAt), [try at("2026-11-01T07:00:00Z")])
        XCTAssertEqual(try armingChanges(e, now: now, deviceZone: newYork).schedule.map(\.fireAt), [try at("2026-11-01T12:00:00Z")], "07:00 EST")
    }

    func testStoredEntriesFromEarlierBuildsStillDecode() throws {
        // Exactly what 0.1.0 wrote under "wakeme.armed" (nested type then, same keys).
        let json = #"{"routine":{"planId":"p1","version":1,"label":"A","localTime":"07:00","timeZone":"UTC","timeZonePolicy":"fixed","recurrence":{"kind":"weekly","days":[1]},"soundId":"bundled:rise.gentle","ringSeconds":60,"paused":false},"label":"A","alarms":[{"id":"6F0A0E1C-7F5B-5B1E-8A5D-0B7C3E0D9A11","role":"MAIN","occurrenceKey":"2026-10-19","fireAt":814086000}],"finished":["2026-10-12"]}"#
        let e = try JSONDecoder().decode(ArmedRoutine.self, from: Data(json.utf8))
        XCTAssertEqual(e.alarms.first?.role, .main)
        XCTAssertEqual(e.finished, ["2026-10-12"])
        XCTAssertEqual(try JSONDecoder().decode(ArmedRoutine.self, from: JSONEncoder().encode(e)), e)
    }
}

private extension Calendar {
    static func gregorian(in zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }
}
