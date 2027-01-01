import SwiftUI

@main
struct WakeMeApp: App {
    @UIApplicationDelegateAdaptor(PushCenter.self) private var pushCenter
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    init() { resetForUITests() }

    var body: some Scene {
        let model = app
        WindowGroup {
            RootView()
                .environment(app)
                .font(WMFont.body)
                .tint(WMColor.accentText)
                .task { await app.start() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            // Catch up on changes from elsewhere and top up the armed window.
            case .active where model.gate == .main: Task { await SyncEngine.shared.sync(model) }
            case .background: SyncEngine.scheduleRefresh()
            default: break
            }
        }
        .backgroundTask(.appRefresh(SyncEngine.refreshTaskId)) {
            await SyncEngine.shared.backgroundRefresh(model)
        }
    }
}
