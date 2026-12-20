import AppKit

/// Runs `body` on the main thread after `delay`. View models take one of these instead of making
/// their own timers, so tests can run the work at once, later, or never.
typealias RunAfter = @MainActor (_ delay: TimeInterval, _ body: @escaping @MainActor () -> Void) -> Void

/// Small system actions handed to view models as closures.
@MainActor
enum SystemActions {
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
