import CoreAudio
import Foundation
import Observation

/// One audio device's volume, mute, format and default-device state. One instance per device and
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

    /// How often the format is re-read while nothing is pending: it rarely changes, and some
    /// devices answer slowly.
    static let formatReadInterval: TimeInterval = 5
    /// How long a requested rate or bit depth is shown before the device must report it.
    static let pendingTimeout: TimeInterval = 3
    /// How long after the volume was last set here a refresh leaves it alone: during a slider
    /// drag the device may still report an earlier value, which would pull the knob back.
    static let volumeHold: TimeInterval = 1

    /// The sample rates and bit depths the device offers, for its Format pop-ups. Read only
    /// while it is the default, the one the Sound tab shows; empty otherwise.
    private(set) var sampleRates: [Double] = []
    private(set) var bitDepths: [AudioBitDepth] = []

    private var storedVolume = 0.0
    private var storedMuted = false
    private var storedSampleRate = 0.0
    private var storedBitDepth: AudioBitDepth?
    @ObservationIgnored private var deviceID: AudioDeviceID
    @ObservationIgnored private let audio: any AudioDeviceService
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var formatReadAt: Date?
    /// When the volume was last set here (see `volumeHold`).
    @ObservationIgnored private var volumeSetAt: Date?
    /// Tells this row at once when the device's volume or mute changes elsewhere (the volume
    /// keys), rather than at the next refresh; and the device it listens to.
    @ObservationIgnored private var volumeObserver: AnyObject?
    @ObservationIgnored private var observedDeviceID: AudioDeviceID?
    /// A rate or bit depth just asked for, until the device reports it or the timeout passes;
    /// meanwhile a refresh keeps showing it rather than the old value.
    @ObservationIgnored private var pendingRate: (rate: Double, until: Date)?
    @ObservationIgnored private var pendingDepth: (depth: AudioBitDepth, until: Date)?

    init(device: AudioDevice, isInput: Bool, audio: any AudioDeviceService = LiveAudioDeviceService(),
         now: @escaping () -> Date = Date.init) {
        id = device.uid
        name = device.name
        self.isInput = isInput
        deviceID = device.id
        self.audio = audio
        self.now = now
    }

    /// 0...1. Setting it changes the device's volume.
    var volume: Double {
        get { storedVolume }
        set {
            storedVolume = newValue
            volumeSetAt = now()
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

    /// The device's sample rate (shared by both sides), or 0 when unknown. Setting it asks the
    /// device to switch.
    var sampleRate: Double {
        get { storedSampleRate }
        set {
            guard newValue > 0, newValue != storedSampleRate else { return }
            storedSampleRate = newValue
            pendingRate = (newValue, now().addingTimeInterval(Self.pendingTimeout))
            audio.setSampleRate(deviceID, to: newValue)
        }
    }

    /// This side's bit depth, or nil when unknown. Setting it switches the device's format.
    var bitDepth: AudioBitDepth? {
        get { storedBitDepth }
        set {
            guard let newValue, newValue != storedBitDepth else { return }
            storedBitDepth = newValue
            pendingDepth = (newValue, now().addingTimeInterval(Self.pendingTimeout))
            audio.setBitDepth(deviceID, input: isInput, to: newValue)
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
        // Listen to the device; again on a later refresh if it had nothing to listen to yet.
        if observedDeviceID != device.id || volumeObserver == nil {
            observedDeviceID = device.id
            volumeObserver = audio.observeVolume(device.id, input: isInput) { [weak self] in
                self?.volumeChangedElsewhere()
            }
        }
        readVolumeAndMute()
        let becameDefault = isDefault && !self.isDefault
        if self.isDefault != isDefault { self.isDefault = isDefault }
        guard isDefault else {
            clearFormat()
            return
        }
        let due = formatReadAt.map { now().timeIntervalSince($0) >= Self.formatReadInterval } ?? true
        if becameDefault || due || pendingRate != nil || pendingDepth != nil {
            refreshFormat()
        }
    }

    /// The device says its volume or mute changed. Mid-drag that is this row's own writes,
    /// already shown.
    private func volumeChangedElsewhere() {
        guard !holdsVolume else { return }
        readVolumeAndMute()
    }

    private func readVolumeAndMute() {
        let volume = audio.volume(deviceID, input: isInput)
        let muted = audio.isMuted(deviceID, input: isInput)
        if hasVolume != (volume != nil) { hasVolume = volume != nil }
        if hasMute != (muted != nil) { hasMute = muted != nil }
        if let volume, !holdsVolume, abs(volume - storedVolume) > 0.005 { storedVolume = volume }
        if storedMuted != (muted ?? false) { storedMuted = muted ?? false }
    }

    /// Whether the volume was set here moments ago (see `volumeHold`).
    private var holdsVolume: Bool {
        volumeSetAt.map { now().timeIntervalSince($0) < Self.volumeHold } ?? false
    }

    private func refreshFormat() {
        formatReadAt = now()
        let rates = audio.availableSampleRates(deviceID)
        let depths = audio.availableBitDepths(deviceID, input: isInput)
        var rate = audio.sampleRate(deviceID)
        var depth = audio.bitDepth(deviceID, input: isInput)
        if let pending = pendingRate {
            if rate == pending.rate || now() >= pending.until { pendingRate = nil } else { rate = pending.rate }
        }
        if let pending = pendingDepth {
            if depth == pending.depth || now() >= pending.until { pendingDepth = nil } else { depth = pending.depth }
        }
        if sampleRates != rates { sampleRates = rates }
        if bitDepths != depths { bitDepths = depths }
        if storedSampleRate != rate { storedSampleRate = rate }
        if storedBitDepth != depth { storedBitDepth = depth }
    }

    /// Not the default any more: drop what was read, so nothing stale is shown if it returns.
    private func clearFormat() {
        formatReadAt = nil
        pendingRate = nil
        pendingDepth = nil
        if !sampleRates.isEmpty { sampleRates = [] }
        if !bitDepths.isEmpty { bitDepths = [] }
        if storedSampleRate != 0 { storedSampleRate = 0 }
        if storedBitDepth != nil { storedBitDepth = nil }
    }
}
