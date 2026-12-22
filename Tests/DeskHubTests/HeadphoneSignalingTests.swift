import ClassicBluetooth
import Foundation
import Testing
@testable import DeskHub

/// Headphones at the other end of the signaling channel.
@MainActor
private final class FakeHeadset {
    struct Endpoint {
        let number: UInt8
        let codec: [UInt8]
        var isInUse = false
        var isListed = true
        var reportsDelay = false
        var isSilent = false
    }

    let near: L2CAPSocket
    private let far: L2CAPSocket
    var endpoints: [Endpoint]
    /// How many times to refuse a command before accepting it.
    var refusals: [AVDTP.Signal: Int] = [:]
    /// Refuses a command never sent before each answer, as a WH-1000XM4 was seen to.
    var sendsStrayRefusals = false
    /// The commands that came, and the answers to what was asked with `send`.
    private(set) var log: [String] = []
    private(set) var answers: [AVDTP.Message] = []

    init(_ endpoints: [Endpoint]) throws {
        var fds: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        near = L2CAPSocket(fd: fds[0], outMTU: 895)
        far = L2CAPSocket(fd: fds[1], outMTU: 895)
        self.endpoints = endpoints
        far.packetHandler = { [weak self] data in
            MainActor.assumeIsolated { AVDTP.messages(in: [UInt8](data)).forEach { self?.handle($0) } }
        }
    }

    func send(_ signal: AVDTP.Signal, _ body: [UInt8] = []) async {
        let count = answers.count
        far.send(Data(AVDTP.Message(label: 9, kind: .command, signal: signal.rawValue, body: body).bytes))
        await MainThread.wait(1) { self.answers.count > count }
    }

    private func handle(_ message: AVDTP.Message) {
        guard message.kind == .command, let signal = AVDTP.Signal(rawValue: message.signal) else { return answers.append(message) }
        func reply(_ kind: AVDTP.Message.Kind, _ body: [UInt8] = []) {
            far.send(Data(AVDTP.Message(label: message.label, kind: kind, signal: message.signal, body: body).bytes))
        }
        let endpoint = endpoints.first { $0.number == message.body.first.map { $0 >> 2 } }
        log.append(endpoint.map { "\(signal) \($0.number)" } ?? "\(signal)")
        if sendsStrayRefusals {
            far.send(Data(AVDTP.Message(label: message.label, kind: .reject, signal: signal == .discover ? 6 : 1, body: [0x31]).bytes))
        }
        if let left = refusals[signal], left > 0 {
            refusals[signal] = left - 1
            return reply(.reject, signal == .setConfiguration ? [7, 0x31] : [0x31])
        }
        switch signal {
        case .discover: reply(.accept, endpoints.filter(\.isListed).flatMap { [$0.number << 2 | ($0.isInUse ? 2 : 0), 8] })
        case .getCapabilities, .getAllCapabilities:
            guard let endpoint else { return reply(.reject, [0x12]) }
            guard !endpoint.isSilent else { return }
            let canReport = endpoint.reportsDelay && signal == .getAllCapabilities
            reply(.accept, AVDTP.capabilities(codec: endpoint.codec) + (canReport ? [8, 0] : []))
        default: reply(.accept)
        }
    }
}

/// The negotiation, with headphones that behave as real ones have been seen to.
@MainActor
@Suite("Headphone signaling")
struct HeadphoneSignalingTests {
    private let sbc: [UInt8] = [0, 0, 0x3F, 0xFF, 2, 53], ldac: [UInt8] = [0, 0xFF, 0x2D, 1, 0, 0, 0xAA, 0, 0x3C, 7]
    private let l2hc: [UInt8] = [0, 0xFF, 0x7D, 2, 0, 0, 0x37, 0x4C, 2, 0x14, 1, 0x60]

    @Test func setsUpTheCodecAskedFor() async throws {
        let headset = try FakeHeadset([.init(number: 1, codec: sbc), .init(number: 3, codec: ldac)])
        let signaling = HeadphoneSignaling(socket: headset.near)
        var isSettled = false
        let stream = try await signaling.configure(LDACCodec(), rate: 96000) {
            #expect(headset.log.last == "setConfiguration 3")
            isSettled = true
        }
        #expect(stream.sampleRate == 96000 && signaling.stream == stream && signaling.endpoint == 3 && isSettled)
        #expect(signaling.capabilities == [sbc, ldac])
        #expect(await signaling.start())
        #expect(headset.log == ["discover", "getCapabilities 1", "getCapabilities 3", "getAllCapabilities 3",
                                "setConfiguration 3", "open 3", "start 3"])
    }

    @Test func findsHuaweisHiddenEndpoint() async throws {
        let headset = try FakeHeadset([.init(number: 1, codec: sbc), .init(number: 25, codec: l2hc, isListed: false)])
        let signaling = HeadphoneSignaling(socket: headset.near)
        #expect(try await signaling.configure(L2HCCodec(), rate: 44100).sampleRate == 48000)
        #expect(signaling.endpoint == 25)
    }

    /// Multipoint headphones have two endpoints for each codec.
    @Test func prefersAnEndpointNoOtherDeviceUses() async throws {
        let headset = try FakeHeadset([.init(number: 3, codec: ldac, isInUse: true), .init(number: 6, codec: ldac)])
        let signaling = HeadphoneSignaling(socket: headset.near)
        _ = try await signaling.configure(LDACCodec(), rate: 48000)
        #expect(signaling.endpoint == 6)
    }

    @Test func takesTheOtherEndpointIfOneIsRefused() async throws {
        let headset = try FakeHeadset([.init(number: 3, codec: ldac), .init(number: 6, codec: ldac)])
        headset.refusals = [.setConfiguration: 1]
        let signaling = HeadphoneSignaling(socket: headset.near)
        _ = try await signaling.configure(LDACCodec(), rate: 48000)
        #expect(signaling.endpoint == 6)
    }

    @Test func asksAgainWhileTheyAreNotReady() async throws {
        let headset = try FakeHeadset([.init(number: 1, codec: sbc)])
        headset.refusals = [.setConfiguration: 1, .open: 2]
        headset.sendsStrayRefusals = true
        let signaling = HeadphoneSignaling(socket: headset.near)
        _ = try await signaling.configure(SBCCodec(), rate: 48000)
        #expect(headset.log.filter { $0 == "setConfiguration 1" }.count == 2)
        #expect(headset.log.filter { $0 == "open 1" }.count == 3)
        #expect(await signaling.start())
    }

    @Test func givesUpOnHeadphonesThatKeepRefusing() async throws {
        let headset = try FakeHeadset([.init(number: 1, codec: sbc)])
        headset.refusals = [.open: 100]
        let signaling = HeadphoneSignaling(socket: headset.near)
        await #expect(throws: HeadphoneLinkError(message: "The headphones refused SBC XQ.")) {
            try await signaling.configure(SBCCodec(), rate: 48000)
        }
        #expect(headset.log.last == "abort 1" && signaling.stream == nil && signaling.endpoint == 0)
    }

    @Test func tellsWhatIsMissing() async throws {
        let headset = try FakeHeadset([.init(number: 1, codec: sbc)])
        let signaling = HeadphoneSignaling(socket: headset.near)
        await #expect(throws: HeadphoneLinkError(
            message: "These headphones don't offer LDAC. Some have it turned off in their own app.", isFinal: true)) {
            try await signaling.configure(LDACCodec(), rate: 48000)
        }
        #expect(signaling.capabilities == [sbc])  // still worth knowing
    }

    /// One that didn't answer may be the one with the codec.
    @Test func isNotSureWhenAnEndpointStaysSilent() async throws {
        let headset = try FakeHeadset([.init(number: 1, codec: sbc), .init(number: 3, codec: ldac, isSilent: true)])
        let signaling = HeadphoneSignaling(socket: headset.near)
        let error = await #expect(throws: HeadphoneLinkError.self) { try await signaling.configure(LDACCodec(), rate: 48000) }
        #expect(error?.isFinal == false && signaling.capabilities.isEmpty)
    }

    @Test func answersWhatTheHeadphonesAsk() async throws {
        let headset = try FakeHeadset([.init(number: 1, codec: sbc, reportsDelay: true)])
        let signaling = HeadphoneSignaling(socket: headset.near)
        var requests: [HeadphoneSignaling.Request] = []
        signaling.onRequest = { requests.append($0) }
        await headset.send(.discover)
        await headset.send(.getCapabilities, [4])
        let stream = try await signaling.configure(SBCCodec(), rate: 48000)
        await headset.send(.discover)
        await headset.send(.getAllCapabilities, [4])
        await headset.send(.delayReport, [4, 0x05, 0xDC])
        #expect(signaling.delay == 150)
        for signal in [AVDTP.Signal.suspend, .start, .close] { await headset.send(signal, [4]) }
        #expect(requests == [.pause, .start, .end])
        await headset.send(.reconfigure, [4])
        #expect(headset.answers.map(\.kind) == Array(repeating: .accept, count: 8) + [.reject])
        #expect(headset.answers[0].body == [4, 0] && headset.answers[2].body == [6, 0])
        #expect(AVDTP.mediaCodec(in: headset.answers[1].body) == AVDTP.commonCodec)
        #expect(AVDTP.mediaCodec(in: headset.answers[3].body) == stream.configuration)
    }

    @Test func stopsWaitingOnceTheHeadphonesAreGone() async throws {
        let headset = try FakeHeadset([.init(number: 1, codec: sbc, isSilent: true)])
        let signaling = HeadphoneSignaling(socket: headset.near)
        let start = Date()
        Task { signaling.isLost = true }
        await #expect(throws: HeadphoneLinkError.self) { try await signaling.configure(SBCCodec(), rate: 48000) }
        #expect(Date().timeIntervalSince(start) < 1)
    }
}
