import UIKit
import UserNotifications
import WakeMeCore

extension PushCenter: UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        prepare()
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        received(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        #if DEBUG && targetEnvironment(simulator)
        // An unsigned Simulator build has no APNs entitlement. A stand-in token lets the dev
        // backend address this device; CI then relays its pushes with `xcrun simctl push`.
        Task { await Self.store(token: "simulator-" + DeviceKey.shared.installId.replacingOccurrences(of: "-", with: "")) }
        #endif
    }

    /// Background updates: a wake request's native alarm path, or a hint to sync.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await background(pushData(fromUserInfo: userInfo)) ? .newData : .noData
    }
}
