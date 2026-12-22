import Foundation

/// The sections of the Settings window, which holds everything that needs typing, setup or
/// longer lists.
enum SettingsSection: String, CaseIterable, Identifiable {
    case general, sound, redirect, displays, lightBar, pcs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .sound: return "Sound"
        case .redirect: return "Redirect"
        case .displays: return "Displays"
        case .lightBar: return "Light Bar"
        case .pcs: return "PCs"
        }
    }

    /// SF Symbol name.
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .sound: return "speaker.wave.2"
        case .redirect: return "arrow.triangle.branch"
        case .displays: return "display"
        case .lightBar: return "lamp.desk"
        case .pcs: return "desktopcomputer"
        }
    }
}

/// The tabs of the panel.
enum PanelTab: String, CaseIterable, Identifiable {
    case home, sound, headphones, displays, lightBar, pcs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .sound: return "Sound"
        case .headphones: return "Headphones"
        case .displays: return "Displays"
        case .lightBar: return "Light Bar"
        case .pcs: return "PCs"
        }
    }

    /// SF Symbol name.
    var symbol: String {
        switch self {
        case .home: return "square.grid.2x2"
        case .sound: return "speaker.wave.2"
        case .headphones: return "headphones"
        case .displays: return "display"
        case .lightBar: return "lamp.desk"
        case .pcs: return "desktopcomputer"
        }
    }
}

extension PanelTab {
    /// The Settings page the panel's gear (and ⌘,) opens on this tab.
    var settingsSection: SettingsSection {
        switch self {
        case .home: return .general
        case .sound, .headphones: return .sound
        case .displays: return .displays
        case .lightBar: return .lightBar
        case .pcs: return .pcs
        }
    }
}
