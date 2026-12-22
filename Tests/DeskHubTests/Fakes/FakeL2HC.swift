import CoreAudio
import Foundation
@testable import DeskHub

/// Records what the view model asks of the Bluetooth side.
@MainActor
final class FakeL2HCLink: L2HCLink {
    var onEvent: ((L2HCLinkEvent) -> Void)?
    var openError: L2HCError?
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

    func open(address: String) async throws -> any SystemAudioSink {
        log.append("open \(address)")
        await Task.yield()
        onOpen()
        if let openError { throw openError }
        return Sink()
    }

    func handBack(address: String) async {
        log.append("hand back")
        await Task.yield()
        onHandBack()
    }

    func close() { log.append("close") }

    var codec: any HeadphoneCodec = HeadphoneCodecs.all[0]
    var quality = HeadphoneCodecs.all[0].qualities[0]
    var sampleRate: Double? = 48000
    var huawei: Set<String> = []
    func isHuawei(address: String) -> Bool { huawei.contains(address) }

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
    func route(to sink: (any SystemAudioSink)?) { self.sink = sink }
    func appSounds() -> [AudioObjectID: Bool] { sounds }
}

@MainActor
final class FakeBluetoothHeadphones: BluetoothHeadphoneService {
    var pairedHeadphones: [PairedHeadphones] = []
    var answers = true
    /// Called when headphones answer, for the audio device macOS then makes.
    var onConnect: () -> Void = {}
    private(set) var asked: [String] = []

    private(set) var disconnected: [String] = []

    func paired() -> [PairedHeadphones] { pairedHeadphones }
    func disconnect(address: String) { disconnected.append(address) }

    func connect(address: String, done: @escaping @MainActor (Bool) -> Void) {
        asked.append(address)
        if answers { onConnect() }
        done(answers)
    }
}
