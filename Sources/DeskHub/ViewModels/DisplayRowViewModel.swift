import CoreGraphics
import Foundation
import Observation

/// One display's brightness and, for DDC monitors, its input switch.
@MainActor
@Observable
final class DisplayRowViewModel: Identifiable {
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
    @ObservationIgnored private let settingsKey: String
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let service: any DisplayService
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let runAfter: RunAfter
    @ObservationIgnored private var probeFailures = 0
    @ObservationIgnored private var inputAttempts = 0
    @ObservationIgnored private var ddcMaximum = 100
    @ObservationIgnored private var advertisedInputs: [DisplayInput] = []
    @ObservationIgnored private var probeInFlight = false
    @ObservationIgnored private var lastProbe = Date.distantPast

    /// The row id for a display; stable while the display stays connected.
    nonisolated static func id(for display: ConnectedDisplay) -> String {
        "\(display.name)#\(display.id)"
    }

    init(
        display: ConnectedDisplay,
        settings: Settings,
        service: any DisplayService = LiveDisplayService(),
        now: @escaping () -> Date = Date.init,
        runAfter: @escaping RunAfter = SystemActions.runAfter
    ) {
        id = Self.id(for: display)
        name = display.name
        displayID = display.id
        settingsKey = display.settingsKey
        self.settings = settings
        self.service = service
        self.now = now
        self.runAfter = runAfter
        selectedInput = settings.displayInputs[settingsKey].map(UInt8.init)
    }

    /// Whether an input is offered (true) or hidden (false); settable, for a Toggle.
    subscript(shown value: UInt8) -> Bool {
        get { !hiddenInputs.contains(value) }
        set {
            guard let input = allInputs.first(where: { $0.value == value }) else { return }
            setHidden(input, !newValue)
        }
    }

    /// The user's own name for an input ("" if none); settable, for a text field.
    subscript(nameOf value: UInt8) -> String {
        get { allInputs.first { $0.value == value }?.customName ?? "" }
        set {
            guard let input = allInputs.first(where: { $0.value == value }) else { return }
            rename(input, to: newValue)
        }
    }

    /// The display this row controls.
    var displayNumber: CGDirectDisplayID { displayID }

    /// 0...1. Setting it changes the display's brightness.
    var brightness: Double {
        get { storedBrightness }
        set {
            storedBrightness = newValue
            switch control {
            case .brightness:
                service.setAppleBrightness(displayID, to: newValue)
            case .brightnessAndInputs:
                service.writeDDC(
                    display: name, code: DDC.brightnessCode, value: UInt16(newValue * Double(ddcMaximum)))
            case .probing, .unsupported:
                break
            }
        }
    }

    /// Switches the monitor to another input, for example from the Mac to a console.
    func select(_ input: DisplayInput) {
        service.writeDDC(display: name, code: DDC.inputCode, value: UInt16(input.value))
        selectedInput = input.value
        settings.displayInputs[settingsKey] = Int(input.value)
    }

    /// Gives an input a name of the user's choosing ("Mac", "Switch"); an empty name restores the standard one.
    func rename(_ input: DisplayInput, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        var names = settings.displayInputNames[settingsKey] ?? [:]
        names[String(input.value)] = name.isEmpty ? nil : name
        settings.displayInputNames[settingsKey] = names
        applyInputPreferences()
    }

    /// Hides an input the monitor lists but the user does not use, or shows it again.
    func setHidden(_ input: DisplayInput, _ hidden: Bool) {
        var values = Set(settings.displayHiddenInputs[settingsKey] ?? [])
        if hidden {
            values.insert(Int(input.value))
            // A hidden input has no tile to highlight, so forget it as the remembered selection.
            if selectedInput == input.value {
                selectedInput = nil
                settings.displayInputs[settingsKey] = nil
            }
        } else {
            values.remove(Int(input.value))
        }
        settings.displayHiddenInputs[settingsKey] = values.isEmpty ? nil : values.sorted()
        applyInputPreferences()
    }

    /// Reads the current brightness; on first call also finds out how the display is controlled.
    func refresh() {
        if service.supportsAppleBrightness(displayID) {
            if control != .brightness { control = .brightness }
            if let value = service.appleBrightness(displayID), abs(value - storedBrightness) > 0.005 {
                storedBrightness = value
            }
            return
        }
        // Ask the monitor over DDC. A monitor that is busy switching inputs or has just been
        // reconnected can miss a request, so a failed probe is retried rather than treated as
        // final. Each failure doubles the wait (5 s, 10 s, ... capped at a minute) so a display
        // that never answers does not keep the shared DDC queue busy.
        guard !probeInFlight else { return }
        switch control {
        case .probing:
            break
        case .unsupported:
            let wait = min(5 * pow(2, Double(max(probeFailures - 1, 0))), 60)
            guard now().timeIntervalSince(lastProbe) > wait else { return }
        case .brightness, .brightnessAndInputs:
            return
        }
        probeInFlight = true
        lastProbe = now()
        service.readDDC(display: name, code: DDC.brightnessCode) { [weak self] reading in
            guard let self else { return }
            self.probeInFlight = false
            guard let reading, reading.maximum > 0 else {
                self.probeFailures += 1
                if self.control != .unsupported { self.control = .unsupported }
                return
            }
            self.probeFailures = 0
            self.ddcMaximum = reading.maximum
            self.storedBrightness = Double(reading.current) / Double(reading.maximum)
            self.control = .brightnessAndInputs
            self.loadInputs()
        }
    }

    private func applyInputPreferences() {
        let names = settings.displayInputNames[settingsKey] ?? [:]
        let hidden = Set((settings.displayHiddenInputs[settingsKey] ?? []).map(UInt8.init(clamping:)))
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

    /// Asks the monitor which inputs it has. If the request is dropped, a standard set is shown
    /// meanwhile and the question is repeated a few times.
    private func loadInputs() {
        inputAttempts += 1
        service.ddcInputs(display: name) { [weak self] inputs, advertised in
            guard let self else { return }
            self.advertisedInputs = inputs
            self.applyInputPreferences()
            if !advertised, self.inputAttempts < 4 {
                self.runAfter(5) { [weak self] in self?.loadInputs() }
            }
        }
    }
}
