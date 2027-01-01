import AVFAudio
import SwiftUI
import WakeMeAPI
import WakeMeCore

/// Records up to 30 seconds, only while the person is on this screen and after they chose Record.
/// The recording stays on this device until they choose Upload.
@MainActor
@Observable
final class VoiceRecorder {
    private(set) var recording = false
    private(set) var draft: URL?
    private(set) var seconds = 0
    private(set) var durationMs = 0
    var message: String?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    /// The screen is showing. The system's microphone question can outlast it.
    @ObservationIgnored var open = false
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// The encoder adds a few frames at the end; the server's limit is 30 s.
    static let limit = 29

    func start() async {
        guard !recording else { return }
        discard()
        guard await AVAudioApplication.requestRecordPermission() else {
            message = "Microphone access is off for Wake Me. Turn it on in \(Device.word == "Mac" ? "System Settings, Privacy & Security" : "Settings"). Built-in sounds still work."
            return
        }
        guard open, !recording else { return }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let url = FileManager.default.temporaryDirectory.appending(path: "voice-draft-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48_000]
        guard let r = try? AVAudioRecorder(url: url, settings: settings), r.record() else {
            try? FileManager.default.removeItem(at: url)
            message = "Couldn't record. Check that a microphone is connected, then try again."
            return
        }
        recorder = r
        draft = url
        recording = true
        message = nil
        seconds = 0
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self, let r = self.recorder else { return }
                self.seconds = Int(r.currentTime)
                if r.currentTime >= Double(Self.limit) || !r.isRecording { self.stop() }
            }
        }
    }

    func stop() {
        guard let r = recorder else { return }
        ticker?.cancel()
        r.stop()
        recorder = nil
        recording = false
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.duckOthers])
        #endif
        guard let draft, use(draft) else {
            message = "That recording was too short. Try again when you're ready."
            return
        }
    }

    /// Takes a finished recording as the draft; false when it is empty, too long or not audio.
    @discardableResult
    func use(_ url: URL) -> Bool {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let ms = (try? AVAudioFile(forReading: url)).map { Int(Double($0.length) / $0.processingFormat.sampleRate * 1000) } ?? 0
        guard ms >= 300, ms <= SoundLimits.milliseconds, size <= SoundLimits.bytes else {
            discard()
            return false
        }
        draft = url
        durationMs = ms
        return true
    }

    func discard() {
        ticker?.cancel()
        recorder?.stop()
        recorder = nil
        recording = false
        if let draft { try? FileManager.default.removeItem(at: draft) }
        draft = nil
        durationMs = 0
        seconds = 0
    }
}

/// Record a voice for wake-ups and quacks, offer it to a friend, and decide on the ones friends offer.
/// Same flow as Android's VoiceSoundsScreen.
struct VoiceSoundsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var recorder = VoiceRecorder()
    @State private var own: [SoundDTO] = []
    @State private var offers: [OfferedSoundDTO] = []
    @State private var friends: [FriendDTO] = []
    @State private var loaded = false
    @State private var rights = false
    @State private var busy = false
    @State private var message: String?
    @State private var deleting: SoundDTO?

    var body: some View {
        ScreenList {
            Group {
                Section {
                    if recorder.recording {
                        StatusPill(text: "Recording · \(recorder.seconds) of \(VoiceRecorder.limit) seconds", tone: .warning, icon: .mic)
                        PrimaryButton(title: "Stop recording", icon: .stop) { recorder.stop() }
                    } else if let draft = recorder.draft {
                        Text("Your recording, \(Self.seconds(recorder.durationMs)) seconds long. It's only on this \(Device.word) until you upload it.").foregroundStyle(WMColor.textPrimary)
                        SecondaryButton(title: "Play it", icon: .play) { SoundPreview.shared.play(file: draft) }
                        Toggle("I recorded this or have the right to use it", isOn: $rights)
                        PrimaryButton(title: busy ? "Uploading…" : "Upload") { Task { await upload(draft) } }.disabled(!rights || busy)
                        Button("Discard", role: .destructive) { recorder.discard() }.disabled(busy).frame(minHeight: WMSize.minTouchTarget)
                    } else {
                        PrimaryButton(title: "Record", icon: .mic) { Task { await recorder.start() } }.disabled(busy)
                    }
                    if let note = recorder.message ?? message { Text(note).foregroundStyle(WMColor.textSecondary) }
                } footer: {
                    Text("Up to \(VoiceRecorder.limit) seconds. Leaving this screen stops the recording.")
                }
                if !offers.isEmpty {
                    Section("From friends") {
                        ForEach(offers) { o in
                            VStack(alignment: .leading, spacing: WMSpacing.xs) {
                                Text("\(o.offeredBy.displayName)'s recording").font(WMFont.cardTitle).foregroundStyle(WMColor.textPrimary)
                                Text(o.state == "approved" ? "In your library" : "It can't play until you approve it.").font(WMFont.supporting).foregroundStyle(WMColor.textSecondary)
                                HStack(spacing: WMSpacing.xs) {
                                    PillButton(title: "Play", icon: .play) { Task { await preview(o.media) } }
                                    if o.state == "approved" {
                                        PillButton(title: "Remove") { Task { await decide(o, approve: false) } }
                                    } else {
                                        PillButton(title: "Approve", primary: true) { Task { await decide(o, approve: true) } }
                                        PillButton(title: "Decline") { Task { await decide(o, approve: false) } }
                                    }
                                }
                                .disabled(busy)
                            }
                            .padding(.vertical, WMSpacing.xxs)
                        }
                    }
                }
                Section {
                    if loaded, own.isEmpty { Text("No recordings yet.").foregroundStyle(WMColor.textSecondary) }
                    ForEach(own) { s in
                        VStack(alignment: .leading, spacing: WMSpacing.xs) {
                            Text(title(s)).font(WMFont.cardTitle).foregroundStyle(WMColor.textPrimary)
                            Text(status(s)).font(WMFont.supporting).foregroundStyle(WMColor.textSecondary)
                            HStack(spacing: WMSpacing.xs) {
                                if s.state == "clean" {
                                    PillButton(title: "Play", icon: .play) { Task { await preview(s) } }
                                    if !friends.isEmpty {
                                        Menu {
                                            ForEach(friends) { f in Button(f.user.displayName) { Task { await offer(s, to: f) } } }
                                        } label: {
                                            Text("Offer to a friend").font(WMFont.label).foregroundStyle(WMColor.accentText).frame(minHeight: WMSize.minTouchTarget)
                                        }
                                        .fixedSize()
                                    }
                                }
                                Spacer(minLength: 0)
                                Button("Delete", role: .destructive) { deleting = s }.buttonStyle(.borderless).frame(minHeight: WMSize.minTouchTarget)
                            }
                            .disabled(busy)
                        }
                        .padding(.vertical, WMSpacing.xxs)
                    }
                } header: {
                    Text("Your recordings")
                } footer: {
                    Text("Choose one as the sound of a wake-up. If a recording isn't available when an alarm rings, Gentle rise plays instead.")
                }
            }
            .cardRows()
        }
        .scrollContentBackground(.hidden)
        .background(WMColor.surface)
        .navigationTitle("Voice sounds")
        .inlineTitle()
        .refreshable { await load() }
        .task { await load() }
        // The server checks a new recording in the background; look again until it has.
        .task(id: own.contains { $0.state == "uploaded" }) {
            guard own.contains(where: { $0.state == "uploaded" }) else { return }
            for wait in [2, 3, 5, 10, 20, 30] {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                await load()
            }
        }
        .onChange(of: recorder.draft) { rights = false }
        .onChange(of: scenePhase) { _, phase in
            recorder.open = phase != .background
            if phase == .background { recorder.stop() }
        }
        .onAppear { recorder.open = true }
        .onDisappear {
            recorder.open = false
            recorder.discard()
            SoundPreview.shared.stop()
        }
        .confirmationDialog("Delete this recording?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { s in
            Button("Delete recording", role: .destructive) { Task { await act { try await app.api.deleteSound(s.id) } } }
        } message: { _ in
            Text("It's removed from your library and from friends' libraries. Alarms that use it play Gentle rise.")
        }
    }

    private static func seconds(_ ms: Int) -> Int { max(1, Int((Double(ms) / 1000).rounded())) }

    private func title(_ s: SoundDTO) -> String {
        let made = (try? Instant.parse(s.createdAt)).map { $0.formatted(.dateTime.day().month(.abbreviated).hour().minute()) } ?? "Recording"
        return s.durationMs.map { "\(made) · \(Self.seconds($0)) s" } ?? made
    }

    private func status(_ s: SoundDTO) -> String {
        switch s.state {
        case "clean": "Ready"
        case "rejected": "Couldn't be used"
        case "pending_upload": "Not uploaded"
        default: "Being checked"
        }
    }

    private func load() async {
        do {
            own = try await app.api.sounds()
            offers = try await app.api.offeredSounds()
            friends = try await app.api.friends().filter { $0.state == "accepted" }
            loaded = true
        } catch {
            message = "Couldn't load your recordings. The sounds in the app still work."
        }
        await SyncEngine.shared.soundsMayHaveChanged(api: app.api)
    }

    private func act(_ done: String? = nil, _ block: () async throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await block()
            message = done
            await load()
        } catch {
            message = (error as? APIError)?.message ?? "That didn't go through. Try again when you're online."
        }
    }

    private func upload(_ draft: URL) async {
        let ms = recorder.durationMs
        await act("Uploaded. It's ready once it's been checked. Nothing was sent to a friend.") {
            _ = try await app.api.uploadSound(try Data(contentsOf: draft), durationMs: ms)
            recorder.discard()
        }
    }

    private func decide(_ o: OfferedSoundDTO, approve: Bool) async { await act { try await app.api.decideSound(o.media.id, approve: approve) } }

    private func offer(_ s: SoundDTO, to f: FriendDTO) async {
        await act("Offered to \(f.user.displayName). They decide whether it can play.") { try await app.api.offerSound(s.id, to: f.user.id) }
    }

    /// Listening is separate from approving: an offered sound plays from memory and isn't kept.
    private func preview(_ s: SoundDTO) async {
        do { SoundPreview.shared.play(data: try await app.api.downloadSound(s.id)) } catch { message = "Couldn't play that recording." }
    }
}
