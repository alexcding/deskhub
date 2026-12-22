import CoreAudio
import Foundation
import Testing
@testable import DeskHub

@MainActor
@Suite("HeadphoneStreamViewModel")
struct HeadphoneStreamViewModelTests {
    let audio = FakeAudioDeviceService()
    let link = FakeHeadphoneLink()
    let router = FakeAudioRouter()
    let store = TestDefaults()
    let clock = TestClock()
    let delayed = DelayedWork()
    let model: HeadphoneStreamViewModel

    let speakers = AudioDevice.make(1, "speakers", name: "Speakers", outputs: 2)
    let earbuds = AudioDevice.make(2, "00-11-22-AA-BB-CC:output", name: "HUAWEI FreeClip 2", inputs: 1, outputs: 2)
    let others = AudioDevice.make(7, "00-11-22-AA-BB-DD:output", name: "Other Buds", outputs: 2)
    let address = "00-11-22-AA-BB-CC", othersAddress = "00-11-22-AA-BB-DD"

    init() {
        audio.sampleRates = [1: 48000, 2: 44100, 7: 44100]
        audio.volumes = ["2/out": 0.2]
        model = HeadphoneStreamViewModel(audio: audio, link: link, router: router, settings: store.settings, now: clock.now,
                                         runAfter: delayed.runAfter)
        link.onOpen = { [audio, speakers] in
            audio.deviceList = [speakers]
            audio.defaultOutputUID = "speakers"
        }
        link.onHandBack = { [audio, speakers, earbuds] in
            audio.deviceList = [speakers, earbuds]
            audio.defaultOutputUID = earbuds.uid
        }
        disconnectEarbuds()
    }

    private func connectEarbuds(inUse: Bool = true) {
        audio.deviceList = [speakers, earbuds]
        audio.defaultOutputUID = inUse ? earbuds.uid : "speakers"
    }

    private func disconnectEarbuds() {
        audio.deviceList = [speakers]
        audio.defaultOutputUID = "speakers"
    }

    /// Lets the model's tasks finish.
    private func settle(_ times: Int = 1) async {
        for _ in 0..<times {
            delayed.fireAll()
            for _ in 0..<20 { await Task.yield() }
        }
    }

    /// Chooses a codec for the earbuds, which then connect.
    private func connect(with codec: String? = "l2hc", inUse: Bool = true) {
        model.start()
        model.setCodec(codec, for: address)
        connectEarbuds(inUse: inUse)
        model.devicesChanged()
    }

    private func activate(with codec: String = "l2hc") async {
        connect(with: codec)
        await settle()
        clock.advance(10)
    }

    /// The model of the next launch.
    private func nextModel() -> HeadphoneStreamViewModel {
        HeadphoneStreamViewModel(audio: audio, link: link, router: router, settings: store.settings, now: clock.now,
                                 runAfter: delayed.runAfter)
    }

    @Test func leavesPairsWithoutAChoiceToMacOS() async {
        connect(with: nil)
        await settle()
        #expect(model.state == .waiting && !model.isEnabled)
        #expect(model.status(of: address) == nil)
        #expect(link.log.isEmpty)
        #expect(!link.announced)
    }

    @Test func takesOverWhenTheHeadphonesBecomeTheOutput() async {
        await activate()
        #expect(model.state == .active)
        #expect(link.announced)
        #expect(link.log == ["open 00-11-22-AA-BB-CC"])
        #expect(link.codec?.id == "l2hc" && model.status(of: address) == nil)
        #expect(router.sink != nil)
        #expect(model.volume == 0.2)
        #expect(link.volumes == [0.2])
    }

    /// Takes over with one app playing (10) and one paused (11), then runs the checks after it.
    private func playCommands(after sounds: [AudioObjectID: Bool]) async -> Int {
        var commands = 0
        model.onPlay = { commands += 1 }
        router.sounds = [10: true, 11: false]
        await activate()
        router.sounds = sounds
        for _ in 0..<20 { await settle() }
        return commands
    }

    @Test func resumesWhatTheTakeoverPaused() async {
        #expect(await playCommands(after: [10: false, 11: false]) == 1)
    }

    /// Lets tasks finish, then timers fire, but not what follows from those.
    private func turn() async {
        for _ in 0..<20 { await Task.yield() }
        delayed.fireAll()
    }

    /// Switches codecs after `silence` seconds without sound, with a browser that keeps a silent stream
    /// running and so never looks stopped.
    private func playCommands(silence: TimeInterval, silenceAfter: TimeInterval) async -> Int {
        var commands = 0
        model.onPlay = { commands += 1 }
        router.sounds = [10: true]
        await activate()
        for _ in 0..<20 { await settle() }
        router.silence = silence
        model.setCodec("ldac", for: address)
        for _ in 0..<5 where model.state != .connecting { await turn() }
        router.silence = silenceAfter
        for _ in 0..<20 { await settle() }
        #expect(model.state == .active)
        return commands
    }

    @Test func soundGoesOnAfterTheFirstTakeover() async {
        var commands = 0
        model.onPlay = { commands += 1 }
        router.sounds = [10: true]
        router.silence = 0.2
        connect()
        #expect(router.listened == 1)
        delayed.fireAll()
        #expect(model.state == .connecting)
        router.silence = 4
        for _ in 0..<20 { await settle() }
        #expect(model.isActive && commands == 1)
    }

    @Test func soundGoesOnAfterACodecSwitch() async {
        #expect(await playCommands(silence: 0.1, silenceAfter: 6) == 1)
    }

    @Test func aCodecSwitchStartsNothingThatWasPausedOrGoesOn() async {
        #expect(await playCommands(silence: 60, silenceAfter: 66) == 0)
        #expect(await playCommands(silence: 0.1, silenceAfter: 0.1) == 0)
    }

    /// The timer of a failed pair goes off while another pair plays.
    @Test func aFailedPairIsNotLeftAloneForGood() async {
        link.openError = HeadphoneLinkError(message: "No.")
        await activate()
        #expect(model.state == .waiting)
        link.openError = nil
        model.setCodec("ldac", for: othersAddress)
        link.onHandBack = { [audio, speakers, others, earbuds] in audio.deviceList = [speakers, others, earbuds] }
        audio.deviceList = [speakers, others, earbuds]
        audio.defaultOutputUID = others.uid
        model.devicesChanged()
        await settle(3)
        #expect(model.isActive && model.headphoneAddress == othersAddress)
        audio.defaultOutputUID = earbuds.uid
        audio.deviceList = [speakers, earbuds]
        clock.advance(100)
        model.outputChanged()
        await settle(3)
        #expect(model.isActive && model.headphoneAddress == address)
    }

    @Test func anOutputChosenWhileConnectingKeepsTheSound() async {
        connect()
        delayed.fireAll()
        #expect(model.state == .connecting && model.takesSound)
        model.pause()
        #expect(!model.takesSound)
        await settle()
        #expect(model.state == .paused && router.sink == nil)
        model.resume()
        #expect(model.isActive && router.sink != nil)
    }

    @Test func choosingTheHeadphonesAgainWhileConnectingUndoesThat() async {
        connect()
        delayed.fireAll()
        model.pause()
        model.resume()
        await settle()
        #expect(model.isActive && router.sink != nil)
    }

    @Test func leavesPlayersThatWentOnOrWerePausedAlone() async {
        #expect(await playCommands(after: [10: true, 11: false]) == 0)
    }

    @Test func leavesPlayersThatQuitAlone() async {
        #expect(await playCommands(after: [11: false]) == 0)
    }

    @Test func remembersLowLatencyOnceChosen() async {
        #expect(link.lowLatencyChoice == nil)  // left as the headphones have it
        link.lowLatency = false
        await activate()
        model.setLowLatency(true)
        let nextLink = FakeHeadphoneLink()
        _ = HeadphoneStreamViewModel(audio: audio, link: nextLink, router: router, settings: store.settings)
        #expect(nextLink.lowLatencyChoice == true)
    }

    @Test func showsLowLatencyOnlyWhileConnected() async {
        link.lowLatency = false
        model.refresh()
        #expect(model.lowLatency == nil)
        await activate()
        model.refresh()
        #expect(model.lowLatency == false)
        model.setLowLatency(true)
        #expect(link.lowLatency == true && model.lowLatency == true)
        link.lowLatency = false  // the headphones refused
        model.refresh()
        #expect(model.lowLatency == false)
    }

    @Test func waitsUntilTheyAreTheOutput() async {
        connect(inUse: false)
        await settle()
        #expect(model.state == .waiting)
        #expect(model.status(of: address) == "L2HC starts when these are the Mac's output.")
        audio.defaultOutputUID = earbuds.uid
        model.outputChanged()
        await settle()
        #expect(model.state == .active)
    }

    @Test func leavesCallsAlone() async {
        audio.sampleRates[2] = 16000
        await activate()
        #expect(model.state == .waiting)
        #expect(link.log.isEmpty)
        // L2HC starts by itself once the call ends.
        audio.sampleRates[2] = 44100
        await settle(2)
        #expect(model.state == .active)
    }

    @Test func leavesThemIfTheyDisconnectWhileSettling() async {
        connect()
        disconnectEarbuds()
        model.devicesChanged()
        await settle()
        #expect(link.log.isEmpty)
    }

    @Test func neverStartsLoud() async {
        audio.volumes["2/out"] = 1
        await activate()
        #expect(model.volume == HeadphoneStreamViewModel.maxStartVolume)
    }

    /// macOS remembers the volume, so it is told the one set here; else it would go back to its own.
    @Test func macOSGetsTheVolumeBack() async {
        await activate()
        model.volume = 0.1
        #expect(audio.setVolumeCalls.isEmpty)
        // Their microphone is a device of its own, with the same address.
        let microphone = AudioDevice.make(9, "00-11-22-AA-BB-CC:input", name: earbuds.name, inputs: 1)
        link.onHandBack = { [audio, speakers, earbuds] in
            audio.deviceList = [speakers, microphone, earbuds]
            audio.defaultOutputUID = earbuds.uid
        }
        model.setCodec(nil, for: address)
        for _ in 0..<20 { await Task.yield() }
        #expect(audio.setVolumeCalls.map(\.volume) == [0.1] && audio.setVolumeCalls.first?.id == earbuds.id)
        // It set its own right after that.
        await settle()
        #expect(audio.setVolumeCalls.map(\.volume) == [0.1, 0.1])
        // From then on macOS's counts.
        audio.volumes["2/out"] = 0.4
        model.setCodec("l2hc", for: address)
        await settle()
        #expect(model.isActive && model.volume == 0.4)
    }

    @Test func keepsTheVolumeOverACodecSwitch() async {
        await activate()
        model.volume = 0.7
        audio.volumes["2/out"] = 0.7
        model.setCodec("ldac", for: address)
        await settle(3)
        #expect(model.isActive && model.volume == 0.7 && link.volumes.last == 0.7)
    }

    /// Put into their case, they leave without macOS being told; its number may be louder.
    @Test func keepsTheVolumeWhenTheyComeBack() async {
        await activate()
        model.volume = 0.1
        link.onEvent?(.lost)
        disconnectEarbuds()
        model.devicesChanged()
        await settle()
        connectEarbuds()
        model.devicesChanged()
        await settle()
        #expect(model.isActive && model.volume == 0.1)
    }

    /// Their sound would come out of the speakers while they change hands.
    @Test func appsAreSilentWhileTheHeadphonesChangeHands() async {
        connect()
        #expect(!router.isSilenced)
        delayed.fireAll()
        #expect(model.state == .connecting && router.isSilenced)
        await settle()
        #expect(model.isActive && !router.isSilenced)
        link.onHandBack = { [audio, speakers, earbuds, router] in
            #expect(router.isSilenced)
            audio.deviceList = [speakers, earbuds]
            audio.defaultOutputUID = earbuds.uid
        }
        model.setCodec(nil, for: address)
        #expect(router.isSilenced)
        await settle()
        #expect(model.state == .waiting && !router.isSilenced && router.sink == nil)
    }

    @Test func anotherOutputChosenWhileConnectingIsHeardAtOnce() async {
        connect()
        delayed.fireAll()
        model.pause()
        #expect(!router.isSilenced)
        await settle()
        #expect(model.state == .paused && !router.isSilenced && router.sink == nil)
    }

    @Test func pausesThePlayerWhenTheyLeave() async {
        var pauses = 0
        model.onPause = { pauses += 1 }
        await activate()
        link.onEvent?(.lost)
        #expect(router.isSilenced && pauses == 0)
        await settle(3)
        #expect(!router.isSilenced && pauses == 1)
    }

    @Test func soundIsHeardAgainAfterAFailure() async {
        link.openError = HeadphoneLinkError(message: "No.", isFinal: true)
        await activate()
        #expect(model.state == .failed("No.") && !router.isSilenced)
    }

    /// What they report before DeskHub has set its volume is theirs, and may be loud.
    @Test func aVolumeToldWhileConnectingIsNotKept() async {
        connect()
        delayed.fireAll()
        link.onEvent?(.volume(1))
        link.openError = HeadphoneLinkError(message: "No.", isFinal: true)
        await settle()
        #expect(audio.setVolumeCalls.isEmpty)
    }

    @Test func staysMutedOverACodecSwitch() async {
        await activate()
        model.toggleMute()
        audio.volumes["2/out"] = 0
        model.setCodec("ldac", for: address)
        await settle(3)
        #expect(audio.setVolumeCalls.first?.volume == 0)
        #expect(model.isActive && model.isMuted && model.volume == 0.2 && link.volumes.last == 0)
        // Turned up on the headphones themselves.
        clock.advance(10)
        link.onEvent?(.volume(0))
        #expect(model.isMuted)
        link.onEvent?(.volume(0.3))
        #expect(!model.isMuted && model.volume == 0.3)
    }

    /// Lets every try run out: each waits, then settles.
    private func failForGood() async {
        await activate()
        await settle(2 * HeadphoneStreamViewModel.retryDelays.count)
    }

    @Test func goesBackToMacOSOnFailureAndTriesAFewTimes() async {
        link.openError = HeadphoneLinkError(message: "No.")
        await activate()
        #expect(model.state == .waiting)
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "hand back"])
        #expect(router.sink == nil)
        model.devicesChanged()  // doesn't cut the wait short
        #expect(model.status(of: address) == "Trying L2HC again in a moment…")
        await settle(2 * HeadphoneStreamViewModel.retryDelays.count)
        #expect(model.state == .failed("No."))
        let tries = (1 + HeadphoneStreamViewModel.retryDelays.count) * 2
        #expect(link.log.count == tries)
        model.devicesChanged()
        await settle()
        #expect(link.log.count == tries)
        // The next connection is a fresh start.
        link.openError = nil
        disconnectEarbuds()
        model.devicesChanged()
        #expect(model.state == .waiting)
        connectEarbuds()
        model.devicesChanged()
        await settle()
        #expect(model.state == .active)
    }

    /// The takeover fails, and macOS then connects the earbuds without sound, so they are no output.
    private func strand() async {
        link.openError = HeadphoneLinkError(message: "No.")
        link.linked = true
        link.onHandBack = {}
        await activate()
    }

    /// From now on macOS gets their sound back.
    private func unstrand() {
        link.openError = nil
        link.onHandBack = { [audio, speakers, earbuds] in
            audio.deviceList = [speakers, earbuds]
            audio.defaultOutputUID = "speakers"
        }
    }

    @Test func getsHeadphonesBackThatMacOSConnectedWithoutSound() async {
        await strand()
        #expect(model.state == .waiting && model.lacksSound)
        model.devicesChanged()  // some other device; doesn't end the tries
        #expect(model.status(of: address) == "Trying L2HC again in a moment…")
        unstrand()
        await settle(3)
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "hand back", "hand back", "open 00-11-22-AA-BB-CC"])
        #expect(model.isActive && !model.lacksSound)
    }

    @Test func saysSoWhenMacOSNeverGetsTheirSoundBack() async {
        var pauses = 0
        model.onPause = { pauses += 1 }
        await strand()
        await settle(2 * HeadphoneStreamViewModel.retryDelays.count)
        #expect(model.state == .failed(HeadphoneStreamViewModel.noSound) && !router.isSilenced)
        #expect(link.log.filter { $0 == "hand back" }.count == 1 + HeadphoneStreamViewModel.retryDelays.count)
        #expect(pauses == 1)  // not what plays elsewhere by then
        unstrand()
        model.retry()
        await settle(3)
        #expect(model.isActive)
    }

    @Test func connectingStrandedHeadphonesByHandIsAFreshStart() async {
        await strand()
        await settle(2 * HeadphoneStreamViewModel.retryDelays.count)
        link.openError = nil
        connectEarbuds()
        model.devicesChanged()
        #expect(model.state == .waiting && !model.lacksSound)
        await settle()
        #expect(model.isActive)
    }

    @Test func strandedHeadphonesDoNotKeepAnotherPairWaiting() async {
        await activate()
        model.setCodec("ldac", for: othersAddress)
        link.linked = true
        link.onHandBack = { [audio, speakers, others] in audio.deviceList = [speakers, others] }
        audio.deviceList = [speakers, others]
        audio.defaultOutputUID = others.uid
        model.devicesChanged()
        model.outputChanged()
        await settle(4)
        #expect(model.isActive && model.headphoneAddress == othersAddress)
        #expect(link.log.filter { $0 == "hand back" }.count == 1)
    }

    @Test func strandedHeadphonesConnectedByHandWhileAnotherPairPlaysAreNotLeftAlone() async {
        await strand()
        await settle(2 * HeadphoneStreamViewModel.retryDelays.count)
        link.openError = nil
        model.setCodec("ldac", for: othersAddress)
        audio.deviceList = [speakers, others]
        audio.defaultOutputUID = others.uid
        model.devicesChanged()
        await settle(2)
        #expect(model.isActive && model.headphoneAddress == othersAddress)
        link.onHandBack = { [audio, speakers, others, earbuds] in audio.deviceList = [speakers, others, earbuds] }
        audio.deviceList = [speakers, earbuds]
        model.devicesChanged()
        audio.defaultOutputUID = earbuds.uid
        clock.advance(100)
        model.outputChanged()
        await settle(4)
        #expect(model.isActive && model.headphoneAddress == address)
    }

    @Test func quittingGetsStrandedHeadphonesBack() async {
        await strand()
        #expect(model.needsShutDown)
        unstrand()
        await model.shutDown()
        #expect(model.state == .off && audio.defaultOutputUID == earbuds.uid)
        #expect(link.log.filter { $0 == "hand back" }.count == 2)
    }

    @Test func anOutputChosenWhileTheyAreStrandedStays() async {
        await strand()
        unstrand()
        audio.deviceList = [speakers, others]
        audio.defaultOutputUID = others.uid
        link.onHandBack = { [audio, speakers, others, earbuds] in audio.deviceList = [speakers, others, earbuds] }
        model.outputChanged()
        await settle(3)
        #expect(audio.defaultOutputUID == others.uid && model.state == .waiting && !model.lacksSound)
    }

    @Test func choosingMacOSsCodecAlsoGetsStrandedHeadphonesBack() async {
        await strand()
        unstrand()
        model.setCodec(nil, for: address)
        await settle(2)
        #expect(model.state == .waiting && !model.lacksSound)
        #expect(audio.defaultOutputUID == earbuds.uid)
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "hand back", "hand back"])
    }

    @Test func doesNotRepeatWhatCannotWork() async {
        link.openError = HeadphoneLinkError(message: "No L2HC.", isFinal: true)
        await activate()
        #expect(model.state == .failed("No L2HC."))
    }

    @Test func recoversOnItsOwnFromAFailure() async {
        link.openError = HeadphoneLinkError(message: "No.")
        await activate()
        link.openError = nil
        await settle(2)
        #expect(model.state == .active)
    }

    @Test func goingBackToMacOSsCodecEndsTheTries() async {
        link.openError = HeadphoneLinkError(message: "No.")
        await activate()
        model.setCodec(nil, for: address)
        await settle(2)
        #expect(model.state == .waiting && model.status(of: address) == nil)
        #expect(link.log.count == 2)
    }

    @Test func takesThemOverAgainWhenOnlyTheStreamDrops() async {
        await activate()
        link.linked = true
        link.onEvent?(.lost)
        await settle()
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "close", "hand back"])
        await settle(2)
        #expect(model.state == .active)
        // Dropping again and again ends in a failure, not a loop.
        for _ in 0..<5 where model.isActive {
            link.onEvent?(.lost)
            await settle(3)
        }
        #expect(model.state == .failed("The L2HC connection keeps dropping."))
    }

    @Test func aSteadyStreamStartsTheCountAfresh() async {
        await activate()
        link.linked = true
        for _ in 0..<6 {
            clock.advance(HeadphoneStreamViewModel.steadyTime + 1)
            link.onEvent?(.lost)
            await settle(3)
            #expect(model.state == .active)
        }
    }

    @Test func triesAgainWhenAsked() async {
        link.openError = HeadphoneLinkError(message: "No.")
        await failForGood()
        link.openError = nil
        model.retry()
        await settle()
        #expect(model.state == .active)
    }

    @Test func handsBackForMacOSsCodec() async {
        await activate()
        model.setCodec(nil, for: address)
        #expect(router.sink == nil)
        await settle()
        #expect(model.state == .waiting)
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "hand back"])
        #expect(audio.defaultOutputUID == earbuds.uid)
        #expect(!link.announced)
        #expect(store.settings.headphoneCodecs.isEmpty)
    }

    @Test func handsBackForMacOSsCodecWhileConnecting() async {
        connect()
        delayed.fireAll()
        #expect(model.state == .connecting && model.status(of: address) == "Connecting with L2HC…")
        model.setCodec(nil, for: address)
        await settle()
        #expect(model.state == .waiting)
        #expect(link.log.last == "hand back")
        #expect(router.sink == nil)
    }

    @Test func startsOverWithAnotherCodec() async {
        await activate()
        model.setCodec("sbc-xq", for: address)
        #expect(!model.isActive && router.sink == nil)
        await settle(2)
        #expect(model.state == .active && router.sink != nil)
        #expect(link.codec?.id == "sbc-xq" && link.quality == SBCCodec().qualities[0])
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "hand back", "open 00-11-22-AA-BB-CC"])
        #expect(!link.announced)  // only L2HC needs that
    }

    @Test func aCodecChosenWhileConnectingIsTheOneUsed() async {
        connect()
        delayed.fireAll()
        #expect(model.state == .connecting)
        model.setCodec("ldac", for: address)
        await settle(2)
        #expect(model.state == .active && link.codec?.id == "ldac")
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "hand back", "open 00-11-22-AA-BB-CC"])
    }

    /// The failure of a codec that is no longer wanted doesn't count.
    @Test func aCodecChosenWhileAnotherFailsIsTriedAtOnce() async {
        connect()
        link.openError = HeadphoneLinkError(message: "No.", isFinal: true)
        delayed.fireAll()
        model.setCodec("ldac", for: address)
        link.onHandBack = { [audio, speakers, earbuds, link] in
            audio.deviceList = [speakers, earbuds]
            audio.defaultOutputUID = earbuds.uid
            link.openError = nil
        }
        await settle(2)
        #expect(model.state == .active && link.codec?.id == "ldac")
    }

    private let sbc: [UInt8] = [0, 0, 0x3F, 0xFF, 2, 53], ldac: [UInt8] = [0, 0xFF, 0x2D, 1, 0, 0, 0xAA, 0, 0x3C, 7]

    private func offered(by model: HeadphoneStreamViewModel) -> [String] {
        model.codecs(for: address, name: earbuds.name).map(\.id)
    }

    @Test func learnsWhichCodecsAPairHas() async {
        #expect(!model.knowsCodecs(of: address) && offered(by: model) == HeadphoneCodecs.all.map(\.id))
        link.told = [sbc, ldac]
        await activate()
        #expect(model.knowsCodecs(of: address) && !model.knowsCodecs(of: othersAddress))
        for model in [model, nextModel()] { #expect(offered(by: model) == ["l2hc", "ldac", "sbc-xq"]) }
    }

    @Test func aCodecTheyDontHaveStaysChosenUntilAnotherIs() async {
        link.told = [sbc]
        link.openError = HeadphoneLinkError(message: "They don't have it.", isFinal: true)
        await activate(with: "ldac")
        #expect(model.state == .failed("They don't have it."))
        #expect(model.status(of: address) == "They don't have it.")
        #expect(offered(by: model) == ["l2hc", "ldac", "sbc-xq"])
        link.openError = nil
        model.setCodec("sbc-xq", for: address)
        await settle()
        #expect(model.state == .active)
        #expect(offered(by: model) == ["l2hc", "sbc-xq"])
    }

    @Test func remembersTheCodecOfEachPair() async {
        model.start()
        model.setCodec("l2hc", for: address)
        model.setCodec("ldac", for: othersAddress)
        connectEarbuds()
        let next = nextModel()
        next.start()
        #expect(next.codec(for: othersAddress)?.id == "ldac")
        await settle()
        #expect(next.state == .active && link.codec?.id == "l2hc")
    }

    /// The first version had one switch, for all Huawei headphones.
    @Test func turnsTheOldSettingIntoAChoice() async {
        store.settings.l2hcEnabled = true
        audio.deviceList = [speakers, others]
        model.start()
        #expect(!model.isEnabled && store.settings.l2hcEnabled)
        var changes = 0
        model.onEnabledChange = { changes += 1 }
        connectEarbuds()
        model.devicesChanged()
        #expect(store.settings.headphoneCodecs == [address: "l2hc"] && !store.settings.l2hcEnabled)
        #expect(link.announced && changes == 1)
        await settle()
        #expect(model.state == .active)
    }

    @Test func soundReturnsToTheMacWhenTheyLeave() async {
        await activate()
        link.onEvent?(.lost)
        #expect(model.state == .waiting)
        #expect(router.sink == nil)
        await settle()
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "close"])  // and are not called back
    }

    @Test func pausesWhenTheUserChoosesAnotherOutput() async {
        await activate()
        model.outputChanged()
        #expect(model.state == .paused)
        #expect(router.sink == nil)
        model.resume()
        #expect(model.state == .active)
        #expect(router.sink != nil)
    }

    @Test func keepsPlayingWhenMacOSChangesTheOutput() async {
        await activate()
        audio.deviceList = [.make(3, "monitor", outputs: 2)]
        audio.defaultOutputUID = "monitor"
        model.devicesChanged()
        model.outputChanged()
        #expect(model.state == .active)
    }

    @Test func followsVolumeSetOnTheHeadphones() async {
        await activate()
        link.onEvent?(.volume(0.6))
        #expect(model.volume == 0.6)
        // Echoes of a drag are ignored.
        model.volume = 0.3
        link.onEvent?(.volume(0.5))
        #expect(model.volume == 0.3)
    }

    @Test func mutesAndUnmutes() async {
        await activate()
        model.toggleMute()
        #expect(link.volumes.last == 0)
        #expect(model.volume == 0.2)
        model.toggleMute()
        #expect(link.volumes.last == 0.2)
    }

    @Test func needsAudioCapturePermission() async {
        router.access = .denied
        router.grants = false
        await activate()
        #expect(link.log.isEmpty)
        if case .failed = model.state {} else { Issue.record("expected a failure, got \(model.state)") }
    }

    @Test func givesThemBackBeforeQuitting() async {
        await activate()
        await model.shutDown()
        #expect(link.log.last == "hand back")
        #expect(model.state == .off)
        #expect(store.settings.headphoneCodecs == [address: "l2hc"])  // on again at the next launch
    }

    @Test func givesThemBackWhenQuittingWhileConnecting() async {
        connect()
        delayed.fireAll()
        #expect(model.state == .connecting)
        #expect(model.isHolding)  // so quitting waits
        await model.shutDown()
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "hand back"])
    }

    @Test func remembersTheBitrateOfEachCodec() async {
        await activate()
        let l2hc = L2HCCodec(), ldac = LDACCodec()
        #expect(model.quality(of: l2hc).id == "auto" && link.quality == l2hc.qualities[0])
        model.setQuality("256", of: l2hc)
        #expect(link.quality == .fixed(256))
        model.setQuality("no such", of: l2hc)
        #expect(model.quality(of: l2hc).id == "256")
        model.setQuality("660", of: ldac)
        #expect(link.quality == .fixed(256))  // L2HC still plays
        let next = nextModel()
        #expect(next.quality(of: l2hc).id == "256" && next.quality(of: ldac).id == "660")
        model.setQuality("auto", of: l2hc)
        #expect(store.settings.codecQualities == ["ldac": "660"])
    }

    /// Other headphones connect while L2HC plays, and macOS makes them the output.
    private func connectOthers() {
        audio.deviceList = [speakers, others]
        audio.defaultOutputUID = others.uid
        model.devicesChanged()
        model.outputChanged()
    }

    @Test func soundGoesToOtherHeadphonesThatConnect() async {
        await activate()
        connectOthers()
        #expect(model.state == .paused && router.sink == nil)
        // They leave again: back to the ones before.
        clock.advance(100)
        disconnectEarbuds()
        model.devicesChanged()
        model.outputChanged()
        #expect(model.state == .active && router.sink != nil)
    }

    /// DeskHub plays to one pair at a time.
    @Test func movesToOtherHeadphonesWithACodecOfTheirOwn() async {
        await activate()
        model.setCodec("ldac", for: othersAddress)
        var returned: [String] = []
        model.onQuietReturn = { returned.append($0) }
        // macOS likes to switch to headphones that connect.
        link.onHandBack = { [audio, speakers, others, earbuds] in
            audio.deviceList = [speakers, others, earbuds]
            audio.defaultOutputUID = earbuds.uid
        }
        link.onOpen = { [audio, speakers, earbuds] in
            audio.deviceList = [speakers, earbuds]
            audio.defaultOutputUID = "speakers"
        }
        connectOthers()
        #expect(model.state == .paused)
        await settle()
        #expect(audio.defaultOutputUID == others.uid && returned == [earbuds.uid])
        await settle()
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "hand back", "open 00-11-22-AA-BB-DD"])
        #expect(model.state == .active && model.headphoneAddress == othersAddress && link.codec?.id == "ldac")
    }

    @Test func aPausedPairGoesBackWithoutTheSound() async {
        await activate()
        model.pause()
        model.setCodec(nil, for: address)
        await settle()
        #expect(link.log.last == "hand back" && model.state == .waiting)
        #expect(audio.defaultOutputUID == "speakers")
    }

    @Test func anotherOutputChosenAfterOtherHeadphonesStays() async {
        await activate()
        connectOthers()
        clock.advance(100)
        audio.defaultOutputUID = "speakers"
        model.outputChanged()
        disconnectEarbuds()
        model.devicesChanged()
        #expect(model.state == .paused)
    }

    @Test func givesBackAPausedStreamThatDropsButKeepsTheOutput() async {
        await activate()
        model.pause()
        link.linked = true
        link.onEvent?(.lost)
        await settle(3)
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "close", "hand back"])
        #expect(audio.defaultOutputUID == "speakers")
        #expect(model.state == .waiting)
    }

    @Test func givesBackAfterADropEvenWithMacOSsCodecChosen() async {
        await activate()
        link.linked = true
        link.onEvent?(.lost)
        model.setCodec(nil, for: address)
        #expect(model.needsShutDown)
        await settle(3)
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "close", "hand back"])
        #expect(model.state == .waiting && !model.needsShutDown)
    }

    @Test func givesBackAfterADropWhenQuitting() async {
        await activate()
        link.linked = true
        link.onEvent?(.lost)
        await model.shutDown()
        #expect(link.log.last == "hand back")
        await settle()
        #expect(link.log.filter { $0 == "hand back" }.count == 1)
    }
}
