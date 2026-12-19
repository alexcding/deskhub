import Foundation
import Testing
@testable import DeskHub

@MainActor
@Suite("RedirectViewModel")
final class RedirectViewModelTests {
    let store = TestDefaults()
    let redirector = FakeRedirector()
    let audio = FakeAudioDeviceService()
    var privacyOpened = 0

    init() {
        audio.deviceList = [
            .make(1, "usb-mic", name: "USB Mic", inputs: 1),
            .make(2, "speakers", name: "Speakers", outputs: 2),
            .make(3, "headset", name: "Headset", inputs: 1, outputs: 2),
        ]
    }

    func makeModel() -> RedirectViewModel {
        RedirectViewModel(settings: store.settings, redirector: redirector, audio: audio,
                          openPrivacySettings: { [unowned self] in self.privacyOpened += 1 })
    }

    @Test func initialValuesComeFromSettings() {
        store.settings.enabled = false
        store.settings.gainDB = 12
        store.settings.ceilingDB = -3
        store.settings.inputUID = "usb-mic"
        let model = makeModel()
        #expect(!model.enabled)
        #expect(model.gainDB == 12)
        #expect(model.ceilingDB == -3)
        #expect(model.inputUID == "usb-mic")
        #expect(model.outputUID == "")
    }

    @Test func enabledWritesSettingsAndReconciles() {
        let model = makeModel()
        model.enabled = false
        #expect(!store.settings.enabled)
        #expect(!model.enabled)
        #expect(redirector.reconcileCalls == [false])
    }

    @Test func inputAndOutputSettersSaveTheDeviceAndReconcile() {
        let model = makeModel()
        model.inputUID = "headset"
        model.outputUID = "speakers"
        #expect(store.settings.inputUID == "headset")
        #expect(store.settings.inputName == "Headset")
        #expect(store.settings.outputUID == "speakers")
        #expect(store.settings.outputName == "Speakers")
        #expect(model.inputUID == "headset")
        #expect(redirector.reconcileCalls == [false, false])
        #expect(model.inputChoices.map(\.id) == ["usb-mic", "headset"])
        #expect(model.outputChoices.map(\.id) == ["speakers", "headset"])
    }

    @Test func anUnknownDeviceIsIgnored() {
        let model = makeModel()
        model.inputUID = "nope"
        #expect(model.inputUID == "")
        #expect(store.settings.inputUID == nil)
        #expect(redirector.reconcileCalls.isEmpty)
    }

    @Test func aMissingSavedDeviceStaysInTheChoicesAsNotConnected() {
        store.settings.inputUID = "gone"
        store.settings.inputName = "Old Mic"
        store.settings.outputUID = "gone-too"
        let model = makeModel()
        model.refresh()
        #expect(model.inputChoices == [
            DeviceChoice(id: "usb-mic", name: "USB Mic"),
            DeviceChoice(id: "headset", name: "Headset"),
            DeviceChoice(id: "gone", name: "Old Mic (not connected)"),
        ])
        #expect(model.outputChoices.last == DeviceChoice(id: "gone-too", name: "Saved device (not connected)"))
    }

    @Test func stateChangedMirrorsTheController() {
        let model = makeModel()
        redirector.state = .running("USB Mic → Speakers")
        redirector.isRunning = true
        redirector.permission = .denied
        model.stateChanged()
        #expect(model.statusText == "USB Mic → Speakers")
        #expect(model.isRunning)
        #expect(model.permissionDenied)

        redirector.state = .off
        redirector.isRunning = false
        redirector.permission = .granted
        model.stateChanged()
        #expect(model.statusText == "Redirect is off")
        #expect(!model.isRunning)
        #expect(!model.permissionDenied)
    }

    @Test func refreshReadsSampleRatesAndSavedSettings() {
        redirector.sampleRates = [44_100, 48_000]
        redirector.currentRate = 48_000
        let model = makeModel()
        model.refresh()
        #expect(model.sampleRates == [44_100, 48_000])
        #expect(model.sampleRate == 48_000)

        store.settings.gainDB = 20
        model.refresh()
        #expect(model.gainDB == 20)
    }

    @Test func runningThroughADeviceAndRestartingAroundAChange() {
        store.settings.inputUID = "usb-mic"
        store.settings.outputUID = "speakers"
        let model = makeModel()
        model.refresh()
        #expect(!model.isRunning(through: "speakers"))
        redirector.isRunning = true
        model.refresh()
        #expect(model.isRunning(through: "usb-mic"))
        #expect(model.isRunning(through: "speakers"))
        #expect(!model.isRunning(through: "headset"))

        var changed = false
        model.restarting { changed = true }
        #expect(changed)
        #expect(redirector.stopCount == 1)
        #expect(redirector.reconcileCalls.last == false)
    }

    @Test func sampleRateSetterCallsThroughOnlyForANewNonZeroValue() {
        redirector.currentRate = 44_100
        let model = makeModel()
        model.refresh()
        model.sampleRate = 44_100
        model.sampleRate = 0
        model.sampleRate = -1
        #expect(redirector.setSampleRateCalls.isEmpty)
        model.sampleRate = 48_000
        model.sampleRate = 48_000
        #expect(redirector.setSampleRateCalls == [48_000])
        #expect(model.sampleRate == 48_000)
    }

    @Test func gainIsRoundedAndSaved() {
        let model = makeModel()
        model.gainDB = 12.6
        #expect(model.gainDB == 13)
        #expect(store.settings.gainDB == 13)
        #expect(redirector.reconcileCalls == [false])
    }

    @Test func ceilingIsSavedAndReconciles() {
        let model = makeModel()
        model.ceilingDB = -6
        #expect(store.settings.ceilingDB == -6)
        #expect(redirector.reconcileCalls == [false])
    }

    @Test func openPrivacySettingsUsesTheInjectedAction() {
        let model = makeModel()
        model.openPrivacySettings()
        #expect(privacyOpened == 1)
    }

    @Test func updateMeterIdlesWhileStoppedAndShowsLevelsWhileRunning() {
        let model = makeModel()
        redirector.snapshot = Levels.Snapshot(inputRMS: 0.1, inputPeak: 0.1, outputRMS: 1, outputPeak: 1)
        model.updateMeter()
        #expect(!model.meter.isActive)

        redirector.isRunning = true
        model.updateMeter()
        #expect(model.meter.isActive)
        #expect(model.meter.inputLevel == 0.75)
        #expect(model.meter.outputLevel == 1)
    }
}

@MainActor
@Suite("MeterViewModel")
struct MeterViewModelTests {
    @Test func idleSnapshot() {
        let meter = MeterViewModel()
        meter.update(Levels.Snapshot(inputRMS: 1, inputPeak: 1, outputRMS: 1, outputPeak: 1))
        meter.update(nil)
        #expect(!meter.isActive)
        #expect(meter.inputLevel == 0)
        #expect(meter.outputPeak == 0)
        #expect(meter.inputText == "–")
        #expect(meter.outputText == "–")
    }

    @Test func silence() {
        let meter = MeterViewModel()
        meter.update(Levels.Snapshot())
        #expect(meter.isActive)
        #expect(meter.inputLevel == 0)
        #expect(meter.outputLevel == 0)
        #expect(meter.inputText == "silent")
        #expect(meter.outputText == "silent")
    }

    @Test func aKnownLevelMapsToTheExpectedFractionAndText() {
        let meter = MeterViewModel()
        // 0.1 linear = −20 dB → (−20 + 80) / 80 = 0.75; 0.01 = −40 dB → 0.5.
        meter.update(Levels.Snapshot(inputRMS: 0.01, inputPeak: 0.1, outputRMS: 0.001, outputPeak: 1))
        #expect(meter.inputLevel == 0.5)
        #expect(meter.inputPeak == 0.75)
        #expect(meter.inputText == "−20 dB")
        #expect(meter.outputLevel == 0.25)
        #expect(meter.outputPeak == 1)
        #expect(meter.outputText == "0 dB")
    }

    @Test func fractionIsClampedAndQuantized() {
        #expect(MeterViewModel.fraction(nil) == 0)
        #expect(MeterViewModel.fraction(1e-9) == 0)
        #expect(MeterViewModel.fraction(4) == 1)
        // Quantized to 1/200 steps.
        let value = MeterViewModel.fraction(0.123)
        #expect((value * 200).rounded() == value * 200)
    }
}
