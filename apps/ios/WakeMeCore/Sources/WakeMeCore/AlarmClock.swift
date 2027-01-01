import Foundation

/// An alarm the app itself has to ring. macOS has no AlarmKit, so on a Mac the running app is the
/// alarm clock (ADR 0023). Everything needed at ring time is here; ringing needs no network.
public struct ClockAlarm: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var planId: String
    public var occurrenceKey: String
    public var role: AlarmRole
    public var fireAt: Date
    public var title: String
    public var soundId: String
    public var ringSeconds: Int
    public var hasChallenge: Bool

    public init(id: UUID, planId: String, occurrenceKey: String, role: AlarmRole, fireAt: Date, title: String, soundId: String, ringSeconds: Int, hasChallenge: Bool) {
        self.id = id
        self.planId = planId
        self.occurrenceKey = occurrenceKey
        self.role = role
        self.fireAt = fireAt
        self.title = title
        self.soundId = soundId
        self.ringSeconds = ringSeconds
        self.hasChallenge = hasChallenge
    }

    /// One wake-up: its main alarm and its follow-up share it.
    public var occurrence: String { "\(planId):\(occurrenceKey)" }
}

/// A Mac that wakes within this long of an alarm still rings it; later than that, ringing would
/// only startle someone who is already up, so it says the alarm was missed instead.
public let lateRingGrace: TimeInterval = 15 * 60

public struct DueAlarms: Equatable, Sendable {
    /// The one to ring now. Others that are due stay waiting until it ends.
    public var ring: ClockAlarm?
    /// Too late to ring: one per wake-up, for an honest "this didn't ring" notice.
    public var missed: [ClockAlarm] = []
    /// Everything still to come.
    public var waiting: [ClockAlarm] = []
}

/// Decides what a clock that has just looked at the time must do. The app may look late: a Mac
/// doesn't run while it sleeps. Of one wake-up, only the latest due alarm rings (after sleeping
/// through both, the follow-up stands for both).
public func dueAlarms(_ alarms: [ClockAlarm], now: Date, grace: TimeInterval = lateRingGrace) -> DueAlarms {
    var result = DueAlarms()
    let byTime = alarms.sorted { ($0.fireAt, $0.id.uuidString) < ($1.fireAt, $1.id.uuidString) }
    result.waiting = byTime.filter { $0.fireAt > now }
    let due = byTime.filter { $0.fireAt <= now }
    var candidates: [ClockAlarm] = []
    var seen = Set<String>()
    for a in due where seen.insert(a.occurrence).inserted {
        let latest = due.last { $0.occurrence == a.occurrence } ?? a
        if now.timeIntervalSince(latest.fireAt) <= grace { candidates.append(latest) } else { result.missed.append(a) }
    }
    candidates.sort { ($0.fireAt, $0.id.uuidString) < ($1.fireAt, $1.id.uuidString) }
    result.ring = candidates.first
    result.waiting = (Array(candidates.dropFirst()) + result.waiting)
    return result
}

/// Whether to hold off idle sleep: only if the person asked for it, and only for a wake-up that is
/// close, so a Mac isn't kept awake for days.
public func keepsAwake(enabled: Bool, nextAlarm: Date?, now: Date, within: TimeInterval = 12 * 3600) -> Bool {
    guard enabled, let nextAlarm else { return false }
    return nextAlarm > now && nextAlarm.timeIntervalSince(now) <= within
}

/// When the clock must look again: at the next alarm, or earlier, when it is time to start keeping
/// the Mac awake for it. Without that look, a Mac left alone in between would fall asleep first.
public func nextLook(keepAwake: Bool, nextAlarm: Date?, now: Date, within: TimeInterval = 12 * 3600) -> Date? {
    guard let nextAlarm else { return nil }
    let start = nextAlarm.addingTimeInterval(-within)
    return keepAwake && start > now ? start : nextAlarm
}

/// Why an alarm rings well after its time.
public enum LateReason: Equatable, Sendable {
    case anotherRang, notOpen, asleep
}

/// Nil when it rings on time. `rang` is when other alarms were last ringing without a break.
public func lateReason(fireAt: Date, now: Date, openedAt: Date, rang: ClosedRange<Date>?) -> LateReason? {
    guard now.timeIntervalSince(fireAt) >= 60 else { return nil }
    // A second's tolerance: an alarm starts a moment after its time, and two can share that time.
    if let rang, fireAt >= rang.lowerBound.addingTimeInterval(-1), fireAt <= rang.upperBound { return .anotherRang }
    return fireAt < openedAt ? .notOpen : .asleep
}

/// Whether account routines ring on this Mac. The person's choice wins; until they choose, a Mac
/// rings only when the account has no phone that would (ADR 0023: never two devices by surprise).
public func macRingsRoutines(choice: Bool?, primaryDeviceId: String?) -> Bool {
    choice ?? (primaryDeviceId == nil)
}
