import Foundation
import Observation

/// A device offered in the redirect's From/To pickers.
struct DeviceChoice: Identifiable, Equatable {
    let id: String
    let name: String
}

/// The audio redirect: its status, its route and processing settings, and its level meter.
/// Setters apply the change (save it and bring the redirect in line).
@MainActor
@Observable
final class RedirectViewModel: AssignsChanges {
    static let ceilingChoices: [Double] = [-1, -3, -6, -12, -18]
    static let gainRange: ClosedRange<Double> = 0...60

    /// Live levels, updated by `updateMeter()`.
    let meter = MeterViewModel()

    private(set) var statusText = ""
    private(set) var isRunning = false
    /// True when macOS has denied microphone access; the panel should offer `openPrivacySettings()`.
    private(set) var permissionDenied = false

    private(set) var inputChoices: [DeviceChoice] = []
    private(set) var outputChoices: [DeviceChoice] = []
    /// Sample rates both redirect devices support; empty when a device is missing.
    private(set) var sampleRates: [Double] = []

    private var storedEnabled: Bool
    private var storedInputUID: String
    private var storedOutputUID: String
    private var storedSampleRate = 0.0
    private var storedGainDB: Double
    private var storedCeilingDB: Double

    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let redirector: any RedirectControlling
    @ObservationIgnored private let audio: any AudioDeviceService
    @ObservationIgnored private let openPrivacySettingsAction: @MainActor () -> Void

    init(
        settings: Settings,
        redirector: any RedirectControlling,
        audio: any AudioDeviceService = LiveAudioDeviceService(),
        openPrivacySettings: @escaping @MainActor () -> Void = SystemActions.openMicrophonePrivacySettings
    ) {
        self.settings = settings
        self.redirector = redirector
        self.audio = audio
        openPrivacySettingsAction = openPrivacySettings
        storedEnabled = settings.enabled
        storedInputUID = settings.inputUID ?? ""
        storedOutputUID = settings.outputUID ?? ""
        storedGainDB = settings.gainDB
        storedCeilingDB = settings.ceilingDB
    }

    // MARK: Editable values (setters apply the change)

    /// Master switch for the redirect.
    var enabled: Bool {
        get { storedEnabled }
        set {
            storedEnabled = newValue
            settings.enabled = newValue
            redirector.reconcile(forceRestart: false)
        }
    }

    /// UID of the device the redirect takes audio from; one of `inputChoices`.
    var inputUID: String {
        get { storedInputUID }
        set {
            guard let device = audio.device(uid: newValue) else { return }
            storedInputUID = newValue
            settings.inputUID = device.uid
            settings.inputName = device.name
            redirector.reconcile(forceRestart: false)
            syncChoices()
        }
    }

    /// UID of the device the redirect plays to; one of `outputChoices`.
    var outputUID: String {
        get { storedOutputUID }
        set {
            guard let device = audio.device(uid: newValue) else { return }
            storedOutputUID = newValue
            settings.outputUID = device.uid
            settings.outputName = device.name
            redirector.reconcile(forceRestart: false)
            syncChoices()
        }
    }

    /// Whether the running redirect uses the device: changing its format must restart it.
    func isRunning(through uid: String) -> Bool {
        isRunning && (uid == storedInputUID || uid == storedOutputUID)
    }

    /// Stops the redirect, runs `change` (a device format change), then starts it again.
    func restarting(around change: () -> Void) {
        redirector.stop()
        change()
        redirector.reconcile(forceRestart: false)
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
            redirector.reconcile(forceRestart: false)
        }
    }

    /// Limiter ceiling in dB; one of `ceilingChoices`.
    var ceilingDB: Double {
        get { storedCeilingDB }
        set {
            storedCeilingDB = newValue
            settings.ceilingDB = newValue
            redirector.reconcile(forceRestart: false)
        }
    }

    // MARK: Actions

    func openPrivacySettings() {
        openPrivacySettingsAction()
    }

    // MARK: Updates

    /// The redirect's state changed; refresh the status line.
    func stateChanged() {
        assign(\.statusText, redirector.state.text)
        assign(\.isRunning, redirector.isRunning)
        assign(\.permissionDenied, redirector.permission == .denied)
    }

    /// Re-reads the status, the device choices and the saved settings.
    func refresh() {
        stateChanged()
        syncChoices()
    }

    /// Feeds the meter the latest levels, or idles it while the redirect is not running.
    func updateMeter() {
        meter.update(redirector.isRunning ? redirector.levelSnapshot() : nil)
    }

    private func syncChoices() {
        let devices = audio.devices()
        assign(\.inputChoices, Self.choices(
            devices.filter { $0.inputChannels > 0 }, selectedUID: settings.inputUID, selectedName: settings.inputName))
        assign(\.outputChoices, Self.choices(
            devices.filter { $0.outputChannels > 0 }, selectedUID: settings.outputUID, selectedName: settings.outputName))
        assign(\.sampleRates, redirector.availableSampleRates())
        assign(\.storedSampleRate, redirector.currentSampleRate() ?? 0)
        assign(\.storedEnabled, settings.enabled)
        assign(\.storedInputUID, settings.inputUID ?? "")
        assign(\.storedOutputUID, settings.outputUID ?? "")
        assign(\.storedGainDB, settings.gainDB)
        assign(\.storedCeilingDB, settings.ceilingDB)
    }

    /// Lists the devices, keeping the saved one visible while it is unplugged.
    static func choices(_ devices: [AudioDevice], selectedUID: String?, selectedName: String?) -> [DeviceChoice] {
        var choices = devices.map { DeviceChoice(id: $0.uid, name: $0.name) }
        if let selectedUID, !choices.contains(where: { $0.id == selectedUID }) {
            choices.append(DeviceChoice(id: selectedUID, name: "\(selectedName ?? "Saved device") (not connected)"))
        }
        return choices
    }
}
