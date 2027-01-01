import AppKit
import SwiftUI
import WakeMeCore

/// The ringing window. It floats over other apps and full-screen spaces, takes the keyboard so
/// Return or Escape stops the alarm at once, and closes only by stopping.
@MainActor
final class RingPanel {
    private(set) var window: NSPanel?
    private unowned let clock: MacAlarmClock

    init(clock: MacAlarmClock) {
        self.clock = clock
    }

    func show() {
        let w = window ?? make()
        window = w
        w.contentView = NSHostingView(rootView: RingingView().environment(clock))
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let f = screen.visibleFrame
            w.setFrameOrigin(NSPoint(x: f.midX - w.frame.width / 2, y: f.midY - w.frame.height / 2))
        }
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless() // another app may be keeping the focus
    }

    func close() {
        window?.orderOut(nil)
        window?.contentView = nil
    }

    private func make() -> NSPanel {
        let w = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 460), styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        w.onEscape = { [weak self] in self?.clock.stop() }
        w.title = "Wake Me alarm"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.level = .modalPanel
        w.worksWhenModal = true // Stop works even while the app waits for an answer elsewhere
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        w.isMovableByWindowBackground = true
        w.hidesOnDeactivate = false
        w.isReleasedWhenClosed = false
        w.animationBehavior = .alertPanel
        return w
    }

    private final class KeyPanel: NSPanel {
        var onEscape: (() -> Void)?
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
        override func cancelOperation(_ sender: Any?) { onEscape?() }
    }
}

/// What someone half awake sees: the time, what it is for, and one large Stop.
struct RingingView: View {
    @Environment(MacAlarmClock.self) private var clock

    var body: some View {
        VStack(spacing: WMSpacing.md) {
            if let r = clock.ringing {
                Spacer(minLength: 0)
                IconChip(icon: .wake, family: WMPalette.gold, size: 72)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(.system(size: 64, weight: .bold)).monospacedDigit()
                        .foregroundStyle(WMColor.textPrimary)
                }
                Text(r.alarm.title).font(WMFont.section).foregroundStyle(WMColor.textPrimary).multilineTextAlignment(.center)
                if let reason = r.lateBecause {
                    Text("Set for \(r.alarm.fireAt.formatted(date: .omitted, time: .shortened)). \(words(reason))")
                        .font(WMFont.supporting).foregroundStyle(WMColor.textSecondary).multilineTextAlignment(.center)
                }
                Spacer(minLength: 0)
                PrimaryButton(title: "Stop") { clock.stop() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("stopAlarm")
                if r.alarm.hasChallenge {
                    SecondaryButton(title: "Start challenge", icon: .trophy) { clock.startChallenge() }
                        .accessibilityIdentifier("startChallenge")
                }
            }
        }
        .padding(WMSpacing.lg)
        .frame(width: 420, height: 460)
        .background(WMColor.surface)
    }
}

private func words(_ reason: LateReason) -> String {
    switch reason {
    case .anotherRang: "Another alarm was ringing then."
    case .notOpen: "Wake Me wasn't open then."
    case .asleep: "This Mac was asleep then."
    }
}
