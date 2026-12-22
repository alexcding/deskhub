import ClassicBluetooth
import Foundation
import IOBluetooth

enum HeadphoneLinkEvent: Equatable {
    /// The headphones went away, or closed the stream.
    case lost
    /// The headphones' volume (0...1) was changed on them, or first became known.
    case volume(Double)
    case button(HeadphoneButton)
}

enum HeadphoneButton: Equatable {
    case play, pause, next, previous
}

struct HeadphoneLinkError: Error, Equatable {
    let message: String
    /// Trying again would end the same way.
    var isFinal = false
}

/// The Bluetooth side of playing to headphones, as `HeadphoneStreamViewModel` needs it.
/// `BluetoothHeadphoneLink` is the live one.
@MainActor
protocol HeadphoneLink: AnyObject {
    var onEvent: ((HeadphoneLinkEvent) -> Void)? { get set }
    /// Announces this Mac to Huawei headphones as one that has L2HC. Kept up while that is in use.
    func setAnnounced(_ announced: Bool)
    /// Takes over headphones that are connected to this Mac and starts a stream. On failure nothing
    /// is left open, but macOS doesn't have the headphones' audio either.
    func open(address: String, codec: any HeadphoneCodec, quality: CodecQuality) async throws -> any SystemAudioSink
    /// All codecs of the headphones, as told at the last `open`: that part of each endpoint's
    /// capabilities. Empty if it didn't get that far.
    var capabilities: [[UInt8]] { get }
    /// Ends the stream, if there is one, and connects the headphones to macOS as usual.
    func handBack(address: String) async
    /// Drops what is left of a stream whose headphones have gone.
    func close()
    /// The Bluetooth number of the headphones' maker; nil if they don't tell.
    func maker(address: String) -> Int?
    /// Whether the headphones still have a Bluetooth link to this Mac, with or without sound.
    func isLinked(address: String) -> Bool
    func setVolume(_ volume: Double)
    /// The stream's current bitrate in kbps, and the headphones' battery (0...100), if known.
    var bitrate: Int? { get }
    var battery: Int? { get }
    /// How long, in ms, the headphones say they take to play what they get; nil if they don't.
    var delay: Int? { get }
    /// The headphones' own low latency mode; nil if they haven't told.
    var lowLatency: Bool? { get }
    /// The user's choice, set again whenever a stream starts with the headphones in the other
    /// mode; nil leaves the mode as it is.
    var lowLatencyChoice: Bool? { get set }
    /// Changes the bitrate of the stream.
    func setQuality(_ quality: CodecQuality)
    /// The stream's; nil without one.
    var sampleRate: Double? { get }
    var bitDepth: Int? { get }
}

/// Plays to headphones over the Mac's own Bluetooth with codecs macOS doesn't have. The connection
/// is taken from macOS: a forced disconnect ends its audio but leaves the radio link up for about
/// two seconds, in which DeskHub opens channels of its own. The remote control and call channels
/// are held too, or macOS takes the headphones back seconds later.
///
/// The channels come from bluetoothd's private interface (`ClassicSession`), which a macOS
/// update may change.
@MainActor
final class BluetoothHeadphoneLink: HeadphoneLink {
    var onEvent: ((HeadphoneLinkEvent) -> Void)?

    private static let audioPSM: UInt16 = 0x19
    private static let controlPSM: UInt16 = 0x17
    private static let handsFreeService: UInt16 = 0x111E

    private var record: IOBluetoothSDPServiceRecord?
    /// The maker's Bluetooth number, by address.
    private var makers: [String: Int] = [:]
    private var sessions: [ClassicSession] = []
    /// For asking about links, also while there is no stream.
    private var observer: ClassicSession?
    private var device: UUID?
    private var signalingSocket: L2CAPSocket?
    private var signaling: HeadphoneSignaling?
    private var media: L2CAPSocket?
    private var remote: AvrcpController?
    private var handsFree: HandsfreeGateway?
    private var sender: HeadphoneSender?
    /// The channels opened, to close them again.
    private var opened: [(session: ClassicSession, psm: UInt16)] = []
    private var openedHandsFree: (session: ClassicSession, channel: UInt8)?

    private(set) var capabilities: [[UInt8]] = []
    /// Set once the headphones have closed the stream or the signaling channel.
    private var isLost = false
    private var isStreaming = false
    private var wantsStreaming = false
    private var streamTask: Task<Void, Never>?
    /// Set while the headphones have paused a stream that should run.
    private var restartTimer: Timer?
    /// How long after a takeover to set up the stream.
    private static let quietTime = 1.8
    /// The waits before asking them to go on.
    private static let restartDelays: [Double] = [2, 5, 10]
    /// Whether the last `open` got as far as having the headphones: if they are gone after that,
    /// they left, and weren't merely disconnected from macOS by the takeover.
    private var hadHeadphones = false
    var delay: Int? { signaling?.delay }
    private(set) var lowLatency: Bool?
    var lowLatencyChoice: Bool? {
        didSet {
            guard let lowLatencyChoice, lowLatency != nil, lowLatency != lowLatencyChoice else { return }
            lowLatency = lowLatencyChoice  // until they answer
            updateLowLatency()
        }
    }
    var sampleRate: Double? { signaling?.stream?.sampleRate }
    var bitDepth: Int? { signaling?.stream?.bitDepth }
    private var settingsTask: Task<Void, Never>?
    /// The volume to send next; a slider drag sets it faster than the headphones answer.
    private var pendingVolume: Double?
    private var volumeTimer: Timer?
    /// A volume applied here because the headphones hadn't yet said they take volume commands.
    private var unsentVolume: Double?

    // MARK: HeadphoneLink

    func setAnnounced(_ announced: Bool) {
        if !announced {
            record?.remove()
            record = nil
        } else if record == nil {
            record = IOBluetoothSDPServiceRecord.publishedServiceRecord(with: [
                "0001 - ServiceClassIDList": [IOBluetoothSDPUUID(uuid16: 0xFE35)!],
                "0005 - BrowseGroupList": [IOBluetoothSDPUUID(uuid16: 0x1002)!],
                "0100 - ServiceName": "DeskHub",
                "FFFF - Vendor": ["DataElementSize": 1, "DataElementType": 1, "DataElementValue": 1],
            ])
            if record == nil { Log.stream("headphones: could not publish the service record") }
        }
    }

    func open(address: String, codec: any HeadphoneCodec, quality: CodecQuality) async throws -> any SystemAudioSink {
        close()
        hadHeadphones = false
        capabilities = []
        // Again each time, in case bluetoothd was restarted.
        observer?.invalidate()
        observer = ClassicSession(label: "DeskHub")
        do {
            return try await connect(address: address, codec: codec, quality: quality)
        } catch {
            close()
            throw error
        }
    }

    private func connect(address: String, codec: any HeadphoneCodec, quality: CodecQuality) async throws -> any SystemAudioSink {
        guard let bluetooth = IOBluetoothDevice(addressString: address) else {
            throw HeadphoneLinkError(message: "The headphones aren't paired with this Mac.")
        }
        // bluetoothd allows one channel at a time per session and device.
        sessions = (0..<8).map { _ in ClassicSession(label: "DeskHub") }
        guard await MainThread.wait(5, until: { self.sessions.allSatisfy(\.ready) }) else {
            throw HeadphoneLinkError(message: "Bluetooth didn't answer. Check that DeskHub may use Bluetooth in Privacy & Security.")
        }
        guard let device = sessions[0].lookupAddress(address.replacingOccurrences(of: "-", with: ":")) else {
            throw HeadphoneLinkError(message: "Bluetooth doesn't know the headphones.")
        }
        self.device = device

        sessions[0].cancelConnection(device)
        await MainThread.wait(0.8) { !Self.macOSHasAudio(address) }
        if codec.needsHuaweiHandshake {
            for message in HuaweiHandshake.opening {
                Self.echo(message, to: bluetooth)
                await MainThread.pause(0.1)
            }
            await MainThread.pause(0.2)
        }

        guard let socket = await openChannel(Self.audioPSM, on: Array(sessions[0..<3]), within: 6) else {
            throw HeadphoneLinkError(message: "macOS didn't let go of the headphones.")
        }
        let takenOver = Date()
        let signaling = HeadphoneSignaling(socket: socket)
        signalingSocket = socket
        self.signaling = signaling
        hadHeadphones = true
        signaling.onRequest = { [weak self] in self?.handle($0) }
        socket.closedHandler = { [weak self] in MainActor.assumeIsolated { self?.lose("signaling channel closed") } }

        // The remote control channel has to come before the media channel.
        if let channel = await openChannel(Self.controlPSM, on: [sessions[3]], within: 1.5) {
            startRemote(channel)
        } else {
            Log.stream("headphones: no remote control channel")
        }
        await openHandsFree(on: sessions[4], address: address)

        if codec.needsHuaweiHandshake {
            Self.echo(HuaweiHandshake.profile, to: bluetooth)
            await MainThread.pause(0.2)
        } else {
            // macOS may still be asking for channels of its own, and some headphones give up a stream
            // that is set up meanwhile.
            await MainThread.pause(max(0, Self.quietTime + takenOver.timeIntervalSinceNow))
        }
        defer { capabilities = signaling.capabilities }
        let rate = AudioSystem.defaultDevice(input: false).map { AudioSystem.sampleRate($0.id) } ?? 48000
        let stream = try await signaling.configure(codec, rate: rate) {
            // Some take any channel that opens after this for the audio channel.
            await MainThread.wait(1.5) { !self.sessions.contains { $0.openInFlight || $0.rfcommInFlight } }
        }
        guard let media = await openChannel(Self.audioPSM, on: Array(sessions[5..<7]), within: 3) else {
            throw HeadphoneLinkError(message: "The headphones didn't open the audio channel.")
        }
        self.media = media
        media.closedHandler = { [weak self] in MainActor.assumeIsolated { self?.lose("media channel closed") } }
        guard let encoder = codec.makeEncoder(for: stream, mtu: Int(media.outMTU)) else {
            throw HeadphoneLinkError(
                message: "\(codec.name) doesn't work with these headphones (packets of \(media.outMTU) bytes).", isFinal: true)
        }
        let sender = HeadphoneSender(socket: media, encoder: encoder, sampleRate: stream.sampleRate, quality: quality)
        self.sender = sender
        sender.onFlowChange = { [weak self] in self?.setFlowing($0) }
        guard await signaling.start() else {
            throw HeadphoneLinkError(message: "The headphones didn't start playing.")
        }
        guard !isLost else { throw HeadphoneLinkError(message: "The headphones closed the connection.") }
        isStreaming = true
        wantsStreaming = true
        sender.setOpen(true)
        Log.stream("headphones: streaming \(codec.name) at \(Int(stream.sampleRate)) Hz, endpoint \(signaling.endpoint), MTU \(media.outMTU), "
            + "remote \(remote != nil), hands-free \(handsFree != nil), link \(linkState(address))")
        let traits = HeadphoneTraits(name: bluetooth.name ?? "", maker: maker(address: address), capabilities: nil)
        if traits.isHuawei { updateLowLatency() }
        logRate(of: sender)
        return sender
    }

    func handBack(address: String) async {
        if let signaling, !isLost {
            if isStreaming { _ = await signaling.suspend() }
            await signaling.close()
        }
        let owner = sessions.first ?? ClassicSession(label: "DeskHub")
        closeChannels()
        guard await MainThread.wait(3, until: { owner.ready }),
              let device = owner.lookupAddress(address.replacingOccurrences(of: "-", with: ":")) else { return close() }
        await MainThread.pause(0.3)
        // The takeover may have failed before macOS let go of them.
        guard !Self.macOSHasAudio(address) else { return close() }
        func hasLink() -> Bool {
            isConnected(address) || owner.linkState(forAddress: address.replacingOccurrences(of: "-", with: ":")) != 0
        }
        // Headphones that have left are not called back. If the takeover itself cut them off, they
        // are called once.
        let tries = hasLink() ? 2 : hadHeadphones ? 0 : 1
        guard tries > 0 else {
            Log.stream("headphones: the headphones have left")
            return close()
        }
        for attempt in 0..<tries where !Self.macOSHasAudio(address) {
            // macOS connects its audio only when a link comes up, so drop the one there is, each time:
            // it may have come up without audio. The headphones get longer the second time. More tries
            // are up to the caller: apps are silent meanwhile, and quitting waits for this.
            owner.cancelConnection(device)
            await MainThread.wait(6) { !hasLink() }
            await MainThread.pause(Double(attempt))
            owner.connectDevice(device)
            await MainThread.wait(attempt == 0 ? 6 : 8) { Self.macOSHasAudio(address) }
        }
        // Else the request stays, and gets them whenever they turn up.
        if !Self.macOSHasAudio(address), !hasLink() { owner.cancelConnection(device) }
        Log.stream("headphones: handed back to macOS, audio \(Self.macOSHasAudio(address) ? "there" : "missing")")
        close()
    }

    func close() {
        closeChannels()
        sessions.forEach { $0.invalidate() }
        sessions = []
        device = nil
    }

    /// IOBluetooth may take headphones for connected for seconds after they have gone; bluetoothd knows,
    /// if it answers.
    func isLinked(address: String) -> Bool { isConnected(address) && linkState(address) != 0 }

    private func isConnected(_ address: String) -> Bool {
        IOBluetoothDevice(addressString: address)?.isConnected() ?? false
    }

    /// bluetoothd's own state: 0 without a link, 2 with one, -1 if not known.
    private func linkState(_ address: String) -> Int64 {
        guard let observer, observer.ready else { return -1 }
        return observer.linkState(forAddress: address.replacingOccurrences(of: "-", with: ":"))
    }

    func maker(address: String) -> Int? {
        if let known = makers[address] { return known }
        // From what macOS remembers of the headphones: their device information record.
        let record = IOBluetoothDevice(addressString: address)?.getServiceRecord(for: IOBluetoothSDPUUID(uuid16: 0x1200))
        let maker = record?.getAttributeDataElement(0x0201)?.getNumberValue()?.intValue
        makers[address] = maker
        return maker
    }

    func setQuality(_ quality: CodecQuality) { sender?.setQuality(quality) }

    private func closeChannels() {
        streamTask?.cancel()
        streamTask = nil
        restartTimer?.invalidate()
        restartTimer = nil
        sender?.onFlowChange = nil
        sender?.stop()
        sender = nil
        media?.closedHandler = nil
        media?.close()
        media = nil
        remote?.closedHandler = nil
        remote?.close()
        remote = nil
        handsFree?.closedHandler = nil
        handsFree?.close()
        handsFree = nil
        signaling?.isLost = true  // for whoever still waits for an answer
        signaling = nil
        signalingSocket?.closedHandler = nil
        signalingSocket?.close()
        signalingSocket = nil
        if let device {
            opened.reversed().forEach { $0.session.closeChannel(device, psm: $0.psm) }
            if let openedHandsFree { openedHandsFree.session.closeRFCOMM(device, channel: openedHandsFree.channel) }
        }
        opened = []
        openedHandsFree = nil
        isLost = false
        isStreaming = false
        wantsStreaming = false
        lowLatency = nil
        volumeTimer?.invalidate()
        volumeTimer = nil
        pendingVolume = nil
        unsentVolume = nil
    }

    func setVolume(_ volume: Double) {
        guard remote?.absoluteVolumeSupported == true else {
            // A square curve, so the slider's middle sounds about half as loud.
            sender?.gain.set(Float(volume * volume))
            unsentVolume = volume
            return
        }
        if unsentVolume == nil { sender?.gain.set(1) } else { unsentVolume = volume }
        pendingVolume = volume
        guard volumeTimer == nil else { return }
        sendPendingVolume()
    }

    private func sendPendingVolume() {
        volumeTimer = nil
        guard let volume = pendingVolume else { return }
        pendingVolume = nil
        remote?.setAbsoluteVolume(Int32((volume * 127).rounded()))
        volumeTimer = MainThread.run(after: 0.08) { [weak self] in self?.sendPendingVolume() }
    }

    var bitrate: Int? {
        guard let kbps = sender?.kbps.load(ordering: .relaxed), kbps > 0 else { return nil }
        return kbps
    }

    var battery: Int? {
        guard let percent = handsFree?.batteryPercent, percent >= 0 else { return nil }
        return Int(percent)
    }

    // MARK: Channels

    /// Asks for a channel, again and again if refused, one request at a time.
    private func openChannel(_ psm: UInt16, on sessions: [ClassicSession], within seconds: Double) async -> L2CAPSocket? {
        guard let device else { return nil }
        let deadline = Date().addingTimeInterval(seconds)
        var attempt = 0
        while Date() < deadline {
            let session = sessions[attempt % sessions.count]
            attempt += 1
            guard !session.openInFlight else {
                await MainThread.pause(0.04)
                continue
            }
            let request = ChannelRequest()
            session.openChannel(device, psm: psm) { result, _, mtu, descriptor in
                MainActor.assumeIsolated {
                    if result == 0, request.isAbandoned {
                        Darwin.close(descriptor)
                        session.closeChannel(device, psm: psm)
                    } else {
                        request.answer = (result, mtu, descriptor)
                    }
                }
            }
            await MainThread.wait(min(2, max(0.1, deadline.timeIntervalSinceNow))) { request.answer != nil }
            if let answer = request.answer, answer.result == 0 {
                opened.append((session, psm))
                return L2CAPSocket(fd: answer.descriptor, outMTU: answer.mtu)
            }
            if request.answer == nil { request.isAbandoned = true }
            await MainThread.pause(0.04)
        }
        return nil
    }

    private final class ChannelRequest {
        var answer: (result: Int32, mtu: UInt16, descriptor: Int32)?
        /// Given up on: a channel that still arrives is closed at once.
        var isAbandoned = false
    }

    private func startRemote(_ socket: L2CAPSocket) {
        guard let remote = AvrcpController(socket: socket) as AvrcpController? else { return }
        self.remote = remote
        remote.logHandler = { Log.stream("headphones: \($0)") }
        remote.volumeHandler = { [weak self] value in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let wanted = self.unsentVolume {
                    // They answered late. They may be set to loud, so our volume goes first, and
                    // the sound stays turned down here until they have had time to follow.
                    self.setVolume(wanted)
                    self.unsentVolume = nil
                    MainThread.run(after: 0.3) { [weak self] in
                        if self?.unsentVolume == nil { self?.sender?.gain.set(1) }
                    }
                    return
                }
                self.sender?.gain.set(1)
                self.onEvent?(.volume(Double(value) / 127))
            }
        }
        remote.operationHandler = { [weak self] operation in
            MainActor.assumeIsolated {
                let button: HeadphoneButton
                switch operation {
                case .play: button = .play
                case .pause, .stop: button = .pause
                case .forward: button = .next
                case .backward: button = .previous
                default: return
                }
                self?.onEvent?(.button(button))
                self?.updateStream()  // they may have paused the stream themselves
            }
        }
        remote.closedHandler = { [weak self] in
            MainActor.assumeIsolated {
                Log.stream("headphones: remote control channel closed")
                self?.remote = nil
            }
        }
        remote.start()
    }

    /// Holds the call channel, so macOS doesn't connect it. The headphones' microphone can't be
    /// used meanwhile.
    private func openHandsFree(on session: ClassicSession, address: String) async {
        let channel = session.rfcommChannel(forService: Self.handsFreeService,
                                            address: address.replacingOccurrences(of: "-", with: ":"))
        guard channel != 0 else { return Log.stream("headphones: no hands-free service listed") }
        guard let socket = await openSerialChannel(channel, on: session) else {
            return Log.stream("headphones: no hands-free channel")
        }
        openedHandsFree = (session, channel)
        let gateway = HandsfreeGateway(socket: socket)
        gateway.logHandler = { Log.stream("headphones: \($0)") }
        gateway.closedHandler = { [weak self] in
            MainActor.assumeIsolated {
                Log.stream("headphones: hands-free channel closed")
                self?.handsFree = nil
            }
        }
        handsFree = gateway
    }

    private func openSerialChannel(_ channel: UInt8, on session: ClassicSession) async -> L2CAPSocket? {
        guard let device else { return nil }
        for _ in 0..<4 {
            let request = ChannelRequest()
            session.openRFCOMM(device, channel: channel) { result, mtu, _, descriptor in
                MainActor.assumeIsolated {
                    if result == 0, request.isAbandoned {
                        Darwin.close(descriptor)
                        session.closeRFCOMM(device, channel: channel)
                    } else {
                        request.answer = (result, mtu, descriptor)
                    }
                }
            }
            await MainThread.wait(1.5) { request.answer != nil }
            if let answer = request.answer, answer.result == 0 {
                return L2CAPSocket(fd: answer.descriptor, outMTU: answer.mtu)
            }
            guard request.answer != nil else {
                request.isAbandoned = true
                return nil
            }
            await MainThread.pause(0.15)
        }
        return nil
    }

    // MARK: Low latency

    /// Reads the headphones' low latency mode, and changes it if the user chose the other. The
    /// serial channel is open only meanwhile. One at a time.
    private func updateLowLatency() {
        guard let session = sessions.last, let device else { return }
        let previous = settingsTask
        settingsTask = Task {
            await previous?.value
            // The connection may have ended, or be a new one.
            guard sessions.last === session else { return }
            guard let socket = await openSerialChannel(HuaweiSettings.channel, on: session) else {
                if sessions.last === session { lowLatency = nil }
                return Log.stream("headphones: no settings channel")
            }
            var received: [UInt8] = []
            socket.packetHandler = { data in MainActor.assumeIsolated { received += data } }
            socket.send(Data(HuaweiSettings.readLowLatency))
            await MainThread.wait(2) { HuaweiSettings.lowLatency(in: received) != nil }
            if let choice = lowLatencyChoice, let current = HuaweiSettings.lowLatency(in: received), current != choice {
                socket.send(Data(HuaweiSettings.setLowLatency(choice)))
                await MainThread.pause(0.5)
                received = []
                socket.send(Data(HuaweiSettings.readLowLatency))
                await MainThread.wait(2) { HuaweiSettings.lowLatency(in: received) != nil }
            }
            socket.packetHandler = nil
            socket.close()
            session.closeRFCOMM(device, channel: HuaweiSettings.channel)
            guard sessions.last === session else { return }
            lowLatency = HuaweiSettings.lowLatency(in: received)
            Log.stream("headphones: low latency " + (lowLatency.map { $0 ? "on" : "off" } ?? "not reported"))
        }
    }

    // MARK: Stream

    private func handle(_ request: HeadphoneSignaling.Request) {
        switch request {
        case .pause:
            Log.stream("headphones: the headphones paused the stream")
            sender?.setOpen(false)
            isStreaming = false
            restart()
        case .start:
            restartTimer?.invalidate()
            isStreaming = true
            sender?.setOpen(true)
        case .end:
            lose("the headphones ended the stream")
        }
    }

    private func lose(_ reason: String) {
        guard !isLost else { return }
        isLost = true
        signaling?.isLost = true
        Log.stream("headphones: \(reason)")
        // Before returning: the sockets are closed right after this and must not be written to.
        sender?.stop()
        // Also while paused: the headphones may leave when nothing plays. A moment later, so that
        // whoever is just getting the stream from `open` has it by then.
        Task { if isLost { onEvent?(.lost) } }
    }

    /// Pauses the stream while the Mac is quiet, so the headphones and the radio can rest.
    private func setFlowing(_ flowing: Bool) {
        wantsStreaming = flowing
        remote?.playing = flowing
        // Sound often stops only for an instant, when the taps are rebuilt.
        updateStream(after: flowing ? 0 : 1)
    }

    /// Asks headphones that paused the stream to go on, if the Mac still plays by then. If they
    /// keep refusing the stream is given up, so that the sound isn't lost.
    private func restart(attempt: Int = 0) {
        restartTimer?.invalidate()
        restartTimer = MainThread.run(after: Self.restartDelays[attempt]) { [weak self] in
            guard let self, self.streamTask == nil, self.sender != nil, !self.isLost,
                  !self.isStreaming, self.wantsStreaming else { return }
            self.streamTask = Task { [weak self] in
                guard let self else { return }
                let isDone = await self.signaling?.start() ?? false
                guard !Task.isCancelled else { return }
                self.streamTask = nil
                if isDone {
                    self.isStreaming = true
                    self.sender?.setOpen(true)
                    Log.stream("headphones: stream started again")
                    self.updateStream()  // the Mac may have gone quiet meanwhile
                } else if attempt + 1 < Self.restartDelays.count {
                    self.restart(attempt: attempt + 1)
                } else {
                    self.lose("the headphones don't go on playing")
                }
            }
        }
    }

    /// Starts or pauses the stream if it isn't as wanted.
    private func updateStream(after delay: Double = 0) {
        guard streamTask == nil, sender != nil, isStreaming != wantsStreaming else { return }
        streamTask = Task { [weak self] in
            if delay > 0 { await MainThread.pause(delay) }
            while let self, !Task.isCancelled, !self.isLost, self.isStreaming != self.wantsStreaming {
                let start = self.wantsStreaming
                if !start { self.sender?.setOpen(false) }
                let isDone = await (start ? self.signaling?.start() : self.signaling?.suspend()) ?? false
                guard !Task.isCancelled else { return }  // `streamTask` may be a newer one by now
                guard isDone else {
                    if start {
                        self.lose("the stream didn't start again")
                    } else {
                        self.sender?.setOpen(true)  // it still runs, so sound may go on using it
                    }
                    break
                }
                self.isStreaming = start
                self.sender?.setOpen(start)
                Log.stream("headphones: stream \(start ? "started" : "paused")")
            }
            if !Task.isCancelled { self?.streamTask = nil }
        }
    }

    /// Checks every 10 s what the Bluetooth socket really took, for comparing with `bitrate`. Logs
    /// it when it changes or sound was dropped.
    private func logRate(of sender: HeadphoneSender, packets: Int = 0, bytes: Int = 0, dropped: Int = 0, logged: Double = 0,
                         since: Date = Date()) {
        MainThread.run(after: 10) { [weak self, weak sender] in
            guard let self, let sender, self.sender === sender else { return }
            let now = Date(), newPackets = sender.sent.load(ordering: .relaxed)
            let newBytes = sender.sentBytes.load(ordering: .relaxed), newDropped = sender.dropped.load(ordering: .relaxed)
            let kbps = Double(newBytes - bytes) * 8 / 1000 / now.timeIntervalSince(since)
            let isNews = newPackets > packets && abs(kbps - logged) > 0.05 * logged || newDropped > dropped
            if isNews {
                Log.stream(String(format: "headphones: sent %d packets, %.0f kbps with headers, now at %d; dropped %d; longest wait %d ms",
                                 newPackets - packets, kbps, sender.kbps.load(ordering: .relaxed), newDropped - dropped,
                                 sender.longestWait.exchange(0, ordering: .relaxed)))
            }
            self.logRate(of: sender, packets: newPackets, bytes: newBytes, dropped: newDropped, logged: isNews ? kbps : logged,
                         since: now)
        }
    }

    // MARK: Helpers

    /// Whether macOS has an audio device for the headphones.
    private static func macOSHasAudio(_ address: String) -> Bool {
        AudioSystem.devices().contains { BluetoothAddress.of(deviceUID: $0.uid) == address }
    }

    private static func echo(_ bytes: [UInt8], to device: IOBluetoothDevice) {
        var bytes = bytes
        let status = device.sendL2CAPEchoRequest(&bytes, length: UInt16(bytes.count))
        if status != kIOReturnSuccess { Log.stream("headphones: handshake message not sent (\(status))") }
    }
}
