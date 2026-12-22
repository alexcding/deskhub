import Foundation

/// The codec macOS plays to headphones with.
struct MacOSCodec: Codable, Equatable, Sendable {
    let name: String
    let kbps: Int
    /// The bitrate varies, up to `kbps`.
    let isMaximum: Bool

    /// The bits of a sample; nil for codecs without a fixed size, such as AAC, and unknown ones.
    var bitDepth: Int? {
        switch name {
        case "SBC", "aptX": 16
        case "aptX HD", "LDAC": 24
        default: nil
        }
    }
}

/// macOS has no interface that tells the codec, but bluetoothd logs it each time it sets up
/// headphones' audio. Reading the log takes an administrator's account; without one, or if the
/// wording changes, nothing is found and nothing shown.
enum MacOSCodecLog {
    /// The codecs last used in the past day, by Bluetooth address as in Core Audio's device UIDs.
    static func read() async -> [String: MacOSCodec] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: codecs(in: output())) }
        }
    }

    private static func output() -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = ["show", "--last", "1d", "--style", "compact", "--predicate", """
            process == "bluetoothd" AND category == "Server.A2DP" AND \
            (eventMessage BEGINSWITH "Configuring A2DP audio device" OR eventMessage BEGINSWITH "A2DP configured")
            """]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// The address comes in one message and the codec in the next from the same thread.
    static func codecs(in log: String) -> [String: MacOSCodec] {
        var addresses: [Substring: String] = [:], found: [String: MacOSCodec] = [:]
        for line in log.split(separator: "\n") {
            guard let thread = line.firstMatch(of: #/bluetoothd\[([0-9a-f:]+)\]/#)?.1 else { continue }
            if let match = line.firstMatch(of: #/Configuring A2DP audio device ([0-9A-Fa-f:]{17})/#) {
                addresses[thread] = match.1.uppercased().replacingOccurrences(of: ":", with: "-")
            } else if let address = addresses.removeValue(forKey: thread),
                      let match = line.firstMatch(of: #/A2DP configured at .*?Codec: ([^,]+), (.*?)([0-9]+) kbps/#),
                      let kbps = Int(match.3) {
                // AAC-LC is the usual AAC.
                found[address] = MacOSCodec(name: match.1 == "AAC-LC" ? "AAC" : String(match.1), kbps: kbps,
                                            isMaximum: match.2.contains("max"))
            }
        }
        return found
    }
}
