import Foundation
import Observation

/// The saved PCs: wake them over the LAN, show which are online, and find new ones by scanning.
@MainActor
@Observable
final class PCsViewModel {
    private(set) var rows: [PCRowViewModel]
    /// Why the last `add` or `update` was rejected, for display under the form; nil when it succeeded.
    private(set) var formError: String?
    /// Devices found by the last network scan, sorted by address.
    private(set) var discovered: [DiscoveredDevice] = []
    private(set) var isScanning = false

    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let network: any PCNetworkService
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let runAfter: RunAfter
    @ObservationIgnored private var lastIPs: [String: String] = [:]
    @ObservationIgnored private var lastCheck: Date?
    @ObservationIgnored private var lastSweep: Date?
    @ObservationIgnored private var isChecking = false

    init(
        settings: Settings,
        network: any PCNetworkService = LivePCNetworkService(),
        now: @escaping () -> Date = Date.init,
        runAfter: @escaping RunAfter = SystemActions.runAfter
    ) {
        self.settings = settings
        self.network = network
        self.now = now
        self.runAfter = runAfter
        rows = settings.savedPCs.map(PCRowViewModel.init)
    }

    /// The broadcast address of the network the Mac is on, used when a form leaves it empty.
    var defaultBroadcast: String { network.defaultBroadcast() }

    /// Sends the Wake-on-LAN packet.
    func wake(_ row: PCRowViewModel) {
        row.setNote(network.wake(row.pc) ?? "Wake signal sent")
        runAfter(4) { [weak row] in row?.setNote(nil) }
        // A waking PC takes a while to join the network; look again shortly.
        runAfter(15) { [weak self] in self?.refresh(force: true) }
    }

    /// Saves a new PC. Returns false and sets `formError` if the entry is not usable.
    /// An empty `broadcast` means the current network's broadcast address.
    @discardableResult
    func add(name: String, mac: String, broadcast: String = "") -> Bool {
        guard let pc = validated(name: name, mac: mac, broadcast: broadcast, replacing: nil) else { return false }
        settings.savedPCs.append(pc)
        rows.append(PCRowViewModel(pc: pc))
        refresh(force: true)
        return true
    }

    /// Changes a saved PC. Returns false and sets `formError` if the entry is not usable.
    @discardableResult
    func update(_ row: PCRowViewModel, name: String, mac: String, broadcast: String) -> Bool {
        guard let pc = validated(name: name, mac: mac, broadcast: broadcast, replacing: row),
              let index = rows.firstIndex(where: { $0.id == row.id }) else { return false }
        var saved = settings.savedPCs
        if let savedIndex = saved.firstIndex(where: { $0.id == row.id }) {
            saved[savedIndex] = pc
        } else {
            saved.append(pc)
        }
        settings.savedPCs = saved
        rows[index] = PCRowViewModel(pc: pc)
        refresh(force: true)
        return true
    }

    func remove(_ row: PCRowViewModel) {
        settings.savedPCs.removeAll { $0.id == row.id }
        rows.removeAll { $0.id == row.id }
    }

    /// True if a scanned device is already in the saved list.
    func isSaved(_ device: DiscoveredDevice) -> Bool {
        rows.contains { $0.id == device.mac }
    }

    /// Clears the message left by a rejected `add` or `update`.
    func clearFormError() {
        formError = nil
    }

    private func validated(name: String, mac: String, broadcast: String, replacing row: PCRowViewModel?) -> SavedPC? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            formError = "Enter a name."
            return nil
        }
        guard network.isValidMAC(mac) else {
            formError = "Enter a MAC address like AA:BB:CC:DD:EE:FF."
            return nil
        }
        let broadcast = broadcast.trimmingCharacters(in: .whitespaces)
        let pc = SavedPC(
            name: name, mac: mac.trimmingCharacters(in: .whitespaces),
            broadcast: broadcast.isEmpty ? defaultBroadcast : broadcast, port: 9, address: nil)
        guard !rows.contains(where: { $0.id == pc.id && $0.id != row?.id }) else {
            formError = "That MAC address is already saved."
            return nil
        }
        formError = nil
        return pc
    }

    // MARK: Online status

    /// Updates the online dots. Runs in the background, at most every 30 s unless forced.
    func refresh(force: Bool = false) {
        guard !rows.isEmpty, !isChecking else { return }
        if !force, let lastCheck, now().timeIntervalSince(lastCheck) < 30 { return }
        isChecking = true
        lastCheck = now()
        // A full ping sweep is slow, so allow one at most every 45 s.
        let allowSweep = lastSweep.map { now().timeIntervalSince($0) > 45 } ?? true
        network.checkStatus(rows.map(\.pc), lastIPs: lastIPs, allowSweep: allowSweep) { [weak self] result in
            self?.apply(result)
        }
    }

    private func apply(_ result: PCStatusChecker.Result) {
        isChecking = false
        if result.didSweep { lastSweep = now() }
        lastIPs.merge(result.ips) { _, new in new }
        for row in rows {
            let status = result.statuses[row.id] ?? .unknown
            row.update(status: status, ip: status == .online ? result.ips[row.id] : nil)
        }
    }

    // MARK: Network scan

    /// Looks for devices on the local network (takes up to about 12 s), then fills in their
    /// names as reverse DNS and NetBIOS answers arrive.
    func scan() {
        guard !isScanning else { return }
        isScanning = true
        network.scan { [weak self] devices in
            self?.scanFinished(devices)
        }
    }

    private func scanFinished(_ devices: [DiscoveredDevice]) {
        isScanning = false
        discovered = devices
        lastSweep = now()
        network.lookUpNames(for: devices) { [weak self] mac, name in
            self?.setName(name, forMAC: mac)
        }
    }

    private func setName(_ name: String, forMAC mac: String) {
        guard let index = discovered.firstIndex(where: { $0.mac == mac }) else { return }
        discovered[index].name = name
    }
}
