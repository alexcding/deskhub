import Foundation

// Pure decisions behind the lamp automation, with the timings and thresholds of
// iScreenBar-StudioDisplay-Sync (MIT License, see THIRD-PARTY-NOTICES.md).
// Nothing here touches a device, so all of it can be tested directly.
enum LightBarRules {
    // MARK: Timings

    /// How often the automation polls the display, the sensors and the lamp.
    static let pollInterval: TimeInterval = 0.25
    /// How often the lamp's USB connection is checked and its state read back.
    static let connectionCheckInterval: TimeInterval = 2
    /// The ambient reading is the median of the samples from this window.
    static let ambientWindow: TimeInterval = 10
    /// Ambient brighter than the off point for this long turns the lamp off.
    static let ambientCloseDelay: TimeInterval = 30
    /// Ambient dimmer than the on point for this long turns the lamp on.
    static let ambientOpenDelay: TimeInterval = 30
    /// The slower path back on after an ambient turn-off, tolerating small fluctuations.
    static let ambientGradualOpenDelay: TimeInterval = 45
    /// Presence away times offered by the lamp, in seconds.
    static let presenceDelayOptions = [180, 300, 600]
    /// Auto Tone ignores white point moves smaller than this, in Kelvin.
    static let trueToneHysteresis = 75

    // MARK: Auto colour temperature

    /// How often each auto colour temperature mode may write to the lamp.
    static func autoTemperatureInterval(for mode: LightBarAutoTemperatureMode) -> TimeInterval {
        mode == .time ? 60 : 5
    }

    /// The Auto Color curve for a minute of the day (0..<1440), in 50 K steps.
    static func scheduledTemperature(minuteOfDay minute: Int) -> Int {
        let value: Double
        switch minute {
        case 0..<(6 * 60):
            value = 3000
        case (6 * 60)..<(10 * 60):
            value = interpolate(minute: minute, from: 6 * 60, to: 10 * 60, start: 3000, end: 5500)
        case (10 * 60)..<(16 * 60):
            value = 5500
        case (16 * 60)..<(21 * 60):
            value = interpolate(minute: minute, from: 16 * 60, to: 21 * 60, start: 5500, end: 3500)
        default:
            value = interpolate(minute: minute, from: 21 * 60, to: 24 * 60, start: 3500, end: 3000)
        }
        return max(2700, min(6500, Int((value / 50).rounded()) * 50))
    }

    static func scheduledTemperature(at date: Date, calendar: Calendar) -> Int {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return scheduledTemperature(minuteOfDay: (components.hour ?? 0) * 60 + (components.minute ?? 0))
    }

    static func interpolate(minute: Int, from: Int, to: Int, start: Double, end: Double) -> Double {
        let progress = Double(minute - from) / Double(to - from)
        return start + (end - start) * max(0, min(1, progress))
    }

    /// Auto Tone's lamp value for a display white point: rounded to 100 K and clamped to the lamp's range.
    static func trueToneTarget(kelvin: Int) -> Int {
        max(2700, min(6500, Int((Double(kelvin) / 100).rounded()) * 100))
    }

    /// True when an Auto Tone reading is too close to the last write to bother the lamp.
    static func trueToneWithinHysteresis(kelvin: Int, lastWritten: Int?, lampTemperature: Int?) -> Bool {
        guard let lastWritten else { return false }
        return abs(kelvin - lastWritten) < trueToneHysteresis && (lampTemperature.map { $0 == lastWritten } ?? true)
    }

    /// False when the target was already written and the lamp still shows it.
    static func shouldWriteAutoTemperature(target: Int, lastWritten: Int?, lampTemperature: Int?, force: Bool) -> Bool {
        force || target != lastWritten || !(lampTemperature.map { $0 == target } ?? true)
    }

    /// McCamy's approximation of the correlated colour temperature of a CIE 1931 xy white point.
    static func correlatedTemperature(x: Double, y: Double) -> Int {
        let n = (x - 0.3320) / (0.1858 - y)
        return Int(449 * n * n * n + 3525 * n * n + 6823.3 * n + 5520.33)
    }

    // MARK: Ambient light

    struct AmbientSample: Equatable {
        var date: Date
        var value: Int
    }

    /// The Studio Display sensor reports in thousandths; the score is the whole part.
    static func ambientScore(rawValue: Int) -> Int {
        max(0, rawValue / 1_000)
    }

    /// Drops samples older than the median window.
    static func recentSamples(_ samples: [AmbientSample], now: Date) -> [AmbientSample] {
        let cutoff = now.addingTimeInterval(-ambientWindow)
        return samples.filter { $0.date >= cutoff }
    }

    /// The upper median, as in the reference; nil without samples.
    static func median(_ values: [Int]) -> Int? {
        let sorted = values.sorted()
        return sorted.isEmpty ? nil : sorted[sorted.count / 2]
    }

    /// A dim turn-on point at or above the bright turn-off point makes the lamp toggle repeatedly.
    static func thresholdsOverlap(onPoint: Int?, offPoint: Int?) -> Bool {
        guard let onPoint, let offPoint else { return false }
        return onPoint >= offPoint
    }

    /// The hysteresis around the off point used by the gradual turn-back-on path.
    static func gradualMargin(offPoint: Int) -> Int {
        max(8, min(20, Int((Double(offPoint) * 0.04).rounded())))
    }

    /// Lamp on, no ambient lock: should it be turned off for brightness?
    static func ambientStepWhileOn(reading: Int, offPoint: Int?, closeSince: Date?, now: Date)
        -> (closeSince: Date?, turnOff: Bool) {
        guard let offPoint, reading >= offPoint else { return (nil, false) }
        let since = closeSince ?? now
        return (since, now.timeIntervalSince(since) >= ambientCloseDelay)
    }

    enum AmbientOffAction: Equatable {
        case none
        /// The lamp is off and it is still bright: take the ambient lock again.
        case relock
        /// Dim for long enough: turn the lamp on.
        case turnOn
    }

    /// Lamp off (or unknown), no ambient lock.
    static func ambientStepWhileOff(reading: Int, offPoint: Int?, onPoint: Int?, openSince: Date?, now: Date)
        -> (openSince: Date?, action: AmbientOffAction) {
        if let offPoint, reading >= offPoint { return (nil, .relock) }
        guard let onPoint, reading <= onPoint else { return (nil, .none) }
        let since = openSince ?? now
        return (since, now.timeIntervalSince(since) >= ambientOpenDelay ? .turnOn : .none)
    }

    enum AmbientLockedAction: Equatable {
        /// Below the dim turn-on point for long enough: release the lock and turn on.
        case releaseAtOnPoint
        /// Below the gradual point for long enough: release the lock and turn on.
        case releaseGradually
        /// Keep the lamp off while a turn-on is being confirmed.
        case keepOff
        /// Keep the lamp off; no turn-on is pending.
        case keepOffIdle
    }

    struct AmbientLockedStep: Equatable {
        var openSince: Date?
        var action: AmbientLockedAction
        /// Set when the gradual timer started on this step, with the point it is measured against.
        var startedGradualAt: Int?
    }

    /// The ambient lock holds the lamp off: decide whether it may come back on.
    static func ambientStepWhileLocked(reading: Int, offPoint: Int?, onPoint: Int?, openSince: Date?, now: Date)
        -> AmbientLockedStep {
        let reachedOnPoint = onPoint.map { reading <= $0 } ?? false
        let margin = offPoint.map(gradualMargin(offPoint:))
        let gradualOpenPoint = offPoint.flatMap { off in margin.map { off - $0 } }
        let gradualCancelPoint = offPoint.flatMap { off in margin.map { off + $0 } }
        let reachedGradualPoint = gradualOpenPoint.map { reading <= $0 } ?? false
        // Once timing, brief jumps are tolerated; only clearly passing the off point again cancels.
        let mayContinue = openSince != nil && (gradualCancelPoint.map { reading < $0 } ?? false)
        if reachedOnPoint {
            let since = openSince ?? now
            let done = now.timeIntervalSince(since) >= ambientOpenDelay
            return AmbientLockedStep(openSince: since, action: done ? .releaseAtOnPoint : .keepOff)
        }
        if reachedGradualPoint || mayContinue {
            let since = openSince ?? now
            let done = now.timeIntervalSince(since) >= ambientGradualOpenDelay && offPoint.map { reading < $0 } == true
            return AmbientLockedStep(openSince: since, action: done ? .releaseGradually : .keepOff,
                                     startedGradualAt: openSince == nil ? gradualOpenPoint : nil)
        }
        return AmbientLockedStep(openSince: nil, action: .keepOffIdle)
    }

    // MARK: Brightness follow

    /// DisplayServices brightness (0...1) as a percentage.
    static func percent(fromFraction value: Double) -> Int {
        Int((max(0, min(1, value)) * 100).rounded())
    }

    /// The fixed difference locked when brightness follow starts.
    static func followOffset(lampBrightness: Int, displayBrightness: Int) -> Int {
        lampBrightness - displayBrightness
    }

    /// The lamp brightness for a display brightness, keeping the 1% minimum.
    static func followTarget(displayBrightness: Int, offset: Int) -> Int {
        max(1, min(100, displayBrightness + offset))
    }

    // MARK: Presets

    static let builtInPresets = [
        LightBarMode(name: "My Favorite", brightness: 47, temperature: 5500, videoMode: false),
        LightBarMode(name: "Night Work", brightness: 30, temperature: 4000, videoMode: false),
        LightBarMode(name: "Wind Down", brightness: 20, temperature: 3000, videoMode: false),
    ]

    /// The modes offered, in order: the built-ins, then the saved custom mode if its name is new.
    /// As in the reference, a saved custom mode also replaces the values of "My Favorite".
    static func presets(saved: LightBarMode?) -> [LightBarMode] {
        var names = builtInPresets.map(\.name)
        if let saved, !names.contains(saved.name) { names.append(saved.name) }
        return names.indices.map { index in
            var mode = presetValues(at: index, saved: saved)
            mode.name = names[index]
            return mode
        }
    }

    /// The values applied for the preset at `index`.
    static func presetValues(at index: Int, saved: LightBarMode?) -> LightBarMode {
        if index == 0 || index >= builtInPresets.count, let saved { return saved }
        return builtInPresets.indices.contains(index) ? builtInPresets[index] : builtInPresets[0]
    }
}
