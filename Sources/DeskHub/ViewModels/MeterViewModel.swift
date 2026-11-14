import Foundation
import Observation

/// Live input/output levels. A separate object so its 10 Hz updates redraw only the meter.
@MainActor
@Observable
final class MeterViewModel {
    /// False while the redirect is not running; the meter should then look idle.
    private(set) var isActive = false
    /// Bar fill, 0...1 across an 80 dB range.
    private(set) var inputLevel = 0.0
    private(set) var outputLevel = 0.0
    /// Peak marker position, 0...1.
    private(set) var inputPeak = 0.0
    private(set) var outputPeak = 0.0
    /// Peak readout such as "−53 dB", or "–" when idle.
    private(set) var inputText = "–"
    private(set) var outputText = "–"

    /// Shows a level snapshot; nil means idle.
    func update(_ snapshot: Levels.Snapshot?) {
        isActive = snapshot != nil
        inputLevel = Self.fraction(snapshot?.inputRMS)
        outputLevel = Self.fraction(snapshot?.outputRMS)
        inputPeak = Self.fraction(snapshot?.inputPeak)
        outputPeak = Self.fraction(snapshot?.outputPeak)
        inputText = Self.text(snapshot?.inputPeak)
        outputText = Self.text(snapshot?.outputPeak)
    }

    /// Quantized so that small fluctuations do not trigger redraws.
    static func fraction(_ linear: Double?) -> Double {
        guard let linear, linear > 0 else { return 0 }
        let fraction = min(max((20 * log10(linear) + 80) / 80, 0), 1)
        return (fraction * 200).rounded() / 200
    }

    static func text(_ linear: Double?) -> String {
        guard let linear else { return "–" }
        guard linear > 0 else { return "silent" }
        return String(format: "%.0f dB", 20 * log10(linear)).replacingOccurrences(of: "-", with: "−")
    }
}
