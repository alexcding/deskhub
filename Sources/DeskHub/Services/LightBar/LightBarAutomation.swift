import CoreGraphics
import Foundation
import Observation

// The lamp automation: Studio Display sleep sync, brightness follow, auto colour temperature,
// ambient light rules, presence suspension, presets and app-bound modes.
// The rules, their priorities and timings are ported from iScreenBar-StudioDisplay-Sync
// (MIT License, see THIRD-PARTY-NOTICES.md), whose `pollDisplayAndLamp` is `poll()` here.
//
// Priorities: sleep sync first (the lamp stays off while the screen is off), then the ambient
// turn-off lock (nothing else turns the lamp back on), then auto light and brightness follow,
// which exclude each other.

/// Runs the lamp automation. Main thread only. Every input is injected, and `poll()` is a plain
/// method, so tests can drive it with fakes and a fake clock; `start()` adds the timer.
@MainActor
@Observable
final class LightBarAutomation {
    // MARK: Dependencies

    @ObservationIgnored let device: LightBarDevice
    @ObservationIgnored private let display: LightBarDisplayReading
    @ObservationIgnored private let ambientSensor: LightBarAmbientSensing
    @ObservationIgnored private let whitePoint: LightBarWhitePointReading
    @ObservationIgnored private let apps: LightBarFrontmostApp
    @ObservationIgnored private let clock: LightBarClock
    @ObservationIgnored private let settings: LightBarSettings
    @ObservationIgnored private let calendar: Calendar

    // MARK: Settings (stored)

    private(set) var isBrightnessFollowEnabled: Bool
    private(set) var isPowerSyncEnabled: Bool
    private(set) var autoTemperatureMode: LightBarAutoTemperatureMode
    private(set) var ambientCloseThreshold: Int?
    private(set) var ambientOpenThreshold: Int?
    private(set) var areAmbientRulesEnabled: Bool
    private(set) var presenceDelaySeconds: Int
    private(set) var presenceSensitivity: LightBarPresenceSensitivity
    private(set) var savedMode: LightBarMode?
    private(set) var appModes: [String: LightBarMode]

    // MARK: Observable state

    /// The lamp's last reported state.
    private(set) var lampStatus: LightBarStatus?
    private(set) var isLampConnected = false
    private(set) var isDisplayFound = false
    private(set) var isDisplayAsleep = false
    /// Lamp connected, Studio Display found, and the last sleep-sync power command worked.
    private(set) var isHealthy = true
    /// Median of the last 10 s of Studio Display ambient scores.
    private(set) var ambientReading: Int?
    /// The ambient rules switched the lamp off and hold it off.
    private(set) var ambientTurnedLampOff: Bool
    /// Sleep sync switched the lamp off and will switch it back on at wake.
    private(set) var helperTurnedLampOff = false
    /// Presence detection and auto light are suspended for the ambient lock.
    private(set) var isAmbientPresenceLockActive: Bool
    private(set) var presenceWasEnabledBeforeAmbientLock: Bool
    private(set) var autoLightWasEnabledBeforeAmbientLock: Bool
    /// Presence detection is suspended while the screen is off.
    private(set) var isScreenSleepPresenceLockActive: Bool
    private(set) var presenceWasEnabledBeforeScreenSleep: Bool
    /// The locked lamp-minus-display difference; nil until brightness follow has a reading.
    private(set) var brightnessOffset: Int?
    /// Auto colour temperature waits while an app with a bound mode is in front.
    private(set) var isAutoTemperaturePausedForApp = false
    /// The name of the mode last applied or saved.
    private(set) var currentModeName = LightBarRules.builtInPresets[0].name
    private(set) var isRunning = false

    // MARK: Poll bookkeeping

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var displayID: CGDirectDisplayID?
    @ObservationIgnored private var wasAsleep = false
    @ObservationIgnored private var ambientCloseCandidateSince: Date?
    @ObservationIgnored private var ambientOpenCandidateSince: Date?
    @ObservationIgnored private var ambientSamples: [LightBarRules.AmbientSample] = []
    @ObservationIgnored private var lastLoggedAmbientReading: Int?
    @ObservationIgnored private var wasBrightnessFollowEnabled = false
    @ObservationIgnored private var wasPowerSyncEnabled = true
    @ObservationIgnored private var wasAmbientLinkEnabled = false
    @ObservationIgnored private var wasAmbientCloseThreshold: Int?
    @ObservationIgnored private var anchorStatusRevision: Int?
    @ObservationIgnored private var lastDisplayBrightness: Int?
    @ObservationIgnored private var lastStatusRequest = Date.distantPast
    @ObservationIgnored private var wasLampConnected = false
    @ObservationIgnored private var lastAutoTemperature: Int?
    @ObservationIgnored private var lastAutoTemperatureCheckAt = Date.distantPast
    @ObservationIgnored private var lastFrontmostBundleID: String?

    /// The real system inputs and `UserDefaults.standard`.
    convenience init(device: LightBarDevice) {
        self.init(device: device, display: LightBarStudioDisplay(), ambientSensor: LightBarAmbientSensor(),
                  whitePoint: LightBarTrueToneReader(), apps: LightBarWorkspaceApps(),
                  clock: LightBarSystemClock(), store: UserDefaults.standard, calendar: .current)
    }

    init(device: LightBarDevice, display: LightBarDisplayReading, ambientSensor: LightBarAmbientSensing,
         whitePoint: LightBarWhitePointReading, apps: LightBarFrontmostApp, clock: LightBarClock,
         store: LightBarStore, calendar: Calendar) {
        self.device = device
        self.display = display
        self.ambientSensor = ambientSensor
        self.whitePoint = whitePoint
        self.apps = apps
        self.clock = clock
        self.calendar = calendar
        let settings = LightBarSettings(store: store)
        self.settings = settings
        isBrightnessFollowEnabled = settings.brightnessFollowEnabled
        isPowerSyncEnabled = settings.powerSyncEnabled
        autoTemperatureMode = settings.autoTemperatureMode
        ambientCloseThreshold = settings.ambientCloseThreshold
        ambientOpenThreshold = settings.ambientOpenThreshold
        areAmbientRulesEnabled = settings.ambientRulesEnabled
        presenceDelaySeconds = settings.presenceDelaySeconds
        presenceSensitivity = settings.presenceSensitivity
        savedMode = settings.savedCustomMode
        appModes = settings.appModes
        ambientTurnedLampOff = settings.ambientLampLockActive
        let presenceSuspendedForAmbient = settings.ambientSuspendedPresenceWasEnabled
        let autoLightSuspendedForAmbient = settings.ambientSuspendedAutoLightWasEnabled
        let presenceSuspendedForSleep = settings.screenSleepSuspendedPresenceWasEnabled
        presenceWasEnabledBeforeAmbientLock = presenceSuspendedForAmbient
        autoLightWasEnabledBeforeAmbientLock = autoLightSuspendedForAmbient
        isAmbientPresenceLockActive = presenceSuspendedForAmbient || autoLightSuspendedForAmbient
        presenceWasEnabledBeforeScreenSleep = presenceSuspendedForSleep
        isScreenSleepPresenceLockActive = presenceSuspendedForSleep
        device.powerOnBlocked = { [weak self] in self?.holdsLampOff ?? false }
        refreshLampState()
    }

    // MARK: Derived state

    /// The ambient rules are on and at least one calibration point exists.
    var isAmbientLinkEnabled: Bool {
        areAmbientRulesEnabled && (ambientCloseThreshold != nil || ambientOpenThreshold != nil)
    }

    /// An ambient rule holds the lamp off; adjustments must not switch it on.
    var holdsLampOff: Bool { isAmbientPresenceLockActive || ambientTurnedLampOff }

    /// Sleep sync is keeping the lamp off because the screen is off.
    var isSleepSyncHoldingLampOff: Bool { isPowerSyncEnabled && isDisplayFound && isDisplayAsleep }

    /// The lamp's auto light switch is greyed out while the ambient lock suspends it.
    var canChangeAutoLight: Bool { isLampConnected && !isAmbientPresenceLockActive }

    var canChangePresenceDetection: Bool {
        isLampConnected && !isAmbientPresenceLockActive && !isScreenSleepPresenceLockActive
    }

    /// Presence detection was on and is suspended by the ambient lock or by sleep sync.
    var isPresenceDetectionPaused: Bool {
        (isAmbientPresenceLockActive || isScreenSleepPresenceLockActive)
            && (presenceWasEnabledBeforeAmbientLock || presenceWasEnabledBeforeScreenSleep)
    }

    /// Auto light was on and is suspended by the ambient lock.
    var isAutoLightPaused: Bool { isAmbientPresenceLockActive && autoLightWasEnabledBeforeAmbientLock }

    var ambientThresholdsOverlap: Bool {
        LightBarRules.thresholdsOverlap(onPoint: ambientOpenThreshold, offPoint: ambientCloseThreshold)
    }

    /// What is wrong, for display; nil when all is well.
    var problem: String? {
        if !isLampConnected { return "The light bar is not connected." }
        if !isDisplayFound { return "No Studio Display found." }
        if !isHealthy { return "The light bar did not accept a command." }
        return nil
    }

    // MARK: Running

    /// Restores state left from the last run, then polls every 0.25 s for the life of the app,
    /// also while menus are open. Calling it again does nothing.
    func start() {
        guard timer == nil else { return }
        restoreStateAtLaunch()
        let tick: @MainActor () -> Void = { [weak self] in self?.poll() }
        let timer = Timer(timeInterval: LightBarRules.pollInterval, repeats: true) { _ in
            MainActor.assumeIsolated(tick)
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        isRunning = true
        poll()
    }

    /// What the reference does once at launch, before the first poll.
    func restoreStateAtLaunch() {
        displayID = display.studioDisplayID()
        wasAsleep = displayID.map { display.isAsleep($0) } ?? false
        isDisplayFound = displayID != nil
        isDisplayAsleep = wasAsleep
        if let displayID {
            log("watching Studio Display \(displayID)")
        } else {
            log("no Studio Display found, waiting for one")
        }
        if !wasAsleep { restorePresenceAfterScreenWake() }
        wasBrightnessFollowEnabled = isBrightnessFollowEnabled
        wasPowerSyncEnabled = isPowerSyncEnabled
        wasAmbientLinkEnabled = isAmbientLinkEnabled
        wasAmbientCloseThreshold = ambientCloseThreshold
        wasLampConnected = device.isConnected
        if !wasAmbientLinkEnabled, ambientTurnedLampOff || hasPendingAmbientPresenceRestore {
            if ambientTurnedLampOff, !wasAsleep { device.switchPower(true) }
            setAmbientLampLock(false)
            restorePresenceAfterAmbientLock()
            log("cleared the ambient lock and presence suspension left from the last run")
        }
        if wasBrightnessFollowEnabled {
            anchorStatusRevision = device.statusRevision
            device.requestStatus()
            log("brightness follow on, locking the current difference")
        }
    }

    /// One automation step: the reference's `pollDisplayAndLamp`, in the same order.
    func poll() {
        let now = clock.now()
        applyModeForFrontmostAppIfNeeded()

        let detectedDisplayID = display.studioDisplayID()
        if detectedDisplayID != displayID {
            displayID = detectedDisplayID
            brightnessOffset = nil
            lastDisplayBrightness = nil
            anchorStatusRevision = nil
            if let detectedDisplayID {
                wasAsleep = display.isAsleep(detectedDisplayID)
                log("Studio Display \(detectedDisplayID) connected")
            } else {
                wasAsleep = false
                log("Studio Display disconnected, waiting for it")
            }
            isDisplayFound = detectedDisplayID != nil
        }
        let isAsleep = displayID.map { display.isAsleep($0) } ?? false
        let followEnabled = isBrightnessFollowEnabled
        let powerSyncEnabled = isPowerSyncEnabled
        let ambientLinkEnabled = isAmbientLinkEnabled
        let closeThreshold = ambientCloseThreshold

        sampleAmbient(now: now)
        let reading = ambientReading

        // Sleep sync has the highest priority: while the screen is off nothing may light the
        // lamp. Checking every poll also catches the lamp switching itself back on.
        if powerSyncEnabled, isAsleep {
            suspendPresenceForScreenSleep()
            if device.status?.isOn == true {
                let turnedOff = device.switchPower(false)
                helperTurnedLampOff = helperTurnedLampOff || turnedOff
                if turnedOff { log("sleep sync switched the lamp off again") }
                update(isAsleep: true, healthy: turnedOff)
            }
        }

        if wasAmbientCloseThreshold != nil, closeThreshold == nil, ambientTurnedLampOff {
            if !isAsleep { device.switchPower(true) }
            setAmbientLampLock(false)
            restorePresenceAfterAmbientLock()
            ambientCloseCandidateSince = nil
            log("bright turn-off point removed, released the ambient lock")
        }
        wasAmbientCloseThreshold = closeThreshold

        if ambientLinkEnabled != wasAmbientLinkEnabled {
            ambientCloseCandidateSince = nil
            ambientOpenCandidateSince = nil
            if !ambientLinkEnabled, ambientTurnedLampOff {
                if !isAsleep { device.switchPower(true) }
                setAmbientLampLock(false)
                restorePresenceAfterAmbientLock()
                log("ambient rules turned off, released the ambient lock")
            }
            wasAmbientLinkEnabled = ambientLinkEnabled
        }

        if ambientLinkEnabled, !isAsleep, let reading {
            applyAmbientRules(reading: reading, now: now)
        } else {
            ambientCloseCandidateSince = nil
            ambientOpenCandidateSince = nil
        }

        if powerSyncEnabled != wasPowerSyncEnabled {
            if powerSyncEnabled, isAsleep {
                suspendPresenceForScreenSleep()
                helperTurnedLampOff = device.switchPower(false)
            } else if !powerSyncEnabled {
                if helperTurnedLampOff { device.switchPower(true) }
                helperTurnedLampOff = false
                restorePresenceAfterScreenWake()
            }
            wasPowerSyncEnabled = powerSyncEnabled
            update(isAsleep: isAsleep, healthy: device.isConnected && displayID != nil)
        }

        if followEnabled != wasBrightnessFollowEnabled {
            brightnessOffset = nil
            lastDisplayBrightness = nil
            if followEnabled {
                anchorStatusRevision = device.statusRevision
                device.requestStatus()
            } else {
                anchorStatusRevision = nil
            }
            wasBrightnessFollowEnabled = followEnabled
            update(isAsleep: isAsleep, healthy: device.isConnected && displayID != nil)
        }

        if isAsleep != wasAsleep {
            if isAsleep {
                log("Studio Display went to sleep")
                if powerSyncEnabled {
                    suspendPresenceForScreenSleep()
                    helperTurnedLampOff = device.switchPower(false)
                    update(isAsleep: true, healthy: helperTurnedLampOff)
                } else {
                    update(isAsleep: true, healthy: device.isConnected && displayID != nil)
                }
            } else {
                log("Studio Display woke")
                if helperTurnedLampOff, !ambientTurnedLampOff {
                    let restored = device.switchPower(true)
                    update(isAsleep: false, healthy: restored)
                } else {
                    update(isAsleep: false, healthy: device.isConnected && displayID != nil)
                }
                helperTurnedLampOff = false
                restorePresenceAfterScreenWake()
            }
            wasAsleep = isAsleep
        }

        applyAutoTemperatureIfNeeded(isAsleep: isAsleep, now: now)

        if followEnabled, !isAsleep, let displayID, let displayBrightness = display.brightnessPercent(displayID) {
            followDisplayBrightness(displayBrightness)
        }

        if now.timeIntervalSince(lastStatusRequest) >= LightBarRules.connectionCheckInterval {
            checkLampConnection(isAsleep: isAsleep, powerSyncEnabled: powerSyncEnabled, followEnabled: followEnabled)
            lastStatusRequest = now
        }
        refreshLampState()
    }

    /// Copies the lamp's state into the observable properties. Call when the lamp reports a change.
    func refreshLampState() {
        if lampStatus != device.status { lampStatus = device.status }
        if isLampConnected != device.isConnected { isLampConnected = device.isConnected }
    }

    // MARK: Poll steps

    private func sampleAmbient(now: Date) {
        if let score = ambientSensor.ambientScore() {
            ambientSamples.append(LightBarRules.AmbientSample(date: now, value: score))
        }
        ambientSamples = LightBarRules.recentSamples(ambientSamples, now: now)
        let reading = LightBarRules.median(ambientSamples.map(\.value))
        if let reading, reading != lastLoggedAmbientReading {
            log("ambient score \(reading) (10 s median)")
            lastLoggedAmbientReading = reading
        }
        if ambientReading != reading { ambientReading = reading }
    }

    private func applyAmbientRules(reading: Int, now: Date) {
        if ambientTurnedLampOff {
            maintainPresenceSuspendedForAmbientLock()
            ambientCloseCandidateSince = nil
            let step = LightBarRules.ambientStepWhileLocked(
                reading: reading, offPoint: ambientCloseThreshold, onPoint: ambientOpenThreshold,
                openSince: ambientOpenCandidateSince, now: now)
            ambientOpenCandidateSince = step.openSince
            if let point = step.startedGradualAt {
                log("ambient below the gradual turn-on point \(point), confirming")
            }
            switch step.action {
            case .releaseAtOnPoint, .releaseGradually:
                if device.switchPower(true) {
                    setAmbientLampLock(false)
                    ambientOpenCandidateSince = nil
                    restorePresenceAfterAmbientLock()
                    log(step.action == .releaseAtOnPoint
                        ? "ambient below the turn-on point, released the ambient lock"
                        : "ambient stayed dimmer, turned the lamp back on")
                }
            case .keepOff:
                if device.status?.isOn == true { device.switchPower(false) }
            case .keepOffIdle:
                if device.status?.isOn == true, device.switchPower(false) {
                    log("ambient lock switched the lamp off again")
                }
            }
        } else if device.status?.isOn == true {
            ambientOpenCandidateSince = nil
            let step = LightBarRules.ambientStepWhileOn(
                reading: reading, offPoint: ambientCloseThreshold, closeSince: ambientCloseCandidateSince, now: now)
            ambientCloseCandidateSince = step.closeSince
            if step.turnOff {
                if suspendPresenceForAmbientLock(), device.switchPower(false) {
                    setAmbientLampLock(true)
                    ambientCloseCandidateSince = nil
                    log("ambient above the turn-off point, switched the lamp off")
                } else {
                    restorePresenceAfterAmbientLock()
                }
            }
        } else {
            ambientCloseCandidateSince = nil
            let step = LightBarRules.ambientStepWhileOff(
                reading: reading, offPoint: ambientCloseThreshold, onPoint: ambientOpenThreshold,
                openSince: ambientOpenCandidateSince, now: now)
            ambientOpenCandidateSince = step.openSince
            switch step.action {
            case .relock:
                setAmbientLampLock(true)
                suspendPresenceForAmbientLock()
                log("lamp off and still bright, took the ambient lock again")
            case .turnOn:
                if device.switchPower(true) {
                    setAmbientLampLock(false)
                    ambientOpenCandidateSince = nil
                    log("ambient below the turn-on point, switched the lamp on")
                }
            case .none:
                break
            }
        }
    }

    private func followDisplayBrightness(_ displayBrightness: Int) {
        if let anchor = anchorStatusRevision, device.statusRevision > anchor, let lampBrightness = device.currentBrightness {
            if device.status?.isAutoLight == true {
                log("lamp auto light still on; brightness follow starts once it is off")
                brightnessOffset = nil
            } else {
                brightnessOffset = LightBarRules.followOffset(lampBrightness: lampBrightness,
                                                              displayBrightness: displayBrightness)
                log("locked brightness difference: lamp \(lampBrightness)%, display \(displayBrightness)%")
            }
            lastDisplayBrightness = displayBrightness
            anchorStatusRevision = nil
        } else if let brightnessOffset, displayBrightness != lastDisplayBrightness {
            let target = LightBarRules.followTarget(displayBrightness: displayBrightness, offset: brightnessOffset)
            if device.writeBrightness(target) { lastDisplayBrightness = displayBrightness }
        }
    }

    private func checkLampConnection(isAsleep: Bool, powerSyncEnabled: Bool, followEnabled: Bool) {
        let connected = device.checkConnection()
        if connected != wasLampConnected {
            if connected {
                log("light bar reconnected, restoring sync state")
                if powerSyncEnabled {
                    if isAsleep {
                        helperTurnedLampOff = device.switchPower(false)
                    } else if !ambientTurnedLampOff {
                        device.switchPower(true)
                    }
                }
                if followEnabled {
                    brightnessOffset = nil
                    lastDisplayBrightness = nil
                    anchorStatusRevision = device.statusRevision
                    device.requestStatus()
                }
            } else {
                log("light bar disconnected")
                brightnessOffset = nil
                anchorStatusRevision = nil
            }
            wasLampConnected = connected
        }
        update(isAsleep: isAsleep, healthy: connected && displayID != nil)
    }

    private func update(isAsleep: Bool, healthy: Bool) {
        if isDisplayAsleep != isAsleep { isDisplayAsleep = isAsleep }
        if isHealthy != healthy { isHealthy = healthy }
        if device.status?.isAutoLight == true, isBrightnessFollowEnabled {
            isBrightnessFollowEnabled = false
            settings.brightnessFollowEnabled = false
            log("lamp auto light is on, turned brightness follow off")
        }
        refreshLampState()
    }

    private func setAmbientLampLock(_ active: Bool) {
        ambientTurnedLampOff = active
        settings.ambientLampLockActive = active
    }

    // MARK: Sleep sync and brightness follow

    /// Sleep sync: the lamp turns off when the Studio Display sleeps and back on at wake if this
    /// switched it off. Applied by the next poll.
    func setPowerSyncEnabled(_ enabled: Bool) {
        isPowerSyncEnabled = enabled
        settings.powerSyncEnabled = enabled
        update(isAsleep: isDisplayAsleep, healthy: isHealthy)
        log(enabled ? "sleep sync on" : "sleep sync off")
    }

    /// Brightness follow; turning it on turns the lamp's auto light off first.
    func setBrightnessFollowEnabled(_ requested: Bool) {
        if requested, device.status?.isAutoLight == true {
            guard device.writeAutoLight(false) else {
                log("could not turn auto light off, brightness follow stays off")
                return
            }
            device.requestStatus()
            log("turned auto light off in favour of brightness follow")
        }
        isBrightnessFollowEnabled = requested
        settings.brightnessFollowEnabled = requested
        update(isAsleep: isDisplayAsleep, healthy: isHealthy)
        log(requested ? "brightness follow on" : "brightness follow off")
    }

    /// Call after the user switched the lamp's auto light; turning it on ends brightness follow.
    func autoLightChanged(to enabled: Bool) {
        guard enabled, isBrightnessFollowEnabled else { return }
        isBrightnessFollowEnabled = false
        settings.brightnessFollowEnabled = false
        update(isAsleep: isDisplayAsleep, healthy: isHealthy)
        log("turned brightness follow off in favour of auto light")
    }

    // MARK: Auto colour temperature

    /// Auto Color and Auto Tone exclude each other. Turning both off keeps the current temperature.
    func setAutoTemperatureMode(_ mode: LightBarAutoTemperatureMode) {
        let previous = autoTemperatureMode
        autoTemperatureMode = mode
        settings.autoTemperatureMode = mode
        isAutoTemperaturePausedForApp = false
        lastAutoTemperature = nil
        lastAutoTemperatureCheckAt = .distantPast
        switch mode {
        case .time: log("Auto Color on")
        case .trueTone: log("Auto Tone on")
        case .off: log(previous == .trueTone ? "Auto Tone off, keeping the temperature" : "Auto Color off, keeping the temperature")
        }
        applyAutoTemperatureIfNeeded(isAsleep: isDisplayAsleep, force: true, now: clock.now())
    }

    /// Writes the scheduled or white-point temperature, throttled to once a minute (Auto Color)
    /// or every 5 s (Auto Tone). Nothing is written while the lamp or the screen is off.
    private func applyAutoTemperatureIfNeeded(isAsleep: Bool, force: Bool = false, now: Date) {
        guard autoTemperatureMode != .off, !isAutoTemperaturePausedForApp, !isAsleep,
              device.isConnected, device.status?.isOn == true else { return }
        guard force || now.timeIntervalSince(lastAutoTemperatureCheckAt)
                >= LightBarRules.autoTemperatureInterval(for: autoTemperatureMode) else { return }
        lastAutoTemperatureCheckAt = now
        let target: Int
        if autoTemperatureMode == .time {
            target = LightBarRules.scheduledTemperature(at: now, calendar: calendar)
        } else {
            guard let kelvin = whitePoint.temperature() else { return }
            if !force, LightBarRules.trueToneWithinHysteresis(kelvin: kelvin, lastWritten: lastAutoTemperature,
                                                               lampTemperature: device.currentTemperature) { return }
            target = LightBarRules.trueToneTarget(kelvin: kelvin)
        }
        guard LightBarRules.shouldWriteAutoTemperature(target: target, lastWritten: lastAutoTemperature,
                                                       lampTemperature: device.currentTemperature, force: force)
        else { return }
        if device.writeTemperature(target) {
            lastAutoTemperature = target
            log(autoTemperatureMode == .time ? "Auto Color set \(target) K" : "Auto Tone set \(target) K")
        }
    }

    // MARK: Ambient light rules

    /// Saves the current ambient reading as the bright turn-off point. False if there is no reading.
    @discardableResult
    func captureAmbientCloseThreshold() -> Bool {
        guard let value = ambientReading else { return false }
        ambientCloseThreshold = value
        settings.ambientCloseThreshold = value
        log("captured the bright turn-off point: \(value)")
        return true
    }

    /// Saves the current ambient reading as the dim turn-on point. False if there is no reading.
    @discardableResult
    func captureAmbientOpenThreshold() -> Bool {
        guard let value = ambientReading else { return false }
        ambientOpenThreshold = value
        settings.ambientOpenThreshold = value
        log("captured the dim turn-on point: \(value)")
        return true
    }

    /// Deletes both calibration points; the next poll releases an ambient lock.
    func clearAmbientThresholds() {
        ambientCloseThreshold = nil
        ambientOpenThreshold = nil
        settings.ambientCloseThreshold = nil
        settings.ambientOpenThreshold = nil
        log("cleared the ambient calibration points")
    }

    /// Whether the saved points are applied; turning it off keeps them.
    func setAmbientRulesEnabled(_ enabled: Bool) {
        areAmbientRulesEnabled = enabled
        settings.ambientRulesEnabled = enabled
        log(enabled ? "ambient rules on" : "ambient rules off, calibration kept")
    }

    @discardableResult
    private func suspendPresenceForAmbientLock() -> Bool {
        if isAmbientPresenceLockActive {
            maintainPresenceSuspendedForAmbientLock()
            return true
        }
        isAmbientPresenceLockActive = true
        presenceWasEnabledBeforeAmbientLock = presenceWasEnabledBeforeAmbientLock || device.status?.isPresenceDetection == true
        autoLightWasEnabledBeforeAmbientLock = autoLightWasEnabledBeforeAmbientLock || device.status?.isAutoLight == true
        if autoLightWasEnabledBeforeAmbientLock {
            guard device.writeAutoLight(false) else {
                isAmbientPresenceLockActive = false
                autoLightWasEnabledBeforeAmbientLock = false
                return false
            }
            settings.ambientSuspendedAutoLightWasEnabled = true
            log("ambient lock paused auto light")
        }
        if presenceWasEnabledBeforeAmbientLock {
            guard sendPresence(false) else {
                if autoLightWasEnabledBeforeAmbientLock {
                    device.writeAutoLight(true)
                    settings.ambientSuspendedAutoLightWasEnabled = false
                }
                isAmbientPresenceLockActive = false
                presenceWasEnabledBeforeAmbientLock = false
                autoLightWasEnabledBeforeAmbientLock = false
                return false
            }
            settings.ambientSuspendedPresenceWasEnabled = true
            log("ambient lock paused presence detection")
        }
        return true
    }

    private func maintainPresenceSuspendedForAmbientLock() {
        guard isAmbientPresenceLockActive else { return }
        // The firmware ignores "leave auto light" while off; if the lamp lit itself, pause again.
        if device.status?.isOn == true, device.status?.isAutoLight == true {
            autoLightWasEnabledBeforeAmbientLock = true
            if device.writeAutoLight(false) {
                settings.ambientSuspendedAutoLightWasEnabled = true
                log("auto light was still on under the ambient lock, paused it")
            }
        }
        if device.status?.isPresenceDetection == true {
            presenceWasEnabledBeforeAmbientLock = true
            if sendPresence(false) {
                settings.ambientSuspendedPresenceWasEnabled = true
                log("presence detection was still on under the ambient lock, paused it")
            }
        }
    }

    private func restorePresenceAfterAmbientLock() {
        guard isAmbientPresenceLockActive || presenceWasEnabledBeforeAmbientLock
                || autoLightWasEnabledBeforeAmbientLock else { return }
        let shouldRestorePresence = presenceWasEnabledBeforeAmbientLock
        let shouldRestoreAutoLight = autoLightWasEnabledBeforeAmbientLock
        isAmbientPresenceLockActive = false
        presenceWasEnabledBeforeAmbientLock = false
        autoLightWasEnabledBeforeAmbientLock = false
        settings.ambientSuspendedPresenceWasEnabled = false
        settings.ambientSuspendedAutoLightWasEnabled = false
        if shouldRestorePresence, isScreenSleepPresenceLockActive {
            // Sleep sync now owns the suspension and restores it at wake.
            presenceWasEnabledBeforeScreenSleep = true
            settings.screenSleepSuspendedPresenceWasEnabled = true
        } else if shouldRestorePresence {
            log(sendPresence(true) ? "ambient lock released, presence detection resumed"
                : "ambient lock released, but presence detection could not be resumed")
        }
        if shouldRestoreAutoLight {
            log(device.writeAutoLight(true) ? "ambient lock released, auto light resumed"
                : "ambient lock released, but auto light could not be resumed")
        }
    }

    private var hasPendingAmbientPresenceRestore: Bool {
        presenceWasEnabledBeforeAmbientLock || autoLightWasEnabledBeforeAmbientLock
    }

    // MARK: Presence detection

    private func suspendPresenceForScreenSleep() {
        if isScreenSleepPresenceLockActive {
            if device.status?.isPresenceDetection == true {
                presenceWasEnabledBeforeScreenSleep = true
                if sendPresence(false) {
                    settings.screenSleepSuspendedPresenceWasEnabled = true
                    log("presence detection was on while the screen is off, paused it again")
                }
            }
            return
        }
        // Under the ambient lock that lock restores presence, so wake does not race it.
        guard !isAmbientPresenceLockActive else { return }
        isScreenSleepPresenceLockActive = true
        presenceWasEnabledBeforeScreenSleep = device.status?.isPresenceDetection == true
        guard presenceWasEnabledBeforeScreenSleep else { return }
        if sendPresence(false) {
            settings.screenSleepSuspendedPresenceWasEnabled = true
            log("sleep sync paused presence detection")
        } else {
            isScreenSleepPresenceLockActive = false
            presenceWasEnabledBeforeScreenSleep = false
            log("could not pause presence detection for sleep")
        }
    }

    private func restorePresenceAfterScreenWake() {
        guard isScreenSleepPresenceLockActive || presenceWasEnabledBeforeScreenSleep else { return }
        let shouldRestore = presenceWasEnabledBeforeScreenSleep
        isScreenSleepPresenceLockActive = false
        presenceWasEnabledBeforeScreenSleep = false
        settings.screenSleepSuspendedPresenceWasEnabled = false
        if shouldRestore, isAmbientPresenceLockActive {
            presenceWasEnabledBeforeAmbientLock = true
            settings.ambientSuspendedPresenceWasEnabled = true
        }
        if shouldRestore, !isAmbientPresenceLockActive {
            log(sendPresence(true) ? "screen woke, presence detection resumed"
                : "screen woke, but presence detection could not be resumed")
        }
    }

    /// Switches the lamp's presence detection. Ignored while a lock suspends it.
    func setPresenceDetection(_ enabled: Bool) {
        guard !isAmbientPresenceLockActive, !isScreenSleepPresenceLockActive else { return }
        sendPresence(enabled)
        device.requestStatus()
        refreshLampState()
    }

    /// One of `LightBarRules.presenceDelayOptions`. Resent to the lamp if detection is on;
    /// kept locally (and logged) if the lamp rejects it.
    func setPresenceDelaySeconds(_ seconds: Int) {
        guard LightBarRules.presenceDelayOptions.contains(seconds) else { return }
        presenceDelaySeconds = seconds
        settings.presenceDelaySeconds = seconds
        log("presence away time \(seconds) s")
        if device.status?.isPresenceDetection == true {
            if !sendPresence(true) { log("away time not accepted by the lamp, kept locally") }
            device.requestStatus()
        }
    }

    func setPresenceSensitivity(_ sensitivity: LightBarPresenceSensitivity) {
        presenceSensitivity = sensitivity
        settings.presenceSensitivity = sensitivity
        log("presence sensitivity \(sensitivity.name)")
        if device.status?.isPresenceDetection == true {
            if !sendPresence(true) { log("sensitivity not accepted by the lamp, kept locally") }
            device.requestStatus()
        }
    }

    @discardableResult
    private func sendPresence(_ enabled: Bool) -> Bool {
        device.setPresenceDetection(enabled: enabled, delaySeconds: presenceDelaySeconds,
                                    sensitivity: presenceSensitivity.rawValue)
    }

    // MARK: Video mode

    func setVideoMode(_ enabled: Bool) {
        device.setVideoMode(enabled)
        device.requestStatus()
        refreshLampState()
    }

    // MARK: Presets and app modes

    /// The modes offered, in order; see `LightBarRules.presets(saved:)`.
    var presets: [LightBarMode] { LightBarRules.presets(saved: savedMode) }

    /// Applies a preset: turns the lamp on (unless an ambient rule holds it off), writes brightness,
    /// temperature and video mode, and turns brightness follow and auto colour temperature off.
    func applyPreset(at index: Int) {
        let modes = presets
        guard modes.indices.contains(index) else { return }
        let name = modes[index].name
        let mode = LightBarRules.presetValues(at: index, saved: savedMode)
        isBrightnessFollowEnabled = false
        settings.brightnessFollowEnabled = false
        if autoTemperatureMode != .off { setAutoTemperatureMode(.off) }
        device.performWhenOn("preset") { [weak self] in
            guard let self else { return }
            self.write(mode)
            self.currentModeName = name
            self.log("applied preset \(name)")
            self.device.requestStatus()
            self.refreshLampState()
        }
    }

    /// Saves the lamp's current brightness, temperature and video mode as the custom mode.
    /// False until the lamp has reported its state. An empty name becomes "My Mode".
    @discardableResult
    func saveCurrentMode(named name: String) -> Bool {
        guard let mode = currentMode(named: name.isEmpty ? "My Mode" : name) else {
            log("lamp state not known yet, cannot save a mode")
            return false
        }
        savedMode = mode
        settings.savedCustomMode = mode
        currentModeName = mode.name
        log("saved mode \(mode.name)")
        return true
    }

    /// Binds the lamp's current state to an app; it is applied whenever that app comes to the front.
    @discardableResult
    func bindCurrentMode(toBundleID bundleID: String, name: String) -> Bool {
        guard let mode = currentMode(named: name) else { return false }
        appModes[bundleID] = mode
        settings.appModes = appModes
        log("bound mode \(mode.name) to \(bundleID)")
        return true
    }

    func removeAppMode(bundleID: String) {
        guard appModes.removeValue(forKey: bundleID) != nil else { return }
        settings.appModes = appModes
        if lastFrontmostBundleID == bundleID { lastFrontmostBundleID = nil }
        log("removed the mode bound to \(bundleID)")
    }

    private func applyModeForFrontmostAppIfNeeded() {
        guard let bundleID = apps.frontmostBundleID, bundleID != lastFrontmostBundleID else { return }
        lastFrontmostBundleID = bundleID
        guard let mode = appModes[bundleID] else {
            if isAutoTemperaturePausedForApp {
                isAutoTemperaturePausedForApp = false
                log("left the app with a bound mode, auto colour temperature resumes")
                applyAutoTemperatureIfNeeded(isAsleep: isDisplayAsleep, force: true, now: clock.now())
            }
            return
        }
        isAutoTemperaturePausedForApp = autoTemperatureMode != .off
        device.performWhenOn("preset") { [weak self] in
            self?.write(mode)
            self?.log("applied the mode bound to the app: \(mode.name)")
        }
    }

    private func write(_ mode: LightBarMode) {
        device.writeBrightness(mode.brightness)
        device.writeTemperature(mode.temperature)
        device.setVideoMode(mode.videoMode)
    }

    private func currentMode(named name: String) -> LightBarMode? {
        guard let brightness = device.currentBrightness, let temperature = device.currentTemperature else { return nil }
        return LightBarMode(name: name, brightness: brightness, temperature: temperature,
                            videoMode: device.status?.isVideoMode == true)
    }

    private func log(_ message: String) {
        Log.write("Light bar: \(message)")
    }
}
