import AppKit
import CoreAudio
import Observation
import ServiceManagement

// The data the panel UI shows and edits. Everything here is main-thread only.
// Views read these objects directly; setters carry the side effect (changing the real device).

/// Live input/output levels. A separate object so its 10 Hz updates redraw only the meter.
@MainActor
@Observable
final class MeterModel {
    /// False while the redirect is not running; the meter should then look idle.
    private(set) var isActive = false
    /// Bar fill, 0...1 across an 80 dB range.
    private(set) var inputLevel = 0.0
    private(set) var outputLevel = 0.0
    /// Peak marker position, 0...1.
    private(set) var inputPeak = 0.0
    private(set) var outputPeak = 0.0
    /// Peak readout such as "−53 dB", or "–" when idle.
    private(set) var inputText = "–"
    private(set) var outputText = "–"

    func update(_ snapshot: Levels.Snapshot?) {
        isActive = snapshot != nil
        inputLevel = Self.fraction(snapshot?.inputRMS)
        outputLevel = Self.fraction(snapshot?.outputRMS)
        inputPeak = Self.fraction(snapshot?.inputPeak)
        outputPeak = Self.fraction(snapshot?.outputPeak)
        inputText = Self.text(snapshot?.inputPeak)
        outputText = Self.text(snapshot?.outputPeak)
    }

    /// Quantized so that small fluctuations do not trigger redraws.
    private static func fraction(_ linear: Double?) -> Double {
        guard let linear, linear > 0 else { return 0 }
        let fraction = min(max((20 * log10(linear) + 80) / 80, 0), 1)
        return (fraction * 200).rounded() / 200
    }

    private static func text(_ linear: Double?) -> String {
        guard let linear else { return "–" }
        guard linear > 0 else { return "silent" }
        return String(format: "%.0f dB", 20 * log10(linear)).replacingOccurrences(of: "-", with: "−")
    }
}

/// A device offered in the redirect's From/To pickers.
struct DeviceChoice: Identifiable, Equatable {
    let id: String
    let name: String
}

/// One audio device's volume, mute and default-device state. One instance per device and
/// direction, kept alive across refreshes so a slider drag redraws only its own row.
@MainActor
@Observable
final class AudioRowModel: Identifiable {
    nonisolated let id: String
    let name: String
    let isInput: Bool
    /// False for devices with no adjustable volume (the row should say so instead of a slider).
    private(set) var hasVolume = false
    private(set) var hasMute = false
    /// True if this is the Mac's default input (or output).
    fileprivate(set) var isDefault = false

    private var storedVolume = 0.0
    private var storedMuted = false
    @ObservationIgnored private var deviceID: AudioDeviceID

    init(device: AudioDevice, isInput: Bool) {
        id = device.uid
        name = device.name
        self.isInput = isInput
        deviceID = device.id
    }

    /// 0...1. Setting it changes the device's volume.
    var volume: Double {
        get { storedVolume }
        set {
            storedVolume = newValue
            AudioSystem.setVolume(deviceID, input: isInput, to: newValue)
        }
    }

    /// Setting it mutes or unmutes the device.
    var isMuted: Bool {
        get { storedMuted }
        set {
            storedMuted = newValue
            AudioSystem.setMuted(deviceID, input: isInput, to: newValue)
        }
    }

    fileprivate func makeDefault() {
        AudioSystem.setDefaultDevice(deviceID, input: isInput)
    }

    /// Re-reads the device so changes made elsewhere (keyboard volume keys) show up.
    fileprivate func sync(with device: AudioDevice, isDefault: Bool) {
        deviceID = device.id
        let volume = AudioSystem.volume(device.id, input: isInput)
        let muted = AudioSystem.isMuted(device.id, input: isInput)
        hasVolume = volume != nil
        hasMute = muted != nil
        if let volume, abs(volume - storedVolume) > 0.005 { storedVolume = volume }
        storedMuted = muted ?? false
        self.isDefault = isDefault
    }
}

/// One display's brightness and, for DDC monitors, its input switch.
@MainActor
@Observable
final class DisplayRowModel: Identifiable {
    enum Control: Equatable {
        /// Still asking the display what it supports.
        case probing
        /// Brightness only (Apple displays).
        case brightness
        /// Brightness and input switching (DDC monitors).
        case brightnessAndInputs
        /// The display accepts no commands.
        case unsupported
    }

    nonisolated let id: String
    let name: String
    private(set) var control = Control.probing
    /// Inputs to offer, with the user's names applied and hidden ones left out;
    /// empty unless `control == .brightnessAndInputs`.
    private(set) var inputs: [DisplayInput] = []
    /// Every input the monitor lists, hidden ones included, with the user's names applied;
    /// for the "edit inputs" list.
    private(set) var allInputs: [DisplayInput] = []
    /// Values of the inputs the user has hidden.
    private(set) var hiddenInputs: Set<UInt8> = []
    /// The input last chosen from this app, if any. Monitors do not report their active input
    /// reliably, so this is a memory of the last click, not a live reading.
    private(set) var selectedInput: UInt8?

    private var storedBrightness = 0.0
    @ObservationIgnored private let displayID: CGDirectDisplayID
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private var ddcMaximum = 100
    @ObservationIgnored private var advertisedInputs: [DisplayInput] = []
    @ObservationIgnored private var probeInFlight = false
    @ObservationIgnored private var lastProbe = Date.distantPast

    init(displayID: CGDirectDisplayID, name: String, settings: Settings) {
        id = "\(name)#\(displayID)"
        self.displayID = displayID
        self.name = name
        self.settings = settings
        selectedInput = settings.displayInputs[name].map(UInt8.init)
    }

    /// 0...1. Setting it changes the display's brightness.
    var brightness: Double {
        get { storedBrightness }
        set {
            storedBrightness = newValue
            switch control {
            case .brightness:
                AppleDisplay.setBrightness(displayID, to: newValue)
            case .brightnessAndInputs:
                DDC.shared.write(
                    display: name, code: DDC.brightnessCode, value: UInt16(newValue * Double(ddcMaximum)))
            case .probing, .unsupported:
                break
            }
        }
    }

    /// Switches the monitor to another input, for example from the Mac to a console.
    func select(_ input: DisplayInput) {
        DDC.shared.write(display: name, code: DDC.inputCode, value: UInt16(input.value))
        selectedInput = input.value
        settings.displayInputs[name] = Int(input.value)
    }

    /// Gives an input a name of the user's choosing ("Mac", "Switch"); an empty name restores the standard one.
    func rename(_ input: DisplayInput, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        var names = settings.displayInputNames[self.name] ?? [:]
        names[String(input.value)] = name.isEmpty ? nil : name
        settings.displayInputNames[self.name] = names
        applyInputPreferences()
    }

    /// Hides an input the monitor lists but the user does not use, or shows it again.
    func setHidden(_ input: DisplayInput, _ hidden: Bool) {
        var values = Set(settings.displayHiddenInputs[name] ?? [])
        if hidden {
            values.insert(Int(input.value))
        } else {
            values.remove(Int(input.value))
        }
        settings.displayHiddenInputs[name] = values.isEmpty ? nil : values.sorted()
        applyInputPreferences()
    }

    private func applyInputPreferences() {
        let names = settings.displayInputNames[name] ?? [:]
        let hidden = Set((settings.displayHiddenInputs[name] ?? []).map(UInt8.init(clamping:)))
        let named = advertisedInputs.map { input -> DisplayInput in
            var input = input
            input.customName = names[String(input.value)]
            return input
        }
        let visible = named.filter { !hidden.contains($0.value) }
        if allInputs != named { allInputs = named }
        if inputs != visible { inputs = visible }
        if hiddenInputs != hidden { hiddenInputs = hidden }
    }

    /// Reads the current brightness; on first call also finds out how the display is controlled.
    fileprivate func sync() {
        if AppleDisplay.supports(displayID) {
            control = .brightness
            if let value = AppleDisplay.brightness(displayID), abs(value - storedBrightness) > 0.005 {
                storedBrightness = value
            }
            return
        }
        // Ask the monitor over DDC. A monitor that is busy switching inputs or has just been
        // reconnected can miss a request, so a failed probe is retried every few seconds rather
        // than being treated as final.
        guard !probeInFlight else { return }
        switch control {
        case .probing:
            break
        case .unsupported:
            guard Date().timeIntervalSince(lastProbe) > 5 else { return }
        case .brightness, .brightnessAndInputs:
            return
        }
        probeInFlight = true
        lastProbe = Date()
        DDC.shared.read(display: name, code: DDC.brightnessCode) { [weak self] reading in
            guard let self else { return }
            self.probeInFlight = false
            guard let reading, reading.maximum > 0 else {
                if self.control != .unsupported { self.control = .unsupported }
                return
            }
            self.ddcMaximum = reading.maximum
            self.storedBrightness = Double(reading.current) / Double(reading.maximum)
            self.control = .brightnessAndInputs
            DDC.shared.inputs(display: self.name) { [weak self] inputs in
                self?.advertisedInputs = inputs
                self?.applyInputPreferences()
            }
        }
    }
}

/// Everything the panel shows. Owned by the app; views take it as a plain `let`.
@MainActor
@Observable
final class PanelModel {
    static let ceilingChoices: [Double] = [-1, -3, -6, -12, -18]
    static let gainRange: ClosedRange<Double> = 0...60

    let meter = MeterModel()
    /// The monitor light bar; check `lightBar.isConnected` before showing its controls.
    let lightBar = LightBarModel()
    /// Saved PCs with Wake-on-LAN.
    let pcs: PCListModel

    // Redirect status.
    private(set) var statusText = ""
    private(set) var isRunning = false
    /// True when macOS has denied microphone access; the panel should offer `openPrivacySettings()`.
    private(set) var permissionDenied = false

    // Redirect choices.
    private(set) var inputChoices: [DeviceChoice] = []
    private(set) var outputChoices: [DeviceChoice] = []
    /// Sample rates both redirect devices support; empty when a device is missing.
    private(set) var sampleRates: [Double] = []

    // Connected accessories. Virtual audio devices are left out.
    private(set) var outputs: [AudioRowModel] = []
    private(set) var inputs: [AudioRowModel] = []
    private(set) var displays: [DisplayRowModel] = []
    /// The Mac's default output device, for the Home tab's volume and mute; nil if it has no row.
    private(set) var defaultOutput: AudioRowModel?

    private var storedEnabled: Bool
    private var storedInputUID: String
    private var storedOutputUID: String
    private var storedSampleRate = 0.0
    private var storedGainDB: Double
    private var storedCeilingDB: Double
    private var storedStartAtLogin = false
    private var storedTab: PanelTab

    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let redirector: Redirector
    @ObservationIgnored private var meterTimer: Timer?
    @ObservationIgnored private var syncTimer: Timer?

    init(settings: Settings, redirector: Redirector) {
        self.settings = settings
        self.redirector = redirector
        storedEnabled = settings.enabled
        storedInputUID = settings.inputUID ?? ""
        storedOutputUID = settings.outputUID ?? ""
        storedGainDB = settings.gainDB
        storedCeilingDB = settings.ceilingDB
        storedTab = settings.panelTab.flatMap(PanelTab.init) ?? .home
        pcs = PCListModel(settings: settings)
        stateChanged()
    }

    // MARK: Editable values (setters apply the change)

    /// The tab being shown; remembered between launches.
    var tab: PanelTab {
        get { storedTab }
        set {
            storedTab = newValue
            settings.panelTab = newValue.rawValue
        }
    }

    /// Master switch for the redirect.
    var enabled: Bool {
        get { storedEnabled }
        set {
            storedEnabled = newValue
            settings.enabled = newValue
            redirector.reconcile()
        }
    }

    /// UID of the device the redirect takes audio from; one of `inputChoices`.
    var inputUID: String {
        get { storedInputUID }
        set {
            guard let device = AudioSystem.device(uid: newValue) else { return }
            storedInputUID = newValue
            settings.inputUID = device.uid
            settings.inputName = device.name
            redirector.reconcile()
            syncRedirect()
        }
    }

    /// UID of the device the redirect plays to; one of `outputChoices`.
    var outputUID: String {
        get { storedOutputUID }
        set {
            guard let device = AudioSystem.device(uid: newValue) else { return }
            storedOutputUID = newValue
            settings.outputUID = device.uid
            settings.outputName = device.name
            redirector.reconcile()
            syncRedirect()
        }
    }

    /// One of `sampleRates`, or 0 when unknown.
    var sampleRate: Double {
        get { storedSampleRate }
        set {
            guard newValue > 0, newValue != storedSampleRate else { return }
            storedSampleRate = newValue
            redirector.setSampleRate(newValue)
        }
    }

    /// Boost in dB, within `gainRange`.
    var gainDB: Double {
        get { storedGainDB }
        set {
            storedGainDB = newValue.rounded()
            settings.gainDB = storedGainDB
            redirector.reconcile()
        }
    }

    /// Limiter ceiling in dB; one of `ceilingChoices`.
    var ceilingDB: Double {
        get { storedCeilingDB }
        set {
            storedCeilingDB = newValue
            settings.ceilingDB = newValue
            redirector.reconcile()
        }
    }

    var startAtLogin: Bool {
        get { storedStartAtLogin }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                Log.write("login item change failed: \(error)")
            }
            settings.loginItemConfigured = true
            storedStartAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    // MARK: Actions

    /// Makes the row's device the Mac's default input or output.
    func makeDefault(_ row: AudioRowModel) {
        row.makeDefault()
        syncAccessories()
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    func quit() {
        NSApp.terminate(nil)
    }

    // MARK: Lifecycle (called by the status item controller)

    /// The redirect's state changed; refresh the status line.
    func stateChanged() {
        statusText = redirector.state.text
        isRunning = redirector.isRunning
        permissionDenied = redirector.permission == .denied
    }

    /// Start live updates while the panel is on screen.
    func panelDidOpen() {
        refresh()
        meterTimer = repeating(every: 0.1) { $0.updateMeter() }
        syncTimer = repeating(every: 1) { $0.refresh() }
    }

    func panelDidClose() {
        meterTimer?.invalidate()
        syncTimer?.invalidate()
        meterTimer = nil
        syncTimer = nil
    }

    /// Re-reads everything from the system.
    func refresh() {
        stateChanged()
        syncRedirect()
        syncAccessories()
        lightBar.refresh()
        pcs.refresh()
        updateMeter()
    }

    /// Forget display rows so they are probed again (displays were added or removed).
    func displaysChanged() {
        DDC.shared.reset()
        displays = []
        syncDisplays()
    }

    // MARK: Sync

    private func repeating(every interval: TimeInterval, _ body: @escaping @MainActor (PanelModel) -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { body(self) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func updateMeter() {
        meter.update(redirector.isRunning ? redirector.levels.snapshot() : nil)
    }

    private func syncRedirect() {
        let devices = AudioSystem.devices()
        assign(\.inputChoices, choices(
            devices.filter { $0.inputChannels > 0 }, selectedUID: settings.inputUID, selectedName: settings.inputName))
        assign(\.outputChoices, choices(
            devices.filter { $0.outputChannels > 0 }, selectedUID: settings.outputUID, selectedName: settings.outputName))
        assign(\.sampleRates, redirector.availableSampleRates())
        assign(\.storedSampleRate, redirector.currentSampleRate() ?? 0)
        assign(\.storedEnabled, settings.enabled)
        assign(\.storedInputUID, settings.inputUID ?? "")
        assign(\.storedOutputUID, settings.outputUID ?? "")
        assign(\.storedGainDB, settings.gainDB)
        assign(\.storedCeilingDB, settings.ceilingDB)
        assign(\.storedStartAtLogin, SMAppService.mainApp.status == .enabled)
    }

    /// Lists the devices, keeping the saved one visible while it is unplugged.
    private func choices(_ devices: [AudioDevice], selectedUID: String?, selectedName: String?) -> [DeviceChoice] {
        var choices = devices.map { DeviceChoice(id: $0.uid, name: $0.name) }
        if let selectedUID, !choices.contains(where: { $0.id == selectedUID }) {
            choices.append(DeviceChoice(id: selectedUID, name: "\(selectedName ?? "Saved device") (not connected)"))
        }
        return choices
    }

    private func syncAccessories() {
        let devices = AudioSystem.devices().filter { !$0.isVirtual }
        let defaultOutput = AudioSystem.defaultDevice(input: false)?.uid
        let defaultInput = AudioSystem.defaultDevice(input: true)?.uid
        outputs = rows(outputs, for: devices.filter { $0.outputChannels > 0 }, isInput: false, defaultUID: defaultOutput)
        inputs = rows(inputs, for: devices.filter { $0.inputChannels > 0 }, isInput: true, defaultUID: defaultInput)
        let currentDefault = outputs.first { $0.isDefault }
        if self.defaultOutput !== currentDefault { self.defaultOutput = currentDefault }
        syncDisplays()
    }

    /// Reuses existing row objects so their identity (and any drag in progress) survives a refresh.
    private func rows(_ existing: [AudioRowModel], for devices: [AudioDevice], isInput: Bool, defaultUID: String?)
        -> [AudioRowModel] {
        let rows = devices.map { device -> AudioRowModel in
            let row = existing.first { $0.id == device.uid } ?? AudioRowModel(device: device, isInput: isInput)
            row.sync(with: device, isDefault: device.uid == defaultUID)
            return row
        }
        return rows.map(\.id) == existing.map(\.id) ? existing : rows
    }

    private func syncDisplays() {
        let screens = NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, String)? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            return (number.uint32Value, screen.localizedName)
        }
        let rows = screens.map { displayID, name -> DisplayRowModel in
            displays.first { $0.id == "\(name)#\(displayID)" }
                ?? DisplayRowModel(displayID: displayID, name: name, settings: settings)
        }
        if rows.map(\.id) != displays.map(\.id) {
            displays = rows
        }
        displays.forEach { $0.sync() }
    }

    /// Assigns only when the value changed, so unchanged refreshes cost no redraw.
    private func assign<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<PanelModel, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }
}
