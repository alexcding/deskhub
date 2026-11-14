import Foundation

/// The sections of the Settings window, which holds everything that needs typing or pop-up
/// lists (neither works reliably inside a menu).
enum SettingsSection: String, CaseIterable, Identifiable {
    case redirect, displays, lightBar, pcs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .redirect: return "Redirect"
        case .displays: return "Displays"
        case .lightBar: return "Light Bar"
        case .pcs: return "PCs"
        }
    }

    /// SF Symbol name.
    var symbol: String {
        switch self {
        case .redirect: return "arrow.triangle.branch"
        case .displays: return "display"
        case .lightBar: return "lamp.desk"
        case .pcs: return "desktopcomputer"
        }
    }
}

/// The tabs of the panel.
enum PanelTab: String, CaseIterable, Identifiable {
    case home, redirect, sound, displays, pcs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .redirect: return "Redirect"
        case .sound: return "Sound"
        case .displays: return "Displays"
        case .pcs: return "PCs"
        }
    }

    /// SF Symbol name.
    var symbol: String {
        switch self {
        case .home: return "square.grid.2x2"
        case .redirect: return "arrow.triangle.branch"
        case .sound: return "speaker.wave.2"
        case .displays: return "display"
        case .pcs: return "desktopcomputer"
        }
    }
}
