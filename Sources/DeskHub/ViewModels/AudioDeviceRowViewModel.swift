import CoreAudio
import Foundation
import Observation

/// One audio device's volume, mute and default-device state. One instance per device and
/// direction, kept alive across refreshes so a slider drag redraws only its own row.
@MainActor
@Observable
final class AudioDeviceRowViewModel: Identifiable {
    nonisolated let id: String
    let name: String
    let isInput: Bool
    /// False for devices with no adjustable volume (the row should say so instead of a slider).
    private(set) var hasVolume = false
    private(set) var hasMute = false
    /// True if this is the Mac's default input (or output).
    private(set) var isDefault = false

    private var storedVolume = 0.0
    private var storedMuted = false
    @ObservationIgnored private var deviceID: AudioDeviceID
    @ObservationIgnored private let audio: any AudioDeviceService

    init(device: AudioDevice, isInput: Bool, audio: any AudioDeviceService = LiveAudioDeviceService()) {
        id = device.uid
        name = device.name
        self.isInput = isInput
        deviceID = device.id
        self.audio = audio
    }

    /// 0...1. Setting it changes the device's volume.
    var volume: Double {
        get { storedVolume }
        set {
            storedVolume = newValue
            audio.setVolume(deviceID, input: isInput, to: newValue)
        }
    }

    /// Setting it mutes or unmutes the device.
    var isMuted: Bool {
        get { storedMuted }
        set {
            storedMuted = newValue
            audio.setMuted(deviceID, input: isInput, to: newValue)
        }
    }

    /// Makes this device the Mac's default input or output. Use `SoundViewModel.makeDefault(_:)`
    /// from views so the other rows update too.
    func makeDefault() {
        audio.setDefaultDevice(deviceID, input: isInput)
    }

    /// Re-reads the device so changes made elsewhere (keyboard volume keys) show up.
    func refresh(with device: AudioDevice, isDefault: Bool) {
        deviceID = device.id
        let volume = audio.volume(device.id, input: isInput)
        let muted = audio.isMuted(device.id, input: isInput)
        if hasVolume != (volume != nil) { hasVolume = volume != nil }
        if hasMute != (muted != nil) { hasMute = muted != nil }
        if let volume, abs(volume - storedVolume) > 0.005 { storedVolume = volume }
        if storedMuted != (muted ?? false) { storedMuted = muted ?? false }
        if self.isDefault != isDefault { self.isDefault = isDefault }
    }
}
