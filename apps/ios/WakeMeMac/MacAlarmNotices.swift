import Foundation
import UserNotifications
import WakeMeCore

/// Notifications around Mac alarms. The clock rings alarms itself; these cover what it can't:
/// - a backup for each upcoming alarm, shown by macOS a few seconds after its time if Wake Me isn't
///   running to ring it (the clock withdraws it the moment it rings);
/// - an honest notice when an alarm was missed (the Mac slept through it) or nobody answered it.
enum MacAlarmNotices {
    private static let prefix = "mac-alarm:"
    /// Long enough for the clock to ring and withdraw it first.
    static let backupDelay: TimeInterval = 5
    /// macOS keeps a limited number of pending notifications per app, so the soonest alarms get them.
    private static let maximum = 32

    nonisolated(unsafe) private static var syncing: Task<Void, Never>?

    static func id(_ alarm: UUID) -> String { prefix + alarm.uuidString }
    static func isAlarmNotice(_ identifier: String) -> Bool { identifier.hasPrefix(prefix) }

    /// Makes the pending backups match the stored alarms.
    @MainActor static func sync(_ alarms: [ClockAlarm]) {
        let wanted = backups(alarms)
        syncing?.cancel()
        syncing = Task {
            try? await Task.sleep(for: .milliseconds(200)) // installing a routine changes several at once
            guard !Task.isCancelled else { return }
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests().filter { isAlarmNotice($0.identifier) }
            let ids = Set(wanted.map { id($0.id) })
            center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { !ids.contains($0) })
            for alarm in wanted {
                let fireAt = alarm.fireAt.addingTimeInterval(backupDelay)
                let set = pending.first { $0.identifier == id(alarm.id) }
                if let set, set.content.userInfo["fireAt"] as? Double == alarm.fireAt.timeIntervalSince1970, set.content.title == alarm.title { continue }
                guard !Task.isCancelled, fireAt.timeIntervalSinceNow > 0 else { continue }
                let content = base(alarm)
                content.body = "\(clock(alarm.fireAt)) wake-up. Wake Me wasn't open, so it can't keep ringing."
                content.sound = UNNotificationSound(named: UNNotificationSoundName(AlarmSound.systemName(for: alarm.soundId)))
                content.interruptionLevel = .timeSensitive
                try? await center.add(UNNotificationRequest(identifier: id(alarm.id), content: content,
                                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: fireAt.timeIntervalSinceNow, repeats: false)))
            }
        }
    }

    /// The alarms that get a backup: only ones still ahead. One that is due is the clock's to ring.
    static func backups(_ alarms: [ClockAlarm], now: Date = Date()) -> [ClockAlarm] {
        Array(alarms.filter { $0.fireAt > now }.sorted { $0.fireAt < $1.fireAt }.prefix(maximum))
    }

    /// Asked when the first wake-up is saved on this Mac: without it nothing can tell about a missed
    /// alarm. Doesn't hold up saving; macOS shows the question in a corner and it may stay unanswered.
    @MainActor static func askIfNeeded() {
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            MacAlarmClock.shared.reload() // alarms already set get their backups
        }
    }

    /// The clock deals with this alarm: its backup must not sound too.
    static func withdraw(_ alarm: UUID) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id(alarm)])
        center.removeDeliveredNotifications(withIdentifiers: [id(alarm)])
    }

    static func missed(_ alarm: ClockAlarm) {
        show(alarm, "Your \(clock(alarm.fireAt)) wake-up didn't ring. This Mac was asleep or Wake Me wasn't open.")
    }

    static func unanswered(_ alarm: ClockAlarm) {
        show(alarm, "Rang at \(clock(alarm.fireAt)) for \(alarm.ringSeconds) seconds. Nobody stopped it.")
    }

    private static func show(_ alarm: ClockAlarm, _ body: String) {
        let content = base(alarm)
        content.body = body
        Task { try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id(alarm.id), content: content, trigger: nil)) }
    }

    private static func base(_ alarm: ClockAlarm) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = alarm.title
        content.threadIdentifier = "alarms"
        content.userInfo = ["fireAt": alarm.fireAt.timeIntervalSince1970, "planId": alarm.planId, "occurrenceKey": alarm.occurrenceKey, "hasChallenge": alarm.hasChallenge]
        return content
    }

    private static func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
}

extension MacAlarmNotices {
    /// Someone clicked an alarm's notice. While it can still help, that opens its challenge;
    /// otherwise just the app.
    @MainActor static func opened(planId: String?, occurrenceKey: String?, hasChallenge: Bool) {
        if hasChallenge, let planId, let occurrenceKey, WakeAlarms.shared.installedRoutine(planId: planId) != nil {
            MacAlarmClock.shared.openChallenge(planId: planId, occurrenceKey: occurrenceKey)
        } else {
            MacWindows.showMain()
        }
    }
}
