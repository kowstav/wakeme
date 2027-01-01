import AVFAudio
import AppKit
import CryptoKit
import SwiftUI
import WakeMeAPI
import WakeMeCore
import XCTest
@testable import WakeMe

/// Walks the running Mac app through its main screens against the local dev backend
/// (npm run dev:api) and keeps a picture of each for design review. Skipped without the backend.
@MainActor
final class ScreensTests: XCTestCase {
    private static let base = URL(string: "http://127.0.0.1:8787")!
    private var app: AppModel { AppModel.current! }

    override func setUp() async throws {
        let up = try? await URLSession.shared.data(from: Self.base.appending(path: "healthz"))
        try XCTSkipIf(up == nil, "the dev backend isn't running")
        await wait("the app starts") { AppModel.current != nil && AppModel.current?.gate != .loading }
        await app.signOut()
    }

    override func tearDown() async throws {
        MacAlarmClock.shared.stop()
        if AppModel.current != nil { await app.signOut() }
    }

    func testJourney() async throws {
        MacWindows.showMain()
        await wait("window") { self.main != nil }
        main?.setContentSize(NSSize(width: 980, height: 720))
        try await shot("01-welcome")

        // An invite link opened before signing in waits, and leads to sign-in.
        app.chooseSelfSetup()
        try await shot("02-guest-empty")
        _ = await LocalRoutines.shared.save(.init(label: "Run", localTime: "06:30", timeZone: TimeZone.current.identifier, timeZonePolicy: "device", recurrence: .weekly([1, 2, 3, 4, 5]), soundId: "bundled:rise.gentle", ringSeconds: 60))
        XCTAssertNotNil(MacAlarmClock.shared.next, "a guest wake-up is set on the clock")
        app.signInFromGuest()
        try await shot("03-sign-in")

        await app.devSignIn()
        XCTAssertEqual(app.gate, .profile)
        try await shot("04-profile")
        await app.createProfile(name: "Maya", adult: true)
        await wait("main") { self.app.gate == .main }
        await wait("the guest wake-up moved to the account and still rings here") {
            LocalRoutines.shared.all().isEmpty && MacAlarmClock.shared.next.map { !isLocalPlan($0.planId) } == true
        }
        XCTAssertNil(app.me?.primaryDeviceId, "a Mac never becomes the phone that rings")

        // A friend with a phone accepts Maya's invite and lets her send quacks.
        let sam = try await Friend.create("Sam", base: Self.base)
        let invite = try await sam.call("POST", "/v1/invites", ["kind": "friend"])
        let token = try XCTUnwrap(invite["token"] as? String)
        XCTAssertTrue(AppRouter.shared.open(URL(string: "wakeme://i/\(token)")!))
        await wait("the invite asks first") { self.main?.attachedSheet != nil }
        try await shot("05-invite", window: main?.attachedSheet)
        let before = try await app.api.friends()
        XCTAssertTrue(before.isEmpty, "opening a link must not accept it")
        XCTAssertTrue(press("Accept", in: main?.attachedSheet), "the invite offers Accept")
        await wait("the alert closes") { self.main?.attachedSheet == nil }
        var friends: [FriendDTO] = []
        for _ in 0..<50 where friends.isEmpty {
            friends = try await app.api.friends()
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(friends.map(\.user.displayName), ["Sam"])
        let presets = try await sam.call("GET", "/v1/grants/presets", nil)["presets"] as? [[String: Any]] ?? []
        // Everything Sam may allow at once: waking and quacks, from the app's own presets.
        var capabilities: Set<String> = [], limits: [String: Any] = [:]
        for preset in presets {
            capabilities.formUnion(preset["capabilities"] as? [String] ?? [])
            limits.merge(preset["limits"] as? [String: Any] ?? [:]) { first, _ in first }
        }
        try await sam.call("POST", "/v1/grants", ["granteeId": try XCTUnwrap(app.me?.id), "capabilities": capabilities.sorted(), "limits": limits, "validUntil": presets.first?["validUntil"] ?? ""])
        let nudge = try await app.api.friends().first?.actions?.first { $0.capability == Capability.nudge }
        XCTAssertEqual(nudge?.granted, true)
        XCTAssertEqual(nudge?.availableNow, true, nudge?.reason ?? "")
        AppRouter.shared.refresh()
        try await Task.sleep(for: .seconds(1))
        try await shot("06-friends")

        for (i, tab) in [MainTab.routines, .challenges, .you].enumerated() {
            AppRouter.shared.tab = tab
            try await Task.sleep(for: .seconds(1))
            try await shot("0\(7 + i)-\(tab.rawValue)")
        }
        AppRouter.shared.tab = .routines
        AppRouter.shared.newWakeUp = true
        await wait("editor") { self.main?.attachedSheet != nil }
        try await shot("10-new-wake-up", window: main?.attachedSheet)
        let sheet = try XCTUnwrap(main?.attachedSheet)
        for type in [NSEvent.EventType.keyDown, .keyUp] { // Escape cancels
            let e = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            NSApp.sendEvent(e)
        }
        await wait("the editor closes") { self.main?.attachedSheet == nil }

        try await shot("11-ready", view: NavigationStack { ReadyView() }.environment(app).frame(width: 520, height: 900))
        try await shot("12-menu-bar", view: MenuBarView().environment(app).environment(MacAlarmClock.shared).font(WMFont.body))

        // The pages behind the main ones.
        let sams = try await app.api.friends()
        let friend = try XCTUnwrap(sams.first)
        let sized: (AnyView) -> AnyView = { [app] v in AnyView(NavigationStack { v }.environment(app).font(WMFont.body).tint(WMColor.accentText).formStyle(.grouped).frame(width: 760, height: 820)) }
        try await shot("15-friend", view: sized(AnyView(FriendDetailView(friendshipId: friend.friendshipId))))
        try await shot("16-permissions", view: sized(AnyView(GrantEditorView(friend: friend, onSaved: {}))))
        try await shot("17-messages", view: sized(AnyView(ConversationView(conversationId: try XCTUnwrap(friend.conversationId), friendName: "Sam"))))
        try await shot("18-safety", view: sized(AnyView(SafetyView())))
        try await shot("19-focus", view: sized(AnyView(FocusView())))
        try await shot("21-plus", view: sized(AnyView(PaywallView())))

        // The narrowest window still works.
        AppRouter.shared.tab = .friends
        main?.setContentSize(NSSize(width: 640, height: 560))
        try await shot("13-narrow")
        main?.setContentSize(NSSize(width: 980, height: 720))
        main?.appearance = NSAppearance(named: .darkAqua)
        try await shot("14-dark")
        main?.appearance = nil
    }

    /// A recording from the microphone's file to a ringing alarm and a friend's library, then gone again.
    /// The tone stands in for a voice: a test can't press the system's microphone prompt.
    func testVoiceSoundFromRecordingToAlarm() async throws {
        await app.devSignIn()
        await app.createProfile(name: "Maya", adult: true)
        await wait("main") { self.app.gate == .main }
        let recorder = VoiceRecorder()
        XCTAssertFalse(recorder.use(try Self.tone(seconds: 0.1)), "too short")
        XCTAssertFalse(recorder.use(try Self.tone(seconds: 31)), "too long")
        let file = try Self.tone(seconds: 3)
        XCTAssertTrue(recorder.use(file))
        let sound = try await app.api.uploadSound(Data(contentsOf: file), durationMs: recorder.durationMs)
        recorder.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(AlarmSound.url(for: sound.soundId)?.lastPathComponent, "rise_gentle.wav", "not usable before it's checked")

        // The server checks it and the sync feed says so.
        for _ in 0..<60 where SoundLibrary.shared.ready.isEmpty {
            await SyncEngine.shared.sync(app)
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(SoundLibrary.shared.ready, [sound.soundId])
        XCTAssertTrue(soundName(sound.soundId).hasPrefix("Your recording"), soundName(sound.soundId))
        let url = try XCTUnwrap(AlarmSound.url(for: sound.soundId))
        XCTAssertEqual(url.pathExtension, "caf")
        let kept = try AVAudioFile(forReading: url)
        XCTAssertEqual(kept.fileFormat.settings[AVFormatIDKey] as? UInt32, kAudioFormatLinearPCM)
        XCTAssertEqual(Double(kept.length) / kept.fileFormat.sampleRate, 3, accuracy: 0.2)

        // A download that fails is tried again; one still running at sign-out leaves nothing behind.
        let folder = FileManager.default.temporaryDirectory.appending(path: "sounds-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let flaky = FlakyStorage(failures: 1)
        let library = SoundLibrary(directory: folder, storage: SoundStorage(transport: flaky))
        let first = await library.refresh(api: app.api)
        XCTAssertFalse(first.complete, "a recording is still missing")
        XCTAssertTrue(first.changed.isEmpty && library.ready.isEmpty)
        flaky.onRequest = { await library.clear() }
        let interrupted = await library.refresh(api: app.api)
        XCTAssertFalse(interrupted.complete)
        XCTAssertTrue(library.ready.isEmpty)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.path())) ?? [], [])
        flaky.onRequest = nil
        let second = await library.refresh(api: app.api)
        XCTAssertTrue(second.complete)
        XCTAssertEqual(second.changed, [sound.soundId])
        let third = await library.refresh(api: app.api)
        XCTAssertTrue(third.complete && third.changed.isEmpty, "nothing to fetch twice")
        XCTAssertEqual(flaky.requests, 3)

        // The server accepts it in a wake-up, and the clock plays the recording itself.
        let plan = try await app.api.createPlan(.init(label: "Voice", localTime: "07:00", timeZone: TimeZone.current.identifier, timeZonePolicy: "fixed", recurrence: .weekly([1, 2, 3, 4, 5, 6, 7]), soundId: sound.soundId, ringSeconds: 60))
        XCTAssertEqual(plan.accepted?.soundId, sound.soundId)
        let store = MacAlarmStore(defaults: UserDefaults(suiteName: "voice-\(UUID().uuidString)")!)
        let clock = MacAlarmClock(store: store, volume: 0)
        store.put(ClockAlarm(id: UUID(), planId: "test", occurrenceKey: "test", role: .main, fireAt: Date(), title: "Voice", soundId: sound.soundId, ringSeconds: 30, hasChallenge: false))
        clock.reload()
        XCTAssertEqual(clock.player?.url?.lastPathComponent, url.lastPathComponent)
        XCTAssertEqual(clock.player?.isPlaying, true)
        clock.stop()

        // Offered to a friend: listed for them, playable only as a preview until they approve it.
        let sam = try await Friend.create("Sam", base: Self.base)
        let invite = try await sam.call("POST", "/v1/invites", ["kind": "friend"])
        _ = try await app.api.redeemInvite(token: invite["token"] as? String, code: nil)
        let friends = try await app.api.friends()
        let samId = try XCTUnwrap(friends.first?.user.id)
        try await app.api.offerSound(sound.id, to: samId)
        let offered = try await sam.call("GET", "/v1/sound-library", nil)["sounds"] as? [[String: Any]]
        XCTAssertEqual(offered?.first?["state"] as? String, "offered")
        try await shot("22-voice-sounds", view: NavigationStack { VoiceSoundsView() }.environment(app).font(WMFont.body).tint(WMColor.accentText).frame(width: 760, height: 620))

        // Tapping "Sam shared a sound with you" leads there in the app itself.
        MacWindows.showMain()
        AppRouter.shared.open(push: ["t": "sound"])
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(AppRouter.shared.tab, .you)
        XCTAssertFalse(AppRouter.shared.showSounds, "the You screen took it")
        try await shot("22-sound-notification-tapped")

        // Sam sets a wake-up for Maya, who can thank Sam once she's up.
        let presets = try await app.api.presets()
        let buddy = try XCTUnwrap(presets.first { $0.id == "wake_buddy" })
        _ = try await app.api.createGrant(granteeId: samId, capabilities: buddy.capabilities, limits: buddy.limits, validUntil: Date().addingTimeInterval(86_400 * 30))
        let window = try XCTUnwrap(buddy.limits.alarm?.windows.first)
        let proposed = try await sam.call("POST", "/v1/alarm-plans", ["ownerId": try XCTUnwrap(app.me?.id), "label": "Run with Sam", "localTime": window.start, "timeZone": "UTC", "timeZonePolicy": "fixed",
                                                                     "recurrence": ["kind": "weekly", "days": window.days], "soundId": buddy.limits.alarm?.sounds.first ?? "", "ringSeconds": 30])
        let planId = try XCTUnwrap(proposed["id"] as? String)
        AppRouter.shared.tab = .routines
        MacWindows.showMain()
        AppRouter.shared.refresh()
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(WakeAlarms.shared.installedPlanIds().contains(plan.id), "with no phone on the account, this Mac rings it")
        XCTAssertFalse(WakeAlarms.shared.installedPlanIds().contains(planId), "a suggestion rings nowhere until it's accepted")
        try await shot("23-suggested")
        _ = try await app.api.acceptPlan(planId, version: 1)
        try await shot("24-youre-up", view: YoureUpView(planId: planId, onDone: {}).environment(app).font(WMFont.body).frame(width: 560, height: 640))

        // A thanks whose answer got lost is sent again as the same message.
        let friend = try await app.api.friends().first
        let conversation = try XCTUnwrap(friend?.conversationId)
        let clientId = WakeMeAPI.messageClientId()
        for _ in 0..<2 { _ = try await app.api.sendMessage(conversation, text: "Thanks, Sam 🦆", clientId: clientId) }
        let thanked = try await app.api.messages(conversation).count
        XCTAssertEqual(thanked, 1)

        // The same routine again, a new one, and a quiz for a circle.
        let reused = try XCTUnwrap(plan.accepted)
        try await shot("25-use-again", view: RoutineEditorView(reuse: reused, onSaved: {}).sheetSize().environment(app))
        try await shot("26-new-routine", view: RoutineEditorView(onSaved: {}).sheetSize().environment(app))
        _ = try await app.api.createCircle(name: "Thursday dinner")
        try await shot("27-new-quiz", view: ChallengeCreatorView(onCreated: { _, _ in }).sheetSize().environment(app))

        // Deleted: gone from this Mac too, and alarms fall back instead of going silent.
        try await app.api.deleteSound(sound.id)
        await SyncEngine.shared.soundsMayHaveChanged(api: app.api)
        XCTAssertTrue(SoundLibrary.shared.ready.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(AlarmSound.url(for: sound.soundId)?.lastPathComponent, "rise_gentle.wav")
    }

    /// Which device rings, and signing out, as changed from another device of the same person.
    func testAnotherDeviceChangesWhatRingsHere() async throws {
        await app.devSignIn()
        await app.createProfile(name: "Maya", adult: true)
        await wait("main") { self.app.gate == .main }
        let issued = await Session.shared.accessToken()
        let maya = Friend(base: Self.base, token: try XCTUnwrap(issued))
        let plan = try await app.api.createPlan(.init(label: "Run", localTime: "07:00", timeZone: "UTC", timeZonePolicy: "fixed", recurrence: .weekly([1, 2, 3, 4, 5, 6, 7]), soundId: "bundled:rise.gentle", ringSeconds: 60))
        func ringsHere() -> Bool {
            let onClock = MacAlarmStore.shared.all().contains { $0.planId == plan.id }
            XCTAssertEqual(onClock, WakeAlarms.shared.installedPlanIds().contains(plan.id), "the clock and the bookkeeping agree")
            return onClock
        }
        await SyncEngine.shared.sync(app)
        XCTAssertTrue(ringsHere(), "no phone on the account")

        // A phone joins and rings from now on.
        let phone = try await maya.registerPhone()
        await SyncEngine.shared.sync(app)
        XCTAssertEqual(app.me?.primaryDeviceId, phone)
        XCTAssertFalse(ringsHere())

        // That phone is signed out. A screen here refreshes the profile before the feed is read.
        try await maya.call("DELETE", "/v1/devices/\(phone)", nil)
        await app.refreshMe()
        XCTAssertNil(app.me?.primaryDeviceId)
        await SyncEngine.shared.sync(app)
        XCTAssertTrue(ringsHere(), "otherwise nothing would ring")

        // Rings here by choice next to a new phone; turned off, it is quiet before any network.
        _ = try await maya.registerPhone()
        MacRinging.choice = true
        await SyncEngine.shared.sync(app)
        XCTAssertTrue(ringsHere())
        MacRinging.choice = false
        await SyncEngine.shared.silenceIfNotRinging(app)
        XCTAssertFalse(ringsHere())
        MacRinging.choice = true
        let reached = await SyncEngine.shared.recheckAll(app)
        XCTAssertTrue(reached)
        XCTAssertTrue(ringsHere())

        // This Mac is signed out from the phone: the next sync empties it and says why.
        try await Task.sleep(for: .seconds(1.1)) // the server compares whole seconds with the sign-in
        let registered = await DeviceKey.shared.deviceId()
        let mac = try XCTUnwrap(registered)
        try await maya.call("DELETE", "/v1/devices/\(mac)", nil)
        await SyncEngine.shared.sync(app)
        XCTAssertEqual(app.gate, .welcome)
        XCTAssertFalse(ringsHere())
        XCTAssertNil(app.me)
        XCTAssertNil(UserDefaults.standard.string(forKey: "sync.cursor"), "the next account starts from the beginning")
        XCTAssertEqual(app.error, "This device was signed out. Sign in again to use it.")
        app.error = nil
        let gone = await DeviceKey.shared.deviceId()
        XCTAssertNil(gone)

        // The next account on this Mac gets its own wake-ups.
        await app.devSignIn()
        await app.createProfile(name: "Noor", adult: true)
        await wait("main again") { self.app.gate == .main }
        let hers = try await app.api.createPlan(.init(label: "Swim", localTime: "06:00", timeZone: "UTC", timeZonePolicy: "fixed", recurrence: .weekly([1, 2, 3, 4, 5, 6, 7]), soundId: "bundled:rise.gentle", ringSeconds: 60))
        await SyncEngine.shared.sync(app)
        XCTAssertEqual(WakeAlarms.shared.installedPlanIds(), [hers.id])

        // Signing out here tells the server, so nobody counts on this Mac any more.
        let hersIssued = await Session.shared.accessToken()
        let noor = Friend(base: Self.base, token: try XCTUnwrap(hersIssued))
        let before = try await noor.call("GET", "/v1/devices", nil)["devices"] as? [[String: Any]]
        XCTAssertEqual(before?.count, 1)
        await app.signOut()
        let after = try await noor.call("GET", "/v1/devices", nil)["devices"] as? [[String: Any]]
        XCTAssertEqual(after?.count, 0)
        XCTAssertTrue(MacAlarmStore.shared.all().isEmpty)
        XCTAssertNil(app.error, "signing out yourself isn't an error")
    }

    /// The system refuses alert sounds of 30 seconds and more.
    func testLongRecordingsAreCutForTheSystem() async throws {
        let file = try Self.tone(seconds: 29.9), made = FileManager.default.temporaryDirectory.appending(path: "cut-\(UUID().uuidString).caf")
        defer { for f in [file, made] { try? FileManager.default.removeItem(at: f) } }
        try await SoundLibrary.convert(Data(contentsOf: file), mime: "audio/mp4", to: made)
        let kept = try AVAudioFile(forReading: made)
        XCTAssertEqual(Double(kept.length) / kept.fileFormat.sampleRate, 29.5, accuracy: 0.05)
        do {
            try await SoundLibrary.convert(Data("not audio".utf8), mime: "audio/mp4", to: made)
            XCTFail("a broken file was accepted")
        } catch {}
        XCTAssertNoThrow(try AVAudioFile(forReading: made), "a failed conversion leaves the good copy alone")
    }

    /// An M4A like the recorder's.
    private static func tone(seconds: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "tone-\(UUID().uuidString).m4a")
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48_000])
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(44_100 * seconds)))
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![0][i] = sin(Float(i) * 2 * .pi * 440 / 44_100) * 0.2 }
        try file.write(from: buffer)
        return url
    }

    func testRingingWindow() async throws {
        let store = MacAlarmStore(defaults: UserDefaults(suiteName: "ringing-shot")!)
        let clock = MacAlarmClock(store: store, volume: 0)
        store.put(ClockAlarm(id: UUID(), planId: "test", occurrenceKey: "test", role: .main, fireAt: Date().addingTimeInterval(-400), title: "Gym with Sam", soundId: "bundled:rise.gentle", ringSeconds: 30, hasChallenge: true))
        clock.reload()
        defer { clock.stop() }
        try await shot("20-ringing", window: clock.panel.window)
    }

    // MARK: helpers

    private var main: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(MacWindows.mainId) == true && $0.isVisible } }

    private func wait(_ what: String, _ limit: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line, until done: @MainActor () -> Bool) async {
        let end = Date().addingTimeInterval(limit)
        while !done() {
            if Date() > end { return XCTFail("timed out: \(what)", file: file, line: line) }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Clicks a button by its title, as the person would.
    private func press(_ title: String, in window: NSWindow?) -> Bool {
        func find(_ v: NSView) -> NSButton? {
            if let b = v as? NSButton, b.title == title { return b }
            for s in v.subviews { if let b = find(s) { return b } }
            return nil
        }
        guard let root = window?.contentView?.superview ?? window?.contentView, let b = find(root) else { return false }
        b.performClick(nil)
        return true
    }

    private func shot(_ name: String, view: some View) async throws {
        let w = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 520, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        w.contentView = host
        w.setContentSize(host.fittingSize)
        w.orderFront(nil)
        try await Task.sleep(for: .seconds(1.5))
        w.setContentSize(host.fittingSize)
        try await shot(name, window: w)
        w.close()
    }

    private func shot(_ name: String, window: NSWindow?) async throws {
        try await Task.sleep(for: .milliseconds(700))
        let window = try XCTUnwrap(window)
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        // What the window server shows, glass included; without it (no screen session) the view's own drawing.
        var rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let server = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage").flatMap { unsafeBitCast($0, to: Capture.self)(.null, 1 << 3, UInt32(window.windowNumber), 1) }
        if let image = server?.takeRetainedValue(), image.width > 1 { rep = NSBitmapImageRep(cgImage: image) } else { view.cacheDisplay(in: view.bounds, to: rep) }
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        let a = XCTAttachment(image: image)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func shot(_ name: String) async throws { try await shot(name, window: main) }
}

/// A second account with a registered phone, acting over HTTP as its own app would.
private struct Friend {
    let base: URL
    let token: String

    static func create(_ name: String, base: URL) async throws -> Friend {
        let issued = try await Friend(base: base, token: "").call("POST", "/dev/token", [:])
        let friend = Friend(base: base, token: try XCTUnwrap(issued["accessToken"] as? String))
        _ = try await friend.call("POST", "/v1/account", ["displayName": name, "timeZone": "UTC", "locale": "en-US", "ageAttestation": true])
        try await friend.registerPhone()
        return friend
    }

    /// Returns the phone's device id. The account's first phone is the one that rings.
    @discardableResult
    func registerPhone() async throws -> String {
        let key = P256.Signing.PrivateKey().publicKey.derRepresentation.base64EncodedString()
        let device = try await call("POST", "/v1/devices", ["installId": "mactest" + UUID().uuidString.prefix(12), "platform": "ios", "osVersion": "26.0", "appBuild": "1", "publicKey": key,
                                                       "capabilities": ["notificationsAuthorized": true, "alarmAuthorized": true],
                                                       "push": ["provider": "apns", "token": UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(), "environment": "sandbox"]])
        return try XCTUnwrap(device["id"] as? String)
    }

    @discardableResult
    func call(_ method: String, _ path: String, _ body: [String: Any]?, optional: Bool = false) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: base.absoluteString + path)!)
        r.httpMethod = method
        if !token.isEmpty { r.setValue("Bearer \(token)", forHTTPHeaderField: "authorization") }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "content-type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: r)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if !optional { XCTAssertTrue((200..<300).contains(status), "\(method) \(path) -> \(status): \(String(decoding: data, as: UTF8.self))") }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

/// Storage that refuses the first downloads, and can run something while one is under way.
private final class FlakyStorage: HTTPTransport, @unchecked Sendable {
    private var failures: Int
    private(set) var requests = 0
    var onRequest: (@Sendable () async -> Void)?
    init(failures: Int) { self.failures = failures }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests += 1
        await onRequest?()
        if failures > 0 {
            failures -= 1
            throw URLError(.networkConnectionLost)
        }
        return try await SoundStorage.session.send(request)
    }
}
