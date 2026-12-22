import ClassicBluetooth
import Foundation

/// Agrees with the headphones on a stream, over the signaling channel (AVDTP).
@MainActor
final class HeadphoneSignaling {
    /// What the headphones do with the stream by themselves.
    enum Request { case start, pause, end }
    var onRequest: ((Request) -> Void)?

    /// All codecs of the headphones: that part of each endpoint's capabilities. Empty until all listed
    /// ones have answered.
    private(set) var capabilities: [[UInt8]] = []
    private(set) var stream: CodecStream?
    /// The headphones' endpoint for it; 0 without one.
    private(set) var endpoint: UInt8 = 0
    /// How long, in ms, the headphones say they take to play what they get.
    private(set) var delay: Int?
    /// Set once the channel or the stream is gone: nothing is asked or waited for any more.
    var isLost = false

    private let socket: L2CAPSocket
    private var nextLabel: UInt8 = 1
    /// The commands waiting for an answer, by label, and the answers that have come.
    private var asked: [UInt8: AVDTP.Signal] = [:]
    private var answers: [UInt8: AVDTP.Message] = [:]

    init(socket: L2CAPSocket) {
        self.socket = socket
        socket.packetHandler = { [weak self] data in
            MainActor.assumeIsolated { AVDTP.messages(in: [UInt8](data)).forEach { self?.handle($0) } }
        }
    }

    // MARK: Asking

    /// Asks the headphones for all their codecs, then sets up the wanted one at an endpoint that
    /// has it. Some have two for each codec, one of which another device may be using. `rate` is the
    /// Mac's sample rate; `settle` is awaited before the stream opens.
    func configure(_ codec: any HeadphoneCodec, rate: Double, settle: () async -> Void = {}) async throws -> CodecStream {
        guard let list = await ask(.discover, []) else {
            throw HeadphoneLinkError(message: "The headphones didn't answer.")
        }
        let sinks = AVDTP.sinks(in: list.body)
        let listed = (sinks.filter { !$0.isInUse } + sinks.filter(\.isInUse)).map(\.number)
        var found: [[UInt8]] = []
        var silent = Set(listed)
        var streams: [(endpoint: UInt8, stream: CodecStream)] = []
        for number in listed + codec.unlistedEndpoints(listed: listed).filter({ !listed.contains($0) }) {
            guard let answer = await ask(.getCapabilities, [number << 2]) else { continue }
            silent.remove(number)
            guard let offered = AVDTP.mediaCodec(in: answer.body) else { continue }
            Log.stream("headphones: endpoint \(number) " + offered.map { String(format: "%02x", $0) }.joined(separator: " "))
            found.append(offered)
            if let stream = codec.stream(for: offered, rate: rate) { streams.append((number, stream)) }
        }
        guard !found.isEmpty else { throw HeadphoneLinkError(message: "The headphones didn't tell their codecs.") }
        if silent.isEmpty { capabilities = found }
        guard !streams.isEmpty else {
            throw HeadphoneLinkError(message: "These headphones don't offer \(codec.name). Some have it turned off in their own app.",
                                     isFinal: silent.isEmpty)
        }
        // An endpoint macOS has just let go of may need a moment.
        for attempt in 0..<3 {
            if attempt > 0 { await MainThread.pause(0.5) }
            for (number, stream) in streams where await setUp(stream, at: number, settle: settle) { return stream }
        }
        throw HeadphoneLinkError(message: "The headphones refused \(codec.name).")
    }

    private func setUp(_ stream: CodecStream, at number: UInt8, settle: () async -> Void) async -> Bool {
        // Our own endpoint is number 1.
        let body = [number << 2, 1 << 2] + AVDTP.capabilities(codec: stream.configuration)
        // Asks them to report their delay, if they offer to.
        let all = await ask(.getAllCapabilities, [number << 2])
        let canReport = all.map { AVDTP.reportsDelay(in: $0.body) } ?? false
        Log.stream("headphones: delay reports \(canReport ? "offered" : "not offered")")
        var isSet = false
        if canReport { isSet = await ask(.setConfiguration, body + [AVDTP.delayReporting, 0]) != nil }
        if !isSet { isSet = await ask(.setConfiguration, body) != nil }
        guard isSet else { return false }
        self.stream = stream
        endpoint = number
        await settle()
        for attempt in 0..<3 {
            if attempt > 0 { await MainThread.pause(0.3) }
            if await askStream(.open) { return true }
        }
        _ = await askStream(.abort)
        self.stream = nil
        endpoint = 0
        return false
    }

    func start() async -> Bool { await askStream(.start) }
    func suspend() async -> Bool { await askStream(.suspend) }
    func close() async { _ = await askStream(.close) }

    private func askStream(_ signal: AVDTP.Signal) async -> Bool { await ask(signal, [endpoint << 2]) != nil }

    /// Sends a command and waits for its answer; nil if it was refused or not answered.
    private func ask(_ signal: AVDTP.Signal, _ body: [UInt8]) async -> AVDTP.Message? {
        guard !isLost else { return nil }
        let label = nextLabel
        nextLabel = nextLabel == 15 ? 1 : nextLabel + 1
        answers[label] = nil
        asked[label] = signal
        defer { asked[label] = nil }
        guard send(AVDTP.Message(label: label, kind: .command, signal: signal.rawValue, body: body)) else { return nil }
        await MainThread.wait(3) { self.answers[label] != nil || self.isLost }
        guard let answer = answers.removeValue(forKey: label), answer.kind == .accept else {
            Log.stream("headphones: \(signal) refused or not answered")
            return nil
        }
        return answer
    }

    @discardableResult
    private func send(_ message: AVDTP.Message) -> Bool { socket.send(Data(message.bytes)) }

    // MARK: Being asked

    private func handle(_ message: AVDTP.Message) {
        guard message.kind == .command else {
            // Some headphones refuse a command they were never sent before they answer the real one.
            if message.kind == .generalReject || asked[message.label]?.rawValue == message.signal {
                answers[message.label] = message
            }
            return
        }
        func reply(_ kind: AVDTP.Message.Kind, _ body: [UInt8] = []) {
            send(AVDTP.Message(label: message.label, kind: kind, signal: message.signal, body: body))
        }
        switch AVDTP.Signal(rawValue: message.signal) {
        case .discover:
            // One audio source endpoint, number 1, in use once streaming.
            reply(.accept, [1 << 2 | (endpoint != 0 ? 2 : 0), 0])
        case .getCapabilities, .getAllCapabilities:
            reply(.accept, AVDTP.capabilities(codec: stream?.configuration ?? AVDTP.commonCodec))
        case .delayReport:
            reply(.accept)
            delay = AVDTP.delay(in: message.body)
            Log.stream("headphones: the headphones report a delay of \(delay ?? -1) ms")
        case .suspend:
            reply(.accept)
            onRequest?(.pause)
        case .start:
            reply(.accept)
            onRequest?(.start)
        case .close, .abort:
            reply(.accept)
            onRequest?(.end)
        default:
            reply(.reject, [0x19])  // not supported
        }
    }
}
