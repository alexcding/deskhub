import AppKit
import CoreGraphics
import IOKit.hid

// The system inputs the lamp automation reads, each behind a small protocol so the engine can
// be tested with fakes. The readers are adapted from iScreenBar-StudioDisplay-Sync
// (MIT License, see THIRD-PARTY-NOTICES.md).

/// The Apple Studio Display: whether one is connected, asleep, and how bright it is.
@MainActor
protocol LightBarDisplayReading: AnyObject {
    /// The connected Studio Display, or nil.
    func studioDisplayID() -> CGDirectDisplayID?
    /// The display has turned its screen off or gone to sleep.
    func isAsleep(_ display: CGDirectDisplayID) -> Bool
    /// The display's brightness, 0...100, or nil if it cannot be read.
    func brightnessPercent(_ display: CGDirectDisplayID) -> Int?
}

/// The Studio Display's ambient light sensor.
@MainActor
protocol LightBarAmbientSensing: AnyObject {
    /// The current ambient score (the sensor's value in whole units), or nil if it cannot be read.
    func ambientScore() -> Int?
}

/// The display's current white point, which includes True Tone and Night Shift.
@MainActor
protocol LightBarWhitePointReading: AnyObject {
    /// Kelvin, unrounded, or nil if it cannot be read.
    func temperature() -> Int?
}

/// The app in front, for modes bound to apps.
@MainActor
protocol LightBarFrontmostApp: AnyObject {
    var frontmostBundleID: String? { get }
}

protocol LightBarClock {
    func now() -> Date
}

struct LightBarSystemClock: LightBarClock {
    func now() -> Date { Date() }
}

@MainActor
final class LightBarWorkspaceApps: LightBarFrontmostApp {
    var frontmostBundleID: String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
}

/// Finds the Studio Display by Apple's vendor ID and its product IDs, or by name for models not
/// listed; reads its brightness through DeskHub's `AppleDisplay` (DisplayServices).
@MainActor
final class LightBarStudioDisplay: LightBarDisplayReading {
    static let appleVendorID: UInt32 = 0x0610
    static let productIDs: Set<UInt32> = [0xAE46, 0xAE3A]

    func studioDisplayID() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return nil }
        return displays.prefix(Int(count)).first {
            CGDisplayIsBuiltin($0) == 0 &&
                CGDisplayIsOnline($0) != 0 &&
                CGDisplayVendorNumber($0) == Self.appleVendorID &&
                (Self.productIDs.contains(CGDisplayModelNumber($0)) || isNamedStudioDisplay($0))
        }
    }

    func isAsleep(_ display: CGDirectDisplayID) -> Bool {
        CGDisplayIsAsleep(display) != 0
    }

    func brightnessPercent(_ display: CGDirectDisplayID) -> Int? {
        AppleDisplay.brightness(display).map(LightBarRules.percent(fromFraction:))
    }

    private func isNamedStudioDisplay(_ id: CGDirectDisplayID) -> Bool {
        NSScreen.screens.contains {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id &&
                $0.localizedName.replacingOccurrences(of: " ", with: "").lowercased().contains("studiodisplay")
        }
    }
}

/// The Studio Display's ambient light sensor over HID. The display rebuilds its HID service after
/// locking, sleeping or rearranging displays, so a failed read rebuilds the manager (at most every 2 s).
@MainActor
final class LightBarAmbientSensor: LightBarAmbientSensing {
    private var manager: IOHIDManager
    private var device: IOHIDDevice?
    private var illuminanceElement: IOHIDElement?
    private var lastReconnectAttempt = Date.distantPast

    init() {
        manager = Self.makeManager()
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            Log.write("Light bar: cannot open the Studio Display light sensor")
            return
        }
        _ = attachSensor()
    }

    func ambientScore() -> Int? {
        if device == nil || illuminanceElement == nil, !attachSensor(), !reconnectIfNeeded() {
            return nil
        }
        if let value = readCurrentValue() { return value }
        // The old device object may linger while every read fails; rebuild the manager.
        device = nil
        illuminanceElement = nil
        guard reconnectIfNeeded() else { return nil }
        return readCurrentValue()
    }

    private static func makeManager() -> IOHIDManager {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [
            kIOHIDVendorIDKey: 0x05AC,
            kIOHIDProductIDKey: 0x1118,
            kIOHIDPrimaryUsagePageKey: 0x20,
            kIOHIDPrimaryUsageKey: 0x41,
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        return manager
    }

    private func readCurrentValue() -> Int? {
        guard let device, let illuminanceElement else { return nil }
        var value: Unmanaged<IOHIDValue> = .fromOpaque(UnsafeRawPointer(bitPattern: 1)!)
        guard IOHIDDeviceGetValue(device, illuminanceElement, &value) == kIOReturnSuccess else { return nil }
        return LightBarRules.ambientScore(rawValue: IOHIDValueGetIntegerValue(value.takeUnretainedValue()))
    }

    private func reconnectIfNeeded() -> Bool {
        let now = Date()
        guard now.timeIntervalSince(lastReconnectAttempt) >= 2 else { return false }
        lastReconnectAttempt = now
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = Self.makeManager()
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess,
              attachSensor() else { return false }
        Log.write("Light bar: Studio Display light sensor reconnected")
        return true
    }

    private func attachSensor() -> Bool {
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>,
              let device = devices.first else { return false }
        let elements = (IOHIDDeviceCopyMatchingElements(device, nil, IOOptionBits(kIOHIDOptionsTypeNone))
            as? [IOHIDElement]) ?? []
        guard let element = elements.first(where: {
            IOHIDElementGetUsagePage($0) == 0x20 && IOHIDElementGetUsage($0) == 0x04D1
        }) else { return false }
        self.device = device
        illuminanceElement = element
        return true
    }
}

/// Reads the display's target white point from the private CoreBrightness framework.
@MainActor
final class LightBarTrueToneReader: LightBarWhitePointReading {
    private let client: NSObject?
    private var hasLoggedReadFailure = false

    init() {
        if dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) == nil {
            Log.write("Light bar: CoreBrightness unavailable, Auto Tone disabled")
        }
        client = (NSClassFromString("BrightnessSystemClient") as? NSObject.Type)?.init()
        if client == nil { Log.write("Light bar: BrightnessSystemClient not found, Auto Tone disabled") }
    }

    func temperature() -> Int? {
        let selector = NSSelectorFromString("copyPropertyForKey:")
        guard let client, client.responds(to: selector),
              let ramp = client.perform(selector, with: "ColorRamp")?.takeRetainedValue() as? [String: Any],
              let whitePoint = ramp["ColorRampWhitePointTarget"] as? [NSNumber], whitePoint.count == 2,
              whitePoint[1].doubleValue != 0.1858 else {
            if !hasLoggedReadFailure {
                hasLoggedReadFailure = true
                Log.write("Light bar: cannot read the display white point, Auto Tone paused")
            }
            return nil
        }
        if hasLoggedReadFailure {
            hasLoggedReadFailure = false
            Log.write("Light bar: display white point readable again")
        }
        return LightBarRules.correlatedTemperature(x: whitePoint[0].doubleValue, y: whitePoint[1].doubleValue)
    }
}
