import AppKit
import SwiftUI

/// The Settings window: a regular window for everything that needs typing, setup or longer
/// lists (redirect devices, naming monitor inputs, managing PCs, Hue pairing).
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let model: AppViewModel
    private var window: NSWindow?

    init(model: AppViewModel) {
        self.model = model
    }

    /// Shows the window on `model.settingsSection`, creating it on first use.
    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        if !window.isVisible {
            model.settingsDidOpen()
            window.center()
        }
        // An app without a Dock icon is not active by default; without this the window would
        // open behind other apps and its text fields would not take typing.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
        window.title = "DeskHub Settings"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        // Opens at the size and place it was last left.
        window.setFrameAutosaveName("DeskHubSettings")
        window.isReleasedWhenClosed = false
        window.delegate = self
        return window
    }

    func windowWillClose(_ notification: Notification) {
        model.settingsDidClose()
    }
}
