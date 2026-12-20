import CoreAudio
import Foundation
@testable import DeskHub

/// In-memory apps and volumes; records every volume change.
@MainActor
final class FakeAppVolumeService: AppVolumeService {
    var appList: [AudioApp] = []
    var volumes: [String: Double] = [:]
    var access = AudioCaptureAccess.granted
    private(set) var setVolumeCalls: [(appID: String, volume: Double)] = []

    func apps() -> [AudioApp] { appList }

    func volume(of appID: String) -> Double { volumes[appID] ?? 1 }

    func setVolume(_ volume: Double, of appID: String) {
        setVolumeCalls.append((appID, volume))
        volumes[appID] = volume
    }
}

extension AudioApp {
    static func make(_ id: String, _ name: String, playing: Bool = false, processes: [AudioObjectID] = [1]) -> AudioApp {
        AudioApp(id: id, name: name, bundleURL: nil, processes: processes, isPlaying: playing)
    }
}
