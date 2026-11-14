import Foundation

/// User settings, stored in UserDefaults. Devices are remembered by UID so they survive replugging.
final class Settings {
    private let defaults = UserDefaults.standard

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

    /// The input last chosen for each DDC monitor, keyed by display name (VCP 0x60 value).
    var displayInputs: [String: Int] {
        get { defaults.dictionary(forKey: "displayInputs") as? [String: Int] ?? [:] }
        set { defaults.set(newValue, forKey: "displayInputs") }
    }

    /// Names the user gave to monitor inputs: display name -> VCP value (as text) -> name.
    var displayInputNames: [String: [String: String]] {
        get { defaults.dictionary(forKey: "displayInputNames") as? [String: [String: String]] ?? [:] }
        set { defaults.set(newValue, forKey: "displayInputNames") }
    }

    /// Monitor inputs the user chose not to show: display name -> VCP values.
    var displayHiddenInputs: [String: [Int]] {
        get { defaults.dictionary(forKey: "displayHiddenInputs") as? [String: [Int]] ?? [:] }
        set { defaults.set(newValue, forKey: "displayHiddenInputs") }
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
