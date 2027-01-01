import SwiftUI
import WakeMeCore

/// The Mac app: one main window, a menu bar clock that keeps running when the window is closed, and
/// Settings. The screens are the iPhone app's; the alarm clock is this app's own (ADR 0023).
@main
struct WakeMeMacApp: App {
    @NSApplicationDelegateAdaptor(PushCenter.self) private var delegate
    @State private var app = AppModel()
    @State private var clock = MacAlarmClock.shared

    init() { resetForUITests() }

    var body: some Scene {
        Window("Wake Me", id: MacWindows.mainId) {
            RootView()
                .modifier(KeepsWindowOpener())
                .environment(app)
                .font(WMFont.body)
                .tint(WMColor.accentText)
                .formStyle(.grouped)
                .frame(minWidth: 640, minHeight: 560)
        }
        .defaultSize(width: 980, height: 720)
        .commands { WakeMeCommands(app: app) }

        MenuBarExtra {
            MenuBarView().environment(app).environment(clock).font(WMFont.body).tint(WMColor.accentText)
        } label: {
            // The label exists from launch, window or not, so the app starts from here.
            MenuBarLabel(ringing: clock.ringing != nil).modifier(KeepsWindowOpener()).task { await app.start() }
        }
        .menuBarExtraStyle(.window)

        Settings {
            NavigationStack { ReadyView() }.environment(app).environment(clock).font(WMFont.body).tint(WMColor.accentText)
                .frame(width: 520, height: 640)
        }
    }
}

/// Lets code outside the views open the main window again after it was closed.
private struct KeepsWindowOpener: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.onAppear { MacWindows.open = { openWindow(id: $0) } }
    }
}

private struct MenuBarLabel: View {
    let ringing: Bool
    var body: some View {
        Image(systemName: ringing ? "bell.and.waves.left.and.right.fill" : "alarm")
            .accessibilityLabel(ringing ? "Wake Me, alarm ringing" : "Wake Me")
    }
}

struct WakeMeCommands: Commands {
    let app: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Wake-up…") { newWakeUp() }.keyboardShortcut("n").disabled(app.gate != .main && app.gate != .guest)
        }
        CommandGroup(after: .toolbar) {
            Button("Refresh") {
                AppRouter.shared.refresh()
                Task { await SyncEngine.shared.sync(app) }
            }
            .keyboardShortcut("r").disabled(app.gate != .main)
        }
        CommandMenu("Go") {
            ForEach(Array(MainTab.allCases.enumerated()), id: \.element) { i, tab in
                Button(tab.rawValue.capitalized) { AppRouter.shared.tab = tab; MacWindows.showMain() }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
            }
            .disabled(app.gate != .main)
        }
        CommandGroup(after: .windowArrangement) {
            Button("Wake Me") { MacWindows.showMain() }.keyboardShortcut("0")
        }
    }

    private func newWakeUp() {
        AppRouter.shared.tab = .routines
        AppRouter.shared.newWakeUp = true
        MacWindows.showMain()
    }
}
