import Foundation
import Observation

// One view model per lamp feature set. Each is a thin observable facade over
// `LightBarAutomation`: getters read the engine's observable state, setters and actions forward
// to it. Reach them through `LightBarViewModel` (for example `lightBar.ambient.isEnabled`).

/// Studio Display sleep sync and brightness follow.
@MainActor
@Observable
final class LightBarDisplaySyncViewModel {
    @ObservationIgnored private let engine: LightBarAutomation

    init(engine: LightBarAutomation) {
        self.engine = engine
    }

    /// Sleep sync: the lamp turns off when the Studio Display sleeps or turns its screen off, and
    /// back on at wake only if this turned it off. Highest priority. On by default.
    var isSleepSyncEnabled: Bool {
        get { engine.isPowerSyncEnabled }
        set { engine.setPowerSyncEnabled(newValue) }
    }

    /// Brightness follow: keeps the lamp at a fixed difference from the Studio Display brightness
    /// (locked when turned on, minimum 1%). Turning it on turns the lamp's auto light off, and
    /// turning auto light on turns this off. Turning it off keeps the current brightness.
    var isBrightnessFollowEnabled: Bool {
        get { engine.isBrightnessFollowEnabled }
        set { engine.setBrightnessFollowEnabled(newValue) }
    }

    /// The locked lamp-minus-display brightness difference in points; nil until locked.
    var brightnessOffset: Int? { engine.brightnessOffset }

    /// A Studio Display is connected. Sleep sync, brightness follow, Auto Tone and the ambient
    /// rules need one.
    var isStudioDisplayConnected: Bool { engine.isDisplayFound }

    /// The Studio Display's screen is off.
    var isDisplayAsleep: Bool { engine.isDisplayAsleep }

    /// Sleep sync is currently keeping the lamp off.
    var isHoldingLampOff: Bool { engine.isSleepSyncHoldingLampOff }

    /// The switches need the lamp to be connected.
    var canChange: Bool { engine.isLampConnected }
}

/// Auto colour temperature: Auto Color (time of day) or Auto Tone (display white point).
@MainActor
@Observable
final class LightBarAutoTemperatureViewModel {
    @ObservationIgnored private let engine: LightBarAutomation

    init(engine: LightBarAutomation) {
        self.engine = engine
    }

    /// Which source drives the colour temperature. Only one can be on; `.off` keeps the current
    /// temperature. Applying a preset sets it to `.off`.
    var mode: LightBarAutoTemperatureMode {
        get { engine.autoTemperatureMode }
        set { engine.setAutoTemperatureMode(newValue) }
    }

    /// "Auto Color": 3000 K until 06:00, rising to 5500 K by 10:00, 5500 K until 16:00, falling to
    /// 3500 K by 21:00 and 3000 K by midnight; written at most once a minute in 50 K steps.
    var isAutoColorEnabled: Bool {
        get { mode == .time }
        set { mode = newValue ? .time : (mode == .time ? .off : mode) }
    }

    /// "Auto Tone": matches the Studio Display's white point (True Tone and Night Shift), checked
    /// every 5 s and written when it moves at least 75 K, rounded to 100 K.
    var isAutoToneEnabled: Bool {
        get { mode == .trueTone }
        set { mode = newValue ? .trueTone : (mode == .trueTone ? .off : mode) }
    }

    /// An app with a bound mode is in front, so the automatic temperature waits.
    var isPausedForApp: Bool { engine.isAutoTemperaturePausedForApp }

    /// The temperature slider should be greyed out while either mode is on.
    var isControllingTemperature: Bool { mode != .off }

    /// The switches need the lamp to be connected.
    var canChange: Bool { engine.isLampConnected }
}

/// Ambient light calibration and automatic on/off from the Studio Display's light sensor.
@MainActor
@Observable
final class LightBarAmbientViewModel {
    @ObservationIgnored private let engine: LightBarAutomation

    init(engine: LightBarAutomation) {
        self.engine = engine
    }

    /// Whether the saved calibration points are applied. Turning it off keeps them.
    var isEnabled: Bool {
        get { engine.areAmbientRulesEnabled }
        set { engine.setAmbientRulesEnabled(newValue) }
    }

    /// The enable switch is only meaningful with a sensor reading and at least one point.
    var canEnable: Bool {
        engine.ambientReading != nil && (engine.ambientCloseThreshold != nil || engine.ambientOpenThreshold != nil)
    }

    /// The current ambient score: the median of the last 10 s of sensor samples; nil without a sensor.
    var currentReading: Int? { engine.ambientReading }

    /// The saved bright turn-off point: above it for 30 s, the lamp turns off.
    var offPoint: Int? { engine.ambientCloseThreshold }

    /// The saved dim turn-on point: below it for about 30 s, the lamp turns on.
    var onPoint: Int? { engine.ambientOpenThreshold }

    /// Capturing needs a current reading.
    var canCapture: Bool { engine.ambientReading != nil }

    /// The turn-on point is at or above the turn-off point, so the lamp may toggle repeatedly.
    var thresholdsOverlap: Bool { engine.ambientThresholdsOverlap }

    /// The ambient rules switched the lamp off and hold it off (only sleep sync outranks this).
    var isHoldingLampOff: Bool { engine.ambientTurnedLampOff }

    /// Auto light and presence detection are suspended for the lock and resume when it releases.
    var isSuspendingLampFeatures: Bool { engine.isAmbientPresenceLockActive }

    /// One line for the settings window, as the reference shows it.
    var statusText: String {
        let current = currentReading.map { "Ambient \($0)" } ?? "Ambient --"
        if thresholdsOverlap { return "\(current) · Thresholds overlap; the light may toggle repeatedly" }
        if !isEnabled, offPoint != nil || onPoint != nil { return "\(current) · Saved, not enabled" }
        return current
    }

    /// Saves the current reading as the bright turn-off point. False when there is no reading.
    @discardableResult
    func captureOffPoint() -> Bool { engine.captureAmbientCloseThreshold() }

    /// Saves the current reading as the dim turn-on point. False when there is no reading.
    @discardableResult
    func captureOnPoint() -> Bool { engine.captureAmbientOpenThreshold() }

    /// Deletes both points; an active ambient lock is released on the next poll.
    func clearPoints() { engine.clearAmbientThresholds() }
}

/// The lamp's presence (away) detection.
@MainActor
@Observable
final class LightBarPresenceViewModel {
    /// Away times offered, in seconds (3, 5 and 10 minutes).
    static let awayTimeOptions = LightBarRules.presenceDelayOptions

    @ObservationIgnored private let engine: LightBarAutomation

    init(engine: LightBarAutomation) {
        self.engine = engine
    }

    /// Presence detection as the lamp reports it; while paused, whether it will resume.
    /// Setting it is ignored while paused (see `canChange`).
    var isEnabled: Bool {
        get {
            if engine.isAmbientPresenceLockActive || engine.isScreenSleepPresenceLockActive {
                return engine.isPresenceDetectionPaused
            }
            return engine.lampStatus?.isPresenceDetection ?? false
        }
        set { engine.setPresenceDetection(newValue) }
    }

    /// Detection was on and is suspended by the ambient lock or by sleep sync; it resumes by itself.
    var isPaused: Bool { engine.isPresenceDetectionPaused }

    /// False while the lamp is disconnected or held off.
    var canChange: Bool { engine.canChangePresenceDetection }

    /// Seconds without presence before the lamp turns off; one of `awayTimeOptions`, 180 by default.
    var awayTimeSeconds: Int {
        get { engine.presenceDelaySeconds }
        set { engine.setPresenceDelaySeconds(newValue) }
    }

    /// Detection sensitivity; high by default.
    var sensitivity: LightBarPresenceSensitivity {
        get { engine.presenceSensitivity }
        set { engine.setPresenceSensitivity(newValue) }
    }

    /// The away time and sensitivity pickers need the lamp to be connected.
    var canChangeOptions: Bool { engine.isLampConnected }
}

/// A mode bound to an app.
struct LightBarAppBinding: Identifiable, Equatable {
    let bundleID: String
    let mode: LightBarMode
    var id: String { bundleID }
}

/// Light presets, the saved custom mode and modes bound to apps (the "Mode Center").
@MainActor
@Observable
final class LightBarModesViewModel {
    @ObservationIgnored private let engine: LightBarAutomation

    init(engine: LightBarAutomation) {
        self.engine = engine
    }

    /// The presets in order: My Favorite, Night Work, Wind Down, then the saved custom mode if its
    /// name is new. A saved custom mode also replaces My Favorite's values, as in the reference.
    var presets: [LightBarMode] { engine.presets }

    /// The name of the mode last applied or saved.
    var currentName: String { engine.currentModeName }

    /// The saved custom mode, if any.
    var savedMode: LightBarMode? { engine.savedMode }

    /// Modes bound to apps, sorted by name.
    var appBindings: [LightBarAppBinding] {
        engine.appModes.map { LightBarAppBinding(bundleID: $0.key, mode: $0.value) }
            .sorted { $0.mode.name.localizedStandardCompare($1.mode.name) == .orderedAscending }
    }

    /// Applies `presets[index]`: turns the lamp on (unless an ambient rule holds it off), writes
    /// brightness, temperature and video mode, and turns brightness follow and auto colour
    /// temperature off.
    func apply(at index: Int) { engine.applyPreset(at: index) }

    /// Saves the lamp's current brightness, temperature and video mode as the custom mode.
    /// False until the lamp has reported its state. An empty name becomes "My Mode".
    @discardableResult
    func saveCurrent(named name: String) -> Bool { engine.saveCurrentMode(named: name) }

    /// Binds the lamp's current state to the app at `url` (an .app bundle), named after the app.
    /// It is applied whenever that app comes to the front. False if the app or lamp state is unknown.
    @discardableResult
    func bindCurrentMode(toAppAt url: URL) -> Bool {
        guard let bundleID = Bundle(url: url)?.bundleIdentifier else { return false }
        return engine.bindCurrentMode(toBundleID: bundleID, name: url.deletingPathExtension().lastPathComponent)
    }

    func removeBinding(bundleID: String) { engine.removeAppMode(bundleID: bundleID) }
}
