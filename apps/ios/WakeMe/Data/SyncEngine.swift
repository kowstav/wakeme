import Foundation
import Observation
import WakeMeAPI
import WakeMeCore

extension WakeMeAPI {
    /// The app's API: tokens from Session, signatures from DeviceKey. Shared by screens,
    /// sync and alarm intents.
    static let app = WakeMeAPI(client: APIClient(baseURL: AppConfig.apiBaseURL, tokens: Session.shared, signer: DeviceKey.shared))
}

/// Converges this device with the server, as Android's SyncEngine does. The cursor feed is the
/// source of truth (push is only a hint), so a device that missed
/// changes catches up when the app opens or the system grants it background time. Applying a routine
/// arms it on the primary phone and reports exactly what AlarmKit accepted; a Mac arms its own
/// copy only if chosen, and reports nothing (ADR 0023).
/// Everything that installs or tops up alarms runs here, one operation at a time.
@MainActor
@Observable
final class SyncEngine {
    static let shared = SyncEngine()
    /// Changes when routines on this phone changed, for the Routines screen to reload.
    private(set) var routinesRevision = 0

    private let defaults = UserDefaults.standard
    private let cursorKey = "sync.cursor"
    /// Set when a receipt couldn't be sent: the next sync re-checks every routine.
    private let reconcileKey = "sync.reconcile"
    /// Whether routines rang here when they were last checked. Compared with this, not with the
    /// profile in memory: a screen may have refreshed that before the feed says it changed.
    private let ringsKey = "sync.ringsHere"
    @ObservationIgnored private var tail: Task<Void, Never>?
    /// Recordings are checked once per launch, when the feed says so, and until every one is here.
    @ObservationIgnored private var soundsDue = true
    /// Bumped at sign-out: work that started before it must not leave anything armed.
    @ObservationIgnored private var epoch = 0

    /// Pulls changes since the last cursor (or re-fetches everything on first run or reset).
    func sync(_ app: AppModel) async {
        await serially { await self.run(app) }
        // Outside the queue: a slow download must not hold up setting alarms.
        if soundsDue, app.me != nil { await soundsMayHaveChanged(api: app.api) }
    }

    /// Fetches approved recordings and drops removed ones, then sets the alarms that use them again.
    func soundsMayHaveChanged(api: WakeMeAPI) async {
        let epoch = self.epoch
        soundsDue = false
        let (changed, complete) = await SoundLibrary.shared.refresh(api: api)
        guard epoch == self.epoch else { return }
        if !complete { soundsDue = true }
        guard !changed.isEmpty else { return }
        await serially { await WakeAlarms.shared.rearm(soundIds: changed) }
    }

    /// Re-checks the given routines against this phone, as the Routines screen lists them;
    /// routines it doesn't list stop ringing here. Returns true when a receipt was sent.
    func reconcile(_ mine: [PlanDTO], app: AppModel) async -> Bool {
        await serially {
            let primary = await app.ringsRoutinesHere()
            return await self.reconcileAll(mine, primary: primary, api: app.api)
        }
    }

    /// Whether routines ring on this device changed (a Mac's own setting): check them all again.
    /// False when the server couldn't be reached; it stays due.
    @discardableResult
    func recheckAll(_ app: AppModel) async -> Bool {
        defaults.set(true, forKey: reconcileKey)
        await sync(app)
        return !defaults.bool(forKey: reconcileKey)
    }

    /// Local top-up of every armed routine, then reports; for alarm intents and background time.
    func topUp() async {
        await serially {
            await self.topUpAll(api: .app)
            await ReceiptQueue.shared.flush(api: .app)
        }
    }

    /// Sign-out, before alarms are cancelled: forget the cursor so another account starts from
    /// a full fetch, and stop work already in flight from arming anything.
    func reset() {
        epoch += 1
        soundsDue = true
        defaults.removeObject(forKey: cursorKey)
        defaults.removeObject(forKey: reconcileKey)
        defaults.removeObject(forKey: ringsKey)
    }

    // MARK: - running one operation at a time

    private func serially<T: Sendable>(_ work: @escaping @MainActor @Sendable () async -> T) async -> T {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            return await work()
        }
        tail = Task { _ = await task.value }
        return await task.value
    }

    /// A Mac whose person turned ringing off goes quiet at once, also with no network.
    func silenceIfNotRinging(_ app: AppModel) async {
        #if os(macOS)
        guard app.me != nil, !(await app.ringsRoutinesHere()) else { return }
        for id in WakeAlarms.shared.installedPlanIds() where !isLocalPlan(id) { WakeAlarms.shared.cancel(planId: id) }
        #endif
    }

    private func run(_ app: AppModel) async {
        let started = epoch
        await silenceIfNotRinging(app)
        // Local first: routines stay armed over the window even when the server can't be reached.
        await topUpAll(api: app.api)
        guard await Session.shared.isSignedIn, app.me != nil else { return }
        await ReceiptQueue.shared.flush(api: app.api)
        do {
            guard let cursor = defaults.string(forKey: cursorKey), !defaults.bool(forKey: reconcileKey) else {
                try await bootstrap(app)
                return
            }
            var next = cursor
            var changed = false
            while true {
                let page = try await app.api.sync(cursor: next)
                if page.resetRequired == true {
                    try await bootstrap(app)
                    return
                }
                for change in page.changes {
                    if try await apply(change, app: app) { changed = true }
                    // Signed out meanwhile: this account's position must not become the next one's.
                    guard epoch == started else { return }
                }
                next = page.cursor
                defaults.set(next, forKey: cursorKey)
                if !page.hasMore { break }
            }
            if try await followRinging(app, since: started) { changed = true }
            if changed { routinesRevision += 1 }
        } catch {
            // Offline or the server is unavailable: armed alarms keep ringing; the next sync retries.
        }
    }

    /// First sync, a reset, or a receipt that didn't arrive: every routine from its list.
    private func bootstrap(_ app: AppModel) async throws {
        let started = epoch
        let head = try await app.api.sync(cursor: nil).cursor
        await app.refreshMe()
        await GrantStore.shared.refresh(api: app.api)
        soundsDue = true
        let mine = try await app.api.plans().mine
        let primary = await app.ringsRoutinesHere()
        guard epoch == started else { return }
        defaults.set(false, forKey: reconcileKey)
        _ = await reconcileAll(mine, primary: primary, api: app.api)
        guard epoch == started else { return }
        defaults.set(primary, forKey: ringsKey)
        defaults.set(head, forKey: cursorKey)
        routinesRevision += 1
    }

    /// The phone that rings changed, or this Mac's choice: move the alarms so exactly the right
    /// devices ring (ADR 0007, 0023). Stays due until it has worked.
    private func followRinging(_ app: AppModel, since started: Int) async throws -> Bool {
        let rings = await app.ringsRoutinesHere()
        guard rings != defaults.object(forKey: ringsKey) as? Bool else { return false }
        let mine = try await app.api.plans().mine
        guard epoch == started else { return false }
        _ = await reconcileAll(mine, primary: rings, api: app.api)
        guard epoch == started else { return false }
        defaults.set(rings, forKey: ringsKey)
        return true
    }

    /// Returns true when routines on this phone may have changed.
    private func apply(_ change: SyncChangeDTO, app: AppModel) async throws -> Bool {
        switch change.entity {
        case "me":
            guard let me = change.me else { return false }
            app.updateMe(me)
            return false // followRinging looks at what it means for alarms
        case "device":
            // Signed out from another device. Registering says so for certain, and signs out here.
            if change.op == "delete", change.id == (await DeviceKey.shared.deviceId()) { await app.registerDevice() }
            return false
        case "grant":
            // Requests are re-validated against this cache; refresh it whenever a grant changes.
            await GrantStore.shared.refresh(api: app.api)
            return false
        case "media", "sound_library":
            soundsDue = true
            return false
        case "alarm_plan":
            guard let me = app.me else { return false }
            guard let plan = change.plan else {
                // No longer visible to this account: it must not ring here.
                WakeAlarms.shared.cancel(planId: change.id)
                return true
            }
            guard plan.owner.id == me.id else { return false }
            let primary = await app.ringsRoutinesHere()
            _ = await apply(plan, primary: primary, api: app.api)
            return true
        default:
            return false
        }
    }

    private func reconcileAll(_ mine: [PlanDTO], primary: Bool, api: WakeMeAPI) async -> Bool {
        // Alarms are installed only from server data, so a routine the server no longer
        // lists (possible only after a server restore) stops ringing here.
        let listed = Set(mine.map(\.id))
        for id in WakeAlarms.shared.installedPlanIds() where !listed.contains(id) && !isLocalPlan(id) { WakeAlarms.shared.cancel(planId: id) }
        var reported = false
        for plan in mine {
            if await apply(plan, primary: primary, api: api) { reported = true }
        }
        return reported
    }

    /// Arms, keeps or removes one of my routines on this phone and reports what AlarmKit
    /// accepted. Returns true when a receipt reached the server.
    private func apply(_ plan: PlanDTO, primary: Bool, api: WakeMeAPI) async -> Bool {
        let started = epoch
        guard let v = plan.accepted, plan.state == "active", primary else {
            WakeAlarms.shared.cancel(planId: plan.id)
            return false
        }
        // The challenge is installed and verified now, so the wake-up never needs the network.
        // If it can't be, the alarm still rings, without the challenge, and the server is told.
        var challenge = v.challengeRevisionId
        if let revision = challenge, !(await ChallengeStore.shared.ensureInstalled(revision, api: api)) { challenge = nil }
        let errorCode = v.challengeRevisionId != nil && challenge == nil ? "challenge_unavailable" : nil
        // Without a challenge there's nothing on iPhone that can cancel a follow-up, so none is armed.
        let routine = InstalledRoutine(planId: plan.id, version: v.version, label: v.label, localTime: v.localTime, timeZone: v.timeZone, timeZonePolicy: v.timeZonePolicy,
                                       recurrence: v.recurrence, soundId: v.soundId, ringSeconds: v.ringSeconds, challengeRevisionId: challenge,
                                       followUpDelaySeconds: challenge == nil ? nil : v.followUpDelaySeconds, paused: false)
        let ready = plan.readiness == "ready" || plan.readiness == "ready_edit_pending"
        let reportedNext = plan.installation?.nextFireAt.flatMap { try? Instant.parse($0) } // server sends milliseconds

        guard epoch == started else { return false }
        if let installed = WakeAlarms.shared.armedRoutine(planId: plan.id), installed.routine == routine, installed.errorCode == errorCode {
            // Already armed as is: only add what entered the window. Installing again would drop
            // a follow-up still pending for an occurrence that just rang.
            let added = await WakeAlarms.shared.topUp(planId: plan.id)
            guard signedOutMeanwhile(plan.id, since: started) == false else { return false }
            let next = WakeAlarms.shared.armed(planId: plan.id).first { $0.role == .main }?.fireAt
            guard next != nil, added || !ready || reportedNext != next else { return false }
            return await report(plan.id, version: v.version, errorCode: errorCode, api: api)
        }

        let receipt: WakeMeAPI.InstallationReceipt
        let result = await WakeAlarms.shared.install(routine, label: v.label, errorCode: errorCode)
        guard signedOutMeanwhile(plan.id, since: started) == false else { return false }
        switch result {
        case .scheduled(let dates):
            // Same version already confirmed with the same next ring: nothing new to report.
            if ready, plan.installation?.version == v.version, reportedNext == dates.first, errorCode == plan.installation?.errorCode { return false }
            receipt = .init(version: v.version, result: "scheduled", nextFireAt: dates.first.map(Instant.format), scheduledInstants: dates.map(Instant.format), errorCode: errorCode)
        case .nothingToSchedule:
            return false
        case .notAuthorized:
            receipt = .init(version: v.version, result: "failed", errorCode: "alarm_permission_missing")
        case .failed(let code):
            receipt = .init(version: v.version, result: "failed", errorCode: code)
        }
        return await send(plan.id, receipt, api: api)
    }

    private func topUpAll(api: WakeMeAPI) async {
        let started = epoch
        for planId in WakeAlarms.shared.installedPlanIds() {
            guard await WakeAlarms.shared.topUp(planId: planId), !signedOutMeanwhile(planId, since: started),
                  let armed = WakeAlarms.shared.armedRoutine(planId: planId) else { continue }
            if isLocalPlan(planId) { continue } // guest wake-ups have no server copy to report to
            _ = await report(planId, version: armed.routine.version, errorCode: armed.errorCode, api: api)
        }
        WakeAlarms.shared.publishUpcoming()
    }

    /// Signed out while AlarmKit was busy: remove what this routine has armed.
    private func signedOutMeanwhile(_ planId: String, since started: Int) -> Bool {
        guard epoch != started else { return false }
        WakeAlarms.shared.cancel(planId: planId)
        return true
    }

    /// Installation receipt with everything armed for the routine from now on (ADR 0011).
    private func report(_ planId: String, version: Int, errorCode: String?, api: WakeMeAPI) async -> Bool {
        let armed = WakeAlarms.shared.armed(planId: planId)
        let next = armed.first { $0.role == .main }?.fireAt
        return await send(planId, .init(version: version, result: "scheduled", nextFireAt: next.map(Instant.format), scheduledInstants: armed.map { Instant.format($0.fireAt) }, errorCode: errorCode), api: api)
    }

    private func send(_ planId: String, _ receipt: WakeMeAPI.InstallationReceipt, api: WakeMeAPI) async -> Bool {
        #if os(macOS)
        // A receipt says "a phone's system accepted this alarm". A Mac can't promise that (it may be
        // asleep), so friends never see its copy as ready (ADR 0023).
        return false
        #else
        do {
            try await api.reportInstallation(planId: planId, receipt)
            return true
        } catch let e as APIError where (400..<500).contains(e.status) && e.status != 401 && e.status != 429 {
            return false // no longer applicable (routine ended, account changed)
        } catch {
            defaults.set(true, forKey: reconcileKey) // try again from the full list on the next sync
            return false
        }
        #endif
    }
}
