import AudioToolbox
import CoreAudio
import Foundation

/// Where an alarm would be heard right now. A Mac alarm plays like any other sound, so a muted Mac
/// or forgotten headphones would make it silent; the readiness screen shows both.
struct AudioOutput: Equatable {
    var name: String
    /// 0...1, nil when the device has no volume control (many displays and interfaces).
    var volume: Float?
    var muted: Bool

    var tooQuiet: Bool { muted || (volume.map { $0 < 0.25 } ?? false) }

    /// What to put back after an alarm.
    struct Level {
        fileprivate let device: AudioDeviceID
        fileprivate let volume: Float32?
        fileprivate let muted: UInt32?

        #if DEBUG
        /// Belongs to no device, for tests.
        static let standIn = Level(device: kAudioObjectUnknown, volume: nil, muted: nil)
        #endif
    }

    /// Loud enough to wake someone, without going to full on headphones.
    static let alarmVolume: Float32 = 0.6

    static func current() -> AudioOutput? {
        guard let device = defaultDevice() else { return nil }
        return AudioOutput(name: name(device), volume: get(device, volumeSelector, Float32(0)), muted: get(device, kAudioDevicePropertyMute, UInt32(0)) == 1)
    }

    /// Only ever raises the volume. Nil when there was nothing to change.
    static func turnUp() -> Level? {
        guard let device = defaultDevice() else { return nil }
        let volume = get(device, volumeSelector, Float32(0)), muted = get(device, kAudioDevicePropertyMute, UInt32(0))
        let quiet = volume.map { $0 < alarmVolume } ?? false
        guard muted == 1 || quiet else { return nil }
        if muted == 1 { set(device, kAudioDevicePropertyMute, UInt32(0)) }
        if quiet { set(device, volumeSelector, alarmVolume) }
        return Level(device: device, volume: quiet ? volume : nil, muted: muted == 1 ? 1 : nil)
    }

    static func restore(_ level: Level) {
        if let volume = level.volume { set(level.device, volumeSelector, volume) }
        if let muted = level.muted { set(level.device, kAudioDevicePropertyMute, muted) }
    }

    private static let volumeSelector = kAudioHardwareServiceDeviceProperty_VirtualMainVolume

    private static func defaultDevice() -> AudioDeviceID? {
        let id = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0), scope: kAudioObjectPropertyScopeGlobal)
        return id == kAudioObjectUnknown ? nil : id
    }

    private static func name(_ device: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr, let value else { return "Sound output" }
        return value.takeRetainedValue() as String
    }

    private static func get<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func set<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var settable = DarwinBoolean(false)
        guard AudioObjectHasProperty(object, &address), AudioObjectIsPropertySettable(object, &address, &settable) == noErr, settable.boolValue else { return }
        var value = value
        AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value)
    }
}
