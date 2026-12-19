import Foundation
@testable import DeskHub

/// A redirect controller whose state the test sets; records reconcile and sample-rate calls.
@MainActor
final class FakeRedirector: RedirectControlling {
    var state = Redirector.State.off
    var isRunning = false
    var permission = Redirector.Permission.unknown
    var sampleRates: [Double] = []
    var currentRate: Double?
    var snapshot = Levels.Snapshot()

    private(set) var reconcileCalls: [Bool] = []
    private(set) var setSampleRateCalls: [Double] = []
    private(set) var stopCount = 0

    func reconcile(forceRestart: Bool) { reconcileCalls.append(forceRestart) }
    func stop() { stopCount += 1 }
    func availableSampleRates() -> [Double] { sampleRates }
    func currentSampleRate() -> Double? { currentRate }
    func setSampleRate(_ rate: Double) { setSampleRateCalls.append(rate) }
    func levelSnapshot() -> Levels.Snapshot { snapshot }
}
