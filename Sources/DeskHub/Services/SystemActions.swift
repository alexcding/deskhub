import AppKit
import IOBluetooth

/// Runs `body` on the main thread after `delay`. View models take one of these instead of making
/// their own timers, so tests can run the work at once, later, or never.
typealias RunAfter = @MainActor (_ delay: TimeInterval, _ body: @escaping @MainActor () -> Void) -> Void

/// Small system actions handed to view models as closures.
@MainActor
enum SystemActions {
    static func bluetoothAudioInfo(address: String) -> BluetoothAudioInfo {
        guard let device = IOBluetoothDevice(addressString: address) else { return BluetoothAudioInfo() }
        var info = BluetoothAudioInfo()
        info.isSpeaker = device.deviceClassMajor == kBluetoothDeviceClassMajorAudio
            && device.deviceClassMinor == kBluetoothDeviceClassMinorAudioLoudspeaker
        // Not public, so asked for by name; 0 means the device doesn't tell.
        let battery = "batteryPercentSingle"
        if device.responds(to: NSSelectorFromString(battery)),
           let percent = (device.value(forKey: battery) as? NSNumber)?.intValue, (1...100).contains(percent) {
            info.battery = percent
        }
        return info
    }

    /// Presses one of the keyboard's media keys, for a gesture made on headphones DeskHub plays to.
    static func pressMediaKey(_ button: HeadphoneButton) {
        // NX_KEYTYPE_PLAY, NX_KEYTYPE_NEXT and NX_KEYTYPE_PREVIOUS.
        let key = switch button {
        case .playPause: 16
        case .next: 17
        case .previous: 18
        }
        for state in [0xA, 0xB] {
            NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: key << 16 | state << 8, data2: -1
            )?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    /// Tells the player that was last playing to play; does nothing to one that is playing. The
    /// media key can't do this: it would pause it. Private to macOS, so looked up by name.
    static func play() {
        typealias SendCommand = @convention(c) (UInt32, CFDictionary?) -> Bool
        guard let framework = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW),
              let symbol = dlsym(framework, "MRMediaRemoteSendCommand") else { return }
        _ = unsafeBitCast(symbol, to: SendCommand.self)(0, nil)
    }

    /// The live `RunAfter`: a one-shot timer in the common run-loop modes.
    static func runAfter(_ delay: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        MainThread.run(after: delay, body)
    }

    /// Bundle identifier of iScreen Menu, the app DeskHub's lamp features were ported from.
    static let iScreenMenuBundleID = "local.qiu.iScreenBarStudioSync"

    /// True while a mouse button is held down in one of DeskHub's windows (the panel or
    /// Settings has focus): a slider being dragged, a button being pressed.
    static func isMouseDown() -> Bool {
        NSEvent.pressedMouseButtons != 0 && NSApp.keyWindow != nil
    }

    /// True while iScreen Menu is running. Two programs must not both automate the lamp.
    static func isOtherLampAppRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: iScreenMenuBundleID).isEmpty
    }

    /// Opens System Settings at Privacy & Security > Microphone.
    static func openMicrophonePrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Opens System Settings at Privacy & Security > Screen & System Audio Recording.
    static func openAudioCapturePrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
