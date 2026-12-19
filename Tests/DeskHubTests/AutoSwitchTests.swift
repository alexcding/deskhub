import Foundation
import Testing
@testable import DeskHub

@MainActor
@Suite("SoundViewModel auto switch")
struct AutoSwitchTests {
    let audio = FakeAudioDeviceService()
    let store = TestDefaults()

    let speakers = AudioDevice.make(1, "speakers", name: "Studio Display Speakers", outputs: 2)
    let earbuds = AudioDevice.make(2, "earbuds", name: "HUAWEI FreeClip 2", inputs: 1, outputs: 2)
    let monitor = AudioDevice.make(3, "monitor", name: "ADAM Audio D3V", outputs: 2)

    init() {
        audio.deviceList = [speakers, monitor]
        audio.defaultOutputUID = "monitor"
    }

    /// A model set to switch to the earbuds and fall back to the speakers, watching devices.
    private func makeModel() throws -> SoundViewModel {
        audio.deviceList = [speakers, earbuds, monitor]
        let model = SoundViewModel(audio: audio, settings: store.settings)
        model.refresh()
        model.setAutoSwitchOutput(try #require(model.outputs.first { $0.id == "earbuds" }))
        model.setFallbackOutput(try #require(model.outputs.first { $0.id == "speakers" }))
        audio.deviceList = [speakers, monitor]
        model.startWatchingDevices()
        return model
    }

    @Test func switchesToTheOutputWhenItConnects() throws {
        let model = try makeModel()
        audio.deviceList = [speakers, earbuds, monitor]
        model.devicesChanged()
        #expect(audio.defaultOutputUID == "earbuds")
        #expect(audio.setDefaultCalls.map(\.input) == [false])
        #expect(model.outputs.first { $0.isDefault }?.id == "earbuds")
    }

    @Test func switchesToTheFallbackWhenItDisconnects() throws {
        let model = try makeModel()
        audio.deviceList = [speakers, earbuds, monitor]
        model.devicesChanged()
        audio.deviceList = [speakers, monitor]
        audio.defaultOutputUID = "monitor"  // what macOS picked
        model.devicesChanged()
        #expect(audio.defaultOutputUID == "speakers")
    }

    @Test func leavesTheOutputAloneWhenTheEarbudsWereNotInUse() throws {
        let model = try makeModel()
        audio.deviceList = [speakers, earbuds, monitor]
        model.devicesChanged()
        audio.defaultOutputUID = "monitor"  // the user picked the monitor
        model.refresh()
        audio.deviceList = [speakers, monitor]
        model.devicesChanged()
        #expect(audio.defaultOutputUID == "monitor")
    }

    @Test func otherDeviceChangesLeaveTheOutputAlone() throws {
        let model = try makeModel()
        audio.deviceList = [speakers]
        model.devicesChanged()
        #expect(audio.setDefaultCalls.isEmpty)
    }

    @Test func withoutAFallbackMacOSChooses() throws {
        let model = try makeModel()
        model.setFallbackOutput(nil)
        audio.deviceList = [speakers, earbuds, monitor]
        model.devicesChanged()
        audio.deviceList = [speakers, monitor]
        model.devicesChanged()
        #expect(audio.setDefaultCalls.count == 1)
    }

    @Test func offWhenNoOutputIsChosen() {
        let model = SoundViewModel(audio: audio, settings: store.settings)
        model.startWatchingDevices()
        audio.deviceList = [speakers, earbuds, monitor]
        model.devicesChanged()
        #expect(audio.setDefaultCalls.isEmpty)
    }

    @Test func choicesAreRememberedWithNamesWhileAway() throws {
        _ = try makeModel()
        let reloaded = SoundViewModel(audio: audio, settings: store.settings)
        #expect(reloaded.autoSwitchOutput == RememberedDevice(uid: "earbuds", name: "HUAWEI FreeClip 2"))
        #expect(reloaded.fallbackOutput == RememberedDevice(uid: "speakers", name: "Studio Display Speakers"))
    }

    @Test func connectingBeforeWatchingStartsDoesNotSwitch() throws {
        _ = try makeModel()
        let fresh = SoundViewModel(audio: audio, settings: store.settings)
        audio.deviceList = [speakers, earbuds, monitor]
        fresh.devicesChanged()
        #expect(audio.setDefaultCalls.isEmpty)
    }
}
