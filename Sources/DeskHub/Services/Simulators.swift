import AppKit

/// Processes running in simulators (iPhone, iPad, Apple TV…). macOS knows them only as children
/// of a background CoreSimulator service, not of any app.
enum Simulators {
    /// All simulators as one app, sharing a row and a saved volume, so that a new simulator or
    /// a test clone starts at the volume already chosen.
    static var app: AudioClientProcess.AppIdentity {
        .init(bundleID: "simulator", name: "Simulator", bundleURL: hostAppURL)
    }

    /// `app` if `pid` runs in a simulator; nil for the Mac's own processes.
    static func app(for pid: pid_t) -> AudioClientProcess.AppIdentity? {
        isSimulated(ProcessEnvironment.of(pid)) ? app : nil
    }

    /// CoreSimulator gives every process it starts its simulator's UDID.
    static func isSimulated(_ environment: [String: String]) -> Bool {
        environment["SIMULATOR_UDID"]?.isEmpty == false
    }

    /// The app that shows simulators, for its icon: Device Hub, or Simulator before Xcode 27.
    private static var hostAppURL: URL? {
        ["com.apple.dt.Devices", "com.apple.iphonesimulator"].lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .first
    }
}

/// Reads the environment another of the user's processes was started with.
enum ProcessEnvironment {
    /// Empty if the process is gone or macOS won't show it.
    static func of(_ pid: pid_t) -> [String: String] {
        var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 0 else { return [:] }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0 else { return [:] }
        return parse(bytes.prefix(size))
    }

    /// `KERN_PROCARGS2`'s layout: the argument count, the executable's path, zero padding,
    /// then the arguments and the environment, each string ending in a zero.
    static func parse(_ bytes: ArraySlice<UInt8>) -> [String: String] {
        let countSize = MemoryLayout<Int32>.size
        guard bytes.count > countSize else { return [:] }
        let argumentCount = bytes.prefix(countSize).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        let strings = bytes.dropFirst(countSize)
            .drop { $0 != 0 }
            .drop { $0 == 0 }
            .split(separator: 0, omittingEmptySubsequences: false)
        var environment: [String: String] = [:]
        for string in strings.dropFirst(max(0, Int(argumentCount))) {
            guard let equals = string.firstIndex(of: UInt8(ascii: "=")) else { continue }
            let key = String(decoding: string[..<equals], as: UTF8.self)
            environment[key] = String(decoding: string[string.index(after: equals)...], as: UTF8.self)
        }
        return environment
    }
}
