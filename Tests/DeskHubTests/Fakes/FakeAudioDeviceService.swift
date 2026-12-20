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
    /// Keyed by device id.
    var sampleRates: [AudioDeviceID: Double] = [:]
    var availableRates: [AudioDeviceID: [Double]] = [:]
    /// Keyed by device id and side.
    var bitDepths: [String: AudioBitDepth] = [:]
    var availableDepths: [String: [AudioBitDepth]] = [:]
    private(set) var setSampleRateCalls: [(id: AudioDeviceID, rate: Double)] = []
    private(set) var setBitDepthCalls: [(id: AudioDeviceID, input: Bool, depth: AudioBitDepth)] = []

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

    /// The latest `observeVolume` handler per device and side, and every registration made.
    private var volumeObservers: [String: @MainActor () -> Void] = [:]
    private(set) var observeVolumeCalls: [String] = []
    /// While false, `observeVolume` has nothing to listen to and returns nil.
    var canObserveVolume = true

    func observeVolume(_ id: AudioDeviceID, input: Bool, onChange: @escaping @MainActor @Sendable () -> Void) -> AnyObject? {
        observeVolumeCalls.append(Self.key(id, input))
        guard canObserveVolume else { return nil }
        volumeObservers[Self.key(id, input)] = onChange
        return NSObject()
    }

    /// The device's volume changes outside DeskHub (the volume keys): sets it and notifies.
    func changeVolumeElsewhere(_ id: AudioDeviceID, input: Bool, to volume: Double) {
        volumes[Self.key(id, input)] = volume
        volumeObservers[Self.key(id, input)]?()
    }

    func isMuted(_ id: AudioDeviceID, input: Bool) -> Bool? { mutes[Self.key(id, input)] }

    func setMuted(_ id: AudioDeviceID, input: Bool, to muted: Bool) {
        setMutedCalls.append((id, input, muted))
    }

    func sampleRate(_ id: AudioDeviceID) -> Double { sampleRates[id] ?? 0 }

    func availableSampleRates(_ id: AudioDeviceID) -> [Double] { availableRates[id] ?? [] }

    func setSampleRate(_ id: AudioDeviceID, to rate: Double) {
        setSampleRateCalls.append((id, rate))
    }

    func bitDepth(_ id: AudioDeviceID, input: Bool) -> AudioBitDepth? { bitDepths[Self.key(id, input)] }

    func availableBitDepths(_ id: AudioDeviceID, input: Bool) -> [AudioBitDepth] {
        availableDepths[Self.key(id, input)] ?? []
    }

    func setBitDepth(_ id: AudioDeviceID, input: Bool, to depth: AudioBitDepth) {
        setBitDepthCalls.append((id, input, depth))
    }
}

extension AudioDevice {
    static func make(
        _ id: AudioDeviceID, _ uid: String, name: String? = nil, inputs: Int = 0, outputs: Int = 0, virtual: Bool = false
    ) -> AudioDevice {
        AudioDevice(id: id, uid: uid, name: name ?? uid, inputChannels: inputs, outputChannels: outputs, isVirtual: virtual)
    }
}
