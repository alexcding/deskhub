import AVFAudio
import ClassicBluetooth
import Foundation
import Synchronization

/// Takes the Mac's sound from the CoreAudio IO thread. `begin` and `end` are called on the main
/// thread around a run of `push` calls.
protocol SystemAudioSink: AnyObject, Sendable {
    func begin(sampleRate: Double)
    /// On the IO thread: no locks, no allocation.
    func push(left: UnsafePointer<Float>, leftStride: Int, right: UnsafePointer<Float>, rightStride: Int, count: Int)
    func end()
}

/// Keeps the apps silent, for while the headphones change hands: their sound would come out of the Mac's
/// speakers.
final class SilentSink: SystemAudioSink {
    func begin(sampleRate: Double) {}
    func push(left: UnsafePointer<Float>, leftStride: Int, right: UnsafePointer<Float>, rightStride: Int, count: Int) {}
    func end() {}
}

/// Encodes the Mac's sound on a thread of its own and sends it to the headphones.
final class HeadphoneSender: SystemAudioSink, @unchecked Sendable {
    private static let capacity = 1 << 16

    private let socket: L2CAPSocket
    private let encoder: any HeadphoneEncoder
    /// The encoder's, which the sound is converted to.
    private let sampleRate: Double
    private let quality: Mutex<CodecQuality>
    /// Volume applied here, for headphones that don't take volume commands.
    let gain = AppGain(1)

    /// Interleaved stereo ring, written by the IO thread and read by the sending thread.
    private let ring = UnsafeMutablePointer<Float>.allocate(capacity: capacity * 2)
    private let written = Atomic<Int>(0)
    private let read = Atomic<Int>(0)
    private let rate = Atomic<Int>(48000)
    private let isOpen = Atomic<Bool>(false)
    /// Counts the times the headphones became ready: each is a new stream for the encoder.
    private let openings = Atomic<Int>(0)
    private let isStopping = Atomic<Bool>(false)
    private let wake = DispatchSemaphore(value: 0)
    private let finished = DispatchSemaphore(value: 0)
    private var isStopped = false

    /// Packets sent and dropped, for the log.
    let sent = Atomic<Int>(0)
    let dropped = Atomic<Int>(0)
    /// Bytes the Bluetooth socket took, packet headers included.
    let sentBytes = Atomic<Int>(0)
    /// The current bitrate, and the most sound that has had to wait, in ms.
    let kbps = Atomic<Int>(0)
    let longestWait = Atomic<Int>(0)

    /// Called on the main thread when sound starts or stops flowing.
    @MainActor var onFlowChange: ((_ isFlowing: Bool) -> Void)?

    init(socket: L2CAPSocket, encoder: any HeadphoneEncoder, sampleRate: Double, quality: CodecQuality) {
        self.socket = socket
        self.encoder = encoder
        self.sampleRate = sampleRate
        self.quality = Mutex(quality)
        let mtu = Int(socket.outMTU)
        // The socket is a byte stream, and bluetoothd sends whatever it reads, up to an MTU, as one
        // packet. So only one of ours may be in it: with both at an MTU, it is writable when empty.
        for option in [SO_SNDBUF, SO_SNDLOWAT] {
            var size = Int32(mtu)
            if setsockopt(socket.fd, SOL_SOCKET, option, &size, socklen_t(MemoryLayout.size(ofValue: size))) != 0 {
                Log.stream("headphones: setting the audio socket's buffer failed, errno \(errno)")
            }
        }
        ring.initialize(repeating: 0, count: Self.capacity * 2)
        let thread = Thread { [unowned self] in run() }
        thread.name = "DeskHub headphones"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    deinit {
        stop()
        ring.deallocate()
    }

    /// Whether the headphones are ready for audio; sound is held back until then.
    func setOpen(_ open: Bool) {
        if open, !isOpen.load(ordering: .relaxed) { openings.add(1, ordering: .releasing) }
        isOpen.store(open, ordering: .releasing)
    }

    /// Changes the bitrate while playing.
    func setQuality(_ quality: CodecQuality) {
        self.quality.withLock { $0 = quality }
    }

    /// Stops the thread and waits for it. Must come before the socket is closed.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        isStopping.store(true, ordering: .releasing)
        wake.signal()
        finished.wait()
    }

    // MARK: SystemAudioSink

    func begin(sampleRate: Double) {
        rate.store(Int(sampleRate.rounded()), ordering: .releasing)
        MainActor.assumeIsolated { onFlowChange?(true) }
    }

    func end() {
        MainActor.assumeIsolated { onFlowChange?(false) }
    }

    func push(left: UnsafePointer<Float>, leftStride: Int, right: UnsafePointer<Float>, rightStride: Int, count: Int) {
        let start = written.load(ordering: .relaxed)
        let free = Self.capacity - (start - read.load(ordering: .acquiring))
        let count = min(count, free)
        guard count > 0 else { return }
        for index in 0..<count {
            let slot = (start + index) & (Self.capacity - 1)
            ring[slot * 2] = left[index * leftStride]
            ring[slot * 2 + 1] = right[index * rightStride]
        }
        written.store(start + count, ordering: .releasing)
        wake.signal()
    }

    // MARK: Sending thread

    private func run() {
        defer { finished.signal() }
        let size = encoder.blockSize
        var resampler = Resampler(rate: sampleRate)
        var pending: [Float] = []
        var pcm = [Float](repeating: 0, count: size * 2)
        /// Samples in the packet the encoder is filling.
        var filled = 0
        var queue = SendQueue(sampleRate: sampleRate)
        var bitrate = BitrateLadder(quality.withLock { $0 }, sampleRate: sampleRate)
        var appliedGain = gain.value
        var opening = 0

        while true {
            // Woken by new sound, or soon if some is still waiting for the socket.
            _ = wake.wait(timeout: queue.isEmpty ? .distantFuture : .now() + .milliseconds(2))
            if isStopping.load(ordering: .acquiring) { return }
            sent.add(queue.flush(send), ordering: .relaxed)
            let rate = Double(rate.load(ordering: .acquiring))
            let end = written.load(ordering: .acquiring)
            var start = read.load(ordering: .relaxed)
            guard isOpen.load(ordering: .acquiring) else {
                // Dropped, not kept for later: the headphones would stay that far behind.
                read.store(end, ordering: .releasing)
                pending.removeAll(keepingCapacity: true)
                queue.clear()
                continue
            }
            let current = openings.load(ordering: .acquiring)
            if current != opening {
                opening = current
                encoder.reset()
                filled = 0
                resampler = Resampler(rate: sampleRate)
                pending.removeAll(keepingCapacity: true)
            }
            var block = [Float]()
            block.reserveCapacity((end - start) * 2)
            while start < end {
                let slot = start & (Self.capacity - 1)
                let run = min(end - start, Self.capacity - slot)
                block.append(contentsOf: UnsafeBufferPointer(start: ring + slot * 2, count: run * 2))
                start += run
            }
            read.store(end, ordering: .releasing)
            pending += rate == sampleRate ? block : resampler.convert(block, from: rate)

            let new = pending.count / 2 / size * size
            guard new > 0 else { continue }
            let wanted = quality.withLock { $0 }
            if wanted != bitrate.quality { bitrate = BitrateLadder(wanted, sampleRate: sampleRate) }
            // Before the new sound joins the queue: what is left of the last by now shows a busy link.
            bitrate.observe(waiting: queue.samples, after: new)

            var used = 0
            while pending.count - used >= size * 2 {
                let target = gain.value
                let step = (target - appliedGain) / Float(size)
                for index in 0..<size {
                    appliedGain += step
                    pcm[index * 2] = Self.limited(pending[used + index * 2] * appliedGain)
                    pcm[index * 2 + 1] = Self.limited(pending[used + index * 2 + 1] * appliedGain)
                }
                appliedGain = target
                used += size * 2
                guard let packets = encoder.encode(pcm, kbps: bitrate.kbps) else {
                    filled = 0
                    dropped.add(1, ordering: .relaxed)
                    continue
                }
                kbps.store(encoder.bitrate, ordering: .relaxed)
                filled += size
                guard !packets.isEmpty else { continue }
                dropped.add(queue.append(packets, samples: filled), ordering: .relaxed)
                filled = 0
                sent.add(queue.flush(send), ordering: .relaxed)
                longestWait.max(queue.samples * 1000 / Int(sampleRate), ordering: .relaxed)
            }
            pending.removeFirst(used)
        }
    }

    /// What encoders take. Sound mixed from several apps can go beyond, and a broken one can even send
    /// what isn't a number.
    private static func limited(_ sample: Float) -> Float { sample.isNaN ? 0 : min(max(sample, -1), 1) }

    /// Sends without waiting, once the socket is empty. Returns the number of bytes it took.
    private func send(_ bytes: ArraySlice<UInt8>) -> Int {
        var state = pollfd(fd: socket.fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&state, 1, 0) > 0, state.revents & Int16(POLLOUT) != 0 else { return 0 }
        let taken = bytes.withUnsafeBytes { socket.sendBytes($0.baseAddress!, length: $0.count) }
        if taken > 0 { sentBytes.add(taken, ordering: .relaxed) }
        return taken
    }
}

/// Converts interleaved stereo to `rate`, piece by piece.
struct Resampler {
    let rate: Double
    private var converter: AVAudioConverter?

    mutating func convert(_ samples: [Float], from source: Double) -> [Float] {
        let count = samples.count / 2
        if converter?.inputFormat.sampleRate != source {
            guard let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: source, channels: 2, interleaved: true),
                  let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: true)
            else { return [] }
            converter = AVAudioConverter(from: input, to: output)
            converter?.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        }
        guard count > 0, let converter,
              let input = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: AVAudioFrameCount(count)),
              let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat,
                                            frameCapacity: AVAudioFrameCount(Double(count) * rate / source) + 64)
        else { return [] }
        input.frameLength = AVAudioFrameCount(count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: count * 2) }
        var given = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : input
        }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength) * 2))
    }
}
