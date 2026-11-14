import Foundation
@testable import DeskHub

/// LAN operations controlled by the test. Status checks, scans and name lookups are held until answered.
@MainActor
final class FakePCNetworkService: PCNetworkService {
    var broadcast = "192.168.1.255"
    var wakeResult: String?

    private(set) var wakeCalls: [SavedPC] = []
    private(set) var checkCalls: [(pcs: [SavedPC], lastIPs: [String: String], allowSweep: Bool)] = []
    private(set) var scanCount = 0
    private(set) var lookUpCalls: [[DiscoveredDevice]] = []

    private var pendingChecks: [@MainActor @Sendable (PCStatusChecker.Result) -> Void] = []
    private var pendingScans: [@MainActor @Sendable ([DiscoveredDevice]) -> Void] = []
    private var nameCallbacks: [@MainActor @Sendable (String, String) -> Void] = []

    var pendingCheckCount: Int { pendingChecks.count }

    func defaultBroadcast() -> String { broadcast }
    /// Uses the app's own pure MAC parser, so validation matches the live service.
    func isValidMAC(_ mac: String) -> Bool { WakeOnLAN.parseMAC(mac) != nil }

    func wake(_ pc: SavedPC) -> String? {
        wakeCalls.append(pc)
        return wakeResult
    }

    func checkStatus(
        _ pcs: [SavedPC], lastIPs: [String: String], allowSweep: Bool,
        completion: @escaping @MainActor @Sendable (PCStatusChecker.Result) -> Void
    ) {
        checkCalls.append((pcs, lastIPs, allowSweep))
        pendingChecks.append(completion)
    }

    func scan(completion: @escaping @MainActor @Sendable ([DiscoveredDevice]) -> Void) {
        scanCount += 1
        pendingScans.append(completion)
    }

    func lookUpNames(
        for devices: [DiscoveredDevice], found: @escaping @MainActor @Sendable (_ mac: String, _ name: String) -> Void
    ) {
        lookUpCalls.append(devices)
        nameCallbacks.append(found)
    }

    func answerCheck(
        statuses: [String: PCStatus] = [:], ips: [String: String] = [:], didSweep: Bool = false
    ) {
        pendingChecks.removeFirst()(PCStatusChecker.Result(statuses: statuses, ips: ips, didSweep: didSweep))
    }

    func answerScan(_ devices: [DiscoveredDevice]) {
        pendingScans.removeFirst()(devices)
    }

    /// Delivers one name from the latest lookup.
    func answerName(mac: String, name: String) {
        nameCallbacks.last?(mac, name)
    }
}
