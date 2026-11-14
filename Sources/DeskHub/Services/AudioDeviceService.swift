import CoreAudio
import Foundation

/// The audio device operations the view models need. `LiveAudioDeviceService` talks to CoreAudio;
/// tests supply their own.
@MainActor
protocol AudioDeviceService {
    /// Connected devices, without this app's private aggregate devices.
    func devices() -> [AudioDevice]
    func device(uid: String) -> AudioDevice?
    /// The Mac's default input (or output) device.
    func defaultDevice(input: Bool) -> AudioDevice?
    func setDefaultDevice(_ id: AudioDeviceID, input: Bool)
    /// 0...1, or nil if the device has no adjustable volume on that side.
    func volume(_ id: AudioDeviceID, input: Bool) -> Double?
    func setVolume(_ id: AudioDeviceID, input: Bool, to volume: Double)
    /// nil if the device has no mute switch on that side.
    func isMuted(_ id: AudioDeviceID, input: Bool) -> Bool?
    func setMuted(_ id: AudioDeviceID, input: Bool, to muted: Bool)
}

/// Forwards to `AudioSystem`.
struct LiveAudioDeviceService: AudioDeviceService {
    /// Nonisolated so it can be a default argument.
    nonisolated init() {}

    func devices() -> [AudioDevice] { AudioSystem.devices() }
    func device(uid: String) -> AudioDevice? { AudioSystem.device(uid: uid) }
    func defaultDevice(input: Bool) -> AudioDevice? { AudioSystem.defaultDevice(input: input) }
    func setDefaultDevice(_ id: AudioDeviceID, input: Bool) { AudioSystem.setDefaultDevice(id, input: input) }
    func volume(_ id: AudioDeviceID, input: Bool) -> Double? { AudioSystem.volume(id, input: input) }
    func setVolume(_ id: AudioDeviceID, input: Bool, to volume: Double) {
        AudioSystem.setVolume(id, input: input, to: volume)
    }
    func isMuted(_ id: AudioDeviceID, input: Bool) -> Bool? { AudioSystem.isMuted(id, input: input) }
    func setMuted(_ id: AudioDeviceID, input: Bool, to muted: Bool) {
        AudioSystem.setMuted(id, input: input, to: muted)
    }
}
