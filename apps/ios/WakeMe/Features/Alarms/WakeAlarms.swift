import Foundation
import Observation
import WakeMeCore

/// The wake session the app should show next (set by the alarm's challenge button).
@MainActor
@Observable
final class WakeSessionRouter {
    static let shared = WakeSessionRouter()
    struct Pending: Equatable, Identifiable {
        let planId: String
        let occurrenceKey: String
        var id: String { "\(planId):\(occurrenceKey)" }
    }
    var pending: Pending?
}

enum AlarmAuthorization: Equatable {
    case notDetermined, denied, authorized
}

/// Result of installing a routine, reported to the server as an installation receipt.
enum InstallResult: Equatable {
    case scheduled([Date])
    case nothingToSchedule
    case notAuthorized
    case failed(String)
}

/// What rings the alarms: AlarmKit on iPhone and iPad (`AlarmKitBackend`), the running app itself on
/// a Mac (`MacAlarmBackend`), where the system has no alarm service for apps (ADR 0023).
protocol AlarmBackend: Sendable {
    var authorization: AlarmAuthorization { get }
    /// Asked for only when the person sets up a wake-up (doc 03 §5 step 7).
    func requestAuthorization() async -> AlarmAuthorization
    /// Replaces any alarm with the same id.
    func schedule(_ alarm: ScheduledAlarm, routine: InstalledRoutine, label: String) async throws
    func scheduleTest(id: UUID, at fireAt: Date) async throws
    func scheduleWakeRequest(id: UUID, commandId: String, soundId: String, friendName: String, at fireAt: Date) async throws
    func cancel(id: UUID)
    /// Nil when the system can't say.
    func scheduledIds() -> Set<UUID>?
}

/// The alarms this device has armed. They are scheduled locally from the accepted routine version,
/// so ringing never needs the network. Each routine is armed over a rolling window (ADR 0011)
/// because the app may not run when an alarm rings; the window is topped up whenever it does.
/// Completing the challenge cancels the follow-up; stopping does not.
/// Installs and top-ups are serialized by SyncEngine; the bookkeeping itself is behind a lock.
final class WakeAlarms: @unchecked Sendable {
    static let shared = WakeAlarms(backend: makeAlarmBackend())
    private let backend: any AlarmBackend
    /// UserDefaults is thread-safe but not marked Sendable; every read-change-write is under `lock`.
    private let defaults: UserDefaults
    private let armedKey = "wakeme.armed" // planId → ArmedRoutine
    private let lock = NSLock()

    private let changed: @Sendable (UpcomingAlarms) -> Void

    init(backend: any AlarmBackend, defaults: UserDefaults = .standard, changed: @escaping @Sendable (UpcomingAlarms) -> Void = armedChanged) {
        self.backend = backend
        self.defaults = defaults
        self.changed = changed
    }

    var authorization: AlarmAuthorization { backend.authorization }

    func requestAuthorization() async -> AlarmAuthorization { await backend.requestAuthorization() }

    /// A wake-up was just saved on this device: ask for what it needs to ring or to say it didn't.
    @MainActor func askForWhatItNeeds() async {
        #if os(macOS)
        MacAlarmNotices.askIfNeeded()
        #else
        if authorization == .notDetermined { _ = await requestAuthorization() }
        #endif
    }

    /// What will really ring, for the widget: nothing while alarms are turned off for Wake Me.
    /// Called on every top-up too, because that can change in Settings at any time.
    func publishUpcoming() { changed(upcoming(armedMap())) }

    private func upcoming(_ map: [String: ArmedRoutine]) -> UpcomingAlarms {
        guard authorization == .authorized else { return UpcomingAlarms(items: []) }
        return UpcomingAlarms(items: map.values.flatMap { entry in
            entry.alarms.filter { $0.role == .main }.map { .init(fireAt: $0.fireAt, label: entry.label) }
        })
    }

    /// Installs the routine's window, replacing whatever was armed for it. Reports exactly what
    /// the system accepted: if it stops accepting alarms part-way, the earlier ones stay armed.
    func install(_ routine: InstalledRoutine, label: String, errorCode: String? = nil, now: Date = Date()) async -> InstallResult {
        guard authorization == .authorized else { return .notAuthorized }
        let alarms: [ScheduledAlarm]
        do {
            alarms = try scheduleFor(routine, now: now, deviceZone: .current)
        } catch {
            return .failed("invalid_routine")
        }
        cancel(planId: routine.planId)
        if alarms.isEmpty { return .nothingToSchedule }
        var armed: [ArmedRoutine.Alarm] = []
        for a in alarms {
            guard (try? await backend.schedule(a, routine: routine, label: label)) != nil else { break }
            armed.append(.init(a))
        }
        guard !armed.isEmpty else { return .failed("alarmkit_schedule_failed") }
        update { $0[routine.planId] = ArmedRoutine(routine: routine, label: label, errorCode: errorCode, alarms: armed) }
        return .scheduled(armed.map(\.fireAt))
    }

    /// Brings a routine's armed alarms in line with its terms (`armingChanges`): adds the occurrences
    /// that entered the window, moves alarms after travel, and re-arms any the system lost (alarms
    /// turned off and on again). A follow-up pending for an occurrence that just rang is kept, and
    /// one cancelled by finishing the wake session isn't brought back. Local only.
    /// Returns true when what is armed changed.
    @discardableResult
    func topUp(planId: String, now: Date = Date()) async -> Bool {
        guard authorization == .authorized, let entry = armedMap()[planId],
              let changes = try? armingChanges(entry, now: now, deviceZone: .current, present: backend.scheduledIds()) else { return false }
        let known = Set(entry.alarms.map(\.id))
        var fresh: [ArmedRoutine.Alarm] = []
        var dropped = Set(changes.cancel)
        for a in changes.schedule {
            let id = a.alarmUUID
            if known.contains(id) {
                // Finished meanwhile (its challenge cancelled the follow-up): it must not come back.
                guard isArmed(planId: planId, id: id) else { continue }
                backend.cancel(id: id)
            }
            if (try? await backend.schedule(a, routine: entry.routine, label: entry.label)) != nil {
                fresh.append(.init(a))
            } else if known.contains(id) {
                dropped.insert(id) // not armed any more; the next top-up tries again
            } else {
                break
            }
        }
        for id in changes.cancel { backend.cancel(id: id) }
        let cutoff = now.addingTimeInterval(-86_400)
        var orphaned: [ArmedRoutine.Alarm] = []
        update { map in
            // Merge into what is stored now; it may have changed while the system was busy.
            guard var current = map[planId] else {
                orphaned = fresh
                return
            }
            guard current.routine == entry.routine else { return }
            // Finished while it was being scheduled: that follow-up must not ring.
            orphaned = fresh.filter { $0.role == .followUp && current.finished.contains($0.occurrenceKey) }
            fresh.removeAll { f in orphaned.contains { $0.id == f.id } }
            let moved = Set(fresh.map(\.id))
            current.alarms.removeAll { $0.fireAt < cutoff || dropped.contains($0.id) || moved.contains($0.id) }
            current.alarms.append(contentsOf: fresh)
            current.alarms.sort { $0.fireAt < $1.fireAt }
            map[planId] = current
        }
        // Ended meanwhile: nothing just added may ring.
        for a in orphaned { backend.cancel(id: a.id) }
        guard armedRoutine(planId: planId) != nil else { return false }
        let before = Dictionary(uniqueKeysWithValues: entry.alarms.map { ($0.id, $0.fireAt) })
        return !dropped.isEmpty || fresh.contains { before[$0.id] != $0.fireAt }
    }

    /// Sets the alarms that use these sounds again: the system keeps the file name it was given, and a
    /// recording has just arrived or gone away. One about to ring is left as it is.
    func rearm(soundIds: Set<String>, now: Date = Date()) async {
        for (planId, entry) in armedMap() where soundIds.contains(entry.routine.soundId) {
            for a in entry.alarms where a.fireAt > now.addingTimeInterval(10) && isArmed(planId: planId, id: a.id) {
                backend.cancel(id: a.id)
                try? await backend.schedule(ScheduledAlarm(planId: planId, version: entry.routine.version, occurrenceKey: a.occurrenceKey, role: a.role, fireAt: a.fireAt), routine: entry.routine, label: entry.label)
                // Ended or finished while the system was busy. (If it refused, the next top-up tries again.)
                if !isArmed(planId: planId, id: a.id) { backend.cancel(id: a.id) }
            }
        }
    }

    /// Alarms still ahead for a routine, soonest first.
    func armed(planId: String, after now: Date = Date()) -> [ArmedRoutine.Alarm] {
        (armedMap()[planId]?.alarms ?? []).filter { $0.fireAt > now }.sorted { $0.fireAt < $1.fireAt }
    }

    func armedRoutine(planId: String) -> ArmedRoutine? { armedMap()[planId] }

    /// The soonest main alarm armed on this device across routines, for the home screen.
    func nextMainAlarm(after now: Date = Date()) -> (fireAt: Date, label: String)? {
        armedMap().values
            .flatMap { r in r.alarms.filter { $0.role == .main && $0.fireAt > now }.map { ($0.fireAt, r.label) } }
            .min { $0.0 < $1.0 }
            .map { (fireAt: $0.0, label: $0.1) }
    }

    /// The installed version and challenge for a routine on this device (for the wake session).
    func installedRoutine(planId: String) -> (version: Int, challengeRevisionId: String?)? {
        armedMap()[planId].map { ($0.routine.version, $0.routine.challengeRevisionId) }
    }

    /// Local cancellation first, so an ended routine never rings even when offline.
    func cancel(planId: String) {
        var removed: ArmedRoutine?
        update { map in removed = map.removeValue(forKey: planId) }
        for a in removed?.alarms ?? [] { backend.cancel(id: a.id) }
    }

    /// Completion or the safe escape cancels the pending follow-up; the system Stop alone does not.
    func cancelFollowUp(planId: String, occurrenceKey: String) {
        let id = ScheduledAlarm(planId: planId, version: 0, occurrenceKey: occurrenceKey, role: .followUp, fireAt: Date()).alarmUUID
        update { map in
            guard var entry = map[planId] else { return }
            entry.alarms.removeAll { $0.id == id }
            if !entry.finished.contains(occurrenceKey) { entry.finished = Array((entry.finished + [occurrenceKey]).suffix(16)) }
            map[planId] = entry
        }
        backend.cancel(id: id)
    }

    func installedPlanIds() -> [String] { Array(armedMap().keys) }

    private func isArmed(planId: String, id: UUID) -> Bool {
        armedMap()[planId]?.alarms.contains { $0.id == id } ?? false
    }

    private func armedMap() -> [String: ArmedRoutine] {
        lock.lock()
        defer { lock.unlock() }
        return load()
    }

    private func update(_ change: (inout [String: ArmedRoutine]) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        var map = load()
        change(&map)
        defaults.set(try? JSONEncoder().encode(map), forKey: armedKey)
        changed(upcoming(map))
    }

    private func load() -> [String: ArmedRoutine] {
        defaults.data(forKey: armedKey).flatMap { try? JSONDecoder().decode([String: ArmedRoutine].self, from: $0) } ?? [:]
    }

    /// A one-off alarm about a minute from now with a bundled sound, for "Make this phone ready".
    func scheduleTestAlarm(in seconds: TimeInterval = 60) async -> InstallResult {
        guard authorization == .authorized else { return .notAuthorized }
        let fireAt = Date().addingTimeInterval(seconds)
        do {
            try await backend.scheduleTest(id: stableUUID("test-alarm"), at: fireAt)
            return .scheduled([fireAt])
        } catch {
            return .failed("alarmkit_schedule_failed")
        }
    }

    /// A friend's wake request that passed local re-validation: one alarm a few seconds from now
    /// with the approved sound. Stop ends it as any alarm; there is no follow-up. Returns whether
    /// the system accepted it (reported as "installed" or refused).
    func scheduleImmediate(commandId: String, soundId: String, friendName: String, in seconds: TimeInterval = 3) async -> Bool {
        guard authorization == .authorized else { return false }
        return (try? await backend.scheduleWakeRequest(id: stableUUID("command:\(commandId)"), commandId: commandId, soundId: soundId, friendName: friendName, at: Date().addingTimeInterval(seconds))) != nil
    }
}
