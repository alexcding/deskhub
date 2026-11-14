import AppKit
import SwiftUI

/// The panel as it sits in the menu: at its natural height, reporting that height whenever it
/// changes (for example on a tab switch) so the menu item can be resized to match.
private struct MenuPanel: View {
    let model: PanelModel
    let onHeightChange: (CGFloat) -> Void

    var body: some View {
        PanelView(model: model)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                onHeightChange(height)
            }
    }
}

/// The menu bar item and its menu: the panel as the top item, native items below it.
@MainActor
final class StatusController: NSObject, NSMenuDelegate {
    /// Must match the width PanelView lays itself out at.
    private static let panelWidth: CGFloat = 380

    private let model: PanelModel
    private let redirector: Redirector
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let panelItem = NSMenuItem()
    private var panelView: NSHostingView<MenuPanel>?
    private let loginItem = NSMenuItem(title: "Start at Login", action: nil, keyEquivalent: "")

    init(model: PanelModel, redirector: Redirector) {
        self.model = model
        self.redirector = redirector
        super.init()

        let panelView = NSHostingView(rootView: MenuPanel(model: model) { [weak self] height in
            self?.panelHeightChanged(height)
        })
        panelView.setFrameSize(NSSize(width: Self.panelWidth, height: max(panelView.fittingSize.height, 200)))
        self.panelView = panelView
        panelItem.view = panelView

        loginItem.target = self
        loginItem.action = #selector(toggleStartAtLogin)
        let quitItem = NSMenuItem(title: "Quit DeskHub", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.target = NSApp

        menu.delegate = self
        menu.autoenablesItems = false
        menu.addItem(panelItem)
        menu.addItem(.separator())
        menu.addItem(loginItem)
        menu.addItem(quitItem)
        statusItem.menu = menu
        updateIcon()
    }

    /// Called by the app when the redirect state changes.
    func stateChanged() {
        model.stateChanged()
        updateIcon()
    }

    private func updateIcon() {
        // A group of panels for "everything on the desk"; filled while the audio redirect is running.
        let running = redirector.isRunning
        let image = NSImage(
            systemSymbolName: running ? "rectangle.3.group.fill" : "rectangle.3.group",
            accessibilityDescription: running ? "DeskHub, audio redirect on" : "DeskHub, audio redirect off")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.title = image == nil ? "DeskHub" : ""
    }

    /// Resizes the menu item to the panel's new height; the menu re-lays itself out, also while open.
    private func panelHeightChanged(_ height: CGFloat) {
        guard let panelView, height > 0, abs(panelView.frame.height - height) > 0.5 else { return }
        panelView.setFrameSize(NSSize(width: Self.panelWidth, height: height))
        menu.itemChanged(panelItem)
    }

    @objc private func toggleStartAtLogin() {
        model.startAtLogin.toggle()
        loginItem.state = model.startAtLogin ? .on : .off
    }

    // MARK: NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        model.panelDidOpen()
        loginItem.state = model.startAtLogin ? .on : .off
    }

    func menuDidClose(_ menu: NSMenu) {
        model.panelDidClose()
    }

    // MARK: Self-test support

    /// Writes a PNG of the panel without showing it.
    func renderPanel(to path: String) {
        model.refresh()
        let view = NSHostingView(rootView: PanelView(model: model))
        let size = view.fittingSize
        view.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        write(view, to: path)
    }

    /// Opens the real menu, steps through every tab, logs the menu's size for each and saves a
    /// PNG per tab into `directory`, then closes the menu. Shows whether the menu follows the
    /// panel when its height changes.
    func runMenuTest(directory: String?) {
        let tabs = PanelTab.allCases
        for (index, tab) in tabs.enumerated() {
            schedule(after: 1.0 + Double(index) * 1.2) { controller in
                controller.model.tab = tab
            }
            schedule(after: 1.9 + Double(index) * 1.2) { controller in
                guard let panel = controller.panelView else { return }
                let window = panel.window
                Log.write("menutest: tab \(tab.rawValue) panel \(Int(panel.frame.width))x\(Int(panel.frame.height)) "
                    + "fitting \(Int(panel.fittingSize.height)) "
                    + "menu window \(window.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "none")")
                if let directory {
                    controller.write(panel, to: "\(directory)/menu-\(tab.rawValue).png")
                }
            }
        }
        schedule(after: 1.5 + Double(tabs.count) * 1.2) { controller in
            controller.menu.cancelTracking()
            Log.write("menutest: done")
        }
        Log.write("menutest: opening menu")
        statusItem.button?.performClick(nil)
    }

    /// Runs `body` after a delay, also while the menu is open (menu tracking blocks the default mode).
    private func schedule(after seconds: TimeInterval, _ body: @escaping @MainActor (StatusController) -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { body(self) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func write(_ view: NSView, to path: String) {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
