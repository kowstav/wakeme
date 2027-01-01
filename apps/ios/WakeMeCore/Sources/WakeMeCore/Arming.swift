import Foundation

/// What this device armed for one routine, kept so the window can be topped up offline.
public struct ArmedRoutine: Codable, Equatable, Sendable {
    public struct Alarm: Codable, Equatable, Sendable {
        public var id: UUID
        public var role: AlarmRole
        public var occurrenceKey: String
        public var fireAt: Date

        public init(id: UUID, role: AlarmRole, occurrenceKey: String, fireAt: Date) {
            self.id = id
            self.role = role
            self.occurrenceKey = occurrenceKey
            self.fireAt = fireAt
        }

        public init(_ a: ScheduledAlarm) {
            self.init(id: a.alarmUUID, role: a.role, occurrenceKey: a.occurrenceKey, fireAt: a.fireAt)
        }
    }

    public var routine: InstalledRoutine
    public var label: String
    /// Repeated in each receipt for this version (e.g. challenge_unavailable).
    public var errorCode: String?
    public var alarms: [Alarm]
    /// Occurrences whose wake session finished: their follow-up is never armed again.
    public var finished: [String] = []

    public init(routine: InstalledRoutine, label: String, errorCode: String?, alarms: [Alarm], finished: [String] = []) {
        self.routine = routine
        self.label = label
        self.errorCode = errorCode
        self.alarms = alarms
        self.finished = finished
    }
}

/// How a routine's armed alarms must change so they match its terms now.
public struct ArmingChanges: Equatable, Sendable {
    /// Armed alarms that must not ring any more.
    public var cancel: [UUID] = []
    /// Alarms to schedule. One that is already armed is replaced: its time moved, or the system lost it.
    public var schedule: [ScheduledAlarm] = []

    public var isEmpty: Bool { cancel.isEmpty && schedule.isEmpty }
}

/// Compares what is armed with the routine's terms, for a top-up (ADR 0011).
///
/// - Occurrences that entered the window are added.
/// - After travel, a routine that follows the device's time zone has its armed alarms moved to the
///   same clock time there. An alarm whose time has already passed in the new zone is cancelled
///   rather than ringing hours late, and an occurrence that already rang doesn't ring again.
/// - A follow-up pending for a main alarm that rang keeps its time: it follows that ring.
/// - Alarms the system no longer has (`present`, nil when unknown) are scheduled again.
public func armingChanges(_ entry: ArmedRoutine, now: Date, deviceZone: TimeZone, present: Set<UUID>? = nil) throws -> ArmingChanges {
    let routine = entry.routine
    let zone = routine.timeZonePolicy == "device" ? deviceZone : try timeZone(routine.timeZone)
    let rang = Set(entry.alarms.filter { $0.role == .main && $0.fireAt <= now }.map(\.occurrenceKey))
    var changes = ArmingChanges()
    for a in entry.alarms where a.fireAt > now {
        var due = a.fireAt
        if !(a.role == .followUp && rang.contains(a.occurrenceKey)) {
            due = try zonedToInstant(LocalDate(a.occurrenceKey), routine.localTime, zone)
            if a.role == .followUp { due += TimeInterval(routine.followUpDelaySeconds ?? 0) }
        }
        if due <= now {
            changes.cancel.append(a.id)
        } else if abs(due.timeIntervalSince(a.fireAt)) >= 1 || present.map({ !$0.contains(a.id) }) == true {
            changes.schedule.append(ScheduledAlarm(planId: routine.planId, version: routine.version, occurrenceKey: a.occurrenceKey, role: a.role, fireAt: due))
        }
    }
    let known = Set(entry.alarms.map(\.id))
    for a in try scheduleFor(routine, now: now, deviceZone: deviceZone) where !known.contains(a.alarmUUID) {
        if a.role == .followUp && entry.finished.contains(a.occurrenceKey) { continue }
        changes.schedule.append(a)
    }
    return changes
}
