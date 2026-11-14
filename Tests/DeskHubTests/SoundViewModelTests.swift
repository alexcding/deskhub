import Foundation
import Testing
@testable import DeskHub

@MainActor
@Suite("SoundViewModel and AudioDeviceRowViewModel")
struct SoundViewModelTests {
    let audio = FakeAudioDeviceService()

    let speakers = AudioDevice.make(1, "speakers", name: "MacBook Speakers", outputs: 2)
    let mic = AudioDevice.make(2, "mic", name: "MacBook Microphone", inputs: 1)
    let headset = AudioDevice.make(3, "headset", name: "Headset", inputs: 1, outputs: 2)
    let blackHole = AudioDevice.make(4, "blackhole", name: "BlackHole 2ch", inputs: 2, outputs: 2, virtual: true)

    init() {
        audio.deviceList = [speakers, mic, headset, blackHole]
        audio.defaultOutputUID = "speakers"
        audio.defaultInputUID = "headset"
        audio.volumes = ["1/out": 0.4, "3/out": 0.7, "3/in": 0.5]
        audio.mutes = ["1/out": true]
    }

    @Test func rowsAreBuiltForNonVirtualDevicesSplitByDirection() {
        let model = SoundViewModel(audio: audio)
        model.refresh()
        #expect(model.outputs.map(\.id) == ["speakers", "headset"])
        #expect(model.inputs.map(\.id) == ["mic", "headset"])
        #expect(model.outputs.allSatisfy { !$0.isInput })
        #expect(model.inputs.allSatisfy { $0.isInput })
    }

    @Test func rowsReadVolumeMuteAndAvailability() throws {
        let model = SoundViewModel(audio: audio)
        model.refresh()
        let speakerRow = try #require(model.outputs.first)
        #expect(speakerRow.hasVolume)
        #expect(speakerRow.volume == 0.4)
        #expect(speakerRow.hasMute)
        #expect(speakerRow.isMuted)

        let micRow = try #require(model.inputs.first)
        #expect(!micRow.hasVolume)
        #expect(!micRow.hasMute)
        #expect(!micRow.isMuted)
    }

    @Test func defaultFlagsAndDefaultOutput() throws {
        let model = SoundViewModel(audio: audio)
        model.refresh()
        #expect(model.outputs.map(\.isDefault) == [true, false])
        #expect(model.inputs.map(\.isDefault) == [false, true])
        let speakerRow = try #require(model.outputs.first)
        #expect(model.defaultOutput === speakerRow)
    }

    @Test func defaultOutputIsNilWhenTheDefaultHasNoRow() {
        audio.defaultOutputUID = "blackhole"
        let model = SoundViewModel(audio: audio)
        model.refresh()
        #expect(model.defaultOutput == nil)
    }

    @Test func rowObjectsAreReusedAcrossRefreshes() throws {
        let model = SoundViewModel(audio: audio)
        model.refresh()
        let outputs = model.outputs
        let inputs = model.inputs

        audio.volumes["1/out"] = 0.9
        model.refresh()
        #expect(model.outputs.elementsEqual(outputs, by: ===))
        #expect(model.inputs.elementsEqual(inputs, by: ===))
        #expect(model.outputs.first?.volume == 0.9)
    }

    @Test func rowsAreReplacedWhenTheDeviceListChanges() throws {
        let model = SoundViewModel(audio: audio)
        model.refresh()
        let speakerRow = try #require(model.outputs.first)

        let monitor = AudioDevice.make(5, "monitor", name: "Monitor", outputs: 2)
        audio.deviceList = [speakers, mic, monitor]
        model.refresh()
        #expect(model.outputs.map(\.id) == ["speakers", "monitor"])
        #expect(model.inputs.map(\.id) == ["mic"])
        // A device that stayed keeps its row object.
        #expect(model.outputs.first === speakerRow)
    }

    @Test func volumeAndMuteSettersCallTheService() throws {
        let model = SoundViewModel(audio: audio)
        model.refresh()
        let headsetIn = try #require(model.inputs.last)
        headsetIn.volume = 0.25
        headsetIn.isMuted = true
        #expect(headsetIn.volume == 0.25)
        #expect(headsetIn.isMuted)
        #expect(audio.setVolumeCalls.map(\.id) == [3])
        #expect(audio.setVolumeCalls.map(\.input) == [true])
        #expect(audio.setVolumeCalls.map(\.volume) == [0.25])
        #expect(audio.setMutedCalls.map(\.muted) == [true])
        #expect(audio.setMutedCalls.map(\.input) == [true])
    }

    @Test func makeDefaultCallsTheServiceAndRefreshes() throws {
        let model = SoundViewModel(audio: audio)
        model.refresh()
        let headsetOut = try #require(model.outputs.last)
        model.makeDefault(headsetOut)
        #expect(audio.setDefaultCalls.map(\.id) == [3])
        #expect(audio.setDefaultCalls.map(\.input) == [false])
        #expect(model.outputs.map(\.isDefault) == [false, true])
        #expect(model.defaultOutput === headsetOut)
    }
}
