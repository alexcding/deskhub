import CoreAudio
import Foundation
@testable import DeskHub

/// In-memory audio devices; records every change request.
@MainActor
final class FakeAudioDeviceService: AudioDeviceService {
    var deviceList: [AudioDevice] = []
    var defaultInputUID: String?
    var defaultOutputUID: String?
    /// Keyed by device id and side; a missing entry means "no volume control".
    var volumes: [String: Double] = [:]
    var mutes: [String: Bool] = [:]

    private(set) var setVolumeCalls: [(id: AudioDeviceID, input: Bool, volume: Double)] = []
    private(set) var setMutedCalls: [(id: AudioDeviceID, input: Bool, muted: Bool)] = []
    private(set) var setDefaultCalls: [(id: AudioDeviceID, input: Bool)] = []

    static func key(_ id: AudioDeviceID, _ input: Bool) -> String { "\(id)/\(input ? "in" : "out")" }

    func devices() -> [AudioDevice] { deviceList }

    func device(uid: String) -> AudioDevice? { deviceList.first { $0.uid == uid } }

    func defaultDevice(input: Bool) -> AudioDevice? {
        (input ? defaultInputUID : defaultOutputUID).flatMap(device(uid:))
    }

    func setDefaultDevice(_ id: AudioDeviceID, input: Bool) {
        setDefaultCalls.append((id, input))
        let uid = deviceList.first { $0.id == id }?.uid
        if input { defaultInputUID = uid } else { defaultOutputUID = uid }
    }

    func volume(_ id: AudioDeviceID, input: Bool) -> Double? { volumes[Self.key(id, input)] }

    func setVolume(_ id: AudioDeviceID, input: Bool, to volume: Double) {
        setVolumeCalls.append((id, input, volume))
    }

    func isMuted(_ id: AudioDeviceID, input: Bool) -> Bool? { mutes[Self.key(id, input)] }

    func setMuted(_ id: AudioDeviceID, input: Bool, to muted: Bool) {
        setMutedCalls.append((id, input, muted))
    }
}

extension AudioDevice {
    static func make(
        _ id: AudioDeviceID, _ uid: String, name: String? = nil, inputs: Int = 0, outputs: Int = 0, virtual: Bool = false
    ) -> AudioDevice {
        AudioDevice(id: id, uid: uid, name: name ?? uid, inputChannels: inputs, outputChannels: outputs, isVirtual: virtual)
    }
}
