import CoreAudio
import Foundation
import Testing
@testable import DeskHub

@MainActor
@Suite("L2HCViewModel")
struct L2HCViewModelTests {
    let audio = FakeAudioDeviceService()
    let link = FakeL2HCLink()
    let router = FakeAudioRouter()
    let store = TestDefaults()
    let clock = TestClock()
    let delayed = DelayedWork()
    let model: L2HCViewModel

    let speakers = AudioDevice.make(1, "speakers", name: "Speakers", outputs: 2)
    let earbuds = AudioDevice.make(2, "00-11-22-AA-BB-CC:output", name: "HUAWEI FreeClip 2", inputs: 1, outputs: 2)

    init() {
        audio.sampleRates = [1: 48000, 2: 44100]
        audio.volumes = ["2/out": 0.2]
        model = L2HCViewModel(audio: audio, link: link, router: router, settings: store.settings, now: clock.now,
                              runAfter: delayed.runAfter)
        connectEarbuds(inUse: false)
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
    private func settle() async {
        delayed.fireAll()
        for _ in 0..<20 { await Task.yield() }
    }

    private func activate() async {
        model.isEnabled = true
        connectEarbuds()
        model.devicesChanged()
        await settle()
        clock.advance(10)
    }

    @Test func doesNothingWhileOff() async {
        model.start()
        connectEarbuds()
        model.devicesChanged()
        await settle()
        #expect(model.state == .off)
        #expect(link.log.isEmpty)
        #expect(!link.announced)
    }

    @Test func takesOverWhenTheHeadphonesBecomeTheOutput() async {
        await activate()
        #expect(model.state == .active)
        #expect(link.announced)
        #expect(link.log == ["open 00-11-22-AA-BB-CC"])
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
        let nextLink = FakeL2HCLink()
        _ = L2HCViewModel(audio: audio, link: nextLink, router: router, settings: store.settings)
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
        model.isEnabled = true
        connectEarbuds(inUse: false)
        model.devicesChanged()
        await settle()
        #expect(model.state == .waiting)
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
        await settle()
        await settle()
        #expect(model.state == .active)
    }

    @Test func leavesThemIfTheyDisconnectWhileSettling() async {
        model.isEnabled = true
        connectEarbuds()
        model.devicesChanged()
        disconnectEarbuds()
        model.devicesChanged()
        await settle()
        #expect(link.log.isEmpty)
    }

    @Test func neverStartsLoud() async {
        audio.volumes["2/out"] = 1
        await activate()
        #expect(model.volume == L2HCViewModel.maxStartVolume)
    }

    /// Lets every try run out: each waits, then settles.
    private func failForGood() async {
        await activate()
        for _ in L2HCViewModel.retryDelays { await settle(); await settle() }
    }

    @Test func goesBackToMacOSOnFailureAndTriesAFewTimes() async {
        link.openError = L2HCError(message: "No.")
        await activate()
        #expect(model.state == .waiting)
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "hand back"])
        #expect(router.sink == nil)
        model.devicesChanged()  // doesn't cut the wait short
        #expect(model.panelStatus == "Trying L2HC again in a moment…")
        for _ in L2HCViewModel.retryDelays { await settle(); await settle() }
        #expect(model.state == .failed("No."))
        let tries = (1 + L2HCViewModel.retryDelays.count) * 2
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

    @Test func doesNotRepeatWhatCannotWork() async {
        link.openError = L2HCError(message: "No L2HC.", isFinal: true)
        await activate()
        #expect(model.state == .failed("No L2HC."))
    }

    @Test func recoversOnItsOwnFromAFailure() async {
        link.openError = L2HCError(message: "No.")
        await activate()
        link.openError = nil
        await settle()
        await settle()
        #expect(model.state == .active)
    }

    @Test func turningOffEndsTheTries() async {
        link.openError = L2HCError(message: "No.")
        await activate()
        model.isEnabled = false
        await settle()
        await settle()
        #expect(model.state == .off)
        #expect(link.log.count == 2)
    }

    @Test func takesThemOverAgainWhenOnlyTheStreamDrops() async {
        await activate()
        link.linked = true
        link.onEvent?(.lost)
        await settle()
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "close", "hand back"])
        await settle()
        await settle()
        #expect(model.state == .active)
        // Dropping again and again ends in a failure, not a loop.
        for _ in 0..<5 where model.isActive {
            link.onEvent?(.lost)
            for _ in 0..<3 { await settle() }
        }
        #expect(model.state == .failed("The L2HC connection keeps dropping."))
    }

    @Test func aSteadyStreamStartsTheCountAfresh() async {
        await activate()
        link.linked = true
        for _ in 0..<6 {
            clock.advance(L2HCViewModel.steadyTime + 1)
            link.onEvent?(.lost)
            for _ in 0..<3 { await settle() }
            #expect(model.state == .active)
        }
    }

    @Test func triesAgainWhenAsked() async {
        link.openError = L2HCError(message: "No.")
        await failForGood()
        link.openError = nil
        model.retry()
        await settle()
        #expect(model.state == .active)
    }

    @Test func handsBackWhenTurnedOff() async {
        await activate()
        model.isEnabled = false
        #expect(router.sink == nil)
        await settle()
        #expect(model.state == .off)
        #expect(link.log.last == "hand back")
        #expect(!link.announced)
        #expect(!store.settings.l2hcEnabled)
    }

    @Test func handsBackWhenTurnedOffWhileConnecting() async {
        model.isEnabled = true
        connectEarbuds()
        model.devicesChanged()
        delayed.fireAll()
        #expect(model.state == .connecting)
        model.isEnabled = false
        await settle()
        #expect(model.state == .off)
        #expect(link.log.last == "hand back")
        #expect(router.sink == nil)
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

    @Test func remembersBeingOn() async {
        store.settings.l2hcEnabled = true
        connectEarbuds()
        model.start()
        await settle()
        #expect(model.state == .active)
    }

    @Test func givesThemBackBeforeQuitting() async {
        await activate()
        await model.shutDown()
        #expect(link.log.last == "hand back")
        #expect(store.settings.l2hcEnabled)  // on again at the next launch
    }

    @Test func givesThemBackWhenQuittingWhileConnecting() async {
        model.isEnabled = true
        connectEarbuds()
        model.devicesChanged()
        delayed.fireAll()
        #expect(model.state == .connecting)
        #expect(model.isHolding)  // so quitting waits
        await model.shutDown()
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "hand back"])
    }

    @Test func remembersTheBitrateChosen() async {
        #expect(model.quality.id == "auto" && link.quality.steps == [528, 256])
        model.setQuality("256")
        #expect(link.quality.steps == [256])
        model.setQuality("no such")
        #expect(model.quality.id == "256")
        let next = L2HCViewModel(audio: audio, link: link, router: router, settings: store.settings)
        #expect(next.quality.id == "256")
        model.setQuality("auto")
        #expect(store.settings.codecQualities.isEmpty)
    }

    @Test func startsOverWithAnotherCodec() async {
        let model = L2HCViewModel(audio: audio, link: link, router: router, settings: store.settings,
                                  codecs: [L2HCCodec(), MadeUpCodec()], now: clock.now, runAfter: delayed.runAfter)
        #expect(model.codecs(for: earbuds).map(\.id) == ["l2hc", "made-up"])
        #expect(model.codecs(for: .make(3, "00-11-22-AA-BB-DD:output", name: "Other Buds", outputs: 2)).map(\.id) == ["made-up"])
        model.isEnabled = true
        connectEarbuds()
        model.devicesChanged()
        await settle()
        #expect(model.state == .active && link.codec.id == "l2hc")
        model.setCodec("made-up")
        #expect(link.codec.id == "made-up" && link.quality.steps == [990, 660, 330])
        await settle()
        await settle()
        #expect(model.state == .active)
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "hand back", "open 00-11-22-AA-BB-CC"])
        #expect(store.settings.headphoneCodec == "made-up")
    }

    private let airPods = AudioDevice.make(7, "00-11-22-AA-BB-DD:output", name: "AirPods", outputs: 2)

    /// AirPods connect while L2HC plays, and macOS makes them the output.
    private func connectAirPods() {
        audio.deviceList = [speakers, airPods]
        audio.defaultOutputUID = airPods.uid
        model.devicesChanged()
        model.outputChanged()
    }

    @Test func soundGoesToOtherHeadphonesThatConnect() async {
        await activate()
        connectAirPods()
        #expect(model.state == .paused && router.sink == nil)
        // They leave again: back to the ones before.
        clock.advance(100)
        disconnectEarbuds()
        model.devicesChanged()
        model.outputChanged()
        #expect(model.state == .active && router.sink != nil)
    }

    @Test func anotherOutputChosenAfterOtherHeadphonesStays() async {
        await activate()
        connectAirPods()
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
        for _ in 0..<3 { await settle() }
        #expect(link.log == ["open 00-11-22-AA-BB-CC", "close", "hand back"])
        #expect(audio.defaultOutputUID == "speakers")
        #expect(model.state == .waiting)
    }

    @Test func givesBackAfterADropEvenWhenTurnedOff() async {
        await activate()
        link.linked = true
        link.onEvent?(.lost)
        model.isEnabled = false
        #expect(model.needsShutDown)
        for _ in 0..<3 { await settle() }
        #expect(link.log.last == "hand back")
        #expect(model.state == .off && !model.needsShutDown)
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
