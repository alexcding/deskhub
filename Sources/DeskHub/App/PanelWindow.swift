import AppKit
import SwiftUI

/// The transparent, borderless window that drops down from the menu bar icon. It only hosts
/// MenuPanel, which draws everything visible (the background, its shadow and the panel), so a size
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
        // MenuPanel draws the shadow, so it follows the panel as it animates.
        hasShadow = false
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

/// Everything the window shows: the panel on a solid card with a shadow, hanging from the
/// top of the window. The window is kept at least as tall as the card; the rest of it is
/// transparent. A new `openID` (one per opening) starts the card afresh: no hover left over
/// from last time, no stale height.
struct MenuPanel: View {
    /// Room around the card for its shadow; the window is this much larger than the card.
    static let shadowInsets = NSEdgeInsets(top: 12, left: 18, bottom: 28, right: 18)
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
        let insets = Self.shadowInsets
        PanelCard(model: model, maxHeight: maxHeight, onTargetHeight: onTargetHeight, onSettledHeight: onSettledHeight)
            .id(openID)
            .padding(EdgeInsets(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// The card. Its height is state of this view, not the window's: after a tab switch it springs
/// to the new tab's height, and the background, the clip and the shadow follow in the same frame. The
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
            // A hairline edge, as a macOS menu has.
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
            // Solid, flat: light grey (near black in dark mode), with solid cards on it. Under it a
            // menu-like shadow: a tight one at the edge and a soft one below, both small enough
            // to stay inside the window's margins (shadowInsets), so neither is cut off.
            .background {
                shape
                    .fill(Color.adaptive(light: 0xF2F2F5, dark: 0x1C1C1E))
                    .shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5)
                    .shadow(color: .black.opacity(0.16), radius: 9, y: 5)
                    .allowsHitTesting(false)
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
