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

/// A device's sample size, as Audio MIDI Setup shows it: "24-bit", "32-bit float".
struct AudioBitDepth: Hashable, Comparable {
    let bits: Int
    let isFloat: Bool

    var name: String { isFloat ? "\(bits)-bit float" : "\(bits)-bit" }

    /// Integer before float at the same size.
    static func < (lhs: AudioBitDepth, rhs: AudioBitDepth) -> Bool {
        (lhs.bits, lhs.isFloat ? 1 : 0) < (rhs.bits, rhs.isFloat ? 1 : 0)
    }
}

extension AudioBitDepth {
    init(_ format: AudioStreamBasicDescription) {
        self.init(bits: Int(format.mBitsPerChannel), isFloat: format.mFormatFlags & kAudioFormatFlagIsFloat != 0)
    }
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

    /// Asks the device for a new nominal sample rate without waiting for it to switch.
    @discardableResult
    static func requestSampleRate(_ id: AudioDeviceID, _ rate: Double) -> Bool {
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var value = rate
        return AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Double>.size), &value) == noErr
    }

    /// Sets the nominal sample rate and waits (up to 2 s) for the device to report it.
    @discardableResult
    static func setSampleRate(_ id: AudioDeviceID, _ rate: Double) -> Bool {
        guard sampleRate(id) != rate else { return true }
        guard requestSampleRate(id, rate) else { return false }
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline, sampleRate(id) != rate {
            usleep(50_000)
        }
        return sampleRate(id) == rate
    }

    // MARK: Bit depth

    /// The device's streams on one side; most devices have one.
    private static func streams(_ id: AudioDeviceID, input: Bool) -> [AudioStreamID] {
        var addr = address(kAudioDevicePropertyStreams, scope(input: input))
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    /// The format the hardware runs at (not the float format apps are given).
    private static func physicalFormat(_ stream: AudioStreamID) -> AudioStreamBasicDescription? {
        var addr = address(kAudioStreamPropertyPhysicalFormat)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(stream, &addr, 0, nil, &size, &format) == noErr,
              format.mFormatID == kAudioFormatLinearPCM else { return nil }
        return format
    }

    /// The PCM formats a stream offers with its current channel count at its current sample rate.
    private static func formatsAtCurrentRate(_ stream: AudioStreamID) -> [AudioStreamBasicDescription] {
        guard let current = physicalFormat(stream) else { return [] }
        var addr = address(kAudioStreamPropertyAvailablePhysicalFormats)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(stream, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ranges = [AudioStreamRangedDescription](
            repeating: AudioStreamRangedDescription(),
            count: Int(size) / MemoryLayout<AudioStreamRangedDescription>.size)
        guard AudioObjectGetPropertyData(stream, &addr, 0, nil, &size, &ranges) == noErr else { return [] }
        let rate = current.mSampleRate
        return ranges.filter { range in
            range.mFormat.mFormatID == kAudioFormatLinearPCM
                && range.mFormat.mChannelsPerFrame == current.mChannelsPerFrame
                && rate >= range.mSampleRateRange.mMinimum - 0.5
                && rate <= range.mSampleRateRange.mMaximum + 0.5
        }.map { range in
            var format = range.mFormat
            format.mSampleRate = rate
            return format
        }
    }

    /// The bit depth of the device's first stream on one side, or nil if it isn't PCM.
    static func bitDepth(_ id: AudioDeviceID, input: Bool) -> AudioBitDepth? {
        streams(id, input: input).first.flatMap(physicalFormat).map(AudioBitDepth.init)
    }

    /// The bit depths the device's first stream offers at its current sample rate.
    static func availableBitDepths(_ id: AudioDeviceID, input: Bool) -> [AudioBitDepth] {
        guard let stream = streams(id, input: input).first else { return [] }
        return Set(formatsAtCurrentRate(stream).map(AudioBitDepth.init)).sorted()
    }

    /// Switches every stream on that side that offers the bit depth, keeping its sample rate
    /// and channel count. Returns whether any stream took it.
    @discardableResult
    static func setBitDepth(_ id: AudioDeviceID, input: Bool, to depth: AudioBitDepth) -> Bool {
        var changed = false
        for stream in streams(id, input: input) {
            // Packed formats first: a 24-bit sample in 3 bytes rather than in a 4-byte container.
            let matches = formatsAtCurrentRate(stream).filter { AudioBitDepth($0) == depth }
            guard var format = matches.first(where: { $0.mFormatFlags & kAudioFormatFlagIsPacked != 0 })
                ?? matches.first else { continue }
            var addr = address(kAudioStreamPropertyPhysicalFormat)
            let status = AudioObjectSetPropertyData(
                stream, &addr, 0, nil, UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &format)
            changed = changed || status == noErr
        }
        return changed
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
        return makeAggregate(description)
    }

    /// A private aggregate device that plays to `output` and takes the given process taps as
    /// its input streams, after any input streams `output` has of its own. Each tap is
    /// drift-compensated to the output's clock. Without an `output` it only listens.
    static func createTapAggregate(output: AudioDevice?, tapUIDs: [String]) -> AudioDeviceID? {
        var description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "DeskHub App Volume",
            kAudioAggregateDeviceUIDKey: "\(aggregateUIDPrefix)\(getpid())-\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceTapListKey: tapUIDs.map {
                [kAudioSubTapUIDKey: $0, kAudioSubTapDriftCompensationKey: 1]
            },
            kAudioAggregateDeviceTapAutoStartKey: 1,
        ]
        if let output {
            description[kAudioAggregateDeviceMainSubDeviceKey] = output.uid
            description[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: output.uid]]
        }
        return makeAggregate(description, hasOutput: output != nil)
    }

    /// Creates the aggregate device and waits (up to 3 s) for its input and output streams.
    private static func makeAggregate(_ description: [String: Any], hasOutput: Bool = true) -> AudioDeviceID? {
        var aggregate = AudioDeviceID(0)
        guard AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate) == noErr,
              aggregate != 0 else { return nil }
        // The HAL publishes the new device's streams asynchronously. Poll with a plain sleep:
        // spinning the run loop here would let timers and device notifications re-enter the caller.
        let deadline = Date().addingTimeInterval(3)
        func ready() -> Bool {
            channelCount(aggregate, kAudioDevicePropertyScopeInput) > 0
                && (!hasOutput || channelCount(aggregate, kAudioDevicePropertyScopeOutput) > 0)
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

    /// Tells the device that this IO proc reads only its last `count` input streams, so the
    /// HAL leaves the others (a sub-device's microphone) closed.
    static func useOnlyLastInputStreams(_ id: AudioDeviceID, ioProc: AudioDeviceIOProcID, count: Int) {
        var addr = address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr,
              let flagsOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn),
              Int(size) > flagsOffset else { return }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: Int(size))
        let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        usage.pointee.mIOProc = unsafeBitCast(ioProc, to: UnsafeMutableRawPointer.self)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return }
        let streams = Int(usage.pointee.mNumberStreams)
        let flags = (raw + flagsOffset).assumingMemoryBound(to: UInt32.self)
        for index in 0..<streams {
            flags[index] = index >= streams - count ? 1 : 0
        }
        AudioObjectSetPropertyData(id, &addr, 0, nil, size, raw)
    }

    // MARK: Change notification

    /// Calls `handler` on the main thread when the device's volume or mute changes on one side,
    /// whoever changed it (the volume keys, another app, DeskHub). Listens for as long as the
    /// returned object lives; nil if the device has neither property to listen to (yet).
    static func observeVolume(
        _ id: AudioDeviceID, input: Bool, _ handler: @escaping @MainActor @Sendable () -> Void
    ) -> AnyObject? {
        let listener = AudioPropertyListener(id: id, addresses: [
            address(virtualMainVolume, scope(input: input)), address(kAudioDevicePropertyMute, scope(input: input)),
        ], handler: handler)
        return listener.isListening ? listener : nil
    }

    /// Calls `handler` on the main thread whenever a device is added or removed.
    static func onDevicesChanged(_ handler: @escaping @Sendable () -> Void) {
        onSystemChange(kAudioHardwarePropertyDevices, handler)
    }

    /// Calls `handler` on the main thread whenever the system object's property changes.
    static func onSystemChange(
        _ selector: AudioObjectPropertySelector, _ handler: @escaping @MainActor @Sendable () -> Void
    ) {
        var addr = address(selector)
        AudioObjectAddPropertyListenerBlock(systemObject, &addr, DispatchQueue.global(qos: .utility)) { _, _ in
            MainThread.run { handler() }
        }
    }

    /// Calls `handler` on the main thread when an object's global property changes, for as long
    /// as the returned object lives; nil if the object doesn't have the property.
    static func observe(
        _ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
        _ handler: @escaping @MainActor @Sendable () -> Void
    ) -> AnyObject? {
        let listener = AudioPropertyListener(id: id, addresses: [address(selector)], handler: handler)
        return listener.isListening ? listener : nil
    }
}

/// CoreAudio property listeners on one object, removed when this object goes away.
private final class AudioPropertyListener: @unchecked Sendable {
    private let id: AudioObjectID
    private let addresses: [AudioObjectPropertyAddress]
    private let queue = DispatchQueue(label: "DeskHub.property-listener", qos: .userInitiated)
    private let block: AudioObjectPropertyListenerBlock
    var isListening: Bool { !addresses.isEmpty }

    init(id: AudioObjectID, addresses: [AudioObjectPropertyAddress],
         handler: @escaping @MainActor @Sendable () -> Void) {
        self.id = id
        self.block = { _, _ in MainThread.run(handler) }
        var listened: [AudioObjectPropertyAddress] = []
        for var address in addresses where AudioObjectHasProperty(id, &address) {
            if AudioObjectAddPropertyListenerBlock(id, &address, queue, block) == noErr { listened.append(address) }
        }
        self.addresses = listened
    }

    deinit {
        for var address in addresses {
            AudioObjectRemovePropertyListenerBlock(id, &address, queue, block)
        }
    }
}
