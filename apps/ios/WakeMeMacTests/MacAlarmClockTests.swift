import AppKit
import WakeMeCore
import XCTest
@testable import WakeMe

/// The Mac's alarm clock with its real timer, sound player and window, at zero volume.
@MainActor
final class MacAlarmClockTests: XCTestCase {
    private var suite = ""
    private var store: MacAlarmStore!
    private var clock: MacAlarmClock!

    override func setUp() async throws {
        suite = "clock-\(UUID().uuidString)"
        store = MacAlarmStore(defaults: UserDefaults(suiteName: suite)!)
        clock = MacAlarmClock(store: store, volume: 0)
    }

    override func tearDown() async throws {
        for a in store.all() { store.remove(a.id) }
        clock.stop()
        clock.reload()
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    /// Plan "test" is the test alarm: it reports nothing and leaves no notice.
    private func alarm(in seconds: TimeInterval, plan: String = "test", key: String = "test", ring: Int = 30, challenge: Bool = false) -> ClockAlarm {
        ClockAlarm(id: UUID(), planId: plan, occurrenceKey: key, role: .main, fireAt: Date().addingTimeInterval(seconds), title: "Test", soundId: "bundled:rise.gentle", ringSeconds: ring, hasChallenge: challenge)
    }

    private func wait(_ limit: TimeInterval, _ what: String, file: StaticString = #filePath, line: UInt = #line, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(limit)
        while !done() {
            if Date() > end { return XCTFail("timed out: \(what)", file: file, line: line) }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testRingsOnTimeWithSoundAndAWindowAndStopSilencesIt() async throws {
        let a = alarm(in: 1)
        store.put(a)
        clock.reload()
        XCTAssertEqual(clock.next, a)
        XCTAssertNil(clock.ringing)
        await wait(3, "rings") { clock.ringing != nil }
        let r = try XCTUnwrap(clock.ringing)
        XCTAssertEqual(r.alarm, a)
        let late = r.startedAt.timeIntervalSince(a.fireAt)
        XCTAssertGreaterThanOrEqual(late, 0, "never early")
        XCTAssertLessThan(late, 0.5)
        XCTAssertFalse(r.late)
        XCTAssertEqual(clock.player?.isPlaying, true)
        XCTAssertEqual(clock.player?.numberOfLoops, -1, "a 20 s sound has to last for the whole ring")
        let window = try XCTUnwrap(clock.panel.window)
        XCTAssertTrue(window.isVisible)
        XCTAssertGreaterThan(window.level, .floating)
        XCTAssertTrue(window.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
        clock.stop()
        XCTAssertNil(clock.ringing)
        XCTAssertNil(clock.player)
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(store.all().isEmpty, "it doesn't ring again")
    }

    func testEscapeStopsTheAlarm() async throws {
        store.put(alarm(in: 0))
        clock.reload()
        try XCTUnwrap(clock.panel.window).cancelOperation(nil)
        XCTAssertNil(clock.ringing)
    }

    func testGoesQuietByItselfAfterTheRingLength() async {
        store.put(alarm(in: 0, ring: 1))
        clock.reload()
        XCTAssertNotNil(clock.ringing)
        await wait(3, "stops") { clock.ringing == nil }
        XCTAssertNil(clock.player)
    }

    func testAlarmDueWhileAnotherRingsWaitsForItsTurn() async {
        let first = alarm(in: -1, plan: "test", key: "a"), second = alarm(in: 0, plan: "test", key: "b")
        store.put(first)
        clock.reload()
        store.put(second)
        clock.reload()
        XCTAssertEqual(clock.ringing?.alarm, first)
        clock.stop()
        XCTAssertEqual(clock.ringing?.alarm, second)
    }

    /// What waking from sleep looks like: the alarm's time has passed while nothing ran.
    func testAfterSleepRingsARecentAlarmAndSaysItIsLate() {
        store.put(alarm(in: -10 * 60))
        clock.reload()
        XCTAssertEqual(clock.ringing?.lateBecause, .notOpen)
        clock.stop()
        clock = MacAlarmClock(store: store, volume: 0, openedAt: Date().addingTimeInterval(-86_400))
        store.put(alarm(in: -10 * 60))
        clock.reload()
        XCTAssertEqual(clock.ringing?.lateBecause, .asleep)
    }

    /// The alarm set 12 hours from now: idle sleep has to be held off from then on, not when it rings.
    func testStartsKeepingTheMacAwakeByItself() async {
        let before = clock.keepAwake
        defer { clock.keepAwake = before }
        clock.keepAwake = false
        store.put(alarm(in: 12 * 3600 + 1.5))
        clock.reload()
        XCTAssertFalse(clock.holdsAwake)
        clock.keepAwake = true
        XCTAssertFalse(clock.holdsAwake, "not for days on end")
        await wait(4, "holds off sleep") { clock.holdsAwake }
        clock.keepAwake = false
        XCTAssertFalse(clock.holdsAwake)
    }

    private func followUp(of main: ClockAlarm, at fireAt: Date) -> ClockAlarm {
        ClockAlarm(id: UUID(), planId: main.planId, occurrenceKey: main.occurrenceKey, role: .followUp, fireAt: fireAt, title: "Follow-up", soundId: main.soundId, ringSeconds: main.ringSeconds, hasChallenge: true)
    }

    /// The main alarm rang for longer than the follow-up's delay before someone pressed Stop.
    func testAFollowUpThatCameDueWhileItsAlarmRangWaitsAfterStop() throws {
        let main = alarm(in: -200, challenge: true)
        store.put(main)
        clock.reload()
        XCTAssertEqual(clock.ringing?.alarm, main)
        let follow = followUp(of: main, at: main.fireAt.addingTimeInterval(180))
        store.put(follow)
        clock.reload()
        clock.stop()
        XCTAssertNil(clock.ringing, "Stop has to bring quiet")
        let moved = try XCTUnwrap(store.all().first)
        XCTAssertEqual(moved.id, follow.id, "finishing the challenge can still cancel it")
        XCTAssertEqual(moved.fireAt.timeIntervalSinceNow, 180, accuracy: 2)
        XCTAssertEqual(clock.next, moved)

        // Another wake-up's follow-up isn't this one's to move, and one still ahead keeps its time.
        for a in store.all() { store.remove(a.id) }
        store.put(main)
        clock.reload()
        let ahead = followUp(of: main, at: Date().addingTimeInterval(45))
        store.put(ahead)
        clock.startChallenge()
        WakeSessionRouter.shared.pending = nil
        XCTAssertEqual(store.all(), [ahead])
    }

    /// Nobody answered the first: the second must still try.
    func testAnUnansweredAlarmIsFollowedAtOnce() async {
        let main = alarm(in: -100, ring: 1, challenge: true)
        store.put(main)
        clock.reload()
        let follow = followUp(of: main, at: Date().addingTimeInterval(-10))
        store.put(follow)
        await wait(4, "the follow-up rings") { clock.ringing?.alarm == follow }
    }

    func testOnlyAlarmsStillAheadGetABackup() {
        let now = Date()
        let list = (0..<40).map { alarm(in: Double(40 - $0) * 60, key: "\($0)") } + [alarm(in: -1), alarm(in: -500)]
        let backups = MacAlarmNotices.backups(list, now: now)
        XCTAssertEqual(backups.count, 32)
        XCTAssertTrue(backups.allSatisfy { $0.fireAt > now })
        XCTAssertEqual(backups.first?.occurrenceKey, "39", "the soonest first")
    }

    /// "Quit Wake Me?" is open when the alarm goes off: the question must not keep Stop from working.
    func testAnAlarmClosesTheQuitQuestion() async throws {
        let later = alarm(in: 3600)
        MacAlarmStore.shared.put(later)
        MacAlarmClock.shared.reload()
        defer {
            MacAlarmStore.shared.remove(later.id)
            MacAlarmClock.shared.reload()
        }
        var reply: NSApplication.TerminateReply?
        // As a click would: from the run loop, not from this test's task.
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { reply = NSApp.delegate?.applicationShouldTerminate?(NSApp) } }
        store.put(alarm(in: 1.5))
        clock.reload()
        await wait(5, "rings and the question goes") { clock.ringing != nil && reply != nil }
        XCTAssertEqual(reply, .terminateCancel, "an unanswered question never quits")
        XCTAssertNil(NSApp.modalWindow)
        let window = try XCTUnwrap(clock.panel.window)
        XCTAssertTrue(window.worksWhenModal)
        window.cancelOperation(nil)
        XCTAssertNil(clock.ringing)
    }

    func testQuittingWhileRingingPutsTheVolumeBack() {
        var turnedUp = 0, restored = 0
        clock = MacAlarmClock(store: store, volume: 0, turnUp: { turnedUp += 1; return .standIn }, restore: { _ in restored += 1 })
        let before = clock.turnUpSound
        defer { clock.turnUpSound = before }
        clock.turnUpSound = true
        store.put(alarm(in: 0))
        clock.reload()
        XCTAssertEqual([turnedUp, restored], [1, 0])
        clock.restoreSound()
        XCTAssertEqual([turnedUp, restored], [1, 1])
        clock.stop()
        XCTAssertEqual([turnedUp, restored], [1, 1], "once is enough")
    }

    /// Travel with only the menu bar item open: no window is there to notice the new time zone.
    func testFollowsTheTimeZoneWithNoWindowOpen() async throws {
        MacWindows.closeMain()
        await wait(5, "the window closes") { !NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix(MacWindows.mainId) == true && $0.isVisible } }
        let zone = ProcessInfo.processInfo.environment["TZ"]
        func move(to name: String?) {
            if let name { setenv("TZ", name, 1) } else { unsetenv("TZ") }
            NSTimeZone.resetSystemTimeZone()
        }
        var saved: String?
        defer {
            if let saved { LocalRoutines.shared.delete(saved) }
            move(to: zone)
        }
        move(to: "Europe/Berlin")
        _ = await LocalRoutines.shared.save(.init(label: "Zone", localTime: "07:00", timeZone: "Europe/Berlin", timeZonePolicy: "device", recurrence: .weekly([1, 2, 3, 4, 5, 6, 7]), soundId: "bundled:rise.gentle", ringSeconds: 60))
        saved = LocalRoutines.shared.all().first { $0.label == "Zone" }?.planId
        let id = try XCTUnwrap(saved)
        func hours(_ name: String) -> Set<Int> {
            var c = Calendar(identifier: .gregorian)
            c.timeZone = TimeZone(identifier: name)!
            return Set(WakeAlarms.shared.armed(planId: id).map { c.component(.hour, from: $0.fireAt) })
        }
        XCTAssertEqual(hours("Europe/Berlin"), [7])
        move(to: "Asia/Tokyo")
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        await wait(5, "rings at 7 in Tokyo") { hours("Asia/Tokyo") == [7] }
    }

    func testAfterALongSleepDoesNotRingHoursLate() {
        store.put(alarm(in: -3 * 3600))
        clock.reload()
        XCTAssertNil(clock.ringing)
        XCTAssertTrue(store.all().isEmpty)
    }

    func testTakingAwayTheRingingAlarmSilencesIt() {
        let a = alarm(in: 0)
        store.put(a)
        clock.reload()
        clock.cancelled(UUID())
        XCTAssertNotNil(clock.ringing, "another alarm's cancellation must not stop this one")
        clock.cancelled(a.id)
        XCTAssertNil(clock.ringing)
    }

    func testStartingTheChallengeSilencesAndOpensIt() {
        defer { WakeSessionRouter.shared.pending = nil }
        store.put(alarm(in: 0, plan: "p-challenge", key: "2026-10-20", challenge: true))
        clock.reload()
        clock.startChallenge()
        XCTAssertNil(clock.ringing)
        XCTAssertEqual(WakeSessionRouter.shared.pending, .init(planId: "p-challenge", occurrenceKey: "2026-10-20"))
    }

    func testStoreSurvivesARestartAndHandsOutEachDueAlarmOnce() {
        let soon = alarm(in: 60, key: "a"), due = alarm(in: -1, key: "b")
        store.put(soon)
        store.put(due)
        let reopened = MacAlarmStore(defaults: UserDefaults(suiteName: suite)!)
        XCTAssertEqual(Set(reopened.all().map(\.id)), [soon.id, due.id])
        XCTAssertEqual(reopened.takeDue(now: Date()).ring, due)
        XCTAssertNil(reopened.takeDue(now: Date()).ring)
        XCTAssertEqual(reopened.all(), [soon])
    }

    func testReadsTheSoundOutput() throws {
        guard let output = AudioOutput.current() else { throw XCTSkip("no sound output on this machine") }
        XCTAssertFalse(output.name.isEmpty)
        if let v = output.volume { XCTAssertTrue((0...1).contains(v)) }
    }

    /// The menu bar item keeps the clock reachable when the window is closed.
    func testMenuBarItemIsThere() async throws {
        func item() -> NSWindow? { NSApp.windows.first { String(describing: type(of: $0)).contains("StatusBar") } }
        // Placed in the bar at the top of a screen, not just created.
        await wait(10, "menu bar item in the menu bar") {
            guard let f = item()?.frame, f.width > 10 else { return false }
            return NSScreen.screens.contains { abs($0.frame.maxY - f.maxY) < 2 && $0.frame.minX <= f.minX && f.maxX <= $0.frame.maxX }
        }
    }

    func testMainWindowOpensAgainAfterItWasClosed() async throws {
        func main() -> NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(MacWindows.mainId) == true && $0.isVisible } }
        MacWindows.showMain()
        await wait(5, "opens") { main() != nil }
        MacWindows.closeMain()
        await wait(5, "closes") { main() == nil }
        MacWindows.showMain()
        await wait(5, "opens again") { main() != nil }
    }
}
