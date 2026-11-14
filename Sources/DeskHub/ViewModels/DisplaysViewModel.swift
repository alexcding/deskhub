import Foundation
import Observation

/// The connected displays, one row each.
@MainActor
@Observable
final class DisplaysViewModel {
    private(set) var displays: [DisplayRowViewModel] = []

    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let service: any DisplayService
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let runAfter: RunAfter

    init(
        settings: Settings,
        service: any DisplayService = LiveDisplayService(),
        now: @escaping () -> Date = Date.init,
        runAfter: @escaping RunAfter = SystemActions.runAfter
    ) {
        self.settings = settings
        self.service = service
        self.now = now
        self.runAfter = runAfter
    }

    /// Matches the rows to the connected displays (keeping existing rows) and refreshes each.
    func refresh() {
        let rows = service.connectedDisplays().map { display -> DisplayRowViewModel in
            displays.first { $0.id == DisplayRowViewModel.id(for: display) } ?? makeRow(for: display)
        }
        if rows.map(\.id) != displays.map(\.id) {
            displays = rows
        }
        displays.forEach { $0.refresh() }
    }

    /// Forget display rows so they are probed again (displays were added or removed).
    func displaysChanged() {
        service.resetDDC()
        displays = []
        refresh()
    }

    private func makeRow(for display: ConnectedDisplay) -> DisplayRowViewModel {
        // Preferences used to be keyed by model name; move them to this display's own key once.
        settings.migrateDisplayPreferences(from: display.name, to: display.settingsKey)
        return DisplayRowViewModel(display: display, settings: settings, service: service, now: now, runAfter: runAfter)
    }
}
