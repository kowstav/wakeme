import AVFAudio
import Foundation
import Observation
import WakeMeAPI
import WakeMeCore

/// The file an alarm plays: a sound that ships in the app, or an approved recording kept on this
/// device. A recording that isn't here (deleted, not downloaded yet) falls back to Gentle rise, so
/// an alarm is never silent because of its sound.
enum AlarmSound {
    static let fallback = "bundled:rise.gentle"

    #if os(iOS)
    /// Where the system looks for an app's own alert sounds, besides the app itself: AlarmKit plays them.
    static var recordings: URL { URL.libraryDirectory.appending(path: "Sounds") }
    #else
    /// The Mac app plays its alarms itself, so any folder does. A sandboxed app's Library/Sounds is a
    /// link to the person's own folder, which it may not write to.
    static var recordings: URL { URL.applicationSupportDirectory.appending(path: "Sounds") }
    #endif

    static func recordingName(_ soundId: String) -> String? {
        guard soundId.hasPrefix("media:"), let id = UUID(uuidString: String(soundId.dropFirst(6))) else { return nil }
        return "voice-\(id.uuidString.lowercased()).caf"
    }

    static func url(for soundId: String) -> URL? {
        if let name = recordingName(soundId) {
            let url = recordings.appending(path: name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        // "bundled:frog.ribbit" ships as frog_ribbit.wav (packages/sounds).
        let file = soundId.replacingOccurrences(of: "bundled:", with: "").replacingOccurrences(of: ".", with: "_")
        if soundId.hasPrefix("bundled:"), let url = Bundle.main.url(forResource: file, withExtension: "wav") { return url }
        return Bundle.main.url(forResource: "rise_gentle", withExtension: "wav")
    }

    /// The name the system finds the file by. On a Mac it finds only the sounds in the app.
    static func systemName(for soundId: String) -> String {
        #if os(iOS)
        url(for: soundId)?.lastPathComponent ?? "rise_gentle.wav"
        #else
        url(for: recordingName(soundId) == nil ? soundId : fallback)?.lastPathComponent ?? "rise_gentle.wav"
        #endif
    }
}

/// Recordings this person made or approved, kept on this device so an alarm can play them with no
/// network. An offer alone never makes a sound available.
@MainActor
@Observable
final class SoundLibrary {
    static let shared = SoundLibrary()

    /// Sound ids that can be chosen here, newest first.
    private(set) var ready: [String] = []
    nonisolated private static let namesKey = "sounds.names"
    @ObservationIgnored private var refreshing: Task<Refresh, Never>?
    /// Bumped at sign-out: a download that started before it must not leave anything here.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let storage: SoundStorage

    init(directory: URL = AlarmSound.recordings, storage: SoundStorage = .init()) {
        self.directory = directory
        self.storage = storage
        ready = Self.names.keys.sorted().filter { has($0) }
    }

    nonisolated private static var names: [String: String] { UserDefaults.standard.dictionary(forKey: namesKey) as? [String: String] ?? [:] }
    /// "Your recording, 12 Oct" or "Sam's recording"; just "A recording" for one that lives on a friend's phone.
    nonisolated static func name(_ soundId: String) -> String { names[soundId] ?? "A recording" }

    private func has(_ soundId: String) -> Bool {
        AlarmSound.recordingName(soundId).map { FileManager.default.fileExists(atPath: directory.appending(path: $0).path) } ?? false
    }

    /// `changed`: sounds whose file arrived or went away, so alarms already set can be set again.
    /// `complete`: every approved recording is here; if not, try again later.
    typealias Refresh = (changed: Set<String>, complete: Bool)

    /// Brings the copies here in line with the library: approved ones in, the rest out. One at a
    /// time, and each looks again: the one before may have started before the latest change.
    @discardableResult
    func refresh(api: WakeMeAPI) async -> Refresh {
        let previous = refreshing, epoch = self.epoch
        let task = Task { () -> Refresh in
            _ = await previous?.value
            return await self.load(api, epoch: epoch)
        }
        refreshing = task
        return await task.value
    }

    private func load(_ api: WakeMeAPI, epoch: Int) async -> Refresh {
        guard let own = try? await api.sounds(), let offers = try? await api.offeredSounds(), epoch == self.epoch else { return ([], false) }
        var names: [String: String] = [:]
        var allowed: [SoundDTO] = []
        for s in own where s.state == "clean" {
            let made = (try? Instant.parse(s.createdAt)).map { ", " + $0.formatted(.dateTime.day().month(.abbreviated)) } ?? ""
            names[s.soundId] = "Your recording\(made)"
            allowed.append(s)
        }
        for o in offers where o.state == "approved" && names[o.media.soundId] == nil {
            names[o.media.soundId] = "\(o.offeredBy.displayName)'s recording"
            allowed.append(o.media)
        }
        var changed: Set<String> = []
        let keep = Set(allowed.compactMap { AlarmSound.recordingName($0.soundId) })
        for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            let name = file.lastPathComponent
            guard name.hasPrefix("voice-"), name.hasSuffix(".caf"), !keep.contains(name) else { continue }
            try? FileManager.default.removeItem(at: file)
            changed.insert("media:" + name.dropFirst(6).dropLast(4))
        }
        UserDefaults.standard.set(names, forKey: Self.namesKey)
        for s in allowed where !has(s.soundId) {
            guard let name = AlarmSound.recordingName(s.soundId), let data = try? await api.downloadSound(s.id, storage: storage) else { continue }
            guard epoch == self.epoch else { return ([], false) }
            let target = directory.appending(path: name)
            let made = (try? await Self.convert(data, mime: s.mime, to: target)) != nil
            guard epoch == self.epoch else {
                try? FileManager.default.removeItem(at: target)
                return ([], false)
            }
            if made { changed.insert(s.soundId) }
        }
        ready = allowed.map(\.soundId).filter { has($0) }
        return (changed, ready.count == allowed.count)
    }

    /// Signing out: nothing of this account stays.
    func clear() {
        epoch += 1
        for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] where file.lastPathComponent.hasPrefix("voice-") {
            try? FileManager.default.removeItem(at: file)
        }
        UserDefaults.standard.removeObject(forKey: Self.namesKey)
        ready = []
    }

    /// The system plays only uncompressed alert sounds shorter than 30 seconds, so a recording is kept
    /// as 16-bit PCM and cut just before that.
    nonisolated static func convert(_ data: Data, mime: String, to target: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let source = fm.temporaryDirectory.appending(path: UUID().uuidString + (mime == "audio/wav" ? ".wav" : ".m4a"))
        let made = fm.temporaryDirectory.appending(path: UUID().uuidString + ".caf")
        defer {
            try? fm.removeItem(at: source)
            try? fm.removeItem(at: made)
        }
        try data.write(to: source)
        do {
            let input = try AVAudioFile(forReading: source)
            let format = input.processingFormat
            let output = try AVAudioFile(forWriting: made, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: format.channelCount,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            var left = AVAudioFrameCount(min(Double(input.length), format.sampleRate * 29.5))
            guard left > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384) else { throw SoundError.notVerified }
            while left > 0 {
                try input.read(into: buffer, frameCount: min(left, buffer.frameCapacity))
                guard buffer.frameLength > 0 else { break }
                try output.write(from: buffer)
                left -= min(left, buffer.frameLength)
            }
        } // both files are closed before the finished one moves into place
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.moveItem(at: made, to: target)
    }
}
