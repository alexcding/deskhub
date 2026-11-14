import CoreAudio
import Foundation

struct AudioDevice: Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let inputChannels: Int
    let outputChannels: Int
    /// Software-only devices such as BlackHole.
    let isVirtual: Bool
}

/// Thin wrappers over the CoreAudio hardware API.
enum AudioSystem {
    /// UID prefix of the private aggregate devices this app creates; they are hidden from device lists.
    static let aggregateUIDPrefix = "deskhub-"

    private static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    /// 'vmvc': one volume for the whole device, also on devices that only expose per-channel volumes.
    private static let virtualMainVolume: AudioObjectPropertySelector = 0x766D_7663

    private static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func scope(input: Bool) -> AudioObjectPropertyScope {
        input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
    }

    // MARK: Device list

    static func deviceIDs() -> [AudioDeviceID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func devices() -> [AudioDevice] {
        deviceIDs().compactMap(describe).filter { !$0.uid.hasPrefix(aggregateUIDPrefix) }
    }

    static func device(uid: String) -> AudioDevice? {
        devices().first { $0.uid == uid }
    }

    static func defaultDevice(input: Bool) -> AudioDevice? {
        var addr = address(input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return describe(id)
    }

    /// Makes a device the Mac's default input or output.
    @discardableResult
    static func setDefaultDevice(_ id: AudioDeviceID, input: Bool) -> Bool {
        var addr = address(input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
        var value = id
        return AudioObjectSetPropertyData(
            systemObject, &addr, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &value) == noErr
    }

    private static func describe(_ id: AudioDeviceID) -> AudioDevice? {
        guard let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        var addr = address(kAudioDevicePropertyTransportType)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &transport)
        return AudioDevice(
            id: id,
            uid: uid,
            name: string(id, kAudioObjectPropertyName) ?? uid,
            inputChannels: channelCount(id, kAudioDevicePropertyScopeInput),
            outputChannels: channelCount(id, kAudioDevicePropertyScopeOutput),
            isVirtual: transport == kAudioDeviceTransportTypeVirtual)
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func channelCount(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    // MARK: Volume and mute

    /// The device's volume (0...1) for its input or output side, or nil if it has no adjustable volume.
    static func volume(_ id: AudioDeviceID, input: Bool) -> Double? {
        var addr = address(virtualMainVolume, scope(input: input))
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(id, &addr, &settable) == noErr, settable.boolValue else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return Double(value)
    }

    static func setVolume(_ id: AudioDeviceID, input: Bool, to volume: Double) {
        var addr = address(virtualMainVolume, scope(input: input))
        var value = Float32(min(max(volume, 0), 1))
        AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    /// Whether the device is muted, or nil if it has no mute switch.
    static func isMuted(_ id: AudioDeviceID, input: Bool) -> Bool? {
        var addr = address(kAudioDevicePropertyMute, scope(input: input))
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(id, &addr, &settable) == noErr, settable.boolValue else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    static func setMuted(_ id: AudioDeviceID, input: Bool, to muted: Bool) {
        var addr = address(kAudioDevicePropertyMute, scope(input: input))
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    // MARK: Sample rate

    static func sampleRate(_ id: AudioDeviceID) -> Double {
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var rate = 0.0
        var size = UInt32(MemoryLayout<Double>.size)
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &rate)
        return rate
    }

    static func availableSampleRates(_ id: AudioDeviceID) -> [Double] {
        var addr = address(kAudioDevicePropertyAvailableNominalSampleRates)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ranges = [AudioValueRange](
            repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ranges) == noErr else { return [] }
        let common: [Double] = [44100, 48000, 88200, 96000, 176400, 192000]
        var rates = Set<Double>()
        for range in ranges {
            if range.mMinimum == range.mMaximum {
                rates.insert(range.mMinimum)
            } else {
                rates.formUnion(common.filter { $0 >= range.mMinimum && $0 <= range.mMaximum })
            }
        }
        return rates.sorted()
    }

    /// Sets the nominal sample rate and waits (up to 2 s) for the device to report it.
    @discardableResult
    static func setSampleRate(_ id: AudioDeviceID, _ rate: Double) -> Bool {
        guard sampleRate(id) != rate else { return true }
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var value = rate
        let status = AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Double>.size), &value)
        guard status == noErr else { return false }
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline, sampleRate(id) != rate {
            usleep(50_000)
        }
        return sampleRate(id) == rate
    }

    // MARK: Aggregate device

    /// Wraps an input and an output device in a private aggregate device clocked by the output,
    /// with drift compensation on the input. Returns nil if CoreAudio refuses or no streams appear.
    static func createAggregate(input: AudioDevice, output: AudioDevice) -> AudioDeviceID? {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "DeskHub",
            kAudioAggregateDeviceUIDKey: "\(aggregateUIDPrefix)\(getpid())-\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceMainSubDeviceKey: output.uid,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: output.uid],
                [kAudioSubDeviceUIDKey: input.uid, kAudioSubDeviceDriftCompensationKey: 1],
            ],
        ]
        var aggregate = AudioDeviceID(0)
        guard AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate) == noErr,
              aggregate != 0 else { return nil }
        // The HAL publishes the new device's streams asynchronously. Poll with a plain sleep:
        // spinning the run loop here would let timers and device notifications re-enter the caller.
        let deadline = Date().addingTimeInterval(3)
        func ready() -> Bool {
            channelCount(aggregate, kAudioDevicePropertyScopeInput) > 0
                && channelCount(aggregate, kAudioDevicePropertyScopeOutput) > 0
        }
        while Date() < deadline, !ready() {
            usleep(50_000)
        }
        guard ready() else {
            AudioHardwareDestroyAggregateDevice(aggregate)
            return nil
        }
        return aggregate
    }

    static func destroyAggregate(_ id: AudioDeviceID) {
        AudioHardwareDestroyAggregateDevice(id)
    }

    // MARK: Change notification

    /// Calls `handler` on the main thread whenever a device is added or removed.
    static func onDevicesChanged(_ handler: @escaping @Sendable () -> Void) {
        var addr = address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(systemObject, &addr, DispatchQueue.global(qos: .utility)) { _, _ in
            MainThread.run { handler() }
        }
    }
}
