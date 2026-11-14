import Foundation
import Observation

/// The Mac's audio devices: volume, mute and which one is the default. Virtual devices are left out.
@MainActor
@Observable
final class SoundViewModel {
    private(set) var outputs: [AudioDeviceRowViewModel] = []
    private(set) var inputs: [AudioDeviceRowViewModel] = []
    /// The Mac's default output device, for the Home tab's volume and mute; nil if it has no row.
    private(set) var defaultOutput: AudioDeviceRowViewModel?

    @ObservationIgnored private let audio: any AudioDeviceService

    init(audio: any AudioDeviceService = LiveAudioDeviceService()) {
        self.audio = audio
    }

    /// Makes the row's device the Mac's default input or output.
    func makeDefault(_ row: AudioDeviceRowViewModel) {
        row.makeDefault()
        refresh()
    }

    /// Re-reads the device list and every row's volume, mute and default state.
    func refresh() {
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
