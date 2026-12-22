import Foundation
import Synchronization
import Testing
@testable import DeskHub

@MainActor
@Suite("HeadphonesViewModel")
struct HeadphonesViewModelTests {
    let audio = FakeAudioDeviceService()
    let link = FakeL2HCLink()
    let bluetooth = FakeBluetoothHeadphones()
    let router = FakeAudioRouter()
    let store = TestDefaults()
    let delayed = DelayedWork()
    let l2hc: L2HCViewModel
    let sound: SoundViewModel
    let model: HeadphonesViewModel

    let speakers = AudioDevice.make(1, "speakers", name: "Speakers", outputs: 2)
    let earbuds = AudioDevice.make(2, "00-11-22-AA-BB-CC:output", name: "HUAWEI FreeClip 2", inputs: 1, outputs: 2)
    let others = AudioDevice.make(3, "00-11-22-AA-BB-DD:output", name: "Other Buds", outputs: 2)
    let boombox = AudioDevice.make(4, "00-11-22-AA-BB-EE:output", name: "Boombox", outputs: 2)

    init() {
        audio.sampleRates = [1: 48000, 2: 44100, 3: 48000, 4: 44100]
        audio.deviceList = [speakers, earbuds, others, boombox]
        audio.defaultOutputUID = "speakers"
        l2hc = L2HCViewModel(audio: audio, link: link, router: router, settings: store.settings, runAfter: delayed.runAfter)
        sound = SoundViewModel(audio: audio, settings: store.settings)
        model = HeadphonesViewModel(audio: audio, l2hc: l2hc, sound: sound, bluetooth: bluetooth,
                                    runAfter: delayed.runAfter) { address in
            BluetoothAudioInfo(isSpeaker: address.hasSuffix("EE"), battery: address.hasSuffix("CC") ? 80 : nil)
        }
        link.onOpen = { [audio, speakers] in
            audio.deviceList = [speakers]
            audio.defaultOutputUID = "speakers"
        }
        link.onHandBack = { [audio, speakers, earbuds] in
            audio.deviceList = [speakers, earbuds]
            audio.defaultOutputUID = earbuds.uid
        }
    }

    private func settle() async {
        delayed.fireAll()
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func listsBluetoothHeadphonesOnly() {
        model.refresh()
        #expect(model.headphones.map(\.name) == ["HUAWEI FreeClip 2", "Other Buds"])
        #expect(model.headphones.map { $0.codecs.map(\.name) } == [["L2HC"], []])
        #expect(model.headphones.map(\.battery) == [80, nil])
        #expect(model.headphones[0].codec == "AAC")
        #expect(model.headphones[0].sampleRate == 44100)
    }

    /// Both pairs are paired; only the speakers are connected.
    private func disconnectAll() {
        audio.deviceList = [speakers]
        bluetooth.pairedHeadphones = [PairedHeadphones(id: "00-11-22-AA-BB-CC", name: earbuds.name),
                                      PairedHeadphones(id: "00-11-22-AA-BB-DD", name: others.name)]
        model.refresh()
    }

    private let earbudsID = "00-11-22-AA-BB-CC", othersID = "00-11-22-AA-BB-DD"

    @Test func offersEveryPairOnce() {
        disconnectAll()
        #expect(model.choices.map(\.name) == ["HUAWEI FreeClip 2", "Other Buds"])
        #expect(model.choices.map(\.isConnected) == [false, false])
        #expect(model.selected == nil && model.summary == "Not connected")
        audio.deviceList = [speakers, others]
        model.refresh()
        #expect(model.choices.map(\.isConnected) == [false, true])
        #expect(bluetooth.asked.isEmpty)  // only ever connects when told to
    }

    @Test func showsThePairInUse() {
        model.refresh()
        #expect(model.selected?.id == earbudsID && !model.isInUse)
        audio.defaultOutputUID = others.uid
        model.refresh()
        #expect(model.selected?.id == othersID && model.isInUse)
        #expect(model.summary == "48 kHz")
        audio.defaultOutputUID = earbuds.uid
        model.refresh()
        #expect(model.summary == "AAC · 44.1 kHz")
        // The auto-switch pair is shown even while away, so it can be turned off.
        sound.setAutoSwitchOutput(RememberedDevice(uid: earbuds.uid, name: earbuds.name))
        disconnectAll()
        #expect(model.selected?.id == earbuds.uid && model.summary == "Not connected")
    }

    @Test func choosingConnectsAndPlaysOnceItsAudioIsThere() async {
        disconnectAll()
        model.choose(othersID)
        #expect(model.selected?.name == "Other Buds" && model.summary == "Connecting…")
        model.choose(othersID)
        #expect(bluetooth.asked == [othersID])
        audio.deviceList = [speakers, others]
        await settle()
        #expect(audio.defaultOutputUID == others.uid)
        #expect(model.connecting.isEmpty && model.isInUse)
    }

    @Test func choosingAnotherPairPausesL2HCAndBack() async {
        link.onOpen = { [audio, speakers, others] in
            audio.deviceList = [speakers, others]
            audio.defaultOutputUID = "speakers"
        }
        l2hc.isEnabled = true
        model.choose(earbudsID)
        await settle()
        #expect(l2hc.state == .active)
        model.choose(othersID)
        #expect(l2hc.state == .paused && audio.defaultOutputUID == others.uid)
        #expect(model.selected?.id == othersID && model.isInUse)
        model.choose(earbudsID)
        #expect(l2hc.state == .active)
        #expect(model.selected?.id == earbudsID && model.isInUse)
    }

    @Test func disconnectsAPairL2HCHas() async {
        l2hc.isEnabled = true
        model.choose(earbudsID)
        await settle()
        model.refresh()
        model.disconnectSelected()
        #expect(l2hc.state == .waiting && router.sink == nil)
        #expect(bluetooth.disconnected == [earbudsID])
        #expect(!link.log.contains("hand back"))
    }

    @Test func connectingStartsL2HCWhenItIsOn() async {
        disconnectAll()
        l2hc.isEnabled = true
        bluetooth.onConnect = { [audio, speakers, earbuds] in audio.deviceList = [speakers, earbuds] }
        model.choose(earbudsID)
        await settle()
        #expect(l2hc.state == .active)
    }

    @Test func tellsWhenConnectingFails() async {
        disconnectAll()
        bluetooth.answers = false
        model.choose(earbudsID)
        #expect(model.connecting == ["00-11-22-AA-BB-CC": .failed])
        // Answers, but its audio never comes.
        bluetooth.answers = true
        model.choose(earbudsID)
        for _ in 0..<25 { await settle() }
        #expect(model.connecting == ["00-11-22-AA-BB-CC": .failed])
        #expect(audio.defaultOutputUID == "speakers")
        #expect(model.selected?.id == earbudsID && model.summary.hasPrefix("Couldn't connect"))
        // They connect by themselves later.
        audio.deviceList = [speakers, earbuds]
        model.refresh()
        #expect(model.connecting.isEmpty)
    }

    @Test func turnsAutoSwitchOnForOnePair() throws {
        model.refresh()
        let first = model.headphones[0], second = model.headphones[1]
        model.setAutoSwitches(true, for: first)
        #expect(model.autoSwitches(first))
        #expect(store.settings.autoSwitchOutputUID == earbuds.uid)
        model.setAutoSwitches(true, for: second)
        #expect(!model.autoSwitches(first) && model.autoSwitches(second))
        // Turning off a pair that isn't chosen leaves the other alone.
        model.setAutoSwitches(false, for: first)
        #expect(model.autoSwitches(second))
        model.setAutoSwitches(false, for: second)
        #expect(sound.autoSwitchOutput == nil)
    }

    @Test func keepsTheAutoSwitchPairListedWhileAway() throws {
        sound.setAutoSwitchOutput(RememberedDevice(uid: earbuds.uid, name: earbuds.name))
        audio.deviceList = [speakers]
        model.refresh()
        let row = try #require(model.headphones.first)
        #expect(row.name == earbuds.name && !row.isConnected && !row.hasDetails)
        audio.deviceList = [speakers, earbuds]
        model.refresh()
        #expect(model.headphones.count == 1)
        #expect(model.headphones[0].isConnected && model.headphones[0].hasDetails)
        audio.deviceList = [speakers]
        model.setAutoSwitches(false, for: row)
        #expect(model.headphones.isEmpty)
    }

    @Test func switchesToL2HCAndBack() async throws {
        model.refresh()
        model.setCodec("l2hc", for: try #require(model.headphones.first))
        // They have to be the output for L2HC to start.
        #expect(audio.defaultOutputUID == earbuds.uid)
        await settle()
        #expect(l2hc.isActive)
        link.bitrate = 528
        link.battery = 75
        l2hc.refresh()
        model.refresh()
        // macOS no longer lists them, but they stay on the tab.
        let row = try #require(model.headphones.first)
        #expect(model.headphones.count == 1)
        #expect((row.codec, row.bitrate, row.battery) == ("L2HC", 528, 75))
        #expect(row.sampleRate == 48000)

        model.setCodec(nil, for: row)
        await settle()
        model.refresh()
        #expect(l2hc.state == .off)
        #expect(model.headphones.map(\.codec) == ["AAC"])
    }

    @Test func showsMacOSsCodecOncePerConnection() async {
        let reads = Mutex(0)
        let codecs = [earbudsID: MacOSCodec(name: "AAC", kbps: 192, isMaximum: true),
                      othersID: MacOSCodec(name: "SBC", kbps: 345, isMaximum: false)]
        func make() -> HeadphonesViewModel {
            HeadphonesViewModel(audio: audio, l2hc: l2hc, sound: sound, bluetooth: bluetooth, runAfter: delayed.runAfter,
                                settings: store.settings, readMacOSCodecs: {
                reads.withLock { $0 += 1 }
                return codecs
            }) { _ in BluetoothAudioInfo() }
        }
        let model = make()
        audio.defaultOutputUID = earbuds.uid
        model.refresh()
        #expect(model.summary == "AAC · 44.1 kHz")
        for _ in 0..<200 where model.headphones[0].bitrate == nil { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(model.summary == "AAC up to 192 kbps · 44.1 kHz")
        audio.defaultOutputUID = others.uid
        model.refresh()
        #expect(model.summary == "SBC 345 kbps · 48 kHz")
        #expect(reads.withLock { $0 } == 1)
        // Connected again: it may be another codec.
        audio.deviceList = [speakers, others]
        model.refresh()
        audio.deviceList = [speakers, earbuds, others]
        model.refresh()
        for _ in 0..<200 where reads.withLock({ $0 }) < 2 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(reads.withLock { $0 } == 2)
        // Remembered for the next start.
        let next = make()
        next.refresh()
        #expect(next.headphones.map(\.bitrate) == [192, 345])
    }

    @Test func choosingAnotherPairLeavesAFailureBehind() {
        disconnectAll()
        bluetooth.answers = false
        model.choose(earbudsID)
        #expect(model.summary.hasPrefix("Couldn't connect"))
        audio.deviceList = [speakers, others]
        model.choose(othersID)
        #expect(model.selected?.id == othersID && model.isInUse && model.connecting.isEmpty)
    }

    @Test func aPairStillConnectingDoesNotTakeTheSoundFromALaterChoice() async {
        disconnectAll()
        model.choose(earbudsID)
        audio.deviceList = [speakers, others]
        model.choose(othersID)
        audio.deviceList = [speakers, others, earbuds]
        await settle()
        #expect(audio.defaultOutputUID == others.uid && model.connecting.isEmpty)
    }

    @Test func autoSwitchToAnotherKindOfOutputCanBeTurnedOff() {
        sound.setAutoSwitchOutput(RememberedDevice(uid: "usb-dac", name: "USB DAC"))
        model.refresh()
        #expect(model.otherAutoSwitch?.name == "USB DAC")
        model.turnOffAutoSwitch()
        #expect(model.otherAutoSwitch == nil && sound.autoSwitchOutput == nil)
        sound.setAutoSwitchOutput(RememberedDevice(uid: others.uid, name: others.name))
        #expect(model.otherAutoSwitch == nil)  // it has a switch of its own
    }
}
