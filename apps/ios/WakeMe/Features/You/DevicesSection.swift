import SwiftUI
import WakeMeAPI
import WakeMeCore

/// Where this account is signed in: which phone rings for friends (ADR 0007), and signing out a
/// device that is lost or no longer used. A Mac can be signed out here but never made the phone that
/// rings (ADR 0023).
struct DevicesSection: View {
    @Environment(AppModel.self) private var app
    @State private var devices: [DeviceDTO] = []
    @State private var thisId: String?
    @State private var removing: DeviceDTO?
    @State private var message: String?

    var body: some View {
        Section {
            ForEach(devices) { d in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name(d)).foregroundStyle(WMColor.textPrimary)
                        Text(detail(d)).font(WMFont.supporting).foregroundStyle(WMColor.textSecondary)
                    }
                    Spacer()
                    if d.platform != "macos", !d.isPrimary || d.id != thisId {
                        Menu {
                            if !d.isPrimary { Button("Ring wake alarms on this phone") { Task { await makePrimary(d) } } }
                            if d.id != thisId { Button("Sign out this device", role: .destructive) { removing = d } }
                        } label: { WMIconImage(.more, size: 22) }
                            .menuStyle(.borderlessButton).fixedSize()
                            .accessibilityLabel("Options for \(name(d))")
                    } else if d.id != thisId {
                        Button("Sign out", role: .destructive) { removing = d }.buttonStyle(.borderless)
                    }
                }
                .frame(minHeight: WMSize.minTouchTarget)
            }
        } header: {
            Text("Your devices")
        }
        .task { await load() }
        .onChange(of: AppRouter.shared.refreshes) { Task { await load() } }
        .confirmationDialog("Sign out \(removing.map(name) ?? "this device")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { d in
            Button("Sign out", role: .destructive) { Task { await revoke(d) } }
        } message: { d in
            Text(d.isPrimary ? "It stops receiving requests, and your most recently used other phone rings instead." : "It stops receiving requests. Alarms already set on it stay until Wake Me there next connects.")
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") { message = nil } }
    }

    private func name(_ d: DeviceDTO) -> String {
        let kind = switch d.platform {
        case "macos": "Mac"
        case "android": "Android phone"
        default: "iPhone or iPad"
        }
        return d.id == thisId ? "This \(Device.word)" : kind
    }

    private func detail(_ d: DeviceDTO) -> String {
        var parts: [String] = []
        if d.isPrimary { parts.append("Rings wake alarms") }
        if let v = d.osVersion { parts.append((d.platform == "macos" ? "macOS " : d.platform == "android" ? "Android " : "iOS ") + v) }
        if d.id != thisId, let seen = d.lastSeenAt.flatMap({ try? Instant.parse($0) }) { parts.append("used \(seen.formatted(.relative(presentation: .named)))") }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        thisId = await DeviceKey.shared.deviceId()
        if let list = try? await app.api.devices() { devices = list }
    }

    private func makePrimary(_ d: DeviceDTO) async {
        do {
            _ = try await app.api.makePrimary(deviceId: d.id)
            await app.refreshMe()
            await SyncEngine.shared.recheckAll(app) // this phone starts or stops ringing them now
        } catch {
            message = (error as? APIError)?.message ?? "You're offline. Nothing was changed."
        }
        await load()
    }

    private func revoke(_ d: DeviceDTO) async {
        do {
            try await app.api.revokeDevice(d.id)
            await app.refreshMe()
            await SyncEngine.shared.recheckAll(app) // this device may be the one that rings now
        } catch {
            message = (error as? APIError)?.message ?? "You're offline. Nothing was changed."
        }
        await load()
    }
}
