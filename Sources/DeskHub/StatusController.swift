import AppKit
import SwiftUI

/// The menu bar item and the popover that hosts the panel.
@MainActor
final class StatusController: NSObject, NSPopoverDelegate {
    private let model: PanelModel
    private let redirector: Redirector
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()

    init(model: PanelModel, redirector: Redirector) {
        self.model = model
        self.redirector = redirector
        super.init()

        let host = NSHostingController(rootView: PanelView(model: model))
        host.sizingOptions = .preferredContentSize
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = host

        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        updateIcon()
    }

    /// Called by the app when the redirect state changes.
    func stateChanged() {
        model.stateChanged()
        updateIcon()
    }

    private func updateIcon() {
        let running = redirector.isRunning
        let names = running ? ["waveform"] : ["waveform.slash", "speaker.slash"]
        let image = names.lazy.compactMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: running ? "Audio redirect on" : "Audio redirect off")
        }.first
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.title = image == nil ? (running ? "♪" : "–") : ""
    }

    @objc private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = statusItem.button else { return }
        model.panelDidOpen()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        model.panelDidClose()
    }

    /// Writes a PNG of the panel without showing it.
    func renderPanel(to path: String) {
        model.refresh()
        let view = NSHostingView(rootView: PanelView(model: model))
        let size = view.fittingSize
        view.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
