import XCTest
@testable import WakeMeCore

final class UpcomingAlarmsTests: XCTestCase {
    private var berlin: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }()
    private func at(_ s: String) -> Date { try! Instant.parse(s) }

    func testShowsTheSoonestStillToComeAndNothingOnceAllPassed() {
        let a = UpcomingAlarms(items: [.init(fireAt: at("2026-10-21T05:00:00.000Z"), label: "Late"), .init(fireAt: at("2026-10-20T05:00:00.000Z"), label: "Gym")])
        XCTAssertEqual(a.next(after: at("2026-10-19T20:00:00.000Z"))?.label, "Gym")
        XCTAssertEqual(a.next(after: at("2026-10-20T05:00:00.000Z"))?.label, "Late", "an alarm ringing now is no longer the next one")
        XCTAssertNil(a.next(after: at("2026-10-21T05:00:00.000Z")))
        XCTAssertNil(UpcomingAlarms(items: []).next(after: Date()))
    }

    func testChangesAtMidnightAndWhenAnAlarmPasses() {
        // Alarm on Wed 07:00 in Berlin, looked at on Monday evening.
        let now = at("2026-10-19T18:00:00.000Z")
        let a = UpcomingAlarms(items: [.init(fireAt: at("2026-10-21T05:00:00.000Z"), label: "")])
        XCTAssertEqual(a.changes(from: now, calendar: berlin), [now, at("2026-10-19T22:00:00.000Z"), at("2026-10-20T22:00:00.000Z"), at("2026-10-21T05:00:00.000Z")])
        XCTAssertEqual(UpcomingAlarms(items: []).changes(from: now), [now])
    }

    func testDayWords() {
        let now = at("2026-10-19T21:30:00.000Z") // 23:30 in Berlin
        XCTAssertEqual(dayWord(at("2026-10-19T21:59:00.000Z"), now: now, calendar: berlin), "Today")
        XCTAssertEqual(dayWord(at("2026-10-19T22:01:00.000Z"), now: now, calendar: berlin), "Tomorrow", "just past midnight there")
        XCTAssertFalse(["Today", "Tomorrow"].contains(dayWord(at("2026-10-22T05:00:00.000Z"), now: now, calendar: berlin)))
    }

    func testSavesOnlyWhenSomethingChanged() {
        let name = "upcoming-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let a = UpcomingAlarms(items: [.init(fireAt: at("2026-10-21T05:00:00.000Z"), label: "Gym")])
        XCTAssertTrue(a.save(defaults))
        XCTAssertFalse(a.save(defaults))
        XCTAssertEqual(UpcomingAlarms.load(defaults), a)
        XCTAssertTrue(UpcomingAlarms(items: []).save(defaults))
        XCTAssertFalse(a.save(nil), "no app group in an unsigned build")
    }
}
