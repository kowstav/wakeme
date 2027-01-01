import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// What differs between the iPhone/iPad app and the Mac app, so the screens can stay shared.
@MainActor
enum Device {
    #if os(iOS)
    /// How the app names the device it runs on: "Ready on this phone".
    nonisolated static let word = "phone"
    static let icon = WMIcon.phone
    static var osVersion: String { UIDevice.current.systemVersion }
    static var backgroundRefreshAvailable: Bool? { UIApplication.shared.backgroundRefreshStatus == .available }

    /// This app's page in Settings.
    static func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
    #else
    nonisolated static let word = "Mac"
    static let icon = WMIcon.alarm
    static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
    static var backgroundRefreshAvailable: Bool? { nil }

    /// Notification settings: on a Mac that is the permission that matters.
    static func openSettings() { openSettings("com.apple.Notifications-Settings.extension") }

    static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:\(pane)") { NSWorkspace.shared.open(url) }
    }
    #endif
}

enum FieldKind { case email, oneTimeCode, number, code, uppercase }

extension View {
    /// A small title in the bar on iPhone; Mac windows have only one kind.
    func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// Keyboard and capitalization for what is typed. A Mac has no on-screen keyboard to choose, and
    /// its fields draw their own box, which the app's fields replace.
    @ViewBuilder func field(_ kind: FieldKind) -> some View {
        #if os(iOS)
        switch kind {
        case .email: textContentType(.emailAddress).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
        case .oneTimeCode: textContentType(.oneTimeCode).keyboardType(.numberPad)
        case .number: keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
        case .code: textInputAutocapitalization(.never).autocorrectionDisabled()
        case .uppercase: textInputAutocapitalization(.characters).autocorrectionDisabled()
        }
        #else
        switch kind {
        case .email: textFieldStyle(.plain).textContentType(.emailAddress).autocorrectionDisabled()
        case .oneTimeCode: textFieldStyle(.plain).textContentType(.oneTimeCode)
        case .uppercase: autocorrectionDisabled()
        case .number, .code: textFieldStyle(.plain).autocorrectionDisabled()
        }
        #endif
    }

    /// A Mac's own field box is dropped where the app draws one.
    func plainOnMac() -> some View {
        #if os(iOS)
        self
        #else
        textFieldStyle(.plain)
        #endif
    }

    /// Covers everything until it is finished: full screen on iPhone, a sheet that Escape can't
    /// dismiss by accident on a Mac.
    func cover<Item: Identifiable, Content: View>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        #if os(iOS)
        fullScreenCover(item: item, content: content)
        #else
        sheet(item: item) { content($0).sheetSize(width: 560, height: 640).interactiveDismissDisabled() }
        #endif
    }

    func cover<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented, content: content)
        #else
        sheet(isPresented: isPresented) { content().sheetSize(width: 560, height: 640).interactiveDismissDisabled() }
        #endif
    }

    /// A Mac sheet takes the size of its content, and a list or form has none of its own.
    @ViewBuilder func sheetSize(width: CGFloat = 520, height: CGFloat = 600) -> some View {
        #if os(iOS)
        self
        #else
        frame(minWidth: width, idealWidth: width, minHeight: min(height, 420), idealHeight: height).formStyle(.grouped).font(WMFont.body).tint(WMColor.accentText)
        #endif
    }
}

/// A text field whose words are only an example, gone once something is typed. In a Mac form a
/// field's title is a label that stays, so there it has to be the prompt.
struct HintField: View {
    let hint: String
    @Binding var text: String
    var axis: Axis = .horizontal

    var body: some View {
        #if os(iOS)
        TextField(hint, text: $text, axis: axis)
        #else
        TextField(hint, text: $text, prompt: Text(hint), axis: axis).labelsHidden().multilineTextAlignment(.leading)
        #endif
    }
}

/// The rows of a screen: a List on iPhone (pull to refresh, swipe actions), grouped cards in one
/// readable column on a Mac, where rows across a whole window are hard to follow.
struct ScreenList<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        #if os(iOS)
        List { content }
        #else
        GeometryReader { g in
            Form { content }
                .formStyle(.grouped)
                .buttonStyle(.borderless)
                .labelStyle(SpacedLabelStyle())
                .contentMargins(.horizontal, max(0, (g.size.width - WMLayout.readableWidth - 2 * WMSpacing.xl) / 2), for: .scrollContent)
        }
        #endif
    }
}

#if os(macOS)
/// A Mac label sets its icon tight against the words; the app's icon circles need room.
private struct SpacedLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: WMSpacing.sm) {
            configuration.icon
            configuration.title
        }
        .contentShape(Rectangle())
    }
}
#endif
