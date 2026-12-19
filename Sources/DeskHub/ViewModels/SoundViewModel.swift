import Foundation
import Observation

/// The Mac's audio devices: volume, mute and which one is the default. Virtual devices are left out.
///
/// Also switches the default output automatically: to the auto-switch output when it connects,
/// and to the fallback output when it disconnects.
@MainActor
@Observable
final class SoundViewModel {
    private(set) var outputs: [AudioDeviceRowViewModel] = []
    private(set) var inputs: [AudioDeviceRowViewModel] = []
    /// The Mac's default output device, for the Home tab's volume and mute; nil if it has no row.
    private(set) var defaultOutput: AudioDeviceRowViewModel?

    /// The output to switch to when it connects, and its name for while it is away.
    private(set) var autoSwitchOutput: RememberedDevice?
    /// The output to switch back to when the auto-switch output disconnects; nil leaves it to macOS.
    private(set) var fallbackOutput: RememberedDevice?

    @ObservationIgnored private let audio: any AudioDeviceService
    @ObservationIgnored private let settings: Settings?
    /// Outputs connected at the last device change; nil until `startWatchingDevices`.
    @ObservationIgnored private var connectedOutputs: Set<String>?
    /// Whether the auto-switch output was the Mac's output when last seen connected: only then
    /// does its disconnecting switch to the fallback (else the user had chosen another output).
    @ObservationIgnored private var autoSwitchOutputWasInUse = false

    /// Without `settings`, auto-switching is off and its choices are not kept.
    init(audio: any AudioDeviceService = LiveAudioDeviceService(), settings: Settings? = nil) {
        self.audio = audio
        self.settings = settings
        autoSwitchOutput = RememberedDevice(uid: settings?.autoSwitchOutputUID, name: settings?.autoSwitchOutputName)
        fallbackOutput = RememberedDevice(uid: settings?.fallbackOutputUID, name: settings?.fallbackOutputName)
    }

    // MARK: Auto switch

    func setAutoSwitchOutput(_ row: AudioDeviceRowViewModel?) {
        autoSwitchOutput = row.map { RememberedDevice(uid: $0.id, name: $0.name) }
        settings?.autoSwitchOutputUID = row?.id
        settings?.autoSwitchOutputName = row?.name
    }

    func setFallbackOutput(_ row: AudioDeviceRowViewModel?) {
        fallbackOutput = row.map { RememberedDevice(uid: $0.id, name: $0.name) }
        settings?.fallbackOutputUID = row?.id
        settings?.fallbackOutputName = row?.name
    }

    /// Notes which outputs are connected now, so the next device change can tell what came and went.
    func startWatchingDevices() {
        connectedOutputs = currentOutputUIDs()
        noteAutoSwitchOutputUse()
    }

    /// Called when devices come or go: switches to the auto-switch output when it has just
    /// connected, or to the fallback output when it has just disconnected while in use.
    func devicesChanged() {
        let connected = currentOutputUIDs()
        defer {
            connectedOutputs = connected
            noteAutoSwitchOutputUse()
        }
        guard settings != nil, let previous = connectedOutputs, let target = autoSwitchOutput?.uid else { return }
        if connected.contains(target), !previous.contains(target) {
            switchOutput(to: target)
        } else if !connected.contains(target), previous.contains(target), autoSwitchOutputWasInUse,
                  let fallback = fallbackOutput?.uid, connected.contains(fallback) {
            switchOutput(to: fallback)
        }
    }

    /// Records whether the auto-switch output is the Mac's output, while it is connected. Once
    /// it has gone, macOS has already picked another, so the last value is kept.
    private func noteAutoSwitchOutputUse() {
        guard let target = autoSwitchOutput?.uid, audio.device(uid: target) != nil else { return }
        autoSwitchOutputWasInUse = audio.defaultDevice(input: false)?.uid == target
    }

    private func currentOutputUIDs() -> Set<String> {
        Set(audio.devices().filter { !$0.isVirtual && $0.outputChannels > 0 }.map(\.uid))
    }

    private func switchOutput(to uid: String) {
        guard let device = audio.device(uid: uid), audio.defaultDevice(input: false)?.uid != uid else { return }
        audio.setDefaultDevice(device.id, input: false)
        refresh()
    }

    // MARK: Devices

    /// Makes the row's device the Mac's default input or output.
    func makeDefault(_ row: AudioDeviceRowViewModel) {
        row.makeDefault()
        refresh()
    }

    /// Re-reads the device list and every row's volume, mute and default state.
    func refresh() {
        noteAutoSwitchOutputUse()
        let devices = audio.devices().filter { !$0.isVirtual }
        let defaultOutputUID = audio.defaultDevice(input: false)?.uid
        let defaultInputUID = audio.defaultDevice(input: true)?.uid
        let outputs = rows(
            self.outputs, for: devices.filter { $0.outputChannels > 0 }, isInput: false, defaultUID: defaultOutputUID)
        let inputs = rows(
            self.inputs, for: devices.filter { $0.inputChannels > 0 }, isInput: true, defaultUID: defaultInputUID)
        if !outputs.elementsEqual(self.outputs, by: ===) { self.outputs = outputs }
        if !inputs.elementsEqual(self.inputs, by: ===) { self.inputs = inputs }
        let currentDefault = outputs.first { $0.isDefault }
        if defaultOutput !== currentDefault { defaultOutput = currentDefault }
    }

    /// Reuses existing row objects so their identity (and any drag in progress) survives a refresh.
    private func rows(
        _ existing: [AudioDeviceRowViewModel], for devices: [AudioDevice], isInput: Bool, defaultUID: String?
    ) -> [AudioDeviceRowViewModel] {
        let rows = devices.map { device -> AudioDeviceRowViewModel in
            let row = existing.first { $0.id == device.uid }
                ?? AudioDeviceRowViewModel(device: device, isInput: isInput, audio: audio)
            row.refresh(with: device, isDefault: device.uid == defaultUID)
            return row
        }
        return rows.map(\.id) == existing.map(\.id) ? existing : rows
    }
}

/// A device chosen by the user, remembered by UID with its name so it can be shown while it is
/// not connected.
struct RememberedDevice: Equatable {
    let uid: String
    let name: String

    init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }

    /// nil when there is no UID.
    init?(uid: String?, name: String?) {
        guard let uid else { return nil }
        self.init(uid: uid, name: name ?? uid)
    }
}
