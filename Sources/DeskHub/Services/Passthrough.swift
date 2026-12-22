import CoreAudio
import Foundation
import Synchronization

/// Most recent metering block, published lock-free by the IO thread about ten times a second.
/// Values are linear amplitudes (1.0 = full scale).
final class Levels: Sendable {
    struct Snapshot {
        var inputRMS = 0.0
        var inputPeak = 0.0
        var outputRMS = 0.0
        var outputPeak = 0.0
    }

    /// Incremented on every published block; a value that stops changing means audio has stalled.
    let sequence = Atomic<UInt64>(0)
    private let inputRMS = Atomic<UInt64>(0)
    private let inputPeak = Atomic<UInt64>(0)
    private let outputRMS = Atomic<UInt64>(0)
    private let outputPeak = Atomic<UInt64>(0)
    /// Uptime in ns when the input was last louder than -60 dB.
    private let lastSound = Atomic<UInt64>(0)

    func publish(_ snapshot: Snapshot) {
        inputRMS.store(snapshot.inputRMS.bitPattern, ordering: .relaxed)
        inputPeak.store(snapshot.inputPeak.bitPattern, ordering: .relaxed)
        outputRMS.store(snapshot.outputRMS.bitPattern, ordering: .relaxed)
        outputPeak.store(snapshot.outputPeak.bitPattern, ordering: .relaxed)
        if snapshot.inputPeak > 0.001 { lastSound.store(DispatchTime.now().uptimeNanoseconds, ordering: .relaxed) }
        sequence.add(1, ordering: .releasing)
    }

    /// Seconds since there was sound in the input.
    var silence: TimeInterval {
        let last = lastSound.load(ordering: .relaxed), now = DispatchTime.now().uptimeNanoseconds
        return last == 0 ? .infinity : Double(now - min(now, last)) / 1e9
    }

    func snapshot() -> Snapshot {
        Snapshot(
            inputRMS: Double(bitPattern: inputRMS.load(ordering: .relaxed)),
            inputPeak: Double(bitPattern: inputPeak.load(ordering: .relaxed)),
            outputRMS: Double(bitPattern: outputRMS.load(ordering: .relaxed)),
            outputPeak: Double(bitPattern: outputPeak.load(ordering: .relaxed)))
    }
}

/// Gain and limiter ceiling, adjustable from the main thread while audio is running.
final class Controls: Sendable {
    private let gain = Atomic<UInt32>(Float(1).bitPattern)
    private let ceiling = Atomic<UInt32>(Float(1).bitPattern)

    func set(gainDB: Double, ceilingDB: Double) {
        gain.store(Float(pow(10, gainDB / 20)).bitPattern, ordering: .relaxed)
        ceiling.store(Float(pow(10, ceilingDB / 20)).bitPattern, ordering: .relaxed)
    }

    var linearGain: Float { Float(bitPattern: gain.load(ordering: .relaxed)) }
    var linearCeiling: Float { Float(bitPattern: ceiling.load(ordering: .relaxed)) }
}

/// Copies input to output with gain and a limiter.
/// `render` runs on the CoreAudio IO thread: no locks, no allocation.
final class Passthrough: @unchecked Sendable {
    static let maxChannels = 64

    private let levels: Levels
    private let controls: Controls
    private let release: Float
    private let framesPerReport: Int
    private let frame = UnsafeMutablePointer<Float>.allocate(capacity: Passthrough.maxChannels)

    private var reduction: Float = 1
    private var inputSum = 0.0, outputSum = 0.0
    private var inputPeak: Float = 0, outputPeak: Float = 0
    private var inputSamples = 0, outputSamples = 0, frames = 0

    init(levels: Levels, controls: Controls, sampleRate: Double) {
        self.levels = levels
        self.controls = controls
        release = Float(1 - exp(-1 / (0.2 * sampleRate)))
        framesPerReport = max(1, Int(sampleRate / 10))
    }

    deinit {
        frame.deallocate()
    }

    func render(input: UnsafeMutableAudioBufferListPointer, output: UnsafeMutableAudioBufferListPointer) {
        let size = MemoryLayout<Float>.size
        var frameCount = Int.max
        var inputChannels = 0
        for buffer in input where buffer.mNumberChannels > 0 && buffer.mData != nil {
            frameCount = min(frameCount, Int(buffer.mDataByteSize) / (size * Int(buffer.mNumberChannels)))
            inputChannels += Int(buffer.mNumberChannels)
        }
        for buffer in output where buffer.mNumberChannels > 0 && buffer.mData != nil {
            frameCount = min(frameCount, Int(buffer.mDataByteSize) / (size * Int(buffer.mNumberChannels)))
        }
        inputChannels = min(inputChannels, Passthrough.maxChannels)
        guard frameCount != Int.max, frameCount > 0 else { return }

        let gain = controls.linearGain
        let ceiling = controls.linearCeiling

        for index in 0..<frameCount {
            // Gather one input frame across all input streams.
            var channel = 0
            var peak: Float = 0
            for buffer in input where buffer.mNumberChannels > 0 && buffer.mData != nil {
                let samples = buffer.mData!.assumingMemoryBound(to: Float.self)
                let width = Int(buffer.mNumberChannels)
                for offset in 0..<width where channel < inputChannels {
                    let value = samples[index * width + offset]
                    frame[channel] = value
                    channel += 1
                    inputSum += Double(value * value)
                    peak = max(peak, abs(value))
                }
            }
            inputPeak = max(inputPeak, peak)
            inputSamples += inputChannels

            // Channel-linked limiter: instant attack, 200 ms release.
            let boosted = peak * gain
            let target = boosted > ceiling ? ceiling / boosted : 1
            reduction = target < reduction ? target : reduction + (target - reduction) * release
            let scale = gain * reduction

            // Write the frame to every output stream, wrapping channels if needed.
            channel = 0
            for buffer in output where buffer.mNumberChannels > 0 && buffer.mData != nil {
                let samples = buffer.mData!.assumingMemoryBound(to: Float.self)
                let width = Int(buffer.mNumberChannels)
                for offset in 0..<width {
                    let value = inputChannels > 0 ? frame[channel % inputChannels] * scale : 0
                    samples[index * width + offset] = value
                    channel += 1
                    outputSum += Double(value * value)
                    outputPeak = max(outputPeak, abs(value))
                }
            }
            outputSamples += channel
        }

        frames += frameCount
        if frames >= framesPerReport {
            levels.publish(Levels.Snapshot(
                inputRMS: inputSamples > 0 ? (inputSum / Double(inputSamples)).squareRoot() : 0,
                inputPeak: Double(inputPeak),
                outputRMS: outputSamples > 0 ? (outputSum / Double(outputSamples)).squareRoot() : 0,
                outputPeak: Double(outputPeak)))
            inputSum = 0
            outputSum = 0
            inputPeak = 0
            outputPeak = 0
            inputSamples = 0
            outputSamples = 0
            frames = 0
        }
    }
}
