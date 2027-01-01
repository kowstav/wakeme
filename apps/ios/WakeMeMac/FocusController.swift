import Foundation
import Observation
import UserNotifications
import WakeMeCore

/// Focus on a Mac: the same finite sessions, breaks and friend requests as on iPhone (ADR 0014),
/// as a timer. macOS gives apps no way to keep other apps closed (Family Controls is iPhone and
/// iPad only), so nothing here claims to; a notification marks the end.
@MainActor
@Observable
final class FocusController {
    static let shared = FocusController()

    private let defaults = UserDefaults.standard
    private static let endNotice = "focus-end"
    private(set) var session: FocusSession?
    private(set) var request: FocusRequest?
    var lastError: String?

    /// Nothing to allow or choose before a timer.
    let authorized = true
    let hasSelection = true

    init() {
        session = defaults.data(forKey: "focus.session").flatMap { try? JSONDecoder().decode(FocusSession.self, from: $0) }
        request = defaults.data(forKey: "focus.request").flatMap { try? JSONDecoder().decode(FocusRequest.self, from: $0) }
    }

    func requestAuthorization() async {}

    func offer(_ r: FocusRequest?) {
        request = r
        defaults.set(r.flatMap { try? JSONEncoder().encode($0) }, forKey: "focus.request")
    }

    @discardableResult
    func start(minutes: Int, limits: FocusLimits? = nil, friendId: String? = nil, friendName: String? = nil, commandId: String? = nil) -> Bool {
        guard let s = startFocus(id: UUID().uuidString, now: Self.nowMs(), minutes: minutes, limits: limits, friendId: friendId, friendName: friendName, commandId: commandId) else { return false }
        save(s)
        let content = UNMutableNotificationContent()
        content.title = "Focus finished"
        content.body = "\(minutes) minutes" + (friendName.map { " with \($0)" } ?? "") + " done."
        content.sound = .default
        let left = TimeInterval(s.endsAt - Self.nowMs()) / 1000
        Task {
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.endNotice, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, left), repeats: false)))
        }
        return true
    }

    @discardableResult
    func takeBreak() -> Bool {
        guard let s = session, let next = WakeMeCore.takeBreak(s, now: Self.nowMs()) else { return false }
        save(next)
        return true
    }

    /// Always allowed, at once, offline.
    func end() {
        guard let s = session else { return }
        save(endFocus(s, now: Self.nowMs()))
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.endNotice])
    }

    func refresh() {}

    func state(now: Int64 = FocusController.nowMs()) -> FocusState? { session.map { focusState($0, now: now) } }

    private func save(_ s: FocusSession) {
        session = s
        defaults.set(try? JSONEncoder().encode(s), forKey: "focus.session")
    }

    nonisolated static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}
