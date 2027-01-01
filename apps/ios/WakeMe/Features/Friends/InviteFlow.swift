import SwiftUI
import WakeMeAPI
import WakeMeCore

/// Doc 03 §5 step 4, for a typed code and an opened link alike: say who invited you and what
/// accepting means, and do nothing until Accept.
struct InviteFlow: ViewModifier {
    @Environment(AppModel.self) private var app
    @State private var router = AppRouter.shared
    @State private var input: InviteInput?
    @State private var preview: InvitePreviewDTO?
    @State private var message: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: router.invite, initial: true) { _, new in
                guard let new else { return }
                router.invite = nil
                Task { await load(new) }
            }
            .alert(title, isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
                if let p = preview, !p.ownInvite, !p.alreadyConnected {
                    Button("Accept") { Task { await redeem() } }
                    Button("Not now", role: .cancel) {}
                } else {
                    Button("OK") {}
                }
            } message: {
                Text(explanation)
            }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") { message = nil } }
    }

    private var title: String {
        guard let p = preview else { return "" }
        return p.kind == "circle" ? "\(p.inviter.displayName) invited you to \(p.circle?.name ?? "a circle")" : "\(p.inviter.displayName) wants to quack you"
    }

    private var explanation: String {
        guard let p = preview else { return "" }
        if p.ownInvite { return "This is your own invite. Share it with a friend." }
        if p.alreadyConnected { return "You're already connected." }
        return p.kind == "circle" ? "" : "Next, you choose what they can do."
    }

    private func load(_ new: InviteInput) async {
        input = new
        do {
            preview = try await app.api.previewInvite(token: new.token, code: new.code)
        } catch {
            message = (error as? APIError)?.message ?? "You're offline. Open the invite again when you're connected."
        }
    }

    private func redeem() async {
        guard let input else { return }
        do {
            _ = try await app.api.redeemInvite(token: input.token, code: input.code)
            AppRouter.shared.refresh()
        } catch {
            message = (error as? APIError)?.message ?? "You're offline. Nothing was accepted."
        }
    }
}

/// A conversation opened from a notification, which says only which one: finds whose it is first.
struct OpenedConversationView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let conversationId: String
    @State private var name: String?

    var body: some View {
        NavigationStack {
            Group {
                if let name {
                    ConversationView(conversationId: conversationId, friendName: name)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(WMColor.surface)
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .task {
            if let friend = try? await app.api.friends().first(where: { $0.conversationId == conversationId }) {
                name = friend.user.displayName
            } else {
                name = (try? await app.api.circles())?.first { $0.conversationId == conversationId }?.name ?? "Messages"
            }
        }
    }
}
