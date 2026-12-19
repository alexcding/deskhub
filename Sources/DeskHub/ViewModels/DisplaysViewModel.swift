import CoreGraphics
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

    /// Whether a brightness key on display `id` is DeskHub's to handle: its brightness can be
    /// set now. Cheap, for the key path; a display not seen yet is probed for next time.
    func canStepBrightness(ofDisplay id: CGDirectDisplayID) -> Bool {
        guard let row = displays.first(where: { $0.displayNumber == id }) else {
            DispatchQueue.main.async { [weak self] in self?.refresh() }
            return false
        }
        return row.control == .brightness || row.control == .brightnessAndInputs
    }

    /// One press of a brightness key on display `id`: moves its brightness one step of
    /// 1/`steps` up or down, snapped to that grid as macOS does (16 steps, or 64 for fine steps).
    /// Returns the new brightness, or nil if that display's brightness can't be set (yet).
    func stepBrightness(ofDisplay id: CGDirectDisplayID, up: Bool, steps: Int) -> Double? {
        if !displays.contains(where: { $0.displayNumber == id }) {
            refresh()
        }
        guard let row = displays.first(where: { $0.displayNumber == id }) else { return nil }
        // Picks up a change made elsewhere (Control Center) for Apple displays. A DDC monitor's
        // level is the one last set here: reading it back on every press would be too slow.
        row.refresh()
        guard row.control == .brightness || row.control == .brightnessAndInputs else { return nil }
        let count = Double(steps)
        let value = min(max(((row.brightness * count).rounded() + (up ? 1 : -1)) / count, 0), 1)
        row.brightness = value
        return value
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
