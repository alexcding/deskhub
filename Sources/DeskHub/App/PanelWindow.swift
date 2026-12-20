import AppKit
import SwiftUI

/// The transparent, borderless window that drops down from the menu bar icon. It only hosts
/// MenuPanel, which draws everything visible (the background and the panel), so a size
/// change is animated by SwiftUI in one pass rather than by resizing the window.
final class PanelWindow: NSPanel {
    /// Escape, or ⌘W.
    var onClose: (() -> Void)?
    /// ⌘, opens Settings.
    var onSettings: (() -> Void)?

    init(content: NSView) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: PanelMetrics.width, height: 300),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        // A menu's shadow: the system's window shadow, taken from the card's shape (the rest of
        // the window is clear). StatusController renews it as the card changes size.
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        contentView = content
    }

    // Key, so it takes Escape and the ⌘ shortcuts; never main.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onClose?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command {
            switch event.charactersIgnoringModifiers {
            case "q": NSApp.terminate(nil); return true
            case ",": onSettings?(); return true
            case "w": onClose?(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Everything the window shows: the panel on a card of menu glass, hanging from the
/// top of the window. The window is kept at least as tall as the card; the rest of it is
/// transparent. A new `openID` (one per opening) starts the card afresh: no hover left over
/// from last time, no stale height.
struct MenuPanel: View {
    static let cornerRadius: CGFloat = 16

    let model: AppViewModel
    let openID: Int
    /// The most height the screen leaves for the card.
    let maxHeight: CGFloat
    /// The card is about to become this tall (the panel's natural height): the window must fit
    /// it now.
    let onTargetHeight: (CGFloat) -> Void
    /// The card has settled at this height: the window may shrink to it.
    let onSettledHeight: (CGFloat) -> Void

    var body: some View {
        PanelCard(model: model, maxHeight: maxHeight, onTargetHeight: onTargetHeight, onSettledHeight: onSettledHeight)
            .id(openID)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// The card. Its height is state of this view, not the window's: after a tab switch it springs
/// to the new tab's height, and the background and the clip follow in the same frame. The
/// content itself switches at once, pinned to the top.
private struct PanelCard: View {
    let model: AppViewModel
    let maxHeight: CGFloat
    let onTargetHeight: (CGFloat) -> Void
    let onSettledHeight: (CGFloat) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cardHeight: CGFloat?
    /// When the tab last changed: a height change that soon after is the tab switch, and
    /// animates. Others (a row added, a section appearing) resize at once.
    @State private var tabChangedAt = Date.distantPast

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: MenuPanel.cornerRadius, style: .continuous)
    }

    var body: some View {
        PanelView(model: model, maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                resize(to: height)
            }
            .onChange(of: model.tab) { tabChangedAt = Date() }
            // Pinned to the top of the card, which may be shorter or taller for a moment.
            .frame(width: PanelMetrics.width)
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .frame(height: cardHeight, alignment: .top)
            .clipShape(shape)
            // The glass macOS draws its menus on, light or dark with the Mac's appearance.
            // Clipped to the card, so the window is clear past its rounded corners and the
            // window's shadow takes the card's shape.
            .background {
                MenuGlass(cornerRadius: MenuPanel.cornerRadius)
                    .clipShape(shape)
            }
    }

    private func resize(to height: CGFloat) {
        guard height > 0 else { return }
        let animates = cardHeight != nil && Date().timeIntervalSince(tabChangedAt) < 0.5 && !reduceMotion
        onTargetHeight(height)
        guard animates else {
            cardHeight = height
            onSettledHeight(height)
            return
        }
        withAnimation(.snappy(duration: 0.22)) {
            cardHeight = height
        } completion: {
            if cardHeight == height {
                onSettledHeight(height)
            }
        }
    }
}

/// An `NSGlassEffectView` set up as AppKit sets up a menu's (`NSMenu` on macOS 26): regular
/// glass in its private "menu" sub-variant, no tint, its appearance the window's. It draws its
/// own edge. The private
/// settings go through the view's own keys, each only if the view still answers to it: should a
/// macOS update take them away, this is plain regular glass.
private struct MenuGlass: NSViewRepresentable {
    let cornerRadius: CGFloat

    /// The private keys and the values a menu's glass has.
    private static let menuSettings: [(key: String, value: Any)] = [
        ("_variant", 0),
        ("_subvariant", "menu"),
        ("_adaptiveAppearance", 1),
        ("_effectInteractiveVariantName", "menu"),
    ]

    func makeNSView(context: Context) -> NSGlassEffectView {
        let view = NSGlassEffectView()
        view.style = .regular
        for (key, value) in Self.menuSettings where Self.accepts(view, key, value) {
            view.setValue(value, forKey: key)
        }
        view.cornerRadius = cornerRadius
        return view
    }

    func updateNSView(_ view: NSGlassEffectView, context: Context) {
        view.cornerRadius = cornerRadius
    }

    /// Whether the view has `key` and it holds the same kind of value (a number or a string)
    /// as `value`: setting a key of another type would raise an exception Swift can't catch.
    private static func accepts(_ view: NSGlassEffectView, _ key: String, _ value: Any) -> Bool {
        guard view.responds(to: NSSelectorFromString(key)),
              view.responds(to: NSSelectorFromString("set\(key):")) else { return false }
        switch (view.value(forKey: key), value) {
        case (is NSNumber, is Int), (is NSString, is String), (nil, is String): return true
        default: return false
        }
    }
}
