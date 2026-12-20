import Foundation
import Observation

/// Per-app volume for the Sound tab. Lists the apps playing now, apps with a volume of their
/// own, and apps that played in the last `recentWindow` (so a row doesn't vanish on pause).
@MainActor
@Observable
final class AppVolumesViewModel: AssignsChanges {
    static let recentWindow: TimeInterval = 60

    private(set) var rows: [AppVolumeRowViewModel] = []
    /// Whether DeskHub may capture app audio. When denied, the panel offers `openPrivacySettings()`.
    private(set) var access = AudioCaptureAccess.granted

    @ObservationIgnored private let service: any AppVolumeService
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let openPrivacySettingsAction: @MainActor () -> Void
    /// When each app was last seen playing.
    @ObservationIgnored private var lastPlayed: [String: Date] = [:]

    init(
        service: any AppVolumeService,
        now: @escaping () -> Date = Date.init,
        openPrivacySettings: @escaping @MainActor () -> Void = SystemActions.openAudioCapturePrivacySettings
    ) {
        self.service = service
        self.now = now
        openPrivacySettingsAction = openPrivacySettings
    }

    func refresh() {
        let time = now()
        let apps = service.apps()
        for app in apps where app.isPlaying {
            lastPlayed[app.id] = time
        }
        let running = Set(apps.map(\.id))
        lastPlayed = lastPlayed.filter { running.contains($0.key) }
        let shown = apps.filter { app in
            app.isPlaying || service.volume(of: app.id) < 1
                || lastPlayed[app.id].map { time.timeIntervalSince($0) < Self.recentWindow } ?? false
        }
        // Reuse row objects so a drag in progress survives a refresh.
        let rows = shown.map { app in
            let row = self.rows.first { $0.id == app.id } ?? AppVolumeRowViewModel(id: app.id, service: service)
            row.refresh(with: app)
            return row
        }
        if !rows.elementsEqual(self.rows, by: ===) { self.rows = rows }
        assign(\.access, service.access)
    }

    func openPrivacySettings() {
        openPrivacySettingsAction()
    }
}

/// One app's volume row.
@MainActor
@Observable
final class AppVolumeRowViewModel: Identifiable {
    nonisolated let id: String
    private(set) var name: String
    private(set) var bundleURL: URL?
    private(set) var isPlaying = false
    private var storedVolume: Double

    @ObservationIgnored private let service: any AppVolumeService

    init(id: String, service: any AppVolumeService) {
        self.id = id
        self.service = service
        name = id
        storedVolume = service.volume(of: id)
    }

    /// 0...1, relative to the output's own volume. Setting it changes the app's volume.
    var volume: Double {
        get { storedVolume }
        set {
            storedVolume = newValue
            service.setVolume(newValue, of: id)
        }
    }

    func refresh(with app: AudioApp) {
        if name != app.name { name = app.name }
        if bundleURL != app.bundleURL { bundleURL = app.bundleURL }
        if isPlaying != app.isPlaying { isPlaying = app.isPlaying }
        let volume = service.volume(of: id)
        if storedVolume != volume { storedVolume = volume }
    }
}
