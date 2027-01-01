import AppKit
import AVFAudio
import IOKit.pwr_mgt
import Observation
import WakeMeAPI
import WakeMeCore

/// The alarm clock on a Mac: waits for the next alarm, rings it with sound and a window over
/// everything else, and catches up after sleep. Decisions are `dueAlarms` in WakeMeCore; this only
/// carries them out. It can ring only while the Mac is awake and Wake Me is running, and says so
/// wherever that matters (readiness, settings, the missed-alarm notice).
@MainActor
@Observable
final class MacAlarmClock {
    static let shared = MacAlarmClock()
    nonisolated static let testPlanId = "test"

    struct Ringing: Equatable {
        let alarm: ClockAlarm
        let startedAt: Date
        /// Nil when it rings on time.
        var lateBecause: LateReason?
        var late: Bool { lateBecause != nil }
    }

    private(set) var ringing: Ringing?
    private(set) var next: ClockAlarm?

    /// Keep the Mac from idle-sleeping before a wake-up that is less than 12 hours away. Off until
    /// chosen; closing the lid or choosing Sleep still puts the Mac to sleep.
    var keepAwake: Bool {
        didSet {
            UserDefaults.standard.set(keepAwake, forKey: Self.keepAwakeKey)
            tick()
        }
    }

    /// Unmute the Mac and turn it up while an alarm rings, then put the volume back. Off until chosen.
    var turnUpSound: Bool {
        didSet { UserDefaults.standard.set(turnUpSound, forKey: Self.turnUpKey) }
    }

    private static let keepAwakeKey = "mac.keepAwake"
    private static let turnUpKey = "mac.turnUpSound"
    @ObservationIgnored private let store: MacAlarmStore
    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var ringTimeout: Task<Void, Never>?
    @ObservationIgnored private var beeps: Task<Void, Never>?
    @ObservationIgnored private(set) var player: AVAudioPlayer?
    @ObservationIgnored private var volumeBefore: AudioOutput.Level?
    @ObservationIgnored private var activity: (options: ProcessInfo.ActivityOptions, token: any NSObjectProtocol)?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private let openedAt: Date
    /// When alarms last rang one after the other, to tell "another alarm was ringing" from "this Mac was asleep".
    @ObservationIgnored private var lastRing: ClosedRange<Date>?
    /// The Mac is being kept from idle sleep.
    var holdsAwake: Bool { activity?.options.contains(.idleSystemSleepDisabled) == true }
    @ObservationIgnored private(set) lazy var panel = RingPanel(clock: self)
    /// Tests ring silently and leave the Mac's volume alone.
    @ObservationIgnored private let volume: Float
    @ObservationIgnored private let turnUp: () -> AudioOutput.Level?
    @ObservationIgnored private let restore: (AudioOutput.Level) -> Void

    init(store: MacAlarmStore = .shared, volume: Float = 1, openedAt: Date = Date(),
         turnUp: @escaping () -> AudioOutput.Level? = AudioOutput.turnUp, restore: @escaping (AudioOutput.Level) -> Void = AudioOutput.restore) {
        self.store = store
        self.volume = volume
        self.openedAt = openedAt
        self.turnUp = turnUp
        self.restore = restore
        keepAwake = UserDefaults.standard.bool(forKey: Self.keepAwakeKey)
        turnUpSound = UserDefaults.standard.bool(forKey: Self.turnUpKey)
    }

    /// Once, at launch: rings or reports whatever came due while the app wasn't running.
    func start() {
        guard observers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
            })
        }
        // Wake-ups that follow this Mac's time zone move with it, also when no window is open.
        for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
                Task { await SyncEngine.shared.topUp() }
            })
        }
        reload()
    }

    /// Quitting while an alarm rings: the volume goes back to what it was.
    func restoreSound() {
        if let volumeBefore { restore(volumeBefore) }
        volumeBefore = nil
    }

    /// What is stored, or the time, may have changed.
    func reload() {
        tick()
        MacAlarmNotices.sync(store.all())
    }

    /// An alarm was taken away (routine ended, challenge finished): it must fall silent too.
    func cancelled(_ id: UUID) {
        if ringing?.alarm.id == id { finish() } else { reload() }
    }

    // MARK: the person's choices

    /// Stop is always there and works at once; it never counts as finishing the challenge.
    func stop() {
        guard let alarm = ringing?.alarm else { return }
        postponeFollowUp(of: alarm)
        finish()
        guard alarm.planId != Self.testPlanId else { return }
        // Only the phone's Stop is news for friends: with a phone on the account, it may still be ringing.
        let alone = AppModel.current?.me.map { $0.primaryDeviceId == nil } ?? false
        let version = alone ? WakeAlarms.shared.installedRoutine(planId: alarm.planId)?.version : nil
        Task {
            if let version { await ReceiptQueue.shared.record(.init(planId: alarm.planId, occurrenceKey: alarm.occurrenceKey, version: version, outcome: "stopped")) }
            await SyncEngine.shared.topUp()
        }
    }

    /// Silences the alarm and opens its challenge. The follow-up stays set until the challenge is finished.
    func startChallenge() {
        guard let alarm = ringing?.alarm, alarm.hasChallenge else { return }
        postponeFollowUp(of: alarm)
        finish()
        openChallenge(planId: alarm.planId, occurrenceKey: alarm.occurrenceKey)
    }

    /// A follow-up that came due while its own alarm was still ringing would start the moment that one
    /// stops. It waits its usual delay from now instead; finishing the challenge still cancels it.
    private func postponeFollowUp(of alarm: ClockAlarm, now: Date = Date()) {
        guard alarm.role == .main else { return }
        for var f in store.all() where f.role == .followUp && f.occurrence == alarm.occurrence && f.fireAt <= now {
            f.fireAt = now.addingTimeInterval(max(60, f.fireAt.timeIntervalSince(alarm.fireAt)))
            store.put(f)
        }
    }

    func openChallenge(planId: String, occurrenceKey: String) {
        WakeSessionRouter.shared.pending = .init(planId: planId, occurrenceKey: occurrenceKey)
        MacWindows.showMain()
    }

    // MARK: ringing

    private func tick(now: Date = Date()) {
        // The clock is here to deal with these, now or after the one that is ringing: their backups,
        // which say Wake Me wasn't open, would be wrong.
        for alarm in store.all() where alarm.fireAt <= now { MacAlarmNotices.withdraw(alarm.id) }
        if ringing == nil {
            let due = store.takeDue(now: now)
            for alarm in due.missed where alarm.planId != Self.testPlanId { MacAlarmNotices.missed(alarm) }
            if let alarm = due.ring { ring(alarm, now: now) }
            if due.ring != nil || !due.missed.isEmpty { Task { await SyncEngine.shared.topUp() } }
        }
        next = store.all().filter { $0.fireAt > now }.min { $0.fireAt < $1.fireAt }
        wait(until: nextLook(keepAwake: keepAwake, nextAlarm: next?.fireAt, now: now))
        updatePower(now: now)
    }

    private func ring(_ alarm: ClockAlarm, now: Date) {
        ringing = Ringing(alarm: alarm, startedAt: now, lateBecause: lateReason(fireAt: alarm.fireAt, now: now, openedAt: openedAt, rang: lastRing))
        PushCenter.closeQuitQuestion()
        wakeDisplay()
        if turnUpSound { volumeBefore = turnUp() }
        play(alarm.soundId)
        panel.show()
        ringTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(alarm.ringSeconds))
            guard !Task.isCancelled else { return }
            self?.finish()
            // Nobody answered: say so where it will be seen, instead of just going quiet.
            if alarm.planId != Self.testPlanId { MacAlarmNotices.unanswered(alarm) }
        }
    }

    private func finish() {
        if let started = ringing?.startedAt {
            let followed = lastRing.map { started.timeIntervalSince($0.upperBound) < 1 } ?? false
            let from = followed ? lastRing?.lowerBound ?? started : started
            lastRing = from...max(Date(), from)
        }
        ringTimeout?.cancel()
        beeps?.cancel()
        player?.stop()
        player = nil
        restoreSound()
        ringing = nil
        panel.close()
        reload() // another alarm may have come due while this one rang
    }

    private func play(_ soundId: String) {
        // A recording that can't be played falls back to the app's own sound before the beep.
        for url in [AlarmSound.url(for: soundId), AlarmSound.url(for: AlarmSound.fallback)].compactMap(\.self) {
            guard let player = try? AVAudioPlayer(contentsOf: url) else { continue }
            player.numberOfLoops = -1
            player.volume = volume
            if player.play() {
                self.player = player
                return
            }
        }
        // The alarm sound can't play (no output device, a damaged file): the system beep is better than silence.
        beeps = Task {
            while !Task.isCancelled {
                NSSound.beep()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: time and power

    /// A wall-clock timer: after sleep it fires as soon as the Mac wakes, not later by the time slept.
    private func wait(until date: Date?) {
        timer?.cancel()
        timer = nil
        guard let date else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        let whole = date.timeIntervalSince1970.rounded(.down)
        t.schedule(wallDeadline: DispatchWallTime(timespec: timespec(tv_sec: Int(whole), tv_nsec: Int((date.timeIntervalSince1970 - whole) * 1e9))), leeway: .milliseconds(50))
        t.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.reload() } }
        t.resume()
        timer = t
    }

    /// While an alarm is set the app must not be napped, or its timer could run late.
    private func updatePower(now: Date = Date()) {
        var options: ProcessInfo.ActivityOptions?
        if ringing != nil {
            options = [.userInitiated, .idleSystemSleepDisabled, .idleDisplaySleepDisabled]
        } else if keepsAwake(enabled: keepAwake, nextAlarm: next?.fireAt, now: now) {
            options = [.userInitiated, .idleSystemSleepDisabled]
        } else if next != nil {
            options = .userInitiatedAllowingIdleSystemSleep
        }
        guard options != activity?.options else { return }
        if let activity { ProcessInfo.processInfo.endActivity(activity.token) }
        activity = options.map { ($0, ProcessInfo.processInfo.beginActivity(options: $0, reason: "A Wake Me alarm is set")) }
    }

    /// Lights a display that dimmed or turned off, so the window with Stop can be seen.
    private func wakeDisplay() {
        var id: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Wake Me alarm" as CFString, kIOPMUserActiveLocal, &id)
    }
}
