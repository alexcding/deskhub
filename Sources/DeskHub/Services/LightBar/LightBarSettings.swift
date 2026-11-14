import Foundation

// Lamp settings, stored under the same UserDefaults keys and with the same defaults as
// iScreenBar-StudioDisplay-Sync (MIT License, see THIRD-PARTY-NOTICES.md).

/// A key-value store; `UserDefaults` in the app, an in-memory fake in tests.
protocol LightBarStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
}

extension UserDefaults: LightBarStore {}

/// Which source drives the lamp's colour temperature. Raw values are the stored strings.
enum LightBarAutoTemperatureMode: String, CaseIterable {
    case off
    /// "Auto Color": follows the time of day (3000 K at night, 5500 K midday).
    case time
    /// "Auto Tone": follows the Studio Display's white point (True Tone and Night Shift).
    case trueTone
}

/// Presence detection sensitivity. Raw values are what is stored and sent to the lamp.
enum LightBarPresenceSensitivity: Int, CaseIterable {
    case low = 0
    case medium = 1
    case high = 2

    var name: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }
}

/// A lighting mode: a preset, the saved custom mode, or a mode bound to an app.
/// Encoded as JSON with the reference's field names.
struct LightBarMode: Codable, Equatable {
    var name: String
    /// 1...100.
    var brightness: Int
    /// Kelvin.
    var temperature: Int
    var videoMode: Bool
}

/// Typed access to the stored lamp settings.
struct LightBarSettings {
    enum Key {
        static let brightnessFollowEnabled = "brightnessFollowEnabled"
        static let powerSyncEnabled = "powerSyncEnabled"
        static let autoTemperatureMode = "autoTemperatureMode"
        static let ambientCloseThreshold = "ambientCloseThreshold"
        static let ambientOpenThreshold = "ambientOpenThreshold"
        static let ambientThresholdSource = "ambientThresholdSource"
        static let ambientRulesEnabled = "ambientRulesEnabled"
        static let ambientLampLockActive = "ambientLampLockActive"
        static let ambientSuspendedPresenceWasEnabled = "ambientSuspendedPresenceWasEnabled"
        static let ambientSuspendedAutoLightWasEnabled = "ambientSuspendedAutoLightWasEnabled"
        static let screenSleepSuspendedPresenceWasEnabled = "screenSleepSuspendedPresenceWasEnabled"
        static let presenceDelaySeconds = "presenceDelaySeconds"
        static let presenceSensitivity = "presenceSensitivity"
        static let savedCustomMode = "savedCustomMode"
        static let appModes = "appModes"
    }

    /// Calibration points are only valid for this sensor source.
    static let ambientSource = "studioDisplayALS-v1"

    let store: LightBarStore

    var brightnessFollowEnabled: Bool {
        get { store.object(forKey: Key.brightnessFollowEnabled) as? Bool ?? false }
        nonmutating set { store.set(newValue, forKey: Key.brightnessFollowEnabled) }
    }

    /// Sleep sync; on by default.
    var powerSyncEnabled: Bool {
        get { store.object(forKey: Key.powerSyncEnabled) as? Bool ?? true }
        nonmutating set { store.set(newValue, forKey: Key.powerSyncEnabled) }
    }

    var autoTemperatureMode: LightBarAutoTemperatureMode {
        get { (store.object(forKey: Key.autoTemperatureMode) as? String).flatMap(LightBarAutoTemperatureMode.init) ?? .off }
        nonmutating set { store.set(newValue.rawValue, forKey: Key.autoTemperatureMode) }
    }

    /// True when the saved calibration points came from the Studio Display sensor.
    var hasCurrentAmbientSource: Bool {
        store.object(forKey: Key.ambientThresholdSource) as? String == Self.ambientSource
    }

    /// "Bright: off" point.
    var ambientCloseThreshold: Int? {
        get { hasCurrentAmbientSource ? store.object(forKey: Key.ambientCloseThreshold) as? Int : nil }
        nonmutating set { setThreshold(newValue, forKey: Key.ambientCloseThreshold) }
    }

    /// "Dim: on" point.
    var ambientOpenThreshold: Int? {
        get { hasCurrentAmbientSource ? store.object(forKey: Key.ambientOpenThreshold) as? Int : nil }
        nonmutating set { setThreshold(newValue, forKey: Key.ambientOpenThreshold) }
    }

    /// Defaults to on when calibration points exist; off if they came from another source.
    var ambientRulesEnabled: Bool {
        get {
            guard hasCurrentAmbientSource else { return false }
            return store.object(forKey: Key.ambientRulesEnabled) as? Bool
                ?? (ambientCloseThreshold != nil || ambientOpenThreshold != nil)
        }
        nonmutating set { store.set(newValue, forKey: Key.ambientRulesEnabled) }
    }

    var ambientLampLockActive: Bool {
        get { flag(Key.ambientLampLockActive) }
        nonmutating set { setFlag(Key.ambientLampLockActive, newValue) }
    }

    var ambientSuspendedPresenceWasEnabled: Bool {
        get { flag(Key.ambientSuspendedPresenceWasEnabled) }
        nonmutating set { setFlag(Key.ambientSuspendedPresenceWasEnabled, newValue) }
    }

    var ambientSuspendedAutoLightWasEnabled: Bool {
        get { flag(Key.ambientSuspendedAutoLightWasEnabled) }
        nonmutating set { setFlag(Key.ambientSuspendedAutoLightWasEnabled, newValue) }
    }

    var screenSleepSuspendedPresenceWasEnabled: Bool {
        get { flag(Key.screenSleepSuspendedPresenceWasEnabled) }
        nonmutating set { setFlag(Key.screenSleepSuspendedPresenceWasEnabled, newValue) }
    }

    /// One of `LightBarRules.presenceDelayOptions`; 180 by default.
    var presenceDelaySeconds: Int {
        get {
            let value = store.object(forKey: Key.presenceDelaySeconds) as? Int ?? 180
            return LightBarRules.presenceDelayOptions.contains(value) ? value : 180
        }
        nonmutating set { store.set(newValue, forKey: Key.presenceDelaySeconds) }
    }

    /// High by default.
    var presenceSensitivity: LightBarPresenceSensitivity {
        get {
            let value = store.object(forKey: Key.presenceSensitivity) as? Int ?? 2
            return LightBarPresenceSensitivity(rawValue: max(0, min(2, value))) ?? .high
        }
        nonmutating set { store.set(newValue.rawValue, forKey: Key.presenceSensitivity) }
    }

    var savedCustomMode: LightBarMode? {
        get {
            (store.object(forKey: Key.savedCustomMode) as? Data)
                .flatMap { try? JSONDecoder().decode(LightBarMode.self, from: $0) }
        }
        nonmutating set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                store.set(data, forKey: Key.savedCustomMode)
            } else if newValue == nil {
                store.removeObject(forKey: Key.savedCustomMode)
            }
        }
    }

    /// Modes bound to apps, by bundle identifier.
    var appModes: [String: LightBarMode] {
        get {
            (store.object(forKey: Key.appModes) as? Data)
                .flatMap { try? JSONDecoder().decode([String: LightBarMode].self, from: $0) } ?? [:]
        }
        nonmutating set {
            if let data = try? JSONEncoder().encode(newValue) { store.set(data, forKey: Key.appModes) }
        }
    }

    private func setThreshold(_ value: Int?, forKey key: String) {
        if let value {
            store.set(value, forKey: key)
            store.set(Self.ambientSource, forKey: Key.ambientThresholdSource)
        } else {
            store.removeObject(forKey: key)
        }
    }

    /// Lock flags are stored as true or removed, as in the reference.
    private func flag(_ key: String) -> Bool {
        store.object(forKey: key) as? Bool ?? false
    }

    private func setFlag(_ key: String, _ on: Bool) {
        if on { store.set(true, forKey: key) } else { store.removeObject(forKey: key) }
    }
}
