import SwiftUI
import UserNotifications
import WakeMeCore

/// "Make this Mac ready", also the app's Settings: everything that decides whether an alarm is
/// heard on a Mac, each with its real state and the way to fix it. It says plainly what a Mac can't
/// do: ring while it is asleep, or when Wake Me isn't open.
struct ReadyView: View {
    @Environment(AppModel.self) private var app
    @State private var clock = MacAlarmClock.shared
    @State private var output = AudioOutput.current()
    @State private var notifications: UNAuthorizationStatus = .notDetermined
    @State private var atLogin = LoginItem.enabled
    @State private var loginNeedsApproval = LoginItem.needsApproval
    @State private var ringsHere = false
    @State private var testResult: String?
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                Text("A Mac can only ring while it's awake and Wake Me is open. For a wake-up you can't miss, use your iPhone.")
                    .foregroundStyle(WMColor.textPrimary)
                if app.gate == .main {
                    Toggle(isOn: Binding(get: { ringsHere }, set: { setRingsHere($0) })) {
                        labelled("Ring my wake-ups on this Mac too", app.me?.primaryDeviceId == nil ? "No phone on your account rings them." : "Your phone keeps ringing them as well.")
                    }
                    .accessibilityIdentifier("ringHere")
                }
            } header: { Text("Alarms on this Mac") }
            Section {
                LabeledContent("Playing through", value: output?.name ?? "No sound output")
                if let output {
                    if output.muted {
                        StatusPill(text: "Sound is muted", tone: clock.turnUpSound ? .info : .danger, icon: .warning)
                    } else if output.tooQuiet {
                        StatusPill(text: "Volume is low (\(Int(((output.volume ?? 0) * 100).rounded()))%)", tone: clock.turnUpSound ? .info : .warning, icon: .warning)
                    } else {
                        StatusPill(text: output.volume.map { "Volume \(Int(($0 * 100).rounded()))%" } ?? "Volume is set on the device itself", tone: .success, icon: toneIcon(.success))
                    }
                } else {
                    StatusPill(text: "No sound output, so an alarm can only beep and show its window", tone: .danger, icon: .warning)
                }
                Toggle(isOn: Bindable(clock).turnUpSound) {
                    labelled("Turn the sound up for alarms", "Unmutes this Mac while an alarm rings, then puts the volume back.")
                }
                Button("Ring a test alarm in 10 seconds") { Task { await test() } }.accessibilityIdentifier("testAlarm")
                if let testResult { Text(testResult).foregroundStyle(WMColor.textSecondary) }
            } header: { Text("Sound") }
            Section {
                Toggle(isOn: Binding(get: { atLogin }, set: { setAtLogin($0) })) {
                    labelled("Open Wake Me at login", "It starts in the menu bar, ready to ring.")
                }
                if loginNeedsApproval {
                    StatusPill(text: "Allow Wake Me in Login Items first", tone: .warning, icon: .warning)
                    Button("Open Login Items…") { LoginItem.openSettings() }
                }
                Toggle(isOn: Bindable(clock).keepAwake) {
                    labelled("Keep this Mac awake before a wake-up", "From 12 hours before. The screen can still turn off, and if the Mac locks, you have to unlock it to press Stop. Closing a laptop's lid still puts it to sleep, so keep it open and plugged in.")
                }
            } header: { Text("Staying ready") }
            Section {
                switch notifications {
                case .authorized, .provisional:
                    StatusPill(text: "Notifications allowed", tone: .success, icon: toneIcon(.success))
                case .denied:
                    StatusPill(text: "Notifications are off", tone: .warning, icon: .warning)
                    Button("Open Notification Settings…") { Device.openSettings() }
                default:
                    Button("Allow notifications") { Task { await allowNotifications() } }
                }
            } header: { Text("Notifications") } footer: {
                Text("They tell you about a missed alarm, back up an alarm if Wake Me isn't open, and show friends' quacks.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(WMColor.surface)
        .navigationTitle("Make this Mac ready")
        // Sound output, permissions and login items change outside the app, so look again while shown.
        .task {
            while !Task.isCancelled {
                await look()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") { problem = nil } }
    }

    private func labelled(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(WMColor.textPrimary)
            Text(detail).font(WMFont.supporting).foregroundStyle(WMColor.textSecondary)
        }
    }

    private func look() async {
        output = AudioOutput.current()
        atLogin = LoginItem.enabled
        loginNeedsApproval = LoginItem.needsApproval
        notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        ringsHere = await app.ringsRoutinesHere()
    }

    private func setRingsHere(_ on: Bool) {
        ringsHere = on
        MacRinging.choice = on
        Task {
            await SyncEngine.shared.silenceIfNotRinging(app) // at once, whatever else is under way
            if await !SyncEngine.shared.recheckAll(app), on {
                problem = "Wake Me couldn't reach its server, so your wake-ups aren't set on this Mac yet. They will be once it's connected."
            }
            if on, notifications == .notDetermined { await allowNotifications() }
        }
    }

    private func setAtLogin(_ on: Bool) {
        do { try LoginItem.set(on) } catch { problem = "macOS didn't change this. You can add Wake Me under System Settings › General › Login Items." }
        atLogin = LoginItem.enabled
        loginNeedsApproval = LoginItem.needsApproval
    }

    private func allowNotifications() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await look()
        clock.reload() // alarms already set get their backups
        await app.reportCapabilities()
    }

    private func test() async {
        switch await WakeAlarms.shared.scheduleTestAlarm(in: 10) {
        case .scheduled: testResult = "It rings in 10 seconds. You can close this window or use another app."
        default: testResult = "The alarm couldn't be set. Try again."
        }
    }
}
