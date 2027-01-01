import AppKit

/// Shows the one main window from places that aren't in it: the menu bar, an alarm, a notification.
@MainActor
enum MacWindows {
    static let mainId = "main"
    /// SwiftUI's own way to open a closed window, handed over by the views that have it.
    static var open: ((String) -> Void)?

    static func showMain() {
        NSApp.activate()
        if let open { open(mainId) } else { main?.makeKeyAndOrderFront(nil) }
    }

    static func closeMain() { main?.close() }

    private static var main: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(mainId) == true } }
}
