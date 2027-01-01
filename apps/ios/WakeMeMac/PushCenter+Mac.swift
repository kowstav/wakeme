import AppKit
import UserNotifications
import WakeMeCore

extension PushCenter: NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        prepare()
        NSApp.registerForRemoteNotifications()
        MacAlarmClock.shared.start()
        if LoginItem.launchedAtLogin { MacWindows.closeMain() } // stay in the menu bar
        // Left open for days, the app still has to top up its alarms and catch up (push is only a hint).
        Task {
            while true {
                try? await Task.sleep(for: .seconds(30 * 60))
                MacAlarmClock.shared.reload() // also catches notifications allowed meanwhile
                if let model = AppModel.current, model.gate == .main { await SyncEngine.shared.sync(model) } else { await SyncEngine.shared.topUp() }
            }
        }
    }

    /// The alarm clock keeps running without a window; the menu bar shows it.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { MacWindows.showMain() }
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        AppRouter.shared.refresh()
        guard let model = AppModel.current, model.gate == .main else { return }
        Task { await SyncEngine.shared.sync(model) }
    }

    /// Quitting silences every alarm, so it asks first when one is set; never while the Mac is
    /// logging out or shutting down.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let systemQuit = event?.eventID == kAEQuitApplication && event?.attributeDescriptor(forKeyword: kAEQuitReason) != nil
        guard !systemQuit, let next = MacAlarmClock.shared.ringing?.alarm ?? MacAlarmClock.shared.next else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit Wake Me?"
        alert.informativeText = "\(next.title) is set for \(nextAlarmText(next.fireAt, label: "")). Alarms on this Mac ring only while Wake Me is open. You can close the window instead; it stays in the menu bar."
        alert.addButton(withTitle: "Keep Wake Me Open")
        alert.addButton(withTitle: "Quit Anyway")
        NSApp.activate()
        Self.quitQuestion = alert
        defer { Self.quitQuestion = nil }
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    /// An alarm starts while the question is open: it goes away unanswered (Wake Me stays open), so
    /// nothing covers Stop.
    static func closeQuitQuestion() {
        guard let window = quitQuestion?.window, NSApp.modalWindow === window else { return }
        NSApp.stopModal(withCode: .abort)
        // The modal loop notices only after an event.
        if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(event, atStart: false)
        }
    }

    func applicationWillTerminate(_ notification: Notification) { MacAlarmClock.shared.restoreSound() }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        received(deviceToken)
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        // Requests from friends are decided once, when their notification is about to show
        // (willPresent). Handling them here as well could make the second look see a duplicate.
        let data = pushData(fromUserInfo: userInfo)
        guard data["t"] == "sync" else { return }
        Task { _ = await background(data) }
    }
}
