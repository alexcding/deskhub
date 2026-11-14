import AppKit
import CoreGraphics
import IOKit

/// A video input a DDC display can switch to (VCP feature 0x60).
struct DisplayInput: Identifiable, Equatable {
    let value: UInt8
    /// A name the user gave this input, such as "Mac" or "Switch"; nil shows the standard name.
    var customName: String?
    var id: UInt8 { value }

    init(value: UInt8) {
        self.value = value
    }

    var name: String { customName ?? standardName }

    /// Names from the VESA MCCS standard. Monitors with USB-C ports report them as DisplayPort.
    var standardName: String {
        switch value {
        case 0x0F: return "USB-C / DP 1"
        case 0x10: return "USB-C / DP 2"
        case 0x11: return "HDMI 1"
        case 0x12: return "HDMI 2"
        case 0x1B: return "USB-C"
        default: return String(format: "Input 0x%02X", value)
        }
    }

    /// Inputs worth offering; legacy analog and DVI codes that monitors list out of habit are skipped.
    static let offered: Set<UInt8> = [0x0F, 0x10, 0x11, 0x12, 0x1B]
    static let fallback: [DisplayInput] = [0x0F, 0x10, 0x11, 0x12].map(DisplayInput.init)
}

/// Brightness of Apple displays through the private DisplayServices framework, which is the
/// only interface a Studio Display offers (it does not answer DDC).
enum AppleDisplay {
    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias CanChange = @convention(c) (CGDirectDisplayID) -> Bool

    private static let handle = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private static let getBrightness = dlsym(handle, "DisplayServicesGetBrightness")
        .map { unsafeBitCast($0, to: GetBrightness.self) }
    private static let setBrightnessFunction = dlsym(handle, "DisplayServicesSetBrightness")
        .map { unsafeBitCast($0, to: SetBrightness.self) }
    private static let canChange = dlsym(handle, "DisplayServicesCanChangeBrightness")
        .map { unsafeBitCast($0, to: CanChange.self) }

    static func supports(_ display: CGDirectDisplayID) -> Bool {
        canChange?(display) ?? false
    }

    static func brightness(_ display: CGDirectDisplayID) -> Double? {
        var value: Float = 0
        guard let getBrightness, getBrightness(display, &value) == 0 else { return nil }
        return Double(value)
    }

    static func setBrightness(_ display: CGDirectDisplayID, to value: Double) {
        _ = setBrightnessFunction?(display, Float(min(max(value, 0), 1)))
    }
}

/// DDC/CI control of external monitors over the Apple Silicon display pipeline (IOAVService).
/// Every transfer blocks for tens of milliseconds, so all work runs on a private serial queue.
final class DDC: @unchecked Sendable {
    static let shared = DDC()

    static let brightnessCode: UInt8 = 0x10
    static let inputCode: UInt8 = 0x60

    struct Reading: Sendable {
        let current: Int
        let maximum: Int
    }

    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private struct WriteKey: Hashable {
        let display: String
        let code: UInt8
    }

    private let queue = DispatchQueue(label: "deskhub.ddc", qos: .userInitiated)
    private let create: Create?
    private let readI2C: Transfer?
    private let writeI2C: Transfer?

    // Queue-confined state.
    private var services: [String: CFTypeRef] = [:]
    private var inputsCache: [String: [DisplayInput]] = [:]
    private var pendingWrites: [WriteKey: UInt16] = [:]
    private var draining = false

    private init() {
        let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
        create = dlsym(handle, "IOAVServiceCreateWithService").map { unsafeBitCast($0, to: Create.self) }
        readI2C = dlsym(handle, "IOAVServiceReadI2C").map { unsafeBitCast($0, to: Transfer.self) }
        writeI2C = dlsym(handle, "IOAVServiceWriteI2C").map { unsafeBitCast($0, to: Transfer.self) }
    }

    /// Display names are matched loosely: the registry says "StudioDisplay" where AppKit says "Studio Display".
    private static func key(_ displayName: String) -> String {
        displayName.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    // MARK: Public API (callbacks arrive on the main thread, also while the menu is open)

    /// Reads a VCP feature; the result is nil if the display does not answer DDC.
    func read(display: String, code: UInt8, completion: @escaping @MainActor @Sendable (Reading?) -> Void) {
        queue.async {
            let reading = self.readVCP(display: Self.key(display), code: code)
            MainThread.run { completion(reading) }
        }
    }

    /// The switchable inputs the display advertises. If it could not be asked (a dropped
    /// request), a standard set is returned with `advertised` false so the caller can ask again.
    func inputs(
        display: String,
        completion: @escaping @MainActor @Sendable (_ inputs: [DisplayInput], _ advertised: Bool) -> Void
    ) {
        queue.async {
            let (inputs, advertised) = self.loadInputs(display: Self.key(display))
            MainThread.run { completion(inputs, advertised) }
        }
    }

    /// Writes a VCP feature. Rapid writes to the same feature (a dragged slider) are coalesced
    /// so only the latest value is sent.
    func write(display: String, code: UInt8, value: UInt16) {
        let key = WriteKey(display: Self.key(display), code: code)
        queue.async {
            self.pendingWrites[key] = value
            guard !self.draining else { return }
            self.draining = true
            while let (next, value) = self.pendingWrites.first {
                self.pendingWrites[next] = nil
                self.writeVCP(display: next.display, code: next.code, value: value)
            }
            self.draining = false
        }
    }

    /// Forgets cached display connections; call when displays are added or removed.
    func reset() {
        queue.async {
            self.services.removeAll()
            self.inputsCache.removeAll()
        }
    }

    // MARK: Protocol (queue only)

    private func service(for display: String) -> CFTypeRef? {
        if let service = services[display] { return service }
        discoverServices()
        return services[display]
    }

    /// Walks the IO registry: each external display's attributes entry is followed by its
    /// DCPAVServiceProxy, which is the object DDC transfers go through.
    private func discoverServices() {
        guard let create else { return }
        services.removeAll()
        var iterator = io_iterator_t()
        guard IORegistryCreateIterator(
            kIOMainPortDefault, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator
        ) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }

        var product: String?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            if let attributes = property(entry, "DisplayAttributes") as? [String: Any],
               let productAttributes = attributes["ProductAttributes"] as? [String: Any],
               let name = productAttributes["ProductName"] as? String {
                product = name
            }
            var nameBuffer = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(entry, &nameBuffer)
            guard String(cString: nameBuffer) == "DCPAVServiceProxy",
                  property(entry, "Location") as? String == "External",
                  let name = product,
                  let service = create(kCFAllocatorDefault, entry)?.takeRetainedValue() else { continue }
            services[Self.key(name)] = service
            product = nil
        }
    }

    private func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// Sends one DDC/CI command and reads the reply. Retries because monitors drop packets.
    private func transfer(display: String, payload: [UInt8], replyLength: Int) -> [UInt8]? {
        guard let readI2C, let writeI2C, let service = service(for: display) else { return nil }
        var packet = [UInt8(0x80 | payload.count)] + payload
        packet.append(packet.reduce(0x6E ^ 0x51, ^))
        for _ in 0..<3 {
            guard writeI2C(service, 0x37, 0x51, &packet, UInt32(packet.count)) == kIOReturnSuccess else {
                usleep(80_000)
                continue
            }
            usleep(60_000)
            guard replyLength > 0 else { return [] }
            var reply = [UInt8](repeating: 0, count: replyLength)
            if readI2C(service, 0x37, 0x51, &reply, UInt32(reply.count)) == kIOReturnSuccess {
                return reply
            }
            usleep(80_000)
        }
        // The connection may be stale (display replugged); rediscover on the next call.
        services[display] = nil
        return nil
    }

    private func readVCP(display: String, code: UInt8) -> Reading? {
        guard let reply = transfer(display: display, payload: [0x01, code], replyLength: 11),
              reply[2] == 0x02, reply[3] == 0x00, reply[4] == code else { return nil }
        return Reading(
            current: Int(reply[8]) << 8 | Int(reply[9]),
            maximum: Int(reply[6]) << 8 | Int(reply[7]))
    }

    private func writeVCP(display: String, code: UInt8, value: UInt16) {
        _ = transfer(display: display, payload: [0x03, code, UInt8(value >> 8), UInt8(value & 0xFF)], replyLength: 0)
    }

    /// Only a list the monitor actually reported is cached; the fallback never is, so a
    /// transient failure does not become permanent.
    private func loadInputs(display: String) -> (inputs: [DisplayInput], advertised: Bool) {
        if let cached = inputsCache[display] { return (cached, true) }
        let advertised = parseInputs(capabilities(display: display))
        guard !advertised.isEmpty else { return (DisplayInput.fallback, false) }
        inputsCache[display] = advertised
        return (advertised, true)
    }

    /// Reads the capabilities string, which arrives in fragments of up to 32 bytes.
    private func capabilities(display: String) -> String {
        var bytes = [UInt8]()
        while bytes.count < 4096 {
            let offset = bytes.count
            guard let reply = transfer(
                display: display, payload: [0xF3, UInt8(offset >> 8), UInt8(offset & 0xFF)], replyLength: 38),
                reply[2] == 0xE3 else { break }
            let length = Int(reply[1] & 0x7F)
            guard length > 3 else { break }
            bytes += reply[5..<min(2 + length, reply.count)]
        }
        return String(decoding: bytes.filter { $0 >= 32 && $0 < 127 }, as: UTF8.self)
    }

    /// Extracts the values listed for feature 60 in a capabilities string such as
    /// "...vcp(10 12 60(0F 10 11 12) 62)...".
    private func parseInputs(_ capabilities: String) -> [DisplayInput] {
        guard let start = capabilities.range(of: "60("),
              let end = capabilities[start.upperBound...].firstIndex(of: ")") else { return [] }
        return capabilities[start.upperBound..<end]
            .split(separator: " ")
            .compactMap { UInt8($0, radix: 16) }
            .filter(DisplayInput.offered.contains)
            .map(DisplayInput.init)
    }
}
