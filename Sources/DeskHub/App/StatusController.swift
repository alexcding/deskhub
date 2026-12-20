import AppKit
import SwiftUI

/// The menu bar item and the panel window it opens: a click on the icon toggles the
/// window, which hangs from the menu bar under the icon. A click anywhere else, Escape or ⌘W
/// closes it; ⌘, opens Settings and ⌘Q quits.
@MainActor
final class StatusController: NSObject {
    private let model: AppViewModel
    private let redirector: Redirector
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var hostingView: NSHostingView<MenuPanel>!
    private var window: PanelWindow!
    /// Click monitors that close the window; installed while it is open.
    private var eventMonitors: [Any] = []
    /// Counts openings; each one gives the card a fresh identity.
    private var openCount = 0
    /// When the window last closed by itself while the pointer was on the icon. Pressing the icon
    /// closes it that way first; the icon's action, on release, must then not reopen it. Closing
    /// it by a click anywhere else leaves this nil, so a quick click on the icon then reopens it.
    private var autoClosedAt: Date?
    /// Observers that close the window when focus or the Space changes; installed while open.
    private var focusObservers: [(NotificationCenter, NSObjectProtocol)] = []
    /// The card's height, as last reported (where it is or is animating to).
    private var cardHeight: CGFloat = 400

    /// Gap between the menu bar and the top of the window.
    private static let gap: CGFloat = 5
    /// Distance kept from the screen's edges.
    private static let margin: CGFloat = 8

    init(model: AppViewModel, redirector: Redirector) {
        self.model = model
        self.redirector = redirector
        super.init()

        hostingView = NSHostingView(rootView: makePanel(maxHeight: 900))
        // The window sizes the hosting view; it never sizes itself.
        hostingView.sizingOptions = []
        window = PanelWindow(content: hostingView)
        window.onClose = { [weak self] in self?.closePanel() }
        window.onSettings = { [weak self] in self?.openSettings() }

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePanel)
            // Open on mouse down, as a menu does.
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        model.stateChanged()
        updateIcon()
    }

    private func makePanel(maxHeight: CGFloat) -> MenuPanel {
        MenuPanel(model: model, openID: openCount, maxHeight: maxHeight, onTargetHeight: { [weak self] height in
            self?.cardHeight = height
            self?.fitWindow(toCard: height, shrink: false)
        }, onSettledHeight: { [weak self] height in
            self?.fitWindow(toCard: height, shrink: true)
            // The card has its final shape: the window's shadow follows it.
            self?.window?.invalidateShadow()
        })
    }

    /// Called by the app when the redirect state changes.
    func stateChanged() {
        model.stateChanged()
        updateIcon()
    }

    private func updateIcon() {
        let running = redirector.isRunning
        let image = Self.menuBarIcon(active: running)
        image.accessibilityDescription = running ? "DeskHub, audio redirect on" : "DeskHub, audio redirect off"
        statusItem.button?.image = image
        statusItem.button?.title = ""
    }

    /// The menu bar icon: a monitor outline with two soft bars inside, a short one above a long
    /// one. Neither bar is solid; the upper is the stronger of the two, and both dim while the
    /// audio redirect is off. Drawn on a 24-unit grid and scaled to 18 pt, as a template image
    /// so the system tints it for light, dark and selected menu bars.
    static func menuBarIcon(active: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let scale: CGFloat = 18.0 / 24.0
            func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
                NSRect(x: x * scale, y: y * scale, width: width * scale, height: height * scale)
            }
            func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                NSPoint(x: x * scale, y: y * scale)
            }

            NSColor.black.setStroke()
            let screen = NSBezierPath(roundedRect: rect(2.5, 3.5, 19, 13), xRadius: 2.3 * scale, yRadius: 2.3 * scale)
            screen.lineWidth = 1.4
            screen.stroke()

            let stand = NSBezierPath()
            stand.move(to: point(12, 16.5))
            stand.line(to: point(12, 19.7))
            stand.move(to: point(8, 20.5))
            stand.line(to: point(16, 20.5))
            stand.lineWidth = 1.4
            stand.lineCapStyle = .round
            stand.stroke()

            NSColor.black.withAlphaComponent(active ? 0.6 : 0.32).setFill()
            NSBezierPath(roundedRect: rect(6.2, 6.4, 7.5, 2.9), xRadius: 1.45 * scale, yRadius: 1.45 * scale).fill()
            NSColor.black.withAlphaComponent(active ? 0.3 : 0.16).setFill()
            NSBezierPath(roundedRect: rect(6.2, 10.6, 11.6, 2.9), xRadius: 1.45 * scale, yRadius: 1.45 * scale).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: Opening and closing

    @objc private func togglePanel() {
        if window.isVisible {
            closePanel()
        } else if let closed = autoClosedAt, Date().timeIntervalSince(closed) < 2 {
            // This click already closed it (pressing the icon took focus from the window).
            autoClosedAt = nil
        } else {
            autoClosedAt = nil
            openPanel()
        }
    }

    /// Opens the window under the icon. `closesOnOutsideClick` is off only for the menu test, so
    /// clicks elsewhere on screen don't end it.
    private func openPanel(closesOnOutsideClick: Bool = true) {
        guard !window.isVisible, let button = statusItem.button, let buttonWindow = button.window else { return }
        model.panelDidOpen()

        // Under the icon, left edges aligned as a menu's are, kept on screen. A tab taller than
        // the room below the menu bar scrolls.
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let visible = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? anchor
        let x = min(max(anchor.minX, visible.minX + Self.margin), visible.maxX - Self.margin - PanelMetrics.width)
        let top = anchor.minY - Self.gap
        // The window is the card's width; fitWindow sets its height.
        window.setFrame(NSRect(x: x, y: top - 1, width: PanelMetrics.width, height: 1), display: false)
        openCount += 1
        // The card stops short of the screen's bottom margin.
        hostingView.rootView = makePanel(maxHeight: top - visible.minY - Self.margin)
        fitWindow(toCard: cardHeight, shrink: true)
        hostingView.layoutSubtreeIfNeeded()
        window.invalidateShadow()
        // At once, as a menu appears.
        window.orderFrontRegardless()
        window.makeKey()
        // Once the glass has drawn, the shadow takes its shape.
        DispatchQueue.main.async { [weak self] in self?.window?.invalidateShadow() }
        button.highlight(true)
        if closesOnOutsideClick {
            installEventMonitors()
            installFocusObservers()
        }
    }

    /// Closes the window by itself: it lost focus, or a click landed elsewhere.
    private func autoClosePanel() {
        guard window.isVisible else { return }
        autoClosedAt = isPressingIcon ? Date() : nil
        closePanel()
    }

    /// Whether the mouse is down on the status item's button now: a press on the icon, whose
    /// action follows on release. (Not just the pointer resting there while ⌘Tab or a Space
    /// change closes the window.)
    private var isPressingIcon: Bool {
        guard NSEvent.pressedMouseButtons & 1 != 0,
              let button = statusItem.button, let buttonWindow = button.window else { return false }
        return buttonWindow.convertToScreen(button.convert(button.bounds, to: nil)).contains(NSEvent.mouseLocation)
    }

    /// Closes the window if it is open (also when the Settings window is about to take over).
    func closePanel() {
        guard window.isVisible else { return }
        removeEventMonitors()
        window.orderOut(nil)
        statusItem.button?.highlight(false)
        model.panelDidClose()
    }

    private func openSettings() {
        closePanel()
        model.showSettings(model.tab.settingsSection)
    }

    /// A click outside the window closes it: in another app (global monitor) or in another of
    /// our windows (local monitor). A click on the icon is left to togglePanel.
    private func installEventMonitors() {
        removeEventMonitors()
        let mouseDowns: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mouseDowns, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.autoClosePanel() }
        }) {
            eventMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mouseDowns, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.window === self.window {
                    // Below a card that is shrinking, the window is clear for a moment: a click
                    // there is outside.
                    if !self.cardFrame.contains(event.locationInWindow) {
                        self.autoClosePanel()
                    }
                } else if event.window !== self.statusItem.button?.window {
                    self.autoClosePanel()
                }
            }
            return event
        }) {
            eventMonitors.append(local)
        }
    }

    private func removeEventMonitors() {
        eventMonitors.forEach(NSEvent.removeMonitor)
        eventMonitors.removeAll()
        focusObservers.forEach { center, token in center.removeObserver(token) }
        focusObservers.removeAll()
    }

    /// As a menu does, the window also closes when it loses focus (⌘Tab, another app or
    /// window coming forward) and when the Space changes.
    private func installFocusObservers() {
        let close: @Sendable (Notification) -> Void = { [weak self] _ in
            MainThread.run { self?.autoClosePanel() }
        }
        let local = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        focusObservers = [
            (local, local.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: nil, using: close)),
            (workspace, workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: nil, using: close)),
            (workspace, workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil, using: close)),
        ]
    }

    // MARK: Height

    /// Sizes the window to hold a card of `height`, top edge fixed. The
    /// card animates inside the window, so the window grows at once, before the card does, and
    /// shrinks only once the card has settled (`shrink`): the change is always in the clear
    /// part of the window.
    private func fitWindow(toCard height: CGFloat, shrink: Bool) {
        // The hosting view is made before the window, so it may report a height first.
        guard let window else { return }
        let windowHeight = height.rounded(.up)
        var frame = window.frame
        guard windowHeight > frame.height || (shrink && windowHeight < frame.height) else { return }
        frame.origin.y = frame.maxY - windowHeight
        frame.size.height = windowHeight
        window.setFrame(frame, display: window.isVisible)
    }

    /// The card's rectangle in window coordinates.
    private var cardFrame: NSRect {
        let bounds = window.contentView?.bounds ?? .zero
        return NSRect(x: 0, y: bounds.maxY - cardHeight, width: PanelMetrics.width, height: cardHeight)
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

    /// Opens the real panel window, steps through every tab, logs the window's size for each and
    /// saves a PNG per tab into `directory`, then closes it. Shows whether the window follows the
    /// panel when its height changes.
    func runMenuTest(directory: String?) {
        let tabs = PanelTab.allCases
        for (index, tab) in tabs.enumerated() {
            MainThread.run(after: 1.0 + Double(index) * 1.2) { [weak self] in
                self?.model.tab = tab
            }
            MainThread.run(after: 1.9 + Double(index) * 1.2) { [weak self] in
                guard let controller = self, let panel = controller.hostingView else { return }
                let window = controller.window.isVisible ? controller.window : nil
                Log.write("menutest: tab \(tab.rawValue) panel \(Int(panel.frame.width))x\(Int(panel.frame.height)) "
                    + "window \(window.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "closed")")
                if let directory {
                    controller.write(panel, to: "\(directory)/menu-\(tab.rawValue).png")
                }
            }
        }
        MainThread.run(after: 1.5 + Double(tabs.count) * 1.2) { [weak self] in
            self?.closePanel()
            Log.write("menutest: done")
        }
        Log.write("menutest: opening panel")
        openPanel(closesOnOutsideClick: false)
    }

    private func write(_ view: NSView, to path: String) {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
