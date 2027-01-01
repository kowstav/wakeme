import WakeMeCore
import XCTest
@testable import WakeMe

/// The bookkeeping both apps share, against a stand-in for the system's alarm service.
final class WakeAlarmsTests: XCTestCase {
    /// Behaves like AlarmKit where it matters: keeps what it accepted, can refuse, can lose alarms.
    private final class FakeBackend: AlarmBackend, @unchecked Sendable {
        var authorization: AlarmAuthorization = .authorized
        var accepts = Int.max
        private(set) var alarms: [UUID: Date] = [:]
        private(set) var calls = 0
        /// Runs while the system is "busy" scheduling, to change things meanwhile.
        var during: (() -> Void)?

        func requestAuthorization() async -> AlarmAuthorization { authorization }
        func schedule(_ a: ScheduledAlarm, routine: InstalledRoutine, label: String) async throws {
            calls += 1
            guard alarms.count < accepts else { throw CocoaError(.featureUnsupported) }
            alarms[a.alarmUUID] = a.fireAt
            during?()
        }
        func scheduleTest(id: UUID, at fireAt: Date) async throws { alarms[id] = fireAt }
        func scheduleWakeRequest(id: UUID, commandId: String, soundId: String, friendName: String, at fireAt: Date) async throws { alarms[id] = fireAt }
        func cancel(id: UUID) { alarms[id] = nil }
        func scheduledIds() -> Set<UUID>? { Set(alarms.keys) }
        func lose(_ id: UUID) { alarms[id] = nil }
    }

    private var suite = ""
    private var backend = FakeBackend()
    private var alarms: WakeAlarms!

    override func setUp() {
        suite = "alarms-\(UUID().uuidString)"
        backend = FakeBackend()
        alarms = WakeAlarms(backend: backend, defaults: UserDefaults(suiteName: suite)!) { [shown] in shown.value = $0 }
    }

    /// What the widget was last told.
    private final class Shown: @unchecked Sendable { var value = UpcomingAlarms(items: []) }
    private let shown = Shown()

    func testTheWidgetShowsNoWakeUpWhileAlarmsAreTurnedOff() async {
        _ = await alarms.install(routine(followUp: 180), label: "Gym")
        let real = shown.value
        XCTAssertGreaterThanOrEqual(real.items.count, 7)
        XCTAssertEqual(Set(real.items.map(\.label)), ["Gym"])
        backend.authorization = .denied
        let changed = await alarms.topUp(planId: "p1")
        XCTAssertFalse(changed)
        alarms.publishUpcoming()
        XCTAssertTrue(shown.value.items.isEmpty, "nothing would ring, so nothing may be promised")
        backend.authorization = .authorized
        alarms.publishUpcoming()
        XCTAssertEqual(shown.value, real)
        alarms.cancel(planId: "p1")
        XCTAssertTrue(shown.value.items.isEmpty)
    }

    override func tearDown() { UserDefaults.standard.removePersistentDomain(forName: suite) }

    private func routine(followUp: Int? = nil, version: Int = 1) -> InstalledRoutine {
        InstalledRoutine(planId: "p1", version: version, label: "Gym", localTime: "07:00", timeZone: "Europe/Berlin", timeZonePolicy: "fixed", recurrence: .weekly([1, 2, 3, 4, 5, 6, 7]),
                         soundId: "bundled:rise.gentle", ringSeconds: 60, challengeRevisionId: followUp == nil ? nil : "c1", followUpDelaySeconds: followUp, paused: false)
    }

    func testInstallsAWindowAndCancelsAllOfIt() async {
        guard case let .scheduled(dates) = await alarms.install(routine(), label: "Gym") else { return XCTFail("not scheduled") }
        XCTAssertEqual(Set(dates), Set(backend.alarms.values))
        XCTAssertGreaterThanOrEqual(dates.count, 7)
        alarms.cancel(planId: "p1")
        XCTAssertTrue(backend.alarms.isEmpty)
        XCTAssertNil(alarms.nextMainAlarm())
    }

    func testReportsOnlyWhatTheSystemAccepted() async {
        backend.accepts = 3
        guard case let .scheduled(dates) = await alarms.install(routine(), label: "") else { return XCTFail("not scheduled") }
        XCTAssertEqual(dates.count, 3)
        backend.accepts = 0
        alarms.cancel(planId: "p1")
        let refused = await alarms.install(routine(), label: "")
        XCTAssertEqual(refused, .failed("alarmkit_schedule_failed"))
        backend.authorization = .denied
        let denied = await alarms.install(routine(), label: "")
        XCTAssertEqual(denied, .notAuthorized)
    }

    func testTopUpAddsNewDaysOnceAndIsQuietOtherwise() async {
        let start = Date()
        _ = await alarms.install(routine(), label: "", now: start)
        let count = backend.alarms.count
        let first = await alarms.topUp(planId: "p1", now: start)
        XCTAssertFalse(first)
        let later = await alarms.topUp(planId: "p1", now: start.addingTimeInterval(2 * 86_400))
        XCTAssertTrue(later)
        XCTAssertEqual(backend.alarms.count, count + 2)
        let again = await alarms.topUp(planId: "p1", now: start.addingTimeInterval(2 * 86_400))
        XCTAssertFalse(again)
    }

    func testBringsBackAnAlarmTheSystemLost() async throws {
        _ = await alarms.install(routine(), label: "")
        let lost = try XCTUnwrap(alarms.armed(planId: "p1").first)
        backend.lose(lost.id)
        let changed = await alarms.topUp(planId: "p1")
        XCTAssertFalse(changed, "the same alarm at the same time is nothing new to report")
        XCTAssertEqual(backend.alarms[lost.id], lost.fireAt)
    }

    func testFinishingTheChallengeRemovesTheFollowUpForGood() async throws {
        _ = await alarms.install(routine(followUp: 180), label: "")
        let main = try XCTUnwrap(alarms.armed(planId: "p1").first { $0.role == .main })
        let follow = try XCTUnwrap(alarms.armed(planId: "p1").first { $0.role == .followUp && $0.occurrenceKey == main.occurrenceKey })
        alarms.cancelFollowUp(planId: "p1", occurrenceKey: main.occurrenceKey)
        XCTAssertNil(backend.alarms[follow.id])
        XCTAssertNotNil(backend.alarms[main.id])
        await alarms.topUp(planId: "p1")
        XCTAssertNil(backend.alarms[follow.id], "a top-up must not bring it back")
    }

    /// Edge: the routine is ended while the system is still accepting its alarms.
    func testEndingARoutineDuringATopUpLeavesNothingArmed() async {
        let start = Date()
        _ = await alarms.install(routine(), label: "", now: start)
        backend.during = { [alarms] in alarms!.cancel(planId: "p1") }
        let changed = await alarms.topUp(planId: "p1", now: start.addingTimeInterval(3 * 86_400))
        XCTAssertFalse(changed)
        XCTAssertTrue(backend.alarms.isEmpty, "\(backend.alarms)")
        XCTAssertNil(alarms.armedRoutine(planId: "p1"))
    }

    /// Edge: the challenge is finished while the system is scheduling that follow-up again.
    func testFinishingDuringATopUpDoesNotReviveTheFollowUp() async throws {
        _ = await alarms.install(routine(followUp: 180), label: "")
        let follow = try XCTUnwrap(alarms.armed(planId: "p1").first { $0.role == .followUp })
        backend.lose(follow.id)
        backend.during = { [alarms] in alarms!.cancelFollowUp(planId: "p1", occurrenceKey: follow.occurrenceKey) }
        await alarms.topUp(planId: "p1")
        XCTAssertNil(backend.alarms[follow.id])
        XCTAssertFalse(alarms.armed(planId: "p1").contains { $0.id == follow.id })
    }

    /// Notifications arrive as keys; the app has to have the words.
    func testNotificationWordsAreInTheApp() {
        XCTAssertEqual(NSString.localizedUserNotificationString(forKey: "push.wake.title", arguments: ["Maya"]), "Maya is waking you up")
        XCTAssertEqual(Bundle.main.localizedString(forKey: "push.message_circle.body", value: "missing", table: nil), "New message from %1$@")
    }

    func testSetsAlarmsAgainWhenTheirRecordingArrives() async throws {
        _ = await alarms.install(routine(followUp: 180), label: "")
        let before = backend.alarms, calls = backend.calls
        await alarms.rearm(soundIds: ["media:other"])
        XCTAssertEqual(backend.calls, calls, "another sound's alarms are left alone")
        await alarms.rearm(soundIds: ["bundled:rise.gentle"])
        XCTAssertEqual(backend.alarms, before, "the same alarms at the same times")
        XCTAssertEqual(backend.calls, calls + before.count)
        // Ended while they are being set again: nothing may be left ringing.
        backend.during = { [alarms] in alarms!.cancel(planId: "p1") }
        await alarms.rearm(soundIds: ["bundled:rise.gentle"])
        XCTAssertTrue(backend.alarms.isEmpty)
    }

    func testSurvivesARestart() async {
        _ = await alarms.install(routine(), label: "Gym")
        let reopened = WakeAlarms(backend: backend, defaults: UserDefaults(suiteName: suite)!)
        XCTAssertEqual(reopened.armed(planId: "p1"), alarms.armed(planId: "p1"))
        XCTAssertEqual(reopened.nextMainAlarm()?.label, "Gym")
    }

    @MainActor func testEveryBundledAlarmSoundShipsInTheApp() {
        for id in bundledSounds + AnimalSounds.ids + SoundToggles.all {
            XCTAssertEqual(AlarmSound.systemName(for: id), id.dropFirst(8).replacingOccurrences(of: ".", with: "_") + ".wav")
        }
        for id in ["media:1234", "media:../../x", "media:\(UUID().uuidString)", "bundled:../../etc/passwd", "anything", ""] {
            XCTAssertEqual(AlarmSound.systemName(for: id), "rise_gentle.wav", id)
        }
    }
}
