import ActivityKit
@preconcurrency import AlarmKit
import AppIntents
import Foundation
import SwiftUI
import WakeMeCore
import WidgetKit

/// What travels with an AlarmKit alarm, so the app can open the right wake session.
nonisolated struct WakeAlarmMetadata: AlarmMetadata {
    var planId: String
    var occurrenceKey: String
    var role: String
    var challengeRevisionId: String?
}

/// Opens the in-app wake challenge from the alarm's secondary button. Never needs the
/// network: the challenge revision was installed and verified with the routine.
struct OpenWakeChallengeIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Start wake challenge"
    static let openAppWhenRun = true

    @Parameter(title: "Plan") var planId: String
    @Parameter(title: "Occurrence") var occurrenceKey: String

    init() {}
    init(planId: String, occurrenceKey: String) {
        self.planId = planId
        self.occurrenceKey = occurrenceKey
    }

    func perform() async throws -> some IntentResult {
        await MainActor.run { WakeSessionRouter.shared.pending = .init(planId: planId, occurrenceKey: occurrenceKey) }
        return .result()
    }
}

/// Runs after the person stops an alarm with the system control; the alarm has already
/// stopped, and this never replaces or delays stopping. Records "stopped" (never completion)
/// and arms the occurrence that entered the window (ADR 0011). Needs no network: the outcome
/// waits in the queue.
struct WakeAlarmStoppedIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Wake alarm stopped"
    static let isDiscoverable = false

    @Parameter(title: "Plan") var planId: String
    @Parameter(title: "Occurrence") var occurrenceKey: String
    @Parameter(title: "Version") var version: Int

    init() {}
    init(planId: String, occurrenceKey: String, version: Int) {
        self.planId = planId
        self.occurrenceKey = occurrenceKey
        self.version = version
    }

    func perform() async throws -> some IntentResult {
        // Local work first; reporting to the server comes last and may finish later.
        await ReceiptQueue.shared.record(.init(planId: planId, occurrenceKey: occurrenceKey, version: version, outcome: "stopped"))
        await SyncEngine.shared.topUp()
        return .result()
    }
}

/// AlarmKit (doc 06): the system rings, even in silent mode or Focus and when the app isn't running.
/// The system Stop control is kept as is (current `Alert` initializer without a custom stop
/// button). The secondary button opens the challenge.
/// Not main-actor isolated: AlarmManager is a thread-safe system service and isn't Sendable,
/// so its async calls must stay in this type's own (nonisolated) context.
final class AlarmKitBackend: AlarmBackend, @unchecked Sendable {
    private let manager = AlarmManager.shared

    var authorization: AlarmAuthorization {
        switch manager.authorizationState {
        case .authorized: .authorized
        case .denied: .denied
        default: .notDetermined
        }
    }

    func requestAuthorization() async -> AlarmAuthorization {
        do {
            switch try await manager.requestAuthorization() {
            case .authorized: return .authorized
            case .denied: return .denied
            default: return .notDetermined
            }
        } catch {
            return authorization
        }
    }

    func scheduledIds() -> Set<UUID>? { (try? manager.alarms).map { Set($0.map(\.id)) } }

    func cancel(id: UUID) { try? manager.cancel(id: id) }

    func schedule(_ a: ScheduledAlarm, routine: InstalledRoutine, label: String) async throws {
        let metadata = WakeAlarmMetadata(planId: a.planId, occurrenceKey: a.occurrenceKey, role: a.role.rawValue, challengeRevisionId: routine.challengeRevisionId)
        let title: LocalizedStringResource = a.role == .main ? "\(label.isEmpty ? "Wake up" : label)" : "Follow-up: \(label.isEmpty ? "wake up" : label)"
        let hasChallenge = routine.challengeRevisionId != nil
        let alert = Self.alert(
            title: title,
            secondary: hasChallenge ? AlarmButton(text: "Start challenge", textColor: WMColor.textOnAccent, systemImageName: "puzzlepiece.extension") : nil
        )
        let attributes = AlarmAttributes<WakeAlarmMetadata>(presentation: AlarmPresentation(alert: alert), metadata: metadata, tintColor: WMColor.accent)
        let configuration = AlarmManager.AlarmConfiguration<WakeAlarmMetadata>.alarm(
            schedule: .fixed(a.fireAt),
            attributes: attributes,
            stopIntent: WakeAlarmStoppedIntent(planId: a.planId, occurrenceKey: a.occurrenceKey, version: a.version),
            secondaryIntent: hasChallenge ? OpenWakeChallengeIntent(planId: a.planId, occurrenceKey: a.occurrenceKey) : nil,
            sound: Self.sound(for: routine.soundId)
        )
        _ = try await manager.schedule(id: a.alarmUUID, configuration: configuration)
    }

    func scheduleTest(id: UUID, at fireAt: Date) async throws {
        let alert = Self.alert(title: "Wake Me test alarm", secondary: nil)
        let attributes = AlarmAttributes<WakeAlarmMetadata>(presentation: AlarmPresentation(alert: alert), metadata: WakeAlarmMetadata(planId: "test", occurrenceKey: "test", role: "MAIN"), tintColor: WMColor.accent)
        _ = try await manager.schedule(id: id, configuration: .alarm(schedule: .fixed(fireAt), attributes: attributes, sound: Self.sound(for: "bundled:rise.gentle")))
    }

    func scheduleWakeRequest(id: UUID, commandId: String, soundId: String, friendName: String, at fireAt: Date) async throws {
        let alert = Self.alert(title: "\(friendName.isEmpty ? "A friend" : friendName) is waking you up", secondary: nil)
        let attributes = AlarmAttributes<WakeAlarmMetadata>(presentation: AlarmPresentation(alert: alert), metadata: WakeAlarmMetadata(planId: "command", occurrenceKey: commandId, role: "MAIN"), tintColor: WMColor.accent)
        _ = try await manager.schedule(id: id, configuration: .alarm(schedule: .fixed(fireAt), attributes: attributes, sound: Self.sound(for: soundId)))
    }

    /// iOS 26.1+ supplies the system Stop control itself (doc 06: use the current initializer);
    /// iOS 26.0 needs an explicit stop button, labelled plainly.
    static func alert(title: LocalizedStringResource, secondary: AlarmButton?) -> AlarmPresentation.Alert {
        if #available(iOS 26.1, *) {
            return AlarmPresentation.Alert(title: title, secondaryButton: secondary, secondaryButtonBehavior: secondary == nil ? nil : .custom)
        }
        return AlarmPresentation.Alert(
            title: title,
            stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.circle"),
            secondaryButton: secondary,
            secondaryButtonBehavior: secondary == nil ? nil : .custom
        )
    }

    static func sound(for soundId: String) -> AlertConfiguration.AlertSound {
        .named(AlarmSound.systemName(for: soundId))
    }
}

func makeAlarmBackend() -> any AlarmBackend { AlarmKitBackend() }

/// What is armed changed: the widget shows the next wake-up. Without the app group (an unsigned
/// build) there is nowhere to share it, and the widget says no wake-up is set.
func armedChanged(_ upcoming: UpcomingAlarms) {
    if upcoming.save(UserDefaults(suiteName: UpcomingAlarms.appGroup)) { WidgetCenter.shared.reloadAllTimelines() }
}
