import Foundation
import Observation

/// The name existing callers use.
typealias LightBarModel = LightBarViewModel

/// The BenQ iScreenBar monitor light. Setters send the change to the lamp.
///
/// Basic control lives here; each automation feature has its own view model:
/// `displaySync` (sleep sync, brightness follow), `autoTemperature` (Auto Color, Auto Tone),
/// `ambient` (ambient light rules), `presence` (away detection) and `modes` (presets, app modes).
/// All of them forward to one `LightBarAutomation` engine, which `startAutomation()` starts.
@MainActor
@Observable
final class LightBarViewModel {
    static let brightnessRange: ClosedRange<Double> = 1...100
    static let temperatureRange: ClosedRange<Double> = 2700...6500

    /// False when no lamp is plugged in; the panel should then hide or grey out its controls.
    private(set) var isConnected = false

    private var storedOn = false
    private var storedBrightness = 50.0
    private var storedTemperature = 4000.0
    private var storedAutoLight = false
    @ObservationIgnored private let lamp: LightBar
    /// The automation engine behind the feature view models.
    @ObservationIgnored let automation: LightBarAutomation

    /// Studio Display sleep sync and brightness follow.
    @ObservationIgnored let displaySync: LightBarDisplaySyncViewModel
    /// Auto Color and Auto Tone.
    @ObservationIgnored let autoTemperature: LightBarAutoTemperatureViewModel
    /// Ambient light calibration and automatic on/off.
    @ObservationIgnored let ambient: LightBarAmbientViewModel
    /// The lamp's presence (away) detection.
    @ObservationIgnored let presence: LightBarPresenceViewModel
    /// Light presets, the saved custom mode and app-bound modes.
    @ObservationIgnored let modes: LightBarModesViewModel

    /// Called on the main thread with the new brightness (1...100) whenever the lamp's brightness
    /// changes, whether DeskHub wrote it or it was read back from the lamp. For Hue sync.
    @ObservationIgnored var onBrightnessChange: ((Int) -> Void)?
    /// Called on the main thread with the new colour temperature (Kelvin) whenever it changes,
    /// whether DeskHub wrote it or it was read back from the lamp. For Hue sync.
    @ObservationIgnored var onTemperatureChange: ((Int) -> Void)?

    init() {
        let lamp = LightBar()
        let automation = LightBarAutomation(device: lamp)
        self.lamp = lamp
        self.automation = automation
        displaySync = LightBarDisplaySyncViewModel(engine: automation)
        autoTemperature = LightBarAutoTemperatureViewModel(engine: automation)
        ambient = LightBarAmbientViewModel(engine: automation)
        presence = LightBarPresenceViewModel(engine: automation)
        modes = LightBarModesViewModel(engine: automation)
        lamp.onChange = { [weak self] in self?.pull() }
        lamp.onBrightnessChange = { [weak self] in self?.onBrightnessChange?($0) }
        lamp.onTemperatureChange = { [weak self] in self?.onTemperatureChange?($0) }
        pull()
    }

    var isOn: Bool {
        get { storedOn }
        set {
            storedOn = newValue
            lamp.setPower(newValue)
        }
    }

    /// Percent, within `brightnessRange`. Adjusting it turns the lamp on and leaves auto light.
    /// It does not turn the lamp on while an ambient light rule holds it off.
    var brightness: Double {
        get { storedBrightness }
        set {
            let value = newValue.rounded()
            guard value != storedBrightness else { return }
            storedBrightness = value
            lamp.setBrightness(Int(value))
        }
    }

    /// Kelvin, within `temperatureRange`, in steps of 50 K. Adjusting it turns the lamp on.
    /// It does not turn the lamp on while an ambient light rule holds it off.
    var temperature: Double {
        get { storedTemperature }
        set {
            let value = (newValue / 50).rounded() * 50
            guard value != storedTemperature else { return }
            storedTemperature = value
            lamp.setTemperature(Int(value))
        }
    }

    /// The lamp sets its own brightness from its ambient light sensor. Turning it on turns
    /// brightness follow off. Ignored while the ambient lock suspends it (see `canChangeAutoLight`).
    var isAutoLight: Bool {
        get { storedAutoLight }
        set {
            guard automation.canChangeAutoLight else { return }
            storedAutoLight = newValue
            lamp.setAutoLight(newValue)
            automation.autoLightChanged(to: newValue)
        }
    }

    /// False while the lamp is disconnected or the ambient lock suspends auto light.
    var canChangeAutoLight: Bool { automation.canChangeAutoLight }

    /// Auto light was on and is paused while an ambient rule holds the lamp off; it resumes by itself.
    var isAutoLightPaused: Bool { automation.isAutoLightPaused }

    /// The lamp's video mode, as read back from the lamp.
    var isVideoMode: Bool {
        get { automation.lampStatus?.isVideoMode ?? false }
        set { automation.setVideoMode(newValue) }
    }

    /// False while the lamp is connected but something needs attention (see `problem`).
    var isHealthy: Bool { automation.problem == nil }

    /// What needs attention, such as a disconnected lamp or no Studio Display; nil when all is well.
    var problem: String? { automation.problem }

    /// The automation is running.
    var isAutomationRunning: Bool { automation.isRunning }

    /// Starts the automation (sleep sync, brightness follow, auto colour temperature, ambient
    /// rules, app modes and reconnection), polling every 0.25 s for the life of the app.
    /// Call once at launch; later calls do nothing.
    func startAutomation() {
        automation.start()
    }

    /// Asks the lamp for its current state (and notices plugging and unplugging).
    func refresh() {
        lamp.refresh()
        pull()
    }

    private func pull() {
        automation.refreshLampState()
        if isConnected != lamp.isConnected { isConnected = lamp.isConnected }
        guard let status = lamp.status else { return }
        if storedOn != status.isOn { storedOn = status.isOn }
        if storedAutoLight != status.isAutoLight { storedAutoLight = status.isAutoLight }
        if storedBrightness != Double(status.brightness) { storedBrightness = Double(status.brightness) }
        if storedTemperature != Double(status.temperature) { storedTemperature = Double(status.temperature) }
    }
}
