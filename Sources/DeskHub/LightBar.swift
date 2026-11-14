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
}

/// Talks to the lamp. Main thread only; replies arrive through the main run loop.
@MainActor
final class LightBar {
    static let vendorID = 0x04A5
    static let productID = 0x2501
    static let brightnessRange = 1...100
    static let temperatureRange = 2700...6500

    /// Nil until the lamp has answered a status request.
    private(set) var status: LightBarStatus? {
        didSet {
            if status != oldValue { onChange?() }
        }
    }

    /// Called when `status` or `isConnected` changes.
    var onChange: (() -> Void)?

    var isConnected: Bool { device != nil }

    private var manager: IOHIDManager
    private var device: IOHIDDevice?
    private let inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private var pendingAfterPowerOn: DispatchWorkItem?

    init() {
        manager = Self.makeManager()
        if IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess, attachFirstDevice() {
            requestStatus()
        }
    }

    // MARK: Commands

    func setPower(_ on: Bool) {
        pendingAfterPowerOn?.cancel()
        guard sendPower(on) || (reconnect() && sendPower(on)) else { return }
        status?.isOn = on
    }

    /// 1...100. Leaves auto light, because the lamp treats a manual brightness as "auto off".
    func setBrightness(_ brightness: Int) {
        let value = min(max(brightness, Self.brightnessRange.lowerBound), Self.brightnessRange.upperBound)
        whenOn { lamp in
            guard lamp.send(command: 0x04, payload: [UInt8(value), UInt8(value)]) else { return }
            lamp.status?.brightness = value
            lamp.status?.isAutoLight = false
        }
    }

    /// Kelvin, 2700...6500.
    func setTemperature(_ kelvin: Int) {
        let value = min(max(kelvin, Self.temperatureRange.lowerBound), Self.temperatureRange.upperBound)
        let high = UInt8(value >> 8), low = UInt8(value & 0xFF)
        whenOn { lamp in
            // The main light and the back light each take a full 16-bit Kelvin value.
            guard lamp.send(command: 0x03, payload: [high, low, high, low]) else { return }
            lamp.status?.temperature = value
        }
    }

    func setAutoLight(_ enabled: Bool) {
        whenOn { lamp in
            if enabled {
                guard lamp.send(command: 0x01, payload: []) else { return }
            } else {
                // There is no "auto off" command; writing the current brightness leaves auto light.
                guard let brightness = lamp.status?.brightness,
                      lamp.send(command: 0x04, payload: [UInt8(brightness), UInt8(brightness)]) else { return }
            }
            lamp.status?.isAutoLight = enabled
            // Auto light changes the brightness on its own; read the result back shortly after.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak lamp] in
                MainActor.assumeIsolated { _ = lamp?.requestStatus() }
            }
        }
    }

    /// Asks the lamp for its state, reconnecting if it was replugged. Call this periodically.
    func refresh() {
        let wasConnected = isConnected
        if !requestStatus(), !(reconnect() && requestStatus()) {
            status = nil
        }
        if wasConnected != isConnected { onChange?() }
    }

    // MARK: Protocol

    /// The firmware ignores adjustments while the lamp is off, so turn it on first and wait.
    private func whenOn(_ action: @escaping @MainActor (LightBar) -> Void) {
        pendingAfterPowerOn?.cancel()
        guard status?.isOn == false else {
            action(self)
            return
        }
        setPower(true)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        }
        pendingAfterPowerOn = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    @discardableResult
    private func requestStatus() -> Bool {
        send(command: 0x20, payload: [])
    }

    private func sendPower(_ on: Bool) -> Bool {
        send(command: 0x07, payload: [on ? 1 : 0])
    }

    private func send(command: UInt8, payload: [UInt8]) -> Bool {
        guard let device else { return false }
        var report = [UInt8](repeating: 0, count: 33)
        report[0] = 0x01
        report[1] = 0xF0
        report[2] = command
        report[3] = UInt8(payload.count + 4)
        report[4] = UInt8(truncatingIfNeeded: 0xF0 + Int(command) + Int(report[3]) + payload.reduce(0) { $0 + Int($1) })
        report.replaceSubrange(5..<(5 + payload.count), with: payload)
        return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 1, report, report.count) == kIOReturnSuccess
    }

    private func handle(report: [UInt8]) {
        guard report.count >= 15, report[0] == 0x02, report[1] == 0xE1, report[2] == 0x20, report[3] == 0x0D else {
            return
        }
        status = LightBarStatus(
            isOn: report[6] & 0x01 != 0,
            brightness: Int(report[10]),
            temperature: Int(report[8]) << 8 | Int(report[9]),
            isAutoLight: report[6] & 0x04 != 0)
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
