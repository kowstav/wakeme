import BackgroundTasks
import Foundation

extension SyncEngine {
    /// Also listed in Info.plist (BGTaskSchedulerPermittedIdentifiers).
    nonisolated static let refreshTaskId = "app.wakeme.ios.sync"

    /// Background app refresh: whatever iOS allows, never used as an alarm clock.
    func backgroundRefresh(_ app: AppModel) async {
        Self.scheduleRefresh()
        await app.prepareForBackgroundWork()
        await sync(app)
    }

    /// Asks iOS for background time in about an hour; iOS decides when, if at all.
    nonisolated static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskId)
        request.earliestBeginDate = Date().addingTimeInterval(60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}
