import AppKit
import CoreGraphics

/// A display attached to the Mac.
struct ConnectedDisplay: Equatable, Sendable {
    let id: CGDirectDisplayID
    let name: String
    /// Identifies this physical display (not just its model), for saved per-display preferences.
    let settingsKey: String
}

/// The display operations the view models need: which displays are attached, Apple display
/// brightness, and DDC/CI for other monitors. `LiveDisplayService` is the real one; tests supply
/// their own. DDC completions arrive on the main thread.
@MainActor
protocol DisplayService {
    func connectedDisplays() -> [ConnectedDisplay]

    /// True if the display's brightness can be set through DisplayServices (Apple displays).
    func supportsAppleBrightness(_ display: CGDirectDisplayID) -> Bool
    func appleBrightness(_ display: CGDirectDisplayID) -> Double?
    func setAppleBrightness(_ display: CGDirectDisplayID, to value: Double)

    /// Reads a VCP feature; nil if the display does not answer DDC.
    func readDDC(display: String, code: UInt8, completion: @escaping @MainActor @Sendable (DDC.Reading?) -> Void)
    /// The switchable inputs; `advertised` is false when a standard set is returned instead.
    func ddcInputs(
        display: String,
        completion: @escaping @MainActor @Sendable (_ inputs: [DisplayInput], _ advertised: Bool) -> Void)
    func writeDDC(display: String, code: UInt8, value: UInt16)
    /// Forgets cached display connections; call when displays are added or removed.
    func resetDDC()
}

/// Forwards to `NSScreen`, `AppleDisplay` and `DDC.shared`.
struct LiveDisplayService: DisplayService {
    /// Nonisolated so it can be a default argument.
    nonisolated init() {}

    func connectedDisplays() -> [ConnectedDisplay] {
        NSScreen.screens.compactMap { screen -> ConnectedDisplay? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let id = number.uint32Value
            let name = screen.localizedName
            // Preferences belong to one physical display, not to every monitor of the same model.
            let key = CGDisplayCreateUUIDFromDisplayID(id)
                .map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? name
            return ConnectedDisplay(id: id, name: name, settingsKey: key)
        }
    }

    func supportsAppleBrightness(_ display: CGDirectDisplayID) -> Bool { AppleDisplay.supports(display) }
    func appleBrightness(_ display: CGDirectDisplayID) -> Double? { AppleDisplay.brightness(display) }
    func setAppleBrightness(_ display: CGDirectDisplayID, to value: Double) {
        AppleDisplay.setBrightness(display, to: value)
    }

    func readDDC(display: String, code: UInt8, completion: @escaping @MainActor @Sendable (DDC.Reading?) -> Void) {
        DDC.shared.read(display: display, code: code, completion: completion)
    }

    func ddcInputs(
        display: String,
        completion: @escaping @MainActor @Sendable (_ inputs: [DisplayInput], _ advertised: Bool) -> Void
    ) {
        DDC.shared.inputs(display: display, completion: completion)
    }

    func writeDDC(display: String, code: UInt8, value: UInt16) {
        DDC.shared.write(display: display, code: code, value: value)
    }

    func resetDDC() {
        DDC.shared.reset()
    }
}
