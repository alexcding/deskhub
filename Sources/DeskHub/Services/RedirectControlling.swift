import Foundation

/// What the redirect view model needs from the audio redirect. `Redirector` is the live one.
@MainActor
protocol RedirectControlling: AnyObject {
    var state: Redirector.State { get }
    var isRunning: Bool { get }
    var permission: Redirector.Permission { get }
    /// Brings the audio path in line with the current settings and connected devices.
    func reconcile(forceRestart: Bool)
    /// Stops the audio path; `reconcile` starts it again.
    func stop()
    /// Sample rates both selected devices support.
    func availableSampleRates() -> [Double]
    /// The input device's current sample rate, if it is connected.
    func currentSampleRate() -> Double?
    func setSampleRate(_ rate: Double)
    /// The latest input and output levels.
    func levelSnapshot() -> Levels.Snapshot
}

extension Redirector: RedirectControlling {
    func levelSnapshot() -> Levels.Snapshot {
        levels.snapshot()
    }
}
