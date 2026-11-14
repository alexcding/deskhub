import ServiceManagement

/// Whether the app starts at login. `LiveLoginItemService` uses the app's own login item.
@MainActor
protocol LoginItemService {
    var isEnabled: Bool { get }
    func setEnabled(_ enabled: Bool) throws
}

/// Forwards to `SMAppService.mainApp`.
struct LiveLoginItemService: LoginItemService {
    /// Nonisolated so it can be a default argument.
    nonisolated init() {}

    var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
