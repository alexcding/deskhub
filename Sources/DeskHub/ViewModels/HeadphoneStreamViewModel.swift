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
    /// Listens for `time` to what plays, for `silence`, without taking it from the apps.
    func listen(for time: TimeInterval)
    /// Seconds since the sound taken from the apps, or listened to, was last more than silence.
    var silence: TimeInterval { get }
}

/// Plays the Mac's sound to headphones over DeskHub's own Bluetooth stream, with codecs macOS
/// doesn't have: to each pair the user has chosen one for.
///
/// It starts only once such a pair is connected to this Mac and is its output, and ends when they
/// leave; DeskHub never calls headphones that aren't connected. If anything goes wrong they go
/// back to macOS and are taken over again a few times, then left alone until they reconnect or the
/// user tries again.
@MainActor
@Observable
final class HeadphoneStreamViewModel: AssignsChanges {
    enum State: Equatable {
        /// Before `start` and after `shutDown`.
        case off
        /// No pair is in use that DeskHub should play to.
        case waiting
        case connecting
        case active
        /// Connected, but the user has chosen another output.
        case paused
        case handingBack
        case failed(String)
    }

    private(set) var state = State.off
    /// The pair being used, or that failed, and the codec for it.
    private(set) var headphones: RememberedDevice?
    private(set) var codec: (any HeadphoneCodec)?
    /// The codec chosen for each pair, by address; the others play with macOS's own.
    private var choices: [String: String]
    /// The codecs of each pair DeskHub has played to, by address.
    private var capabilities: [String: [[UInt8]]]
    /// The bitrate choice of each codec; left out while it's the default.
    private var qualities: [String: String]
    private var storedVolume = 0.3
    private(set) var isMuted = false
    /// The user chose another output while DeskHub was still connecting: sound stays there.
    private var isPauseWanted = false
    /// The stream's bitrate in kbps and the headphones' battery (0...100), as of the last `refresh`.
    private(set) var bitrate: Int?
    private(set) var battery: Int?
    /// The delay the headphones report, in ms, as of the last `refresh`.
    private(set) var delay: Int?
    /// The headphones' low latency mode, as of the last `refresh`; nil if not known.
    private(set) var lowLatency: Bool?

    /// Set by the app: carries out a play or skip gesture made on the headphones.
    @ObservationIgnored var onButton: ((HeadphoneButton) -> Void)?
    /// Set by the app: `isEnabled` changed.
    @ObservationIgnored var onEnabledChange: (() -> Void)?
    /// Set by the app: tells the player that was last playing to play.
    @ObservationIgnored var onPlay: (() -> Void)?
    /// Set by the app: tells the player that is playing to pause.
    @ObservationIgnored var onPause: (() -> Void)?
    /// Set by the app: a device is macOS's again that was never away, and isn't to be switched to.
    @ObservationIgnored var onQuietReturn: ((_ uid: String) -> Void)?

    /// How long the headphones must be the output before they are taken over, so macOS has
    /// finished connecting them.
    static let settleTime: TimeInterval = 1.5
    /// How much of that to listen whether anything plays; ends before the takeover.
    static let listenTime: TimeInterval = 1.3
    /// Output changes this soon after devices came or went are macOS's doing, not the user's.
    static let deviceChangeTime: TimeInterval = 3
    /// The loudest DeskHub starts at, except at a volume it had here before.
    static let maxStartVolume = 0.5
    /// How long after headphones are macOS's again to look whether it kept the volume it was told.
    static let volumeCheckTime: TimeInterval = 0.7

    /// What to say of headphones that macOS keeps connecting without sound.
    static let noSound = "macOS can't play to them. Put them in their case for a moment, then try again."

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
    /// So many checks after a takeover, silence means the player is paused.
    private static let silentChecks = 3
    /// Sound with a gap this long still counts as playing.
    private static let soundGap: TimeInterval = 2
    /// How long a player gets to pause before its sound could be heard elsewhere.
    private static let pauseTime: TimeInterval = 0.5

    @ObservationIgnored private let audio: any AudioDeviceService
    @ObservationIgnored private let link: any HeadphoneLink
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
    /// Headphones macOS connected without sound when it got them back. They are no output then, so
    /// nothing else would notice them.
    @ObservationIgnored private var strandedAddress: String?
    @ObservationIgnored private var isAwaitingCallEnd = false
    @ObservationIgnored private var activeSince = Date.distantPast
    @ObservationIgnored private var lastVolumeSet = Date.distantPast
    /// The volume a pair last had here, and whether macOS has been told. macOS is the one to remember
    /// it: it sets its own again whenever it gets headphones back, however loud.
    private struct LastVolume {
        let volume: Double
        let isMuted: Bool
        var isTold = false
        /// Muted is volume 0 for macOS, as not all headphones have a mute switch there.
        var forMacOS: Double { isMuted ? 0 : volume }
    }
    /// By address.
    @ObservationIgnored private var lastVolumes: [String: LastVolume] = [:]
    @ObservationIgnored private var lastDeviceChange = Date.distantPast
    @ObservationIgnored private var devices: Set<String> = []
    /// Devices of the last change that weren't there before it.
    @ObservationIgnored private var arrived: Set<String> = []
    /// The headphones whose arrival paused the stream; it goes on when they leave.
    @ObservationIgnored private var pausedFor: String?
    /// Headphones whose stream has just ended, until it is known whether they are still here.
    @ObservationIgnored private var droppedAddress: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(audio: any AudioDeviceService, link: any HeadphoneLink, router: any SystemAudioRouting, settings: Settings,
         codecs: [any HeadphoneCodec] = HeadphoneCodecs.all,
         now: @escaping () -> Date = Date.init, runAfter: @escaping RunAfter = SystemActions.runAfter) {
        self.audio = audio
        self.link = link
        self.router = router
        self.settings = settings
        self.codecs = codecs
        self.now = now
        self.runAfter = runAfter
        choices = settings.headphoneCodecs
        capabilities = settings.headphoneCapabilities
        qualities = settings.codecQualities
        link.lowLatencyChoice = settings.headphoneLowLatency
        link.onEvent = { [weak self] in self?.handle($0) }
    }

    // MARK: State for the views

    /// Whether the headphones are connected through DeskHub, so its volume is theirs.
    var isActive: Bool { state == .active }

    /// Whether DeskHub has the headphones, so macOS doesn't list them.
    var hasHeadphones: Bool { state == .active || state == .paused }

    /// Whether the Mac's sound goes to the headphones, or will once they are connected.
    var takesSound: Bool { state == .active || (state == .connecting && !isPauseWanted) }

    /// Whether the headphones are in DeskHub's hands, or on the way there or back.
    var isHolding: Bool { hasHeadphones || state == .connecting || state == .handingBack }

    /// Whether `headphones` are connected but neither DeskHub nor macOS can play to them.
    var lacksSound: Bool {
        guard let strandedAddress, strandedAddress == headphoneAddress else { return false }
        return isFree && isStranded(strandedAddress)
    }

    /// Whether `shutDown` may have something to give back.
    var needsShutDown: Bool { isHolding || droppedAddress != nil || (state == .waiting && lacksSound) }

    /// Whether DeskHub is to play to any headphones.
    var isEnabled: Bool { !choices.isEmpty }

    /// The Bluetooth address of `headphones`.
    var headphoneAddress: String? {
        headphones.flatMap { BluetoothAddress.of(deviceUID: $0.uid) }
    }

    /// What there is to say about a pair, by address, besides how it plays.
    func status(of address: String) -> String? {
        if address == headphoneAddress {
            switch state {
            case .active: return nil
            case .paused: return "Sound goes to the output you chose."
            case .connecting: return "Connecting with \(codec?.name ?? "")…"
            case .handingBack: return "Giving them back to macOS…"
            case .failed(let reason): return reason
            case .off, .waiting: break
            }
        }
        guard let codec = codec(for: address) else { return nil }
        return address == leftAlone
            ? "Trying \(codec.name) again in a moment…" : "\(codec.name) starts when these are the Mac's output."
    }

    /// 0...1.
    var volume: Double {
        get { storedVolume }
        set {
            storedVolume = min(max(newValue, 0), 1)
            isMuted = false
            applyVolume()
        }
    }

    func toggleMute() {
        isMuted.toggle()
        applyVolume()
    }

    private func applyVolume() {
        noteVolume()
        lastVolumeSet = now()
        link.setVolume(isMuted ? 0 : storedVolume)
    }

    // MARK: Codecs

    /// The codecs to offer for a pair, by address.
    func codecs(for address: String, name: String) -> [any HeadphoneCodec] {
        let traits = traits(of: address, name: name)
        // The one chosen stays even if they don't have it: they may get it in their own app.
        return codecs.filter { $0.isOffered(for: traits) || $0.id == choices[address] }
    }

    /// Whether a pair has told its codecs. macOS doesn't tell them.
    func knowsCodecs(of address: String) -> Bool { capabilities[address] != nil }

    /// The codec chosen for a pair; nil for macOS's own.
    func codec(for address: String) -> (any HeadphoneCodec)? {
        choices[address].flatMap { id in codecs.first { $0.id == id } }
    }

    /// Chooses the codec for a pair, or with nil macOS's own. A stream to them starts over.
    func setCodec(_ id: String?, for address: String) {
        guard id != choices[address] else { return }
        choose(id, for: address)
        failures = 0
        if address == leftAlone {
            leftAlone = nil
            if case .failed = state { state = .waiting }
        }
        if hasHeadphones, address == headphoneAddress {
            giveBack(address, inUse: isActive || id != nil)
        } else if lacksSound, address == headphoneAddress {
            reconnect(address, inUse: true)
        } else {
            evaluate()  // an attempt under way notices at its end
        }
    }

    func quality(of codec: any HeadphoneCodec) -> CodecQuality {
        codec.qualities.first { $0.id == qualities[codec.id] } ?? codec.qualities[0]
    }

    func setQuality(_ id: String, of codec: any HeadphoneCodec) {
        guard let chosen = codec.qualities.first(where: { $0.id == id }) else { return }
        qualities[codec.id] = chosen == codec.qualities[0] ? nil : id
        settings.codecQualities = qualities
        if hasHeadphones, codec.id == self.codec?.id { link.setQuality(chosen) }
    }

    private func traits(of address: String, name: String) -> HeadphoneTraits {
        HeadphoneTraits(name: name, maker: link.maker(address: address), capabilities: capabilities[address])
    }

    private func choose(_ id: String?, for address: String) {
        let wasEnabled = isEnabled
        choices[address] = id
        settings.headphoneCodecs = choices
        announce()
        if isEnabled != wasEnabled { onEnabledChange?() }
    }

    private func announce() {
        link.setAnnounced(codecs.contains { $0.needsHuaweiHandshake && choices.values.contains($0.id) })
    }

    private func learnCodecs(of address: String) {
        guard !link.capabilities.isEmpty, link.capabilities != capabilities[address] else { return }
        capabilities[address] = link.capabilities
        settings.headphoneCapabilities = capabilities
    }

    /// Turns the setting for all Huawei headphones into a choice for those that are here.
    private func adoptOldSetting() {
        guard settings.l2hcEnabled else { return }
        for device in audio.devices() where device.outputChannels > 0 {
            guard let address = BluetoothAddress.of(deviceUID: device.uid),
                  traits(of: address, name: device.name).isHuawei else { continue }
            settings.l2hcEnabled = false
            choose(L2HCCodec().id, for: address)
        }
    }

    // MARK: Actions

    /// Call at launch.
    func start() {
        devices = Set(audio.devices().map(\.uid))
        state = .waiting
        adoptOldSetting()
        announce()
        evaluate()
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
        settings.headphoneLowLatency = isOn
        link.lowLatencyChoice = isOn
        refresh()
    }

    /// The stream's sample rate and size; nil without one, or if the codec has no size.
    var sampleRate: Double? { hasHeadphones ? link.sampleRate : nil }
    var bitDepth: AudioBitDepth? { hasHeadphones ? link.bitDepth.map { AudioBitDepth(bits: $0, isFloat: false) } : nil }

    /// Devices came or went.
    func devicesChanged() {
        let current = Set(audio.devices().map(\.uid))
        if current != devices {
            arrived = current.subtracting(devices)
            devices = current
            lastDeviceChange = now()
        }
        adoptOldSetting()
        if let stranded = strandedAddress, state != .handingBack, macOSDevice(stranded) != nil {
            strandedAddress = nil  // connected again by hand
            if leftAlone == stranded { leftAlone = nil }
            if case .failed = state, headphoneAddress == stranded {
                failures = 0
                state = .waiting
            }
        }
        // Once headphones that failed have disconnected, their next connection is a fresh start.
        if let leftAlone, leftAlone != strandedAddress, macOSDevice(leftAlone) == nil {
            self.leftAlone = nil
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
            } else if let output, arrived.contains(output), let address = BluetoothAddress.of(deviceUID: output),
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
        if state == .connecting {
            isPauseWanted = true
            router.route(to: nil)
        }
        guard state == .active else { return }
        router.route(to: nil)
        state = .paused
        pausedFor = nil
    }

    func resume() {
        if state == .connecting, isPauseWanted {
            isPauseWanted = false
            router.route(to: SilentSink())
        }
        guard state == .paused, let sink else { return }
        router.route(to: sink)
        state = .active
        pausedFor = nil
    }

    /// Lets go of the headphones without giving them back to macOS, for disconnecting them.
    func release() {
        guard hasHeadphones else { return }
        let wasActive = isActive
        if wasActive { router.route(to: SilentSink()) }
        sink = nil
        link.close()
        state = .waiting
        if wasActive { pauseThenLetSoundOut() }
    }

    /// The headphones have left: like macOS, pauses the player before it could be heard elsewhere.
    private func pauseThenLetSoundOut() {
        onPause?()
        runAfter(Self.pauseTime) { [weak self] in
            guard let self else { return }
            switch self.state {
            case .off, .waiting, .paused, .failed: self.router.route(to: nil)
            case .connecting, .active, .handingBack: break  // that sees to it
            }
        }
    }

    func retry() {
        let lacksSound = lacksSound
        if !lacksSound { guard case .failed = state else { return } }
        leftAlone = nil
        failures = 0
        if lacksSound, let address = headphoneAddress { return reconnect(address, inUse: true) }
        state = .waiting
        evaluate()
    }

    /// Gives the headphones back to macOS, for example before quitting.
    func shutDown() async {
        await task?.value
        if let dropped = droppedAddress {
            droppedAddress = nil
            if isStranded(dropped) { await handBack(dropped, inUse: true) }
            router.route(to: nil)
        }
        if state == .waiting, lacksSound, let address = headphoneAddress {
            state = .handingBack  // the next try won't come any more
            await handBack(address, inUse: true, pausesIfGone: false)
            state = .off
            return
        }
        guard hasHeadphones, let address = headphoneAddress else { return }
        let wasActive = isActive
        if wasActive { router.route(to: SilentSink()) }
        sink = nil
        state = .handingBack
        await handBack(address, inUse: wasActive)
        state = .off
    }

    // MARK: Taking over and giving back

    /// macOS's device for playing to a pair, not the one for their microphone; nil while it doesn't have
    /// them.
    private func macOSDevice(_ address: String) -> AudioDevice? {
        audio.devices().first { $0.outputChannels > 0 && BluetoothAddress.of(deviceUID: $0.uid) == address }
    }

    /// Still here, but macOS doesn't have them.
    private func isStranded(_ address: String) -> Bool {
        macOSDevice(address) == nil && link.isLinked(address: address)
    }

    /// Whether headphones could be taken over now; a paused pair is given back for others.
    private var isFree: Bool {
        switch state {
        case .waiting, .paused, .failed: true
        case .off, .connecting, .active, .handingBack: false
        }
    }

    /// The Mac's output, if DeskHub is to play to it.
    private var wantedOutput: AudioDevice? {
        guard let device = audio.defaultDevice(input: false), let address = BluetoothAddress.of(deviceUID: device.uid),
              codec(for: address) != nil, address != leftAlone else { return nil }
        return device
    }

    /// That, if it plays music.
    private var candidate: AudioDevice? { wantedOutput.flatMap { isInCall($0) ? nil : $0 } }

    /// A call runs at 24 kHz or less.
    static func isCallRate(_ rate: Double) -> Bool { rate < 32000 }

    private func isInCall(_ device: AudioDevice) -> Bool { Self.isCallRate(audio.sampleRate(device.id)) }

    /// Nothing else tells when a call ends, as the headphones stay the output.
    private func awaitCallEnd() {
        guard !isAwaitingCallEnd, isFree, let device = wantedOutput, isInCall(device) else { return }
        isAwaitingCallEnd = true
        runAfter(Self.callCheckTime) { [weak self] in
            self?.isAwaitingCallEnd = false
            self?.evaluate()
        }
    }

    private func evaluate() {
        guard isFree, let device = candidate else {
            settling = nil
            return awaitCallEnd()
        }
        guard settling != device.uid else { return }
        settling = device.uid
        router.listen(for: Self.listenTime)
        runAfter(Self.settleTime) { [weak self] in
            guard let self, self.settling == device.uid else { return }
            self.settling = nil
            guard self.isFree, self.candidate?.uid == device.uid else { return self.awaitCallEnd() }
            if self.state == .paused, let held = self.headphoneAddress {
                self.giveBack(held, inUse: false)  // one pair at a time
            } else {
                self.requestAccessThenConnect(device)
            }
        }
    }

    private func requestAccessThenConnect(_ device: AudioDevice) {
        if headphones?.uid != device.uid { failures = 0 }
        headphones = RememberedDevice(uid: device.uid, name: device.name)
        state = .waiting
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
        guard let address = BluetoothAddress.of(deviceUID: device.uid), let codec = codec(for: address) else { return }
        let start = startVolume(of: device, address: address)
        // Heard while it was still macOS's: a player that was paused by then is to stay so.
        let hasSounded = router.silence < Self.soundGap
        isPauseWanted = false
        state = .connecting
        self.codec = codec
        let playing = Set(router.appSounds().filter(\.value).keys)
        router.route(to: SilentSink())
        task = Task {
            do {
                let sink = try await link.open(address: address, codec: codec, quality: quality(of: codec))
                learnCodecs(of: address)
                guard self.codec(for: address)?.id == codec.id else { return await startOver(address, inUse: !isPauseWanted) }
                link.setQuality(quality(of: codec))  // chosen meanwhile
                self.sink = sink
                state = isPauseWanted ? .paused : .active
                activeSince = now()
                (storedVolume, isMuted) = (start.volume, start.isMuted)
                applyVolume()
                router.route(to: isActive ? sink : nil)
                resumePlayback(of: playing, hasSounded: hasSounded)
                evaluate()  // the output chosen meanwhile may be another pair
            } catch {
                learnCodecs(of: address)
                let failure = error as? HeadphoneLinkError
                let message = failure?.message ?? error.localizedDescription
                Log.stream("headphones: \(message)")
                await giveUp(on: address, with: codec, after: message, isFinal: failure?.isFinal ?? false,
                             inUse: !isPauseWanted)
            }
        }
    }

    /// The volume macOS played at, but never loud, unless it's the one the pair had here. That one
    /// also counts if the pair left before macOS could be told.
    private func startVolume(of device: AudioDevice, address: String) -> LastVolume {
        let current = audio.volume(device.id, input: false)
        if let last = lastVolumes[address], !last.isTold || current.map({ abs($0 - last.forMacOS) < 0.02 }) ?? true {
            return last
        }
        return LastVolume(volume: min(current ?? storedVolume, Self.maxStartVolume), isMuted: false)
    }

    private func noteVolume() {
        if let address = headphoneAddress { lastVolumes[address] = LastVolume(volume: storedVolume, isMuted: isMuted) }
    }

    /// Tells macOS the volume a pair had here, and again if it still sets its own after that.
    private func passVolumeOn(to device: AudioDevice, address: String) {
        guard let last = lastVolumes[address], !last.isTold else { return }
        lastVolumes[address]?.isTold = true
        let volume = last.forMacOS
        func percent(_ volume: Double?) -> String { volume.map { "\(Int(($0 * 100).rounded()))%" } ?? "none" }
        Log.stream("headphones: volume \(percent(volume)) for macOS, which has \(percent(audio.volume(device.id, input: false)))")
        audio.setVolume(device.id, input: false, to: volume)
        runAfter(Self.volumeCheckTime) { [weak self] in
            guard let self, let device = self.macOSDevice(address), let current = self.audio.volume(device.id, input: false),
                  abs(current - volume) >= 0.02 else { return }
            Log.stream("headphones: macOS set its own volume, \(percent(current)); told again")
            self.audio.setVolume(device.id, input: false, to: volume)
        }
    }

    /// Gives headphones back and looks again what to play to.
    private func startOver(_ address: String, inUse: Bool = true) async {
        state = .handingBack
        await handBack(address, inUse: inUse)
        guard !isStranded(address) else { return tryAgainLater(address, after: Self.noSound, inUse: inUse) }
        state = .waiting
        evaluate()
    }

    /// Has macOS connect stranded headphones again, and then looks what to play to.
    private func reconnect(_ address: String, inUse: Bool) {
        state = .handingBack
        task = Task {
            // The player was paused when they went; by now it may play elsewhere.
            await handBack(address, inUse: inUse, pausesIfGone: false)
            guard !isStranded(address) else { return tryAgainLater(address, after: Self.noSound, inUse: inUse) }
            strandedAddress = nil
            state = .waiting
            evaluate()
        }
    }

    /// Gives headphones back after a failure, to take them over again later.
    private func giveUp(on address: String, with codec: any HeadphoneCodec, after message: String, isFinal: Bool = false,
                        inUse: Bool = true) async {
        state = .handingBack
        await handBack(address, inUse: inUse)
        guard !isStranded(address) else { return tryAgainLater(address, after: Self.noSound, inUse: inUse) }
        guard self.codec(for: address)?.id == codec.id else {
            // Another codec was chosen meanwhile, so that failure is of no interest any more.
            state = .waiting
            return evaluate()
        }
        if isFinal { failures = Self.retryDelays.count }
        tryAgainLater(address, after: message)
    }

    private func giveBack(_ address: String, inUse: Bool) {
        if isActive { router.route(to: SilentSink()) }
        sink = nil
        pausedFor = nil
        state = .handingBack
        task = Task { await startOver(address, inUse: inUse) }
    }

    /// Gives headphones back to macOS. Those in use stay the Mac's output; for others, the output
    /// stays what it is, though macOS may want to switch to headphones that connect.
    private func handBack(_ address: String, inUse: Bool, pausesIfGone: Bool = true) async {
        let before = audio.defaultDevice(input: false)
        await link.handBack(address: address)
        guard let device = macOSDevice(address) else {
            if inUse, pausesIfGone { pauseThenLetSoundOut() } else { router.route(to: nil) }
            return
        }
        defer { router.route(to: nil) }  // once they are the output
        passVolumeOn(to: device, address: address)
        let output = audio.defaultDevice(input: false)
        if inUse {
            if output?.uid == before?.uid, output?.uid != device.uid { audio.setDefaultDevice(device.id, input: false) }
        } else {
            onQuietReturn?(device.uid)
            if let before, output?.uid == device.uid { audio.setDefaultDevice(before.id, input: false) }
        }
    }

    /// Leaves the headphones to macOS for a while and then takes them over again, or for good if
    /// that has failed too often. Stranded ones (see `strandedAddress`) macOS has to connect first.
    private func tryAgainLater(_ address: String, after message: String, inUse: Bool = true) {
        leftAlone = address
        strandedAddress = isStranded(address) ? address : nil
        defer { evaluate() }  // another pair may be the output by now
        guard failures < Self.retryDelays.count else {
            state = .failed(message)
            return
        }
        let delay = Self.retryDelays[failures]
        failures += 1
        state = .waiting
        Log.stream("headphones: trying again in \(Int(delay)) s")
        let output = audio.defaultDevice(input: false)?.uid
        runAfter(delay) { [weak self] in
            guard let self, self.leftAlone == address else { return }
            if case .failed = self.state { return }  // for good meanwhile
            // Also while another pair plays, or this one would stay left alone.
            self.leftAlone = nil
            guard self.state == .waiting, self.lacksSound, self.strandedAddress == address,
                  self.wantedOutput == nil else { return self.evaluate() }
            // Another output chosen meanwhile stays the output.
            self.reconnect(address, inUse: inUse && self.audio.defaultDevice(input: false)?.uid == output)
        }
    }

    /// The stream ended by itself. Headphones that left come back on their own terms; ones that
    /// are still here go to macOS, which would otherwise not have them, and are taken over again
    /// if they were in use.
    private func dropped(wasActive: Bool) {
        let address = headphoneAddress
        if wasActive { router.route(to: SilentSink()) }
        sink = nil
        link.close()
        state = .waiting
        pausedFor = nil
        if now().timeIntervalSince(activeSince) > Self.steadyTime { failures = 0 }
        guard let address else {
            router.route(to: nil)
            return evaluate()
        }
        droppedAddress = address
        runAfter(Self.dropCheckTime) { [weak self] in
            guard let self, self.droppedAddress == address else { return }
            self.droppedAddress = nil
            guard self.state == .waiting, self.isStranded(address) else {
                if wasActive, self.macOSDevice(address) == nil {
                    self.pauseThenLetSoundOut()
                } else if self.state == .waiting {
                    self.router.route(to: nil)
                }
                return self.evaluate()
            }
            self.state = .handingBack
            self.task = Task {
                if wasActive, let codec = self.codec(for: address) {
                    await self.giveUp(on: address, with: codec, after: "The \(codec.name) connection keeps dropping.")
                } else {
                    await self.startOver(address, inUse: wasActive)
                }
            }
        }
    }

    /// macOS pauses the player when its headphones go away, as they do in a takeover. Tells it to go
    /// on once a process that was playing is seen stopped twice in a row (once can be it changing
    /// outputs). A browser may keep another, silent stream running, so if there was sound just before
    /// (`hasSounded`), silence now counts too. What the user had paused before stays paused.
    private func resumePlayback(of playing: Set<AudioObjectID>, hasSounded: Bool, stopped: Set<AudioObjectID> = [],
                                check: Int = 1) {
        guard !playing.isEmpty || hasSounded, check <= Self.resumeChecks else { return }
        runAfter(Self.resumeInterval) { [weak self] in
            guard let self, self.hasHeadphones else { return }
            let sounds = self.router.appSounds()
            let stoppedNow = playing.filter { sounds[$0] == false }
            let isSilent = hasSounded && check >= Self.silentChecks
                && self.router.silence > Self.resumeInterval * Double(Self.silentChecks - 1)
            if stoppedNow.isDisjoint(with: stopped), !isSilent {
                self.resumePlayback(of: playing, hasSounded: hasSounded, stopped: stoppedNow, check: check + 1)
            } else {
                Log.stream("headphones: resuming what the takeover paused")
                self.onPlay?()
            }
        }
    }

    private func handle(_ event: HeadphoneLinkEvent) {
        switch event {
        case .lost:
            guard hasHeadphones else { return }
            dropped(wasActive: isActive)
        case .volume(let value):
            // Not before our own volume is set, nor while the slider is dragged: these are echoes of
            // values it has passed.
            guard hasHeadphones, now().timeIntervalSince(lastVolumeSet) > 0.5, !(isMuted && value == 0) else { return }
            isMuted = false  // turned up on the headphones
            storedVolume = value
            noteVolume()
        case .button(let button):
            onButton?(button)
        }
    }
}
