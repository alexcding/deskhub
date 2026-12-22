import CoreAudio
import Foundation
@testable import DeskHub

/// Records what the view model asks of the Bluetooth side.
@MainActor
final class FakeHeadphoneLink: HeadphoneLink {
    var onEvent: ((HeadphoneLinkEvent) -> Void)?
    var openError: HeadphoneLinkError?
    /// What the headphones tell of their codecs when taken over, and their makers, by address.
    var told: [[UInt8]] = []
    var makers: [String: Int] = [:]
    private(set) var capabilities: [[UInt8]] = []
    /// As last asked for.
    private(set) var codec: (any HeadphoneCodec)?
    private(set) var quality: CodecQuality?
    /// Called at the end of `open` and `handBack`, for what happens to macOS's devices meanwhile.
    var onOpen: () -> Void = {}
    var onHandBack: () -> Void = {}
    var bitrate: Int?
    var battery: Int?
    var delay: Int?
    var lowLatency: Bool?
    var lowLatencyChoice: Bool? { didSet { if lowLatency != nil { lowLatency = lowLatencyChoice } } }
    private(set) var announced = false
    private(set) var log: [String] = []
    private(set) var volumes: [Double] = []

    final class Sink: SystemAudioSink {
        func begin(sampleRate: Double) {}
        func push(left: UnsafePointer<Float>, leftStride: Int, right: UnsafePointer<Float>, rightStride: Int, count: Int) {}
        func end() {}
    }

    func setAnnounced(_ announced: Bool) { self.announced = announced }

    func open(address: String, codec: any HeadphoneCodec, quality: CodecQuality) async throws -> any SystemAudioSink {
        log.append("open \(address)")
        (self.codec, self.quality, capabilities) = (codec, quality, [])
        await Task.yield()
        onOpen()
        capabilities = told
        if let openError { throw openError }
        return Sink()
    }

    func handBack(address: String) async {
        log.append("hand back")
        await Task.yield()
        onHandBack()
    }

    func close() { log.append("close") }

    func setQuality(_ quality: CodecQuality) { self.quality = quality }
    var sampleRate: Double? = 48000
    var bitDepth: Int? = 24
    func maker(address: String) -> Int? { makers[address] }

    var linked = false
    func isLinked(address: String) -> Bool { linked }

    func setVolume(_ volume: Double) { volumes.append(volume) }
}

@MainActor
final class FakeAudioRouter: SystemAudioRouting {
    var access = AudioCaptureAccess.granted
    var grants = true
    private(set) var sink: (any SystemAudioSink)?

    func requestAccess(_ done: @escaping @MainActor (Bool) -> Void) { done(grants) }
    var sounds: [AudioObjectID: Bool] = [:]
    var silence = TimeInterval.infinity
    private(set) var listened = 0
    func listen(for time: TimeInterval) { listened += 1 }
    /// The apps are kept silent; `sink` is only for one that plays.
    private(set) var isSilenced = false
    func route(to sink: (any SystemAudioSink)?) {
        isSilenced = sink is SilentSink
        self.sink = isSilenced ? nil : sink
    }
    func appSounds() -> [AudioObjectID: Bool] { sounds }
}

@MainActor
final class FakeBluetoothHeadphones: BluetoothHeadphoneService {
    var pairedHeadphones: [PairedHeadphones] = []
    var answers = true
    /// Never tells how a request went.
    var isSilent = false
    /// Called when headphones answer, for the audio device macOS then makes.
    var onConnect: () -> Void = {}
    private(set) var asked: [String] = []

    private(set) var disconnected: [String] = []

    func paired() -> [PairedHeadphones] { pairedHeadphones }
    func disconnect(address: String) { disconnected.append(address) }

    func connect(address: String, done: @escaping @MainActor (Bool) -> Void) {
        asked.append(address)
        if answers { onConnect() }
        if !isSilent { done(answers) }
    }
}
