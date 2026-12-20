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
    /// Calls `onChange` (on the main thread) when the device's volume or mute changes on that
    /// side, by whatever means; for as long as the returned object lives. nil if there is
    /// nothing to listen to (yet).
    func observeVolume(_ id: AudioDeviceID, input: Bool, onChange: @escaping @MainActor @Sendable () -> Void) -> AnyObject?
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
        VolumeWriter.shared.write(volume, to: id, input: input)
    }
    func observeVolume(_ id: AudioDeviceID, input: Bool, onChange: @escaping @MainActor @Sendable () -> Void) -> AnyObject? {
        AudioSystem.observeVolume(id, input: input, onChange)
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

/// Writes volumes to devices off the main thread, keeping only the latest per device and side.
/// A slider drag asks many times a second and each write takes a couple of milliseconds, which
/// on the main thread makes the drag stutter; values asked for while one is being written are
/// replaced by the newest, which is written next.
final class VolumeWriter: @unchecked Sendable {
    static let shared = VolumeWriter()

    private struct Target: Hashable {
        let id: AudioDeviceID
        let input: Bool
    }

    private let queue = DispatchQueue(label: "DeskHub.volume", qos: .userInitiated)
    private let lock = NSLock()
    /// The volume to write next, per device and side; guarded by `lock`.
    private var pending: [Target: Double] = [:]

    func write(_ volume: Double, to id: AudioDeviceID, input: Bool) {
        let target = Target(id: id, input: input)
        let isQueued = lock.withLock {
            let queued = pending[target] != nil
            pending[target] = volume
            return queued
        }
        guard !isQueued else { return }
        queue.async { [self] in
            guard let latest = lock.withLock({ pending.removeValue(forKey: target) }) else { return }
            AudioSystem.setVolume(target.id, input: target.input, to: latest)
        }
    }
}
