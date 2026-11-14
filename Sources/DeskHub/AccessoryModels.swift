import Foundation
import Observation

// Panel data for the light bar and the saved PCs. Main-thread only, like PanelModel.

/// The tabs of the panel.
enum PanelTab: String, CaseIterable, Identifiable {
    case redirect, sound, displays, pcs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .redirect: return "Redirect"
        case .sound: return "Sound"
        case .displays: return "Displays"
        case .pcs: return "PCs"
        }
    }

    /// SF Symbol name.
    var symbol: String {
        switch self {
        case .redirect: return "arrow.triangle.branch"
        case .sound: return "speaker.wave.2"
        case .displays: return "display"
        case .pcs: return "desktopcomputer"
        }
    }
}

/// The BenQ iScreenBar monitor light. Setters send the change to the lamp.
@MainActor
@Observable
final class LightBarModel {
    static let brightnessRange: ClosedRange<Double> = 1...100
    static let temperatureRange: ClosedRange<Double> = 2700...6500

    /// False when no lamp is plugged in; the panel should then hide or grey out its controls.
    private(set) var isConnected = false

    private var storedOn = false
    private var storedBrightness = 50.0
    private var storedTemperature = 4000.0
    private var storedAutoLight = false
    @ObservationIgnored private let lamp = LightBar()

    init() {
        lamp.onChange = { [weak self] in self?.pull() }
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
    var temperature: Double {
        get { storedTemperature }
        set {
            let value = (newValue / 50).rounded() * 50
            guard value != storedTemperature else { return }
            storedTemperature = value
            lamp.setTemperature(Int(value))
        }
    }

    /// The lamp sets its own brightness from its ambient light sensor.
    var isAutoLight: Bool {
        get { storedAutoLight }
        set {
            storedAutoLight = newValue
            lamp.setAutoLight(newValue)
        }
    }

    /// Asks the lamp for its current state (and notices plugging and unplugging).
    func refresh() {
        lamp.refresh()
        pull()
    }

    private func pull() {
        if isConnected != lamp.isConnected { isConnected = lamp.isConnected }
        guard let status = lamp.status else { return }
        if storedOn != status.isOn { storedOn = status.isOn }
        if storedAutoLight != status.isAutoLight { storedAutoLight = status.isAutoLight }
        if storedBrightness != Double(status.brightness) { storedBrightness = Double(status.brightness) }
        if storedTemperature != Double(status.temperature) { storedTemperature = Double(status.temperature) }
    }
}

/// One saved PC with its online state.
@MainActor
@Observable
final class PCRowModel: Identifiable {
    nonisolated let id: String
    let name: String
    /// The MAC address as the user entered it.
    let mac: String
    fileprivate(set) var status = PCStatus.unknown
    /// Short feedback after a wake attempt ("Wake signal sent" or an error); nil otherwise.
    fileprivate(set) var note: String?
    @ObservationIgnored fileprivate let pc: SavedPC

    fileprivate init(pc: SavedPC) {
        id = pc.id
        name = pc.name
        mac = pc.mac
        self.pc = pc
    }
}

/// The saved PCs: wake them over the LAN and show which are online.
@MainActor
@Observable
final class PCListModel {
    private(set) var rows: [PCRowModel] = []
    /// Why the last `add` was rejected, for display under the form; nil when it succeeded.
    private(set) var addError: String?

    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private var lastIPs: [String: String] = [:]
    @ObservationIgnored private var lastCheck: Date?
    @ObservationIgnored private var lastSweep: Date?
    @ObservationIgnored private var isChecking = false

    init(settings: Settings) {
        self.settings = settings
        settings.importWakeMenuPCsIfNeeded()
        rows = settings.savedPCs.map(PCRowModel.init)
    }

    /// Sends the Wake-on-LAN packet.
    func wake(_ row: PCRowModel) {
        row.note = WakeOnLAN.send(row.pc) ?? "Wake signal sent"
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak row] in
            MainActor.assumeIsolated { row?.note = nil }
        }
        // A waking PC takes a while to join the network; look again shortly.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            MainActor.assumeIsolated { self?.refresh(force: true) }
        }
    }

    /// Saves a new PC. Returns false and sets `addError` if the name or MAC address is not usable.
    @discardableResult
    func add(name: String, mac: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            addError = "Enter a name."
            return false
        }
        guard WakeOnLAN.parseMAC(mac) != nil else {
            addError = "Enter a MAC address like AA:BB:CC:DD:EE:FF."
            return false
        }
        let pc = SavedPC(
            name: name, mac: mac.trimmingCharacters(in: .whitespaces),
            broadcast: LANNetwork.defaultBroadcast(), port: 9, address: nil)
        guard !rows.contains(where: { $0.id == pc.id }) else {
            addError = "That MAC address is already saved."
            return false
        }
        addError = nil
        settings.savedPCs.append(pc)
        rows.append(PCRowModel(pc: pc))
        refresh(force: true)
        return true
    }

    func remove(_ row: PCRowModel) {
        settings.savedPCs.removeAll { $0.id == row.id }
        rows.removeAll { $0.id == row.id }
    }

    /// Updates the online dots. Runs in the background, at most every 30 s unless forced.
    func refresh(force: Bool = false) {
        guard !rows.isEmpty, !isChecking else { return }
        if !force, let lastCheck, Date().timeIntervalSince(lastCheck) < 30 { return }
        isChecking = true
        lastCheck = Date()
        let pcs = rows.map(\.pc)
        let ips = lastIPs
        // A full ping sweep is slow, so allow one at most every 45 s.
        let allowSweep = lastSweep.map { Date().timeIntervalSince($0) > 45 } ?? true
        DispatchQueue.global(qos: .utility).async {
            let result = PCStatusChecker.check(pcs, lastIPs: ips, allowSweep: allowSweep)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.apply(result) }
            }
        }
    }

    private func apply(_ result: PCStatusChecker.Result) {
        isChecking = false
        if result.didSweep { lastSweep = Date() }
        lastIPs.merge(result.ips) { _, new in new }
        for row in rows {
            let status = result.statuses[row.id] ?? .unknown
            if row.status != status { row.status = status }
        }
    }
}
