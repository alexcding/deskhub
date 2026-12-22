import CoreAudio
import Foundation
import Observation

/// Where the Mac's sound goes; `AppVolumeEngine` is the live one.
@MainActor
protocol SystemAudioRouting: AnyObject {
    var access: AudioCaptureAccess { get }
    /// Asks macOS for the permission if it hasn't been answered; `done` tells whether it is granted.
    func requestAccess(_ done: @escaping @MainActor (Bool) -> Void)
    func route(to sink: (any SystemAudioSink)?)
    /// The other apps' processes that use audio, and whether each is playing.
    func appSounds() -> [AudioObjectID: Bool]
}

/// L2HC for Huawei headphones: plays the Mac's sound to them over DeskHub's own Bluetooth
/// stream, which sounds better than the AAC macOS uses.
///
/// It starts only once headphones are connected to this Mac and are its output, and ends when
/// they leave; DeskHub never calls headphones that aren't connected. If anything goes wrong they
/// go back to macOS and are taken over again a few times, then left alone until they reconnect or
/// the user tries again.
@MainActor
@Observable
final class L2HCViewModel: AssignsChanges {
    enum State: Equatable {
        case off
        /// On, with no supported headphones in use.
        case waiting
        case connecting
        case active
        /// Connected, but the user has chosen another output.
        case paused
        case handingBack
        case failed(String)
    }

    private(set) var state = State.off
    /// The headphones being used, or that failed.
    private(set) var headphones: RememberedDevice?
    private var storedEnabled = false
    private var storedVolume: Double
    private(set) var isMuted = false
    /// The stream's bitrate in kbps and the headphones' battery (0...100), as of the last `refresh`.
    private(set) var bitrate: Int?
    private(set) var battery: Int?
    /// The delay the headphones report, in ms, as of the last `refresh`.
    private(set) var delay: Int?
    /// The headphones' low latency mode, as of the last `refresh`; nil if not known.
    private(set) var lowLatency: Bool?
    /// The codec used, and the user's bitrate choice for it.
    private(set) var codec: any HeadphoneCodec
    private(set) var quality: CodecQuality

    /// Set by the app: carries out a play or skip gesture made on the headphones.
    @ObservationIgnored var onButton: ((HeadphoneButton) -> Void)?
    /// Set by the app: L2HC was turned on or off.
    @ObservationIgnored var onEnabledChange: (() -> Void)?
    /// Set by the app: tells the player that was last playing to play.
    @ObservationIgnored var onPlay: (() -> Void)?

    /// How long the headphones must be the output before they are taken over, so macOS has
    /// finished connecting them.
    static let settleTime: TimeInterval = 1.5
    /// Output changes this soon after devices came or went are macOS's doing, not the user's.
    static let deviceChangeTime: TimeInterval = 3
    /// The loudest DeskHub starts at, whatever the volume was last time.
    static let maxStartVolume = 0.5

    /// How often to look whether a call on the headphones has ended.
    static let callCheckTime: TimeInterval = 5
    /// The waits before headphones are taken over again after a failure or a drop.
    static let retryDelays: [TimeInterval] = [3, 10, 30]
    /// A stream that lasted this long worked: a drop after it starts the count of tries afresh.
    static let steadyTime: TimeInterval = 60
    /// How long after a drop to look whether the headphones are still here; if they left, their
    /// link is down by then.
    static let dropCheckTime: TimeInterval = 1

    /// How often, and how many times, to look for apps that stopped playing in the takeover.
    private static let resumeInterval: TimeInterval = 0.3
    private static let resumeChecks = 15

    @ObservationIgnored private let audio: any AudioDeviceService
    @ObservationIgnored private let link: any L2HCLink
    @ObservationIgnored private let router: any SystemAudioRouting
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let codecs: [any HeadphoneCodec]
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let runAfter: RunAfter
    @ObservationIgnored private var sink: (any SystemAudioSink)?
    /// The headphones waiting out `settleTime`.
    @ObservationIgnored private var settling: String?
    /// Headphones that failed; left to macOS until the next try, or else until they disconnect.
    @ObservationIgnored private var leftAlone: String?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var isAwaitingCallEnd = false
    @ObservationIgnored private var activeSince = Date.distantPast
    @ObservationIgnored private var lastVolumeSet = Date.distantPast
    @ObservationIgnored private var lastDeviceChange = Date.distantPast
    @ObservationIgnored private var devices: Set<String> = []
    /// Devices of the last change that weren't there before it.
    @ObservationIgnored private var arrived: Set<String> = []
    /// The headphones whose arrival paused the stream; it goes on when they leave.
    @ObservationIgnored private var pausedFor: String?
    /// Headphones whose stream has just ended, until it is known whether they are still here.
    @ObservationIgnored private var droppedAddress: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(audio: any AudioDeviceService, link: any L2HCLink, router: any SystemAudioRouting, settings: Settings,
         codecs: [any HeadphoneCodec] = HeadphoneCodecs.all,
         now: @escaping () -> Date = Date.init, runAfter: @escaping RunAfter = SystemActions.runAfter) {
        self.audio = audio
        self.link = link
        self.router = router
        self.settings = settings
        self.codecs = codecs
        let codec = codecs.first { $0.id == settings.headphoneCodec } ?? codecs[0]
        self.codec = codec
        let quality = Self.quality(of: codec, in: settings)
        self.quality = quality
        link.codec = codec
        link.quality = quality
        self.now = now
        self.runAfter = runAfter
        storedVolume = settings.l2hcVolume
        link.lowLatencyChoice = settings.l2hcLowLatency
        link.onEvent = { [weak self] in self?.handle($0) }
    }

    // MARK: State for the views

    /// Whether the headphones are connected through DeskHub, so its volume is theirs.
    var isActive: Bool { state == .active }

    /// Whether DeskHub has the headphones, so macOS doesn't list them.
    var hasHeadphones: Bool { state == .active || state == .paused }

    /// Whether the headphones are in DeskHub's hands, or on the way there or back.
    var isHolding: Bool { hasHeadphones || state == .connecting || state == .handingBack }

    /// Whether `shutDown` may have something to give back.
    var needsShutDown: Bool { isHolding || droppedAddress != nil }

    var detail: String {
        let name = headphones?.name ?? "the headphones"
        return switch state {
        case .off: "Off"
        case .waiting where leftAlone != nil: "Trying \(codec.name) again in a moment…"
        case .waiting: "Waiting for Huawei headphones to be the Mac's output"
        case .connecting: "Connecting to \(name)…"
        case .active: "Playing to \(name) with \(codec.name)"
        case .paused: "\(name) is connected; sound goes to the output you chose"
        case .handingBack: "Giving \(name) back to macOS…"
        case .failed(let reason): reason
        }
    }

    /// For the Headphones tab: nil when off or playing.
    var panelStatus: String? {
        switch state {
        case .off, .active: nil
        case .waiting where leftAlone != nil: detail
        case .waiting: "\(codec.name) starts when these are the Mac's output."
        case .paused: "Sound goes to the output you chose."
        case .connecting, .handingBack, .failed: detail
        }
    }

    var isEnabled: Bool {
        get { storedEnabled }
        set {
            guard newValue != storedEnabled else { return }
            storedEnabled = newValue
            settings.l2hcEnabled = newValue
            newValue ? turnOn() : turnOff()
            onEnabledChange?()
        }
    }

    /// 0...1.
    var volume: Double {
        get { storedVolume }
        set {
            storedVolume = min(max(newValue, 0), 1)
            settings.l2hcVolume = storedVolume
            isMuted = false
            lastVolumeSet = now()
            link.setVolume(storedVolume)
        }
    }

    func toggleMute() {
        isMuted.toggle()
        link.setVolume(isMuted ? 0 : storedVolume)
    }

    // MARK: Actions

    /// Call at launch.
    func start() {
        devices = Set(audio.devices().map(\.uid))
        if settings.l2hcEnabled {
            storedEnabled = true
            turnOn()
        }
    }

    /// Re-reads what the headphones report; for while a window shows it.
    func refresh() {
        assign(\.bitrate, isActive ? link.bitrate : nil)
        assign(\.battery, hasHeadphones ? link.battery : nil)
        assign(\.delay, isActive ? link.delay : nil)
        assign(\.lowLatency, hasHeadphones ? link.lowLatency : nil)
    }

    /// Remembered, as headphones may forget it when they disconnect.
    func setLowLatency(_ isOn: Bool) {
        settings.l2hcLowLatency = isOn
        link.lowLatencyChoice = isOn
        refresh()
    }

    /// The stream's sample rate; nil without one.
    var sampleRate: Double? { hasHeadphones ? link.sampleRate : nil }

    /// Changes the codec. A stream under way starts over with it.
    func setCodec(_ id: String) {
        guard id != codec.id, let chosen = codecs.first(where: { $0.id == id }) else { return }
        settings.headphoneCodec = id
        codec = chosen
        quality = Self.quality(of: chosen, in: settings)
        link.codec = chosen
        link.quality = quality
        failures = 0
        if hasHeadphones, let headphoneAddress { giveBack(headphoneAddress) } else { retry() }
    }

    func setQuality(_ id: String) {
        guard let chosen = codec.qualities.first(where: { $0.id == id }) else { return }
        quality = chosen
        link.quality = chosen
        settings.codecQualities[codec.id] = chosen == codec.qualities[0] ? nil : id
    }

    private static func quality(of codec: any HeadphoneCodec, in settings: Settings) -> CodecQuality {
        codec.qualities.first { $0.id == settings.codecQualities[codec.id] } ?? codec.qualities[0]
    }

    /// Devices came or went.
    func devicesChanged() {
        let current = Set(audio.devices().map(\.uid))
        if current != devices {
            arrived = current.subtracting(devices)
            devices = current
            lastDeviceChange = now()
        }
        // Once headphones that failed have disconnected, their next connection is a fresh start.
        if leftAlone != nil, !isHolding, !isConnectedToMacOS(leftAlone) {
            leftAlone = nil
            failures = 0
            if case .failed = state { state = .waiting }
        }
        if let pausedFor, !current.contains(pausedFor) { resume() }
        evaluate()
    }

    /// The Mac's output changed.
    func outputChanged() {
        let output = audio.defaultDevice(input: false)?.uid
        if state == .active {
            if now().timeIntervalSince(lastDeviceChange) > Self.deviceChangeTime {
                pause()
            } else if let output, arrived.contains(output), let address = L2HCHeadphones.address(ofDeviceUID: output),
                      address != headphoneAddress {
                // Other headphones have just connected, and the sound is meant for them.
                pause()
                pausedFor = output
            }
        } else if let other = pausedFor, output != other, devices.contains(other) {
            pausedFor = nil  // yet another output was chosen
        }
        evaluate()
    }

    /// The user chose another output: sound goes there, and the headphones stay connected.
    func pause() {
        guard state == .active else { return }
        router.route(to: nil)
        state = .paused
        pausedFor = nil
    }

    func resume() {
        guard state == .paused, let sink else { return }
        router.route(to: sink)
        state = .active
        pausedFor = nil
    }

    /// Lets go of the headphones without giving them back to macOS, for disconnecting them.
    func release() {
        guard hasHeadphones else { return }
        router.route(to: nil)
        sink = nil
        link.close()
        state = isEnabled ? .waiting : .off
    }

    func retry() {
        guard case .failed = state else { return }
        leftAlone = nil
        failures = 0
        state = .waiting
        evaluate()
    }

    /// Gives the headphones back to macOS, for example before quitting.
    func shutDown() async {
        await task?.value
        if let dropped = droppedAddress {
            droppedAddress = nil
            if isStranded(dropped) { await link.handBack(address: dropped) }
        }
        guard hasHeadphones, let address = headphoneAddress else { return }
        router.route(to: nil)
        sink = nil
        state = .handingBack
        await link.handBack(address: address)
        state = .off
    }

    // MARK: Taking over and giving back

    private var headphoneAddress: String? {
        headphones.flatMap { L2HCHeadphones.address(ofDeviceUID: $0.uid) }
    }

    private func isConnectedToMacOS(_ address: String?) -> Bool {
        guard let address else { return false }
        return audio.devices().contains { L2HCHeadphones.address(ofDeviceUID: $0.uid) == address }
    }

    /// Still here, but macOS doesn't have them.
    private func isStranded(_ address: String) -> Bool {
        !isConnectedToMacOS(address) && link.isLinked(address: address)
    }

    private func turnOn() {
        link.setAnnounced(true)
        // Turned off and on again while busy: that finishes first, and sees it is on.
        guard state == .off else { return }
        state = .waiting
        evaluate()
    }

    private func turnOff() {
        link.setAnnounced(false)
        settling = nil
        leftAlone = nil
        failures = 0
        guard hasHeadphones, let address = headphoneAddress else {
            // While connecting, the attempt notices and gives the headphones back itself.
            if state != .connecting, state != .handingBack { state = .off }
            return
        }
        giveBack(address)
    }

    /// The codecs DeskHub can offer for headphones.
    func codecs(for device: AudioDevice) -> [any HeadphoneCodec] {
        codecs.filter { $0.isExpected(on: device, isHuawei: link.isHuawei) }
    }

    private func supports(_ device: AudioDevice) -> Bool {
        codec.isExpected(on: device, isHuawei: link.isHuawei)
    }

    /// The supported headphones that are the Mac's output.
    private var supportedOutput: AudioDevice? {
        guard let device = audio.defaultDevice(input: false), supports(device),
              L2HCHeadphones.address(ofDeviceUID: device.uid) != leftAlone else { return nil }
        return device
    }

    /// Those, if they play music.
    private var candidate: AudioDevice? { supportedOutput.flatMap { isInCall($0) ? nil : $0 } }

    /// A call runs at 24 kHz or less.
    private func isInCall(_ device: AudioDevice) -> Bool { audio.sampleRate(device.id) < 32000 }

    /// Nothing else tells when a call ends, as the headphones stay the output.
    private func awaitCallEnd() {
        guard !isAwaitingCallEnd, state == .waiting, let device = supportedOutput, isInCall(device) else { return }
        isAwaitingCallEnd = true
        runAfter(Self.callCheckTime) { [weak self] in
            self?.isAwaitingCallEnd = false
            self?.evaluate()
        }
    }

    private func evaluate() {
        guard state == .waiting, let device = candidate else {
            settling = nil
            return awaitCallEnd()
        }
        guard settling != device.uid else { return }
        settling = device.uid
        runAfter(Self.settleTime) { [weak self] in
            guard let self, self.settling == device.uid else { return }
            self.settling = nil
            guard self.state == .waiting, self.candidate?.uid == device.uid else { return self.awaitCallEnd() }
            self.requestAccessThenConnect(device)
        }
    }

    private func requestAccessThenConnect(_ device: AudioDevice) {
        headphones = RememberedDevice(uid: device.uid, name: device.name)
        guard router.access != .granted else { return connect(device) }
        router.requestAccess { [weak self] granted in
            guard let self, self.state == .waiting else { return }
            if granted {
                self.connect(device)
            } else {
                self.leftAlone = self.headphoneAddress
                self.state = .failed("Allow DeskHub under System Audio Recording in Privacy & Security.")
            }
        }
    }

    private func connect(_ device: AudioDevice) {
        guard let address = L2HCHeadphones.address(ofDeviceUID: device.uid) else { return }
        // Start from what macOS played at, but never loud.
        let start = min(audio.volume(device.id, input: false) ?? storedVolume, Self.maxStartVolume)
        state = .connecting
        let playing = Set(router.appSounds().filter(\.value).keys)
        task = Task {
            do {
                let sink = try await link.open(address: address)
                guard isEnabled else {
                    await link.handBack(address: address)
                    state = .off
                    return
                }
                self.sink = sink
                state = .active
                activeSince = now()
                volume = start
                router.route(to: sink)
                resumePlayback(of: playing)
            } catch {
                let message = (error as? L2HCError)?.message ?? error.localizedDescription
                if (error as? L2HCError)?.isFinal == true { failures = Self.retryDelays.count }
                Log.stream("L2HC: \(message)")
                await link.handBack(address: address)
                tryAgainLater(address, after: message)
            }
        }
    }

    /// Leaves the headphones to macOS for a while and then takes them over again, or for good if
    /// that has failed too often.
    private func tryAgainLater(_ address: String, after message: String) {
        guard isEnabled else {
            state = .off
            return
        }
        leftAlone = address
        guard failures < Self.retryDelays.count else {
            state = .failed(message)
            return
        }
        let delay = Self.retryDelays[failures]
        failures += 1
        state = .waiting
        Log.stream("L2HC: trying again in \(Int(delay)) s")
        runAfter(delay) { [weak self] in
            guard let self, self.state == .waiting, self.leftAlone == address else { return }
            self.leftAlone = nil
            self.evaluate()
        }
    }

    /// The stream ended by itself. Headphones that left come back on their own terms; ones that
    /// are still here go to macOS, which would otherwise not have them, and are taken over again
    /// if they were in use.
    private func dropped(wasActive: Bool) {
        let address = headphoneAddress
        router.route(to: nil)
        sink = nil
        link.close()
        state = .waiting
        pausedFor = nil
        if now().timeIntervalSince(activeSince) > Self.steadyTime { failures = 0 }
        guard let address else { return evaluate() }
        droppedAddress = address
        // Also if L2HC is turned off meanwhile.
        runAfter(Self.dropCheckTime) { [weak self] in
            guard let self, self.droppedAddress == address else { return }
            self.droppedAddress = nil
            guard self.state == .waiting || self.state == .off, self.isStranded(address) else { return self.evaluate() }
            self.state = .handingBack
            self.task = Task {
                let output = self.audio.defaultDevice(input: false)
                await self.link.handBack(address: address)
                if wasActive {
                    self.tryAgainLater(address, after: "The \(self.codec.name) connection keeps dropping.")
                } else {
                    // macOS may switch to headphones that connect; the user had chosen another output.
                    if let output, let current = self.audio.defaultDevice(input: false), current.uid != output.uid,
                       L2HCHeadphones.address(ofDeviceUID: current.uid) == address {
                        self.audio.setDefaultDevice(output.id, input: false)
                    }
                    self.state = self.isEnabled ? .waiting : .off
                    self.evaluate()
                }
            }
        }
    }

    /// macOS pauses the player when its headphones go away, as they do in a takeover. Once a
    /// process that was playing is seen stopped twice in a row (once can be it changing
    /// outputs), tells the player to go on. What the user had paused before stays paused.
    private func resumePlayback(of playing: Set<AudioObjectID>, stopped: Set<AudioObjectID> = [], check: Int = 1) {
        guard !playing.isEmpty, check <= Self.resumeChecks else { return }
        runAfter(Self.resumeInterval) { [weak self] in
            guard let self, self.state == .active else { return }
            let sounds = self.router.appSounds()
            let stoppedNow = playing.filter { sounds[$0] == false }
            if stoppedNow.isDisjoint(with: stopped) {
                self.resumePlayback(of: playing, stopped: stoppedNow, check: check + 1)
            } else {
                Log.stream("L2HC: resuming what the takeover paused")
                self.onPlay?()
            }
        }
    }

    private func giveBack(_ address: String) {
        router.route(to: nil)
        sink = nil
        state = .handingBack
        task = Task {
            await link.handBack(address: address)
            state = isEnabled ? .waiting : .off  // it may have been turned on again meanwhile
            evaluate()
        }
    }

    private func handle(_ event: L2HCLinkEvent) {
        switch event {
        case .lost:
            guard hasHeadphones else { return }
            dropped(wasActive: isActive)
        case .volume(let value):
            // Not while the slider is dragged: these are echoes of values it has passed.
            guard !isMuted, now().timeIntervalSince(lastVolumeSet) > 0.5 else { return }
            storedVolume = value
            settings.l2hcVolume = value
        case .button(let button):
            onButton?(button)
        }
    }
}
