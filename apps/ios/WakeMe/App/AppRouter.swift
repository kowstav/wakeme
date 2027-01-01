import Foundation
import Observation
import WakeMeCore

enum MainTab: String, CaseIterable { case friends, routines, challenges, you }

/// Where something outside the app wants to go: an invite link, a tapped notification, a Mac menu
/// command. Each is kept until the main screens can show it, so a link opened before signing in
/// isn't lost. Going somewhere never does anything on its own: invites still ask first.
@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()

    struct Conversation: Identifiable, Equatable { let id: String }

    var tab: MainTab = .friends
    /// An invite waiting for its preview.
    var invite: InviteInput?
    var conversation: Conversation?
    var showSafety = false
    var showSounds = false
    var newWakeUp = false
    /// Bumped to make the visible lists load again (the app came forward, ⌘R, an accepted invite).
    private(set) var refreshes = 0

    func refresh() { refreshes += 1 }

    /// Follows an invite link; anything else is ignored. Returns whether it was one.
    @discardableResult
    func open(_ url: URL) -> Bool {
        guard let input = InviteInput(url: url, inviteHost: AppConfig.inviteHost) else { return false }
        invite = input
        tab = .friends
        return true
    }

    /// A tapped notification: `t` says what it is about (services/api worker/handlers.ts).
    func open(push data: [String: String]) {
        switch data["t"] {
        case "plan": tab = .routines
        case "safety":
            tab = .you
            showSafety = true
        case "message":
            tab = .friends
            if let id = data["id"] { conversation = Conversation(id: id) }
        case "command": tab = .friends
        case "sound":
            tab = .you
            showSounds = true
        default: break
        }
    }

    /// Signing out: nothing waiting belongs to the next account, except an invite just opened.
    func reset() {
        tab = .friends
        conversation = nil
        showSafety = false
        showSounds = false
        newWakeUp = false
    }
}
