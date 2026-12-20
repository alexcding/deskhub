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

    @Test func theDefaultDeviceReadsItsFormat() throws {
        let bit16 = AudioBitDepth(bits: 16, isFloat: false)
        let bit24 = AudioBitDepth(bits: 24, isFloat: false)
        audio.sampleRates = [1: 48000, 3: 16000]
        audio.availableRates = [1: [44100, 48000, 96000], 3: [16000]]
        audio.bitDepths = ["1/out": bit24]
        audio.availableDepths = ["1/out": [bit16, bit24]]
        let model = SoundViewModel(audio: audio)
        model.refresh()
        let speakerRow = try #require(model.outputs.first)
        #expect(speakerRow.sampleRates == [44100, 48000, 96000])
        #expect(speakerRow.sampleRate == 48000)
        #expect(speakerRow.bitDepths == [bit16, bit24])
        #expect(speakerRow.bitDepth == bit24)
        // The headset's output isn't the default, so its formats aren't read.
        let headsetOut = try #require(model.outputs.last)
        #expect(headsetOut.sampleRates.isEmpty)
    }

    @Test func formatSettersCallTheService() throws {
        let bit16 = AudioBitDepth(bits: 16, isFloat: false)
        let bit24 = AudioBitDepth(bits: 24, isFloat: false)
        audio.sampleRates = [1: 48000]
        audio.availableRates = [1: [44100, 48000]]
        audio.bitDepths = ["1/out": bit24]
        audio.availableDepths = ["1/out": [bit16, bit24]]
        let model = SoundViewModel(audio: audio)
        model.refresh()
        let speakerRow = try #require(model.outputs.first)
        speakerRow.sampleRate = 48000
        speakerRow.bitDepth = bit24
        #expect(audio.setSampleRateCalls.isEmpty)
        #expect(audio.setBitDepthCalls.isEmpty)
        speakerRow.sampleRate = 44100
        speakerRow.bitDepth = bit16
        #expect(audio.setSampleRateCalls.map(\.id) == [1])
        #expect(audio.setSampleRateCalls.map(\.rate) == [44100])
        #expect(audio.setBitDepthCalls.map(\.input) == [false])
        #expect(audio.setBitDepthCalls.map(\.depth) == [bit16])
    }

    @Test func aVolumeJustSetIsNotPulledBackByARefresh() {
        var clock = Date(timeIntervalSince1970: 0)
        let row = AudioDeviceRowViewModel(device: speakers, isInput: false, audio: audio, now: { clock })
        row.refresh(with: speakers, isDefault: false)
        #expect(row.volume == 0.4)

        // Mid-drag the device still reports the old volume: the slider keeps the new one.
        row.volume = 0.8
        clock += 0.5
        row.refresh(with: speakers, isDefault: false)
        #expect(row.volume == 0.8)

        // Once the drag is over, what the device reports wins again.
        clock += AudioDeviceRowViewModel.volumeHold
        row.refresh(with: speakers, isDefault: false)
        #expect(row.volume == 0.4)
    }

    @Test func aVolumeChangedElsewhereShowsAtOnceUnlessJustSetHere() {
        var clock = Date(timeIntervalSince1970: 0)
        let row = AudioDeviceRowViewModel(device: speakers, isInput: false, audio: audio, now: { clock })
        row.refresh(with: speakers, isDefault: false)

        // The volume keys: shown without waiting for a refresh.
        audio.changeVolumeElsewhere(1, input: false, to: 0.6)
        #expect(row.volume == 0.6)

        // Mid-drag, the device reporting its own earlier writes doesn't pull the slider back.
        row.volume = 0.9
        audio.changeVolumeElsewhere(1, input: false, to: 0.85)
        #expect(row.volume == 0.9)

        clock += AudioDeviceRowViewModel.volumeHold
        audio.changeVolumeElsewhere(1, input: false, to: 0.3)
        #expect(row.volume == 0.3)
    }

    @Test func aRowListensAgainWhenItsDeviceChangesOrHadNothingToListenTo() {
        audio.canObserveVolume = false
        let row = AudioDeviceRowViewModel(device: speakers, isInput: false, audio: audio)
        row.refresh(with: speakers, isDefault: false)
        // Nothing to listen to yet: tried again on the next refresh, then kept.
        audio.canObserveVolume = true
        row.refresh(with: speakers, isDefault: false)
        row.refresh(with: speakers, isDefault: false)
        #expect(audio.observeVolumeCalls == ["1/out", "1/out"])

        // The same device back under a new id (reconnected): listens to the new one.
        let reconnected = AudioDevice.make(9, "speakers", name: "MacBook Speakers", outputs: 2)
        audio.volumes["9/out"] = 0.2
        row.refresh(with: reconnected, isDefault: false)
        #expect(audio.observeVolumeCalls == ["1/out", "1/out", "9/out"])
        audio.changeVolumeElsewhere(9, input: false, to: 0.7)
        #expect(row.volume == 0.7)
    }

    @Test func aRequestedRateIsHeldUntilTheDeviceReportsItOrTimesOut() {
        var clock = Date(timeIntervalSince1970: 0)
        audio.sampleRates = [1: 48000]
        audio.availableRates = [1: [44100, 48000, 96000]]
        let row = AudioDeviceRowViewModel(device: speakers, isInput: false, audio: audio, now: { clock })
        row.refresh(with: speakers, isDefault: true)
        row.sampleRate = 96000

        // The device hasn't switched yet: keep showing the request.
        clock += 1
        row.refresh(with: speakers, isDefault: true)
        #expect(row.sampleRate == 96000)

        // It switched: the request is done.
        audio.sampleRates[1] = 96000
        clock += 1
        row.refresh(with: speakers, isDefault: true)
        #expect(row.sampleRate == 96000)

        // A request the device never takes gives way to what it reports after the timeout.
        row.sampleRate = 44100
        clock += AudioDeviceRowViewModel.pendingTimeout + 0.1
        row.refresh(with: speakers, isDefault: true)
        #expect(row.sampleRate == 96000)
    }

    @Test func theFormatIsReadEverySoOftenAndClearedWhenNotDefault() {
        var clock = Date(timeIntervalSince1970: 0)
        audio.sampleRates = [1: 48000]
        audio.availableRates = [1: [44100, 48000]]
        let row = AudioDeviceRowViewModel(device: speakers, isInput: false, audio: audio, now: { clock })
        row.refresh(with: speakers, isDefault: true)
        #expect(row.sampleRate == 48000)

        // Changed elsewhere: not picked up until the read interval has passed.
        audio.sampleRates[1] = 44100
        clock += 1
        row.refresh(with: speakers, isDefault: true)
        #expect(row.sampleRate == 48000)
        clock += AudioDeviceRowViewModel.formatReadInterval
        row.refresh(with: speakers, isDefault: true)
        #expect(row.sampleRate == 44100)

        row.refresh(with: speakers, isDefault: false)
        #expect(row.sampleRates.isEmpty)
        #expect(row.sampleRate == 0)
        // Default again: read at once.
        row.refresh(with: speakers, isDefault: true)
        #expect(row.sampleRates == [44100, 48000])
    }

    @Test func bitDepthsSortIntegerBeforeFloat() {
        let depths: [AudioBitDepth] = [
            .init(bits: 32, isFloat: true), .init(bits: 16, isFloat: false), .init(bits: 32, isFloat: false),
        ]
        #expect(depths.sorted().map(\.name) == ["16-bit", "32-bit", "32-bit float"])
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
