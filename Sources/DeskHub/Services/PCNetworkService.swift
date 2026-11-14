import Foundation

/// The LAN operations the PC list needs. `LivePCNetworkService` runs the blocking work on a
/// background queue and calls back on the main thread; tests supply their own.
@MainActor
protocol PCNetworkService {
    /// The broadcast address of the network the Mac is on.
    func defaultBroadcast() -> String
    func isValidMAC(_ mac: String) -> Bool
    /// Sends the Wake-on-LAN packet. Returns nil on success, or an error message.
    func wake(_ pc: SavedPC) -> String?
    /// Finds out which PCs are online; `completion` runs on the main thread.
    func checkStatus(
        _ pcs: [SavedPC], lastIPs: [String: String], allowSweep: Bool,
        completion: @escaping @MainActor @Sendable (PCStatusChecker.Result) -> Void)
    /// Lists the devices on the local network (takes up to about 12 s); `completion` runs on the main thread.
    func scan(completion: @escaping @MainActor @Sendable ([DiscoveredDevice]) -> Void)
    /// Looks up names for scanned devices; `found` runs on the main thread once per name found.
    func lookUpNames(
        for devices: [DiscoveredDevice], found: @escaping @MainActor @Sendable (_ mac: String, _ name: String) -> Void)
}

/// Forwards to `LANNetwork`, `WakeOnLAN`, `PCStatusChecker`, `LANScanner` and `HostNameResolver`.
struct LivePCNetworkService: PCNetworkService {
    /// Nonisolated so it can be a default argument.
    nonisolated init() {}

    func defaultBroadcast() -> String {
        LANNetwork.defaultBroadcast()
    }

    func isValidMAC(_ mac: String) -> Bool {
        WakeOnLAN.parseMAC(mac) != nil
    }

    func wake(_ pc: SavedPC) -> String? {
        WakeOnLAN.send(pc)
    }

    func checkStatus(
        _ pcs: [SavedPC], lastIPs: [String: String], allowSweep: Bool,
        completion: @escaping @MainActor @Sendable (PCStatusChecker.Result) -> Void
    ) {
        DispatchQueue.global(qos: .utility).async {
            let result = PCStatusChecker.check(pcs, lastIPs: lastIPs, allowSweep: allowSweep)
            MainThread.run { completion(result) }
        }
    }

    func scan(completion: @escaping @MainActor @Sendable ([DiscoveredDevice]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let devices = LANScanner.scan()
            MainThread.run { completion(devices) }
        }
    }

    func lookUpNames(
        for devices: [DiscoveredDevice], found: @escaping @MainActor @Sendable (_ mac: String, _ name: String) -> Void
    ) {
        let lookups = DispatchQueue(label: "deskhub.names", qos: .utility, attributes: .concurrent)
        let limit = DispatchSemaphore(value: 12)
        for device in devices {
            lookups.async {
                limit.wait()
                defer { limit.signal() }
                guard let name = HostNameResolver.name(forIP: device.ip) else { return }
                MainThread.run { found(device.mac, name) }
            }
        }
    }
}
