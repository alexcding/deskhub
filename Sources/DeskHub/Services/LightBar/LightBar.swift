import Foundation
import IOKit.hid

// BenQ iScreenBar control over USB HID.
//
// The report formats and the control flow (power-on before adjusting, exiting auto light by
// writing a brightness, rebuilding the HID manager after a replug) are adapted from
// iScreenBar-StudioDisplay-Sync, MIT License, Copyright (c) 2026 rogerbush007-a11y.
// See THIRD-PARTY-NOTICES.md.
//
// Every command is a 33-byte output report with report ID 1:
//   01 F0 <command> <length> <checksum> <payload...>
//   length = payload count + 4, checksum = (F0 + command + length + sum(payload)) & FF
// The lamp answers a status request with an input report starting 02 E1 20 0D.

/// The lamp's last reported state.
struct LightBarStatus: Equatable {
    var isOn: Bool
    /// 1...100.
    var brightness: Int
    /// Kelvin, 2700...6500.
    var temperature: Int
    /// The lamp is adjusting its own brightness from its ambient light sensor.
    var isAutoLight: Bool
    /// The lamp's own presence (away) detection is on. Reply byte 6, bit 5.
    var isPresenceDetection: Bool = false
    /// Video mode is on. Reply byte 6, bit 7.
    var isVideoMode: Bool = false
}

/// What the automation engine needs from the lamp. `LightBar` is the real device; tests can
/// supply a fake. Every command returns whether the lamp accepted it, and none of them waits.
@MainActor
protocol LightBarDevice: AnyObject {
    /// Nil until the lamp has answered a status request, and again after it is unplugged.
    var status: LightBarStatus? { get }
    var isConnected: Bool { get }
    /// Counts status replies, including unchanged ones, so a caller can wait for a fresh reading.
    var statusRevision: Int { get }
    /// The last brightness written or read back; kept across disconnects.
    var currentBrightness: Int? { get }
    /// The last colour temperature written or read back; kept across disconnects.
    var currentTemperature: Int? { get }
    /// Asked before the lamp is switched on to apply an adjustment; true drops the adjustment.
    var powerOnBlocked: (() -> Bool)? { get set }

    @discardableResult func switchPower(_ on: Bool) -> Bool
    @discardableResult func writeBrightness(_ brightness: Int) -> Bool
    @discardableResult func writeTemperature(_ kelvin: Int) -> Bool
    @discardableResult func writeAutoLight(_ enabled: Bool) -> Bool
    @discardableResult func setPresenceDetection(enabled: Bool, delaySeconds: Int, sensitivity: Int) -> Bool
    @discardableResult func setVideoMode(_ enabled: Bool) -> Bool
    @discardableResult func requestStatus() -> Bool
    @discardableResult func checkConnection() -> Bool
    /// Runs `action` now if the lamp is on; otherwise turns it on and runs it about 0.5 s later.
    /// While waiting, a newer action with the same key replaces the older one.
    func performWhenOn(_ key: String, _ action: @escaping @MainActor () -> Void)
}

/// Talks to the lamp. Main thread only; replies arrive through the main run loop.
@MainActor
final class LightBar: LightBarDevice {
    static let vendorID = 0x04A5
    static let productID = 0x2501
    static let brightnessRange = 1...100
    static let temperatureRange = 2700...6500
    /// Presence sensitivity as the lamp encodes it: 0 low, 1 medium, 2 high.
    static let presenceSensitivityRange = 0...2

    /// Nil until the lamp has answered a status request.
    private(set) var status: LightBarStatus? {
        didSet {
            if let status {
                noteBrightness(status.brightness)
                noteTemperature(status.temperature)
            }
            if status != oldValue { onChange?() }
        }
    }

    /// Called when `status` or `isConnected` changes.
    var onChange: (() -> Void)?
    /// Called with the new brightness whenever it changes, whether written here or read back.
    var onBrightnessChange: ((Int) -> Void)?
    /// Called with the new colour temperature whenever it changes, whether written here or read back.
    var onTemperatureChange: ((Int) -> Void)?
    var powerOnBlocked: (() -> Bool)?

    private(set) var statusRevision = 0
    private(set) var currentBrightness: Int?
    private(set) var currentTemperature: Int?

    var isConnected: Bool { device != nil }

    private var manager: IOHIDManager
    private var device: IOHIDDevice?
    private let inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private var pendingAfterPowerOn: Timer?
    private var pendingActions: [(key: String, action: @MainActor () -> Void)] = []
    private var lastLoggedReport: [UInt8]?

    init() {
        manager = Self.makeManager()
        if IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess, attachFirstDevice() {
            requestStatus()
        } else {
            Log.write("Light bar: no iScreenBar found, waiting for it to be plugged in")
        }
    }

    // MARK: Commands

    func setPower(_ on: Bool) {
        cancelPendingAdjustments()
        switchPower(on)
    }

    /// 1...100. Leaves auto light, because the lamp treats a manual brightness as "auto off".
    func setBrightness(_ brightness: Int) {
        let value = min(max(brightness, Self.brightnessRange.lowerBound), Self.brightnessRange.upperBound)
        performWhenOn("brightness") { [weak self] in
            guard let lamp = self, lamp.send(command: 0x04, payload: [UInt8(value), UInt8(value)]) else { return }
            lamp.status?.brightness = value
            lamp.status?.isAutoLight = false
            lamp.noteBrightness(value)
        }
    }

    /// Kelvin, 2700...6500.
    func setTemperature(_ kelvin: Int) {
        let value = min(max(kelvin, Self.temperatureRange.lowerBound), Self.temperatureRange.upperBound)
        performWhenOn("temperature") { [weak self] in
            guard let lamp = self, lamp.send(command: 0x03, payload: Self.temperaturePayload(value)) else { return }
            lamp.status?.temperature = value
            lamp.noteTemperature(value)
        }
    }

    func setAutoLight(_ enabled: Bool) {
        performWhenOn("autoLight") { [weak self] in
            guard let lamp = self else { return }
            if enabled {
                guard lamp.send(command: 0x01, payload: []) else { return }
            } else {
                // There is no "auto off" command; writing the current brightness leaves auto light.
                guard let brightness = lamp.status?.brightness,
                      lamp.send(command: 0x04, payload: [UInt8(brightness), UInt8(brightness)]) else { return }
            }
            lamp.status?.isAutoLight = enabled
            // Auto light changes the brightness on its own; read the result back shortly after.
            MainThread.run(after: 0.35) { [weak lamp] in _ = lamp?.requestStatus() }
        }
    }

    /// Asks the lamp for its state, reconnecting if it was replugged. Call this periodically.
    func refresh() {
        checkConnection()
    }

    // MARK: Immediate commands (used by the automation; they never switch the lamp on first)

    /// Switches the lamp on or off right away, rebuilding the HID connection once if it went stale.
    @discardableResult
    func switchPower(_ on: Bool) -> Bool {
        if sendPower(on) {
            status?.isOn = on
            Log.write("Light bar: turned \(on ? "on" : "off")")
            return true
        }
        Log.write("Light bar: HID connection lost, reconnecting")
        guard reconnect(), sendPower(on) else {
            Log.write("Light bar: command still failing after reconnecting")
            return false
        }
        status?.isOn = on
        Log.write("Light bar: reconnected and turned \(on ? "on" : "off")")
        return true
    }

    /// 1...100. The lamp ignores it while off.
    @discardableResult
    func writeBrightness(_ brightness: Int) -> Bool {
        let value = min(max(brightness, Self.brightnessRange.lowerBound), Self.brightnessRange.upperBound)
        guard send(command: 0x04, payload: [UInt8(value), UInt8(value)]) else { return false }
        status?.brightness = value
        noteBrightness(value)
        Log.write("Light bar: brightness \(value)%")
        return true
    }

    /// Kelvin, 2700...6500, written to the main light and the back light. The lamp ignores it while off.
    @discardableResult
    func writeTemperature(_ kelvin: Int) -> Bool {
        let value = min(max(kelvin, Self.temperatureRange.lowerBound), Self.temperatureRange.upperBound)
        guard send(command: 0x03, payload: Self.temperaturePayload(value)) else { return false }
        status?.temperature = value
        noteTemperature(value)
        Log.write("Light bar: colour temperature \(value) K")
        return true
    }

    /// Enters auto light, or leaves it by writing the current brightness. Does nothing if the lamp
    /// already reports the requested state.
    @discardableResult
    func writeAutoLight(_ enabled: Bool) -> Bool {
        if status?.isAutoLight == enabled { return true }
        if enabled {
            guard send(command: 0x01, payload: []) else { return false }
        } else {
            guard let brightness = currentBrightness else {
                Log.write("Light bar: brightness not known yet, cannot leave auto light")
                return false
            }
            guard writeBrightness(brightness) else { return false }
        }
        status?.isAutoLight = enabled
        Log.write("Light bar: auto light \(enabled ? "on" : "off")")
        return true
    }

    /// Presence (away) detection with the away time in seconds (sent as minutes) and sensitivity
    /// 0...2. Falls back to the plain on/off form if the long form is rejected.
    @discardableResult
    func setPresenceDetection(enabled: Bool, delaySeconds: Int, sensitivity: Int) -> Bool {
        let payload = Self.presencePayload(enabled: enabled, delaySeconds: delaySeconds, sensitivity: sensitivity)
        if !send(command: 0x06, payload: payload) {
            guard send(command: 0x06, payload: [payload[0]]) else { return false }
            Log.write("Light bar: presence time parameters rejected, sent on/off only")
        }
        status?.isPresenceDetection = enabled
        Log.write("Light bar: presence detection \(enabled ? "on" : "off")")
        return true
    }

    @discardableResult
    func setVideoMode(_ enabled: Bool) -> Bool {
        guard send(command: 0x09, payload: [enabled ? 1 : 0]) else { return false }
        status?.isVideoMode = enabled
        Log.write("Light bar: video mode \(enabled ? "on" : "off")")
        return true
    }

    /// Asks the lamp for its state; the reply arrives later through the run loop.
    @discardableResult
    func requestStatus() -> Bool {
        send(command: 0x20, payload: [])
    }

    /// Requests the state, rebuilding the HID connection if the lamp was replugged. False when it is gone.
    @discardableResult
    func checkConnection() -> Bool {
        let wasConnected = isConnected
        var connected = requestStatus()
        if !connected, reconnect(), requestStatus() {
            connected = true
            Log.write("Light bar: HID reconnected")
        }
        if !connected { status = nil }
        if wasConnected != isConnected { onChange?() }
        return connected
    }

    func performWhenOn(_ key: String, _ action: @escaping @MainActor () -> Void) {
        if pendingAfterPowerOn != nil {
            pendingActions.removeAll { $0.key == key }
            pendingActions.append((key: key, action: action))
            return
        }
        // The firmware ignores adjustments while the lamp is off, so turn it on first and wait.
        guard status?.isOn == false else {
            action()
            return
        }
        guard powerOnBlocked?() != true, switchPower(true) else { return }
        pendingActions = [(key: key, action: action)]
        pendingAfterPowerOn = MainThread.run(after: 0.5) { [weak self] in
            guard let self else { return }
            let actions = self.pendingActions
            self.pendingActions = []
            self.pendingAfterPowerOn = nil
            actions.forEach { $0.action() }
        }
    }

    // MARK: Frames (pure)

    /// The 33-byte output report for `command`.
    nonisolated static func frame(command: UInt8, payload: [UInt8]) -> [UInt8] {
        var report = [UInt8](repeating: 0, count: 33)
        report[0] = 0x01
        report[1] = 0xF0
        report[2] = command
        report[3] = UInt8(payload.count + 4)
        report[4] = checksum(command: command, length: report[3], payload: payload)
        report.replaceSubrange(5..<(5 + payload.count), with: payload)
        return report
    }

    /// (F0 + command + length + sum(payload)) & FF.
    nonisolated static func checksum(command: UInt8, length: UInt8, payload: [UInt8]) -> UInt8 {
        UInt8(truncatingIfNeeded: 0xF0 + Int(command) + Int(length) + payload.reduce(0) { $0 + Int($1) })
    }

    /// Main light and back light each take the full 16-bit Kelvin value, high byte first.
    nonisolated static func temperaturePayload(_ kelvin: Int) -> [UInt8] {
        let high = UInt8((kelvin >> 8) & 0xFF), low = UInt8(kelvin & 0xFF)
        return [high, low, high, low]
    }

    /// Command 0x06 long form: on/off, away time in minutes, sensitivity 0...2.
    nonisolated static func presencePayload(enabled: Bool, delaySeconds: Int, sensitivity: Int) -> [UInt8] {
        [enabled ? 1 : 0, UInt8(clamping: delaySeconds / 60), UInt8(clamping: max(0, min(2, sensitivity)))]
    }

    /// Decodes a status reply (02 E1 20 0D ...); nil for any other report.
    nonisolated static func parseStatus(_ report: [UInt8]) -> LightBarStatus? {
        guard report.count >= 15, report[0] == 0x02, report[1] == 0xE1, report[2] == 0x20, report[3] == 0x0D else {
            return nil
        }
        return LightBarStatus(
            isOn: report[6] & 0x01 != 0,
            brightness: Int(report[10]),
            temperature: Int(report[8]) << 8 | Int(report[9]),
            isAutoLight: report[6] & 0x04 != 0,
            isPresenceDetection: report[6] & 0x20 != 0,
            isVideoMode: report[6] & 0x80 != 0)
    }

    // MARK: Protocol

    private func cancelPendingAdjustments() {
        pendingAfterPowerOn?.invalidate()
        pendingAfterPowerOn = nil
        pendingActions = []
    }

    private func noteBrightness(_ value: Int) {
        guard value != currentBrightness else { return }
        currentBrightness = value
        onBrightnessChange?(value)
    }

    private func noteTemperature(_ value: Int) {
        guard value != currentTemperature else { return }
        currentTemperature = value
        onTemperatureChange?(value)
    }

    private func sendPower(_ on: Bool) -> Bool {
        send(command: 0x07, payload: [on ? 1 : 0])
    }

    private func send(command: UInt8, payload: [UInt8]) -> Bool {
        guard let device else { return false }
        let report = Self.frame(command: command, payload: payload)
        let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 1, report, report.count)
        if result != kIOReturnSuccess {
            Log.write(String(format: "Light bar: HID command failed: 0x%08X", result))
        }
        return result == kIOReturnSuccess
    }

    private func handle(report: [UInt8]) {
        guard let parsed = Self.parseStatus(report) else { return }
        if report != lastLoggedReport {
            lastLoggedReport = report
            Log.write("Light bar: status " + report.map { String(format: "%02X", $0) }.joined(separator: " "))
        }
        statusRevision += 1
        status = parsed
    }

    // MARK: Connection

    private static func makeManager() -> IOHIDManager {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [kIOHIDVendorIDKey: vendorID, kIOHIDProductIDKey: productID]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        return manager
    }

    private func attachFirstDevice() -> Bool {
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, let first = devices.first else {
            return false
        }
        device = first
        IOHIDDeviceScheduleWithRunLoop(first, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDDeviceRegisterInputReportCallback(
            first, inputBuffer, 64,
            { context, _, _, _, _, report, length in
                guard let context, length > 0 else { return }
                let bytes = Array(UnsafeBufferPointer(start: report, count: length))
                let lamp = Unmanaged<LightBar>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { lamp.handle(report: bytes) }
            },
            Unmanaged.passUnretained(self).toOpaque())
        return true
    }

    /// After a replug the old device object is dead; the manager has to be rebuilt to find the new one.
    private func reconnect() -> Bool {
        if let device {
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        }
        device = nil
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = Self.makeManager()
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return false }
        return attachFirstDevice()
    }
}
