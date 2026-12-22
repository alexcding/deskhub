import Foundation
import Synchronization
import Testing
@testable import DeskHub

@MainActor
@Suite("HeadphonesViewModel")
struct HeadphonesViewModelTests {
    let audio = FakeAudioDeviceService()
    let link = FakeHeadphoneLink()
    let bluetooth = FakeBluetoothHeadphones()
    let router = FakeAudioRouter()
    let store = TestDefaults()
    let delayed = DelayedWork()
    let stream: HeadphoneStreamViewModel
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
        stream = HeadphoneStreamViewModel(audio: audio, link: link, router: router, settings: store.settings, runAfter: delayed.runAfter)
        stream.start()
        sound = SoundViewModel(audio: audio, settings: store.settings)
        model = HeadphonesViewModel(audio: audio, stream: stream, sound: sound, bluetooth: bluetooth,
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
        #expect(model.headphones.map(\.battery) == [80, nil])
        #expect(model.headphones[0].codec == nil)  // macOS's log hasn't been read
        #expect(model.headphones[0].sampleRate == 44100)
    }

    @Test func offersTheCodecsEachPairMayHave() async throws {
        model.refresh()
        let all = HeadphoneCodecs.all.map(\.name)
        #expect(model.headphones.map { $0.codecs.map(\.name) } == [all, all.filter { $0 != "L2HC" }])
        let row = try #require(model.headphones.first)
        #expect(model.codec(of: row) == nil)
        #expect(model.status(of: row) == "DeskHub finds out which of these they have when you choose one.")
        // They tell once DeskHub plays to them, also those codecs it isn't playing with.
        link.told = [[0, 0, 0x3F, 0xFF, 2, 35], [0, 2, 0x80, 1, 0x8C, 0x82, 0xEE, 0]]
        model.setCodec("sbc-xq", for: row)
        await settle()
        model.setCodec(nil, for: row)
        await settle()
        model.refresh()
        #expect(model.headphones[0].codecs.map(\.name) == ["L2HC", "SBC XQ"])
        #expect(model.status(of: model.headphones[0]) == nil)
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

    @Test func isNotConnectingAnyMoreOnceItPlays() async {
        disconnectAll()
        stream.setCodec("l2hc", for: earbudsID)
        bluetooth.isSilent = true
        model.choose(earbudsID)
        #expect(model.summary == "Connecting…")
        audio.deviceList = [speakers, earbuds]
        audio.defaultOutputUID = earbuds.uid
        stream.devicesChanged()
        await settle()
        model.refresh()
        #expect(stream.isActive && model.isInUse && model.connecting.isEmpty)
        #expect(model.summary.hasPrefix("L2HC"))
        await settle()
    }

    @Test func showsAPairMacOSConnectedWithoutSound() async {
        link.openError = HeadphoneLinkError(message: "No.")
        link.linked = true
        link.onHandBack = {}
        stream.setCodec("l2hc", for: earbudsID)
        audio.defaultOutputUID = earbuds.uid
        stream.outputChanged()
        for _ in 0..<8 { await settle() }
        model.refresh()
        #expect(model.selected?.id == earbudsID && model.selected?.hasDetails == true)
        #expect(model.selected.flatMap(model.status) == HeadphoneStreamViewModel.noSound)
        model.choose(earbudsID)
        #expect(stream.state == .handingBack && bluetooth.asked.isEmpty)
        // Chosen again meanwhile: waits for that instead of connecting them a second time.
        model.choose(earbudsID)
        #expect(model.summary == "Connecting…" && bluetooth.asked.isEmpty)
        link.openError = nil
        link.onHandBack = { [audio, speakers, earbuds] in audio.deviceList = [speakers, earbuds] }
        for _ in 0..<6 { await settle() }
        model.refresh()
        #expect(stream.isActive && model.connecting.isEmpty && bluetooth.asked.isEmpty)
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
        #expect(model.summary == "44.1 kHz")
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
        stream.setCodec("l2hc", for: earbudsID)
        model.choose(earbudsID)
        await settle()
        #expect(stream.state == .active)
        model.choose(othersID)
        #expect(stream.state == .paused && audio.defaultOutputUID == others.uid)
        #expect(model.selected?.id == othersID && model.isInUse)
        model.choose(earbudsID)
        #expect(stream.state == .active)
        #expect(model.selected?.id == earbudsID && model.isInUse)
    }

    @Test func disconnectsAPairL2HCHas() async {
        stream.setCodec("l2hc", for: earbudsID)
        model.choose(earbudsID)
        await settle()
        model.refresh()
        model.disconnectSelected()
        #expect(stream.state == .waiting && router.sink == nil)
        #expect(bluetooth.disconnected == [earbudsID])
        #expect(!link.log.contains("hand back"))
    }

    @Test func connectingStartsL2HCIfThatIsTheirCodec() async {
        disconnectAll()
        stream.setCodec("l2hc", for: earbudsID)
        bluetooth.onConnect = { [audio, speakers, earbuds] in audio.deviceList = [speakers, earbuds] }
        model.choose(earbudsID)
        await settle()
        #expect(stream.state == .active)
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
        #expect(stream.isActive)
        link.bitrate = 528
        link.battery = 75
        stream.refresh()
        model.refresh()
        // macOS no longer lists them, but they stay on the tab.
        let row = try #require(model.headphones.first)
        #expect(model.headphones.count == 1)
        #expect((row.codec, row.bitrate, row.battery) == ("L2HC", 528, 75))
        #expect(row.sampleRate == 48000 && model.codec(of: row)?.id == "l2hc")

        model.setCodec(nil, for: row)
        await settle()
        model.refresh()
        #expect(stream.state == .waiting)
        #expect(model.headphones.map(\.codec) == [nil])
    }

    /// Each pair has its own codec and, if DeskHub plays to it, low latency mode.
    @Test func choosingACodecForOnePairLeavesTheOthersAlone() async {
        model.refresh()
        let first = model.headphones[0], second = model.headphones[1]
        link.lowLatency = false
        model.setCodec("ldac", for: second)
        await settle()
        #expect(link.log == ["open \(othersID)"] && link.codec?.id == "ldac")
        stream.refresh()
        #expect(model.codec(of: first) == nil && model.codec(of: second)?.id == "ldac")
        #expect(model.lowLatency(of: first) == nil && model.lowLatency(of: second) == false)
        #expect(store.settings.headphoneCodecs == [othersID: "ldac"])
    }

    @Test func showsMacOSsCodecOncePerConnection() async {
        let reads = Mutex(0)
        let codecs = [earbudsID: MacOSCodec(name: "AAC", kbps: 192, isMaximum: true),
                      othersID: MacOSCodec(name: "SBC", kbps: 345, isMaximum: false)]
        func make() -> HeadphonesViewModel {
            HeadphonesViewModel(audio: audio, stream: stream, sound: sound, bluetooth: bluetooth, runAfter: delayed.runAfter,
                                settings: store.settings, readMacOSCodecs: {
                reads.withLock { $0 += 1 }
                return codecs
            }) { _ in BluetoothAudioInfo() }
        }
        let model = make()
        audio.defaultOutputUID = earbuds.uid
        model.refresh()
        #expect(model.summary == "44.1 kHz")
        for _ in 0..<200 where model.headphones[0].bitrate == nil { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(model.summary == "AAC up to 192 kbps · 44.1 kHz")
        audio.defaultOutputUID = others.uid
        model.refresh()
        #expect(model.summary == "SBC 345 kbps · 48 kHz · 16-bit")
        // In a call it isn't the codec for music.
        audio.sampleRates[3] = 16000
        model.refresh()
        #expect(model.summary == "16 kHz")
        audio.sampleRates[3] = 48000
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
        // And still the one to go back to while DeskHub plays with another.
        next.setCodec("l2hc", for: next.headphones[0])
        await settle()
        next.refresh()
        #expect(next.headphones[0].codec == "L2HC" && next.headphones[0].macOSCodec == "AAC")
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
