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
    /// The device's nominal sample rate (for both sides), and the rates it offers.
    func sampleRate(_ id: AudioDeviceID) -> Double
    func availableSampleRates(_ id: AudioDeviceID) -> [Double]
    /// Asks for a new rate; the device may take a moment to switch.
    func setSampleRate(_ id: AudioDeviceID, to rate: Double)
    /// The bit depth on one side, and the depths offered at the current sample rate.
    func bitDepth(_ id: AudioDeviceID, input: Bool) -> AudioBitDepth?
    func availableBitDepths(_ id: AudioDeviceID, input: Bool) -> [AudioBitDepth]
    func setBitDepth(_ id: AudioDeviceID, input: Bool, to depth: AudioBitDepth)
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
    func sampleRate(_ id: AudioDeviceID) -> Double { AudioSystem.sampleRate(id) }
    func availableSampleRates(_ id: AudioDeviceID) -> [Double] { AudioSystem.availableSampleRates(id) }
    func setSampleRate(_ id: AudioDeviceID, to rate: Double) {
        let ok = AudioSystem.requestSampleRate(id, rate)
        Log.write("device \(id) sample rate \(formatSampleRate(rate)): \(ok ? "ok" : "FAILED")")
    }
    func bitDepth(_ id: AudioDeviceID, input: Bool) -> AudioBitDepth? { AudioSystem.bitDepth(id, input: input) }
    func availableBitDepths(_ id: AudioDeviceID, input: Bool) -> [AudioBitDepth] {
        AudioSystem.availableBitDepths(id, input: input)
    }
    func setBitDepth(_ id: AudioDeviceID, input: Bool, to depth: AudioBitDepth) {
        let ok = AudioSystem.setBitDepth(id, input: input, to: depth)
        Log.write("device \(id) \(input ? "input" : "output") bit depth \(depth.name): \(ok ? "ok" : "FAILED")")
    }
}
