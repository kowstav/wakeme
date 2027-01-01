import SwiftUI
import WakeMeAPI
import WakeMeCore

/// Literal readiness copy. "Ready" means this phone's OS accepted the alarm, not just that the server saved it.
func readinessText(_ r: String, owner: String, mine: Bool) -> (String, Tone) {
    let place = mine ? (Device.word == "Mac" ? "your phone" : "this phone") : "\(owner)'s phone"
    switch r {
    case "ready": return ("Ready on \(place)", .success)
    case "ready_edit_pending": return ("Ready on \(place) · a change is waiting for approval", .info)
    case "awaiting_acceptance": return (mine ? "Waiting for you to accept" : "Waiting for \(owner) to accept", .info)
    case "awaiting_installation": return ("Saved · not yet confirmed on \(place)", .warning)
    case "install_failed": return ("Couldn't schedule on \(place). Check alarm permission.", .warning)
    case "paused": return ("Paused", .neutral)
    case "permission_lost": return ("Permission removed", .warning)
    case "finished": return ("Finished", .neutral)
    case "declined": return ("Declined", .neutral)
    default: return ("Ended", .neutral)
    }
}

func daysText(_ r: Recurrence) -> String {
    if r.kind == "once" { return "Once on \(r.date ?? "")" }
    let d = (r.days ?? []).sorted()
    switch d {
    case [1, 2, 3, 4, 5]: return "Weekdays"
    case [6, 7]: return "Weekends"
    case [1, 2, 3, 4, 5, 6, 7]: return "Every day"
    default: return d.map { ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"][$0 - 1] }.joined(separator: ", ")
    }
}

struct RoutinesView: View {
    @Environment(AppModel.self) private var app
    @State private var plans: PlansDTO?
    @State private var message: String?
    @State private var editing = false
    @State private var ending: PlanDTO?
    @State private var reusing: PlanDTO?
    /// Routines with alarms set on this device, read again after each load has set them.
    @State private var armedHere: Set<String> = []

    var body: some View {
        ScreenList {
            Group {
                if WakeAlarms.shared.authorization != .authorized {
                    Section {
                        StatusPill(text: "Alarms aren't allowed on this \(Device.word) yet", tone: .warning, icon: .warning)
                        NavigationLink("Make this \(Device.word) ready") { ReadyView() }
                    }
                }
                let mine = plans?.mine ?? []
                let proposals = mine.filter { $0.pending != nil }
                if !proposals.isEmpty {
                    Section("Waiting for you") { ForEach(proposals) { p in PlanRow(plan: p, mine: true, here: armedHere.contains(p.id), onAccept: { await act { try await app.api.acceptPlan(p.id, version: p.pending!.version) } }, onDecline: { await act { try await app.api.declinePlan(p.id, version: p.pending!.version) } }) } }
                }
                Section(Device.word == "Mac" ? "Your wake-ups" : "On this phone") {
                    let active = mine.filter { $0.accepted != nil && !["cancelled", "declined"].contains($0.state) }
                    if active.isEmpty { EmptyState(title: "No alarms yet") }
                    ForEach(active) { p in
                        PlanRow(plan: p, mine: true, here: armedHere.contains(p.id), onAccept: nil, onDecline: nil)
                            #if os(macOS)
                            // No swipe on a Mac, and a right-click menu alone is easy to miss.
                            .overlay(alignment: .bottomTrailing) {
                                Menu {
                                    Button(p.state == "paused" ? "Resume" : "Pause") { Task { await act { try await app.api.pausePlan(p.id, paused: p.state != "paused") } } }
                                    Button("Use this routine again") { reusing = p }
                                    Button("End this routine", role: .destructive) { ending = p }
                                } label: {
                                    Image(systemName: "ellipsis.circle").font(.title2).foregroundStyle(WMColor.onHeroSecondary)
                                }
                                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                                .padding(WMLayout.cardPadding)
                                .accessibilityLabel("Pause or end")
                            }
                            #endif
                            .swipeActions {
                                Button("End", role: .destructive) { ending = p }
                                Button(p.state == "paused" ? "Resume" : "Pause") { Task { await act { try await app.api.pausePlan(p.id, paused: p.state != "paused") } } }
                            }
                            .contextMenu {
                                Button(p.state == "paused" ? "Resume" : "Pause") { Task { await act { try await app.api.pausePlan(p.id, paused: p.state != "paused") } } }
                                Button("Use this routine again") { reusing = p }
                                Button("End this routine", role: .destructive) { ending = p }
                            }
                    }
                    Button { editing = true } label: {
                        Label { Text("Set a wake-up") } icon: { WMIconImage(.plus, size: WMLayout.iconSizeSmall) }
                            .font(WMFont.cardTitle)
                            .foregroundStyle(WMColor.accentText)
                    }
                    .accessibilityLabel("Set a wake-up")
                }
                if let helping = plans?.helping, !helping.isEmpty {
                    Section("Helping friends") { ForEach(helping) { p in PlanRow(plan: p, mine: false, here: false, onAccept: nil, onDecline: nil) } }
                }
            }
            .cardRows()
        }
        .scrollContentBackground(.hidden)
        .background(WMColor.surface)
        .navigationTitle("Routines")
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: AppRouter.shared.refreshes) { Task { await load() } }
        .onChange(of: AppRouter.shared.newWakeUp, initial: true) { _, new in
            if new { AppRouter.shared.newWakeUp = false; editing = true }
        }
        // A sync applied a change from elsewhere (a friend's proposal accepted on another phone, a restore).
        .onChange(of: SyncEngine.shared.routinesRevision) { Task { await load() } }
        .sheet(isPresented: $editing) { RoutineEditorView(onSaved: { await load() }).sheetSize() }
        .sheet(item: $reusing) { p in RoutineEditorView(reuse: p.accepted, onSaved: { await load() }).sheetSize() }
        .confirmationDialog("End this routine?", isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }), presenting: ending) { p in
            Button("End routine", role: .destructive) { Task { await act { try await app.api.cancelPlan(p.id) } } }
        } message: { _ in
            Text(Device.word == "Mac" ? "It stops ringing on this Mac straight away, and on your phone when it next syncs. You can set a new one any time." : "It stops ringing on this phone straight away. You can set a new one any time.")
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") { message = nil } }
    }

    private func act(_ block: () async throws -> PlanDTO) async {
        do {
            let plan = try await block()
            // Ending or pausing stops the local alarms at once, even before the list reloads.
            if plan.state != "active" { WakeAlarms.shared.cancel(planId: plan.id) }
        } catch {
            message = (error as? APIError)?.message ?? "That didn't go through."
        }
        await load()
    }

    private func load() async {
        guard let p = try? await app.api.plans() else { return }
        plans = p
        // A receipt changes the server's readiness line; show what this phone just reported.
        if await SyncEngine.shared.reconcile(p.mine, app: app), let fresh = try? await app.api.plans() { plans = fresh }
        armedHere = Set(WakeAlarms.shared.installedPlanIds())
    }
}

private struct PlanRow: View {
    @Environment(AppModel.self) private var app
    let plan: PlanDTO
    let mine: Bool
    /// Rings on this device.
    let here: Bool
    let onAccept: (() async -> Void)?
    let onDecline: (() async -> Void)?

    var body: some View {
        let v = plan.pending ?? plan.accepted
        HeroCard {
            if let v {
                HStack(alignment: .top, spacing: WMSpacing.sm) {
                    VStack(alignment: .leading, spacing: WMSpacing.xxs) {
                        RoutineTimeLabel(time: v.localTime, days: daysText(v.recurrence))
                        if !v.label.isEmpty { Text(v.label).foregroundStyle(WMColor.onHeroSecondary) }
                    }
                    Spacer(minLength: 0)
                    let tod = timeOfDay(v.localTime)
                    IconChip(icon: tod.icon, family: tod.family, size: 48)
                }
            }
            if !mine { Text("For \(plan.owner.displayName)").foregroundStyle(WMColor.onHeroSecondary) }
            else if plan.creator.id != plan.owner.id { Text("Suggested by \(plan.creator.displayName)").foregroundStyle(WMColor.onHeroSecondary) }
            let readiness = readinessText(plan.readiness, owner: plan.owner.displayName, mine: mine)
            #if os(macOS)
            // Two places can ring: this Mac (its own choice, only while awake) and the phone.
            let noPhone = mine && plan.readiness == "awaiting_installation" && app.me?.primaryDeviceId == nil
            if mine, plan.state == "active", plan.accepted != nil {
                StatusPill(text: here ? "Rings on this Mac while it's awake" : "Doesn't ring on this Mac", tone: here ? .success : .info, icon: toneIcon(here ? .success : .info))
            }
            // Without a phone there is nothing to wait for: either this Mac rings it, or nothing does.
            if noPhone {
                if !here { StatusPill(text: "No phone on your account to ring it", tone: .warning, icon: toneIcon(.warning)) }
            } else {
                StatusPill(text: readiness.0, tone: readiness.1, icon: toneIcon(readiness.1)).animation(WMMotion.standard, value: readiness.0)
            }
            #else
            StatusPill(text: readiness.0, tone: readiness.1, icon: toneIcon(readiness.1)).animation(WMMotion.standard, value: readiness.0)
            #endif
            if let onAccept, let onDecline {
                Text("Nothing changes until you accept.").font(.footnote).foregroundStyle(WMColor.onHeroSecondary)
                HStack {
                    #if os(macOS)
                    PillButton(title: "Accept", primary: true) { Task { await onAccept() } }
                    PillButton(title: "Decline") { Task { await onDecline() } }
                    #else
                    Button("Accept") { Task { await onAccept() } }.buttonStyle(.borderedProminent).tint(WMColor.accent).foregroundStyle(WMColor.textOnAccent)
                    Button("Decline") { Task { await onDecline() } }.buttonStyle(.bordered)
                    #endif
                }
            }
        }
        .padding(.vertical, WMSpacing.xs)
    }
}
