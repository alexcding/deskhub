import Foundation

/// User settings, stored in UserDefaults. Devices are remembered by UID so they survive replugging.
final class Settings {
    private let defaults: UserDefaults

    /// `defaults` is the store to use; tests pass a throwaway suite.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var enabled: Bool {
        get { defaults.object(forKey: "enabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "enabled") }
    }

    var inputUID: String? {
        get { defaults.string(forKey: "inputUID") }
        set { defaults.set(newValue, forKey: "inputUID") }
    }

    /// Display name of the chosen input, kept so the menu can name it while it is unplugged.
    var inputName: String? {
        get { defaults.string(forKey: "inputName") }
        set { defaults.set(newValue, forKey: "inputName") }
    }

    var outputUID: String? {
        get { defaults.string(forKey: "outputUID") }
        set { defaults.set(newValue, forKey: "outputUID") }
    }

    var outputName: String? {
        get { defaults.string(forKey: "outputName") }
        set { defaults.set(newValue, forKey: "outputName") }
    }

    var gainDB: Double {
        get { defaults.object(forKey: "gainDB") as? Double ?? 40 }
        set { defaults.set(newValue, forKey: "gainDB") }
    }

    var ceilingDB: Double {
        get { defaults.object(forKey: "ceilingDB") as? Double ?? -12 }
        set { defaults.set(newValue, forKey: "ceilingDB") }
    }

    /// True once the login item has been registered or the user has toggled it, so a choice to
    /// turn it off is never overridden on the next launch.
    var loginItemConfigured: Bool {
        get { defaults.bool(forKey: "loginItemConfigured") }
        set { defaults.set(newValue, forKey: "loginItemConfigured") }
    }

    /// The input last chosen for each DDC monitor (VCP 0x60 value), keyed per display.
    var displayInputs: [String: Int] {
        get { defaults.dictionary(forKey: "displayInputs") as? [String: Int] ?? [:] }
        set { defaults.set(newValue, forKey: "displayInputs") }
    }

    /// Names the user gave to monitor inputs: display key -> VCP value (as text) -> name.
    var displayInputNames: [String: [String: String]] {
        get { defaults.dictionary(forKey: "displayInputNames") as? [String: [String: String]] ?? [:] }
        set { defaults.set(newValue, forKey: "displayInputNames") }
    }

    /// Monitor inputs the user chose not to show: display key -> VCP values.
    var displayHiddenInputs: [String: [Int]] {
        get { defaults.dictionary(forKey: "displayHiddenInputs") as? [String: [Int]] ?? [:] }
        set { defaults.set(newValue, forKey: "displayHiddenInputs") }
    }

    /// Moves a display's saved input preferences from an old key (the model name, shared by
    /// identical monitors) to a new per-display key, once.
    func migrateDisplayPreferences(from oldKey: String, to newKey: String) {
        guard oldKey != newKey else { return }
        if displayInputs[newKey] == nil, let value = displayInputs[oldKey] {
            displayInputs[newKey] = value
            displayInputs[oldKey] = nil
        }
        if displayInputNames[newKey] == nil, let value = displayInputNames[oldKey] {
            displayInputNames[newKey] = value
            displayInputNames[oldKey] = nil
        }
        if displayHiddenInputs[newKey] == nil, let value = displayHiddenInputs[oldKey] {
            displayHiddenInputs[newKey] = value
            displayHiddenInputs[oldKey] = nil
        }
    }

    /// The brightness keys change the display under the pointer instead of only the main one.
    var brightnessKeysFollowPointer: Bool {
        get { defaults.object(forKey: "brightnessKeysFollowPointer") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "brightnessKeysFollowPointer") }
    }

    /// True once macOS has been asked for the Accessibility access the brightness keys need, so
    /// later launches don't ask again.
    var brightnessKeysAccessRequested: Bool {
        get { defaults.bool(forKey: "brightnessKeysAccessRequested") }
        set { defaults.set(newValue, forKey: "brightnessKeysAccessRequested") }
    }

    /// Output to switch to whenever it connects (for example Bluetooth earbuds); nil for none.
    var autoSwitchOutputUID: String? {
        get { defaults.string(forKey: "autoSwitchOutputUID") }
        set { defaults.set(newValue, forKey: "autoSwitchOutputUID") }
    }

    var autoSwitchOutputName: String? {
        get { defaults.string(forKey: "autoSwitchOutputName") }
        set { defaults.set(newValue, forKey: "autoSwitchOutputName") }
    }

    /// L2HC for all Huawei headphones, as the first version with it had it. Replaced by
    /// `headphoneCodecs` once DeskHub sees such a pair.
    var l2hcEnabled: Bool {
        get { defaults.bool(forKey: "l2hcEnabled") }
        set { defaults.set(newValue, forKey: "l2hcEnabled") }
    }

    /// Low latency mode for headphones that have one; nil until the user has chosen.
    var headphoneLowLatency: Bool? {
        get { defaults.object(forKey: "l2hcLowLatency") as? Bool }
        set { defaults.set(newValue, forKey: "l2hcLowLatency") }
    }

    /// The codec DeskHub plays with to each pair of headphones, by Bluetooth address; pairs that
    /// play with macOS's own are left out.
    var headphoneCodecs: [String: String] {
        get { defaults.dictionary(forKey: "headphoneCodecs") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "headphoneCodecs") }
    }

    /// The codecs each pair has told DeskHub of, by address: that part of its endpoints' capabilities.
    var headphoneCapabilities: [String: [[UInt8]]] {
        get { (defaults.dictionary(forKey: "headphoneCapabilities") as? [String: [Data]] ?? [:]).mapValues { $0.map(Array.init) } }
        set { defaults.set(newValue.mapValues { $0.map { Data($0) } }, forKey: "headphoneCapabilities") }
    }

    /// The bitrate choice of each codec, by codec; left out while it's the default.
    var codecQualities: [String: String] {
        get { defaults.dictionary(forKey: "codecQualities") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "codecQualities") }
    }

    /// The codec macOS last used for each pair of headphones, by Bluetooth address.
    var macOSCodecs: [String: MacOSCodec] {
        get { defaults.data(forKey: "macOSCodecs").flatMap { try? JSONDecoder().decode([String: MacOSCodec].self, from: $0) } ?? [:] }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "macOSCodecs") }
    }

    /// Per-app volumes (0...1) by bundle ID; apps at full volume are left out.
    var appVolumes: [String: Double] {
        get { defaults.dictionary(forKey: "appVolumes") as? [String: Double] ?? [:] }
        set { defaults.set(newValue, forKey: "appVolumes") }
    }

    /// The panel tab that was open last (a `PanelTab` raw value).
    var panelTab: String? {
        get { defaults.string(forKey: "panelTab") }
        set { defaults.set(newValue, forKey: "panelTab") }
    }

    /// PCs that can be woken over the LAN.
    var savedPCs: [SavedPC] {
        get { defaults.data(forKey: "savedPCs").map(SavedPC.decodeList) ?? [] }
        set { defaults.set(SavedPC.encodeList(newValue), forKey: "savedPCs") }
    }

    /// Copies the lamp and Hue settings (including the Hue bridge pairing) from iScreen Menu
    /// once, so its configuration carries over. Keys DeskHub already has are left alone.
    func importIScreenMenuSettingsIfNeeded() {
        guard !defaults.bool(forKey: "iScreenMenuImported") else { return }
        defaults.set(true, forKey: "iScreenMenuImported")
        guard let source = UserDefaults(suiteName: "local.qiu.iScreenBarStudioSync") else { return }
        let keys = [
            "brightnessFollowEnabled", "powerSyncEnabled", "autoTemperatureMode",
            "ambientCloseThreshold", "ambientOpenThreshold", "ambientThresholdSource", "ambientRulesEnabled",
            "presenceDelaySeconds", "presenceSensitivity", "savedCustomMode", "appModes",
            "hueUsername", "hueBridgeHost", "hueBridgeID", "hueLightIDs",
            "hueSyncEnabled", "hueSyncColor", "hueSyncBrightness", "hueBrightnessScale",
        ]
        for key in keys where defaults.object(forKey: key) == nil {
            if let value = source.object(forKey: key) {
                defaults.set(value, forKey: key)
            }
        }
    }

    /// Copies the PC list from the WakeMenu app once, if this app has none of its own yet.
    func importWakeMenuPCsIfNeeded() {
        guard !defaults.bool(forKey: "wakeMenuImported") else { return }
        defaults.set(true, forKey: "wakeMenuImported")
        guard savedPCs.isEmpty,
              let data = UserDefaults(suiteName: "local.wakemenu.app")?.data(forKey: "wakemenu.hosts") else { return }
        savedPCs = SavedPC.decodeList(data)
    }

    /// On first launch, adopt the current system default input and output.
    func adoptSystemDefaultsIfNeeded() {
        if inputUID == nil, let device = AudioSystem.defaultDevice(input: true), device.inputChannels > 0 {
            inputUID = device.uid
            inputName = device.name
        }
        if outputUID == nil, let device = AudioSystem.defaultDevice(input: false), device.outputChannels > 0 {
            outputUID = device.uid
            outputName = device.name
        }
    }
}
