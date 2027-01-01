import Foundation
import WakeMeCore

/// The alarms this Mac still has to ring, on disk so they survive a restart. Read and changed from
/// any thread; the clock itself runs on the main actor.
final class MacAlarmStore: @unchecked Sendable {
    static let shared = MacAlarmStore(defaults: .standard)
    private let defaults: UserDefaults
    private let key = "mac.alarms"
    private let lock = NSLock()

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func all() -> [ClockAlarm] {
        lock.withLock { load() }
    }

    func put(_ alarm: ClockAlarm) {
        change { list in
            list.removeAll { $0.id == alarm.id }
            list.append(alarm)
        }
    }

    func remove(_ id: UUID) {
        change { $0.removeAll { $0.id == id } }
    }

    /// Takes what is due out of the store in one step, so an alarm added meanwhile isn't lost and
    /// one that is due is never handled twice.
    func takeDue(now: Date) -> DueAlarms {
        lock.withLock {
            let due = dueAlarms(load(), now: now)
            if due.ring != nil || !due.missed.isEmpty { save(due.waiting) }
            return due
        }
    }

    private func change(_ edit: (inout [ClockAlarm]) -> Void) {
        lock.withLock {
            var list = load()
            edit(&list)
            save(list)
        }
    }

    private func load() -> [ClockAlarm] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([ClockAlarm].self, from: $0) } ?? []
    }

    private func save(_ list: [ClockAlarm]) {
        defaults.set(try? JSONEncoder().encode(list), forKey: key)
    }
}

/// Alarms on a Mac (ADR 0023). macOS has no alarm service for apps, so this hands them to
/// `MacAlarmClock`, which rings them while Wake Me is running and the Mac is awake. There is no
/// alarm permission to ask for; sound output and notifications are checked on the readiness screen.
final class MacAlarmBackend: AlarmBackend {
    var authorization: AlarmAuthorization { .authorized }
    func requestAuthorization() async -> AlarmAuthorization { .authorized }
    func scheduledIds() -> Set<UUID>? { Set(MacAlarmStore.shared.all().map(\.id)) }

    func schedule(_ a: ScheduledAlarm, routine: InstalledRoutine, label: String) async throws {
        let name = label.isEmpty ? "Wake up" : label
        add(ClockAlarm(id: a.alarmUUID, planId: a.planId, occurrenceKey: a.occurrenceKey, role: a.role, fireAt: a.fireAt,
                       title: a.role == .main ? name : "Follow-up: \(name)", soundId: routine.soundId, ringSeconds: routine.ringSeconds,
                       hasChallenge: routine.challengeRevisionId != nil))
    }

    func scheduleTest(id: UUID, at fireAt: Date) async throws {
        add(ClockAlarm(id: id, planId: MacAlarmClock.testPlanId, occurrenceKey: MacAlarmClock.testPlanId, role: .main, fireAt: fireAt,
                       title: "Wake Me test alarm", soundId: "bundled:rise.gentle", ringSeconds: 30, hasChallenge: false))
    }

    /// The server never sends a wake request to a Mac (it can't be the phone that rings).
    func scheduleWakeRequest(id: UUID, commandId: String, soundId: String, friendName: String, at fireAt: Date) async throws {
        throw CocoaError(.featureUnsupported)
    }

    func cancel(id: UUID) {
        MacAlarmStore.shared.remove(id)
        Task { @MainActor in MacAlarmClock.shared.cancelled(id) }
    }

    private func add(_ alarm: ClockAlarm) {
        MacAlarmStore.shared.put(alarm)
        Task { @MainActor in MacAlarmClock.shared.reload() }
    }
}

func makeAlarmBackend() -> any AlarmBackend { MacAlarmBackend() }

/// The menu bar shows the next alarm from the clock itself.
func armedChanged(_ upcoming: UpcomingAlarms) {}
