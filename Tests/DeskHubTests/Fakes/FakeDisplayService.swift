import CoreGraphics
import Foundation
@testable import DeskHub

/// Displays and DDC replies controlled by the test. DDC completions are held until the test answers them.
@MainActor
final class FakeDisplayService: DisplayService {
    var displays: [ConnectedDisplay] = []
    var appleDisplays: Set<CGDirectDisplayID> = []
    var appleBrightnessValues: [CGDirectDisplayID: Double] = [:]

    private(set) var setAppleBrightnessCalls: [(display: CGDirectDisplayID, value: Double)] = []
    private(set) var writes: [(display: String, code: UInt8, value: UInt16)] = []
    private(set) var readRequests: [(display: String, code: UInt8)] = []
    private(set) var inputRequests: [String] = []
    private(set) var resetCount = 0

    private var pendingReads: [@MainActor @Sendable (DDC.Reading?) -> Void] = []
    private var pendingInputs: [@MainActor @Sendable ([DisplayInput], Bool) -> Void] = []

    var pendingReadCount: Int { pendingReads.count }
    var pendingInputCount: Int { pendingInputs.count }

    func connectedDisplays() -> [ConnectedDisplay] { displays }
    func supportsAppleBrightness(_ display: CGDirectDisplayID) -> Bool { appleDisplays.contains(display) }
    func appleBrightness(_ display: CGDirectDisplayID) -> Double? { appleBrightnessValues[display] }
    func setAppleBrightness(_ display: CGDirectDisplayID, to value: Double) {
        setAppleBrightnessCalls.append((display, value))
    }

    func readDDC(display: String, code: UInt8, completion: @escaping @MainActor @Sendable (DDC.Reading?) -> Void) {
        readRequests.append((display, code))
        pendingReads.append(completion)
    }

    func ddcInputs(
        display: String, completion: @escaping @MainActor @Sendable (_ inputs: [DisplayInput], _ advertised: Bool) -> Void
    ) {
        inputRequests.append(display)
        pendingInputs.append(completion)
    }

    func writeDDC(display: String, code: UInt8, value: UInt16) { writes.append((display, code, value)) }
    func resetDDC() { resetCount += 1 }

    /// Answers the oldest pending DDC read.
    func answerRead(_ reading: DDC.Reading?) {
        pendingReads.removeFirst()(reading)
    }

    /// Answers the oldest pending input-list request.
    func answerInputs(_ values: [UInt8], advertised: Bool) {
        pendingInputs.removeFirst()(values.map(DisplayInput.init), advertised)
    }
}
