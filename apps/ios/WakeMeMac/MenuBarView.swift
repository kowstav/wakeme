import SwiftUI
import WakeMeAPI
import WakeMeCore

/// The menu bar panel: what rings next, a quack to a friend in one click, and the way into the app.
struct MenuBarView: View {
    @Environment(AppModel.self) private var app
    @Environment(MacAlarmClock.self) private var clock
    @Environment(\.openSettings) private var openSettings
    @State private var friends: [FriendDTO] = []
    @State private var sending: String?
    /// Friend id → what happened to the last quack from here.
    @State private var sent: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: WMSpacing.sm) {
            if let r = clock.ringing {
                Text(r.alarm.title).font(WMFont.cardTitle).foregroundStyle(WMColor.textPrimary)
                PrimaryButton(title: "Stop") { clock.stop() }
                if r.alarm.hasChallenge { SecondaryButton(title: "Start challenge", icon: .trophy) { clock.startChallenge() } }
            } else if let next = clock.next {
                HStack(spacing: WMSpacing.sm) {
                    IconChip(icon: .alarm, family: WMPalette.gold)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(nextAlarmText(next.fireAt, label: "")).font(WMFont.cardTitle).foregroundStyle(WMColor.textPrimary).monospacedDigit()
                        Text(next.title).font(WMFont.supporting).foregroundStyle(WMColor.textSecondary)
                    }
                }
                .accessibilityElement(children: .combine)
                Text("Rings on this Mac while it's awake.").font(WMFont.supporting).foregroundStyle(WMColor.textSecondary)
            } else {
                Text("No wake-up set on this Mac").foregroundStyle(WMColor.textSecondary)
            }
            if !friends.isEmpty {
                Divider()
                Text("Send a quack").font(WMFont.label).foregroundStyle(WMColor.textSecondary).accessibilityAddTraits(.isHeader)
                ForEach(friends.prefix(5)) { f in
                    Button { Task { await quack(f) } } label: {
                        HStack(spacing: WMSpacing.sm) {
                            FriendAvatar(name: f.user.displayName, key: f.user.id, size: 28)
                            Text(f.user.displayName).foregroundStyle(WMColor.textPrimary)
                            Spacer(minLength: WMSpacing.sm)
                            Text(sending == f.id ? "Sending…" : sent[f.id] ?? "").font(WMFont.supporting).foregroundStyle(WMColor.textSecondary).lineLimit(1)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(sending != nil)
                    .accessibilityLabel("Send a quack to \(f.user.displayName)")
                }
            }
            Divider()
            row("Open Wake Me") { MacWindows.showMain() }
            row("Alarm settings…") {
                NSApp.activate()
                openSettings()
            }
            row("Quit Wake Me") { NSApp.terminate(nil) }
        }
        .padding(WMSpacing.md)
        .frame(width: 300)
        .background(WMColor.surface)
        .task { await load() }
    }

    private func row(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).foregroundStyle(WMColor.textPrimary).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
            .buttonStyle(.plain)
    }

    /// Only friends who allow a quack right now.
    private func load() async {
        sent = [:]
        guard app.gate == .main, let all = try? await app.api.friends() else {
            friends = []
            return
        }
        friends = all.filter { f in f.actions?.contains { $0.capability == Capability.nudge && $0.granted && $0.availableNow } == true }
    }

    private func quack(_ f: FriendDTO) async {
        sending = f.id
        defer { sending = nil }
        let sounds = f.theyAllowMe?.limits.nudge?.sounds ?? []
        do {
            let c = try await app.api.send(.init(targetUserId: f.user.id, capability: Capability.nudge, expectedGrantVersion: f.theyAllowMe?.version,
                                                 soundId: sounds.first { AnimalSounds.ids.contains($0) } ?? sounds.first ?? AnimalSounds.defaultId))
            sent[f.id] = statusText(c.displayStatus)
        } catch {
            sent[f.id] = (error as? APIError)?.message ?? "You're offline"
        }
    }
}
