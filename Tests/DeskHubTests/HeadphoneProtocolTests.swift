import CoreAudio
import ClassicBluetooth
import Foundation
import L2HCEncoder
import Synchronization
import Testing
@testable import DeskHub

@Suite("Headphone protocols")
struct HeadphoneProtocolTests {
    @Test func handshakeFramesEndWithTheirChecksum() {
        for message in HuaweiHandshake.opening {
            #expect(message[0] == 0x3F)
            let crc = HuaweiHandshake.crc16(Array(message.dropLast(2)))
            #expect(Array(message.suffix(2)) == [UInt8(crc & 0xFF), UInt8(crc >> 8)])
        }
        // The published CRC-16/BUYPASS check value.
        #expect(HuaweiHandshake.crc16(Array("123456789".utf8)) == 0xFEE8)
    }

    @Test func fieldsCarryTheirTypeAndLength() {
        let frame = HuaweiHandshake.frame(service: 9, command: 1, fields: [(35, [1])])
        #expect(Array(frame.dropLast(2)) == [0x3F, 9, 1, 35, 1, 0, 1])
    }

    @Test func messagesRoundTrip() throws {
        let message = AVDTP.Message(label: 9, kind: .command, signal: 3, body: [0x64, 4])
        #expect(message.bytes == [0x90, 3, 0x64, 4])
        #expect(AVDTP.Message(message.bytes) == message)
        #expect(AVDTP.Message([0x92, 3])?.kind == .accept)
        #expect(AVDTP.Message([0x92]) == nil)
        #expect(AVDTP.Message([0x94, 3, 0]) == nil)  // the start of a longer message
    }

    /// What a FreeClip 2 answered: two endpoints listed, L2HC at an unlisted third.
    @Test func findsTheUnlistedL2HCEndpoint() {
        let listed = AVDTP.sinks(in: [0x04, 0x08, 0x24, 0x08]).map(\.number)
        #expect(listed == [1, 9])
        #expect(L2HCCodec().unlistedEndpoints(listed: listed) == [25])
        #expect(L2HCCodec().unlistedEndpoints(listed: [2, 10]) == [26])
        #expect(L2HCCodec().unlistedEndpoints(listed: []) == [])
    }

    @Test func tellsTheSinksInUseAndLeavesSourcesOut() {
        let sinks = AVDTP.sinks(in: [0x06, 0x08, 0x24, 0x00, 0x0C, 0x08, 0x28])
        #expect(sinks.map(\.number) == [1, 3])
        #expect(sinks.map(\.isInUse) == [true, false])
    }

    @Test func capabilitiesHoldTheCodec() {
        let codec: [UInt8] = [0, 0xFF, 0x7D, 2, 0, 0, 0x37, 0x4C, 2, 0x14, 1, 0x60]
        #expect(AVDTP.capabilities(codec: codec) == [1, 0, 7, 12] + codec)
        #expect(AVDTP.mediaCodec(in: AVDTP.capabilities(codec: codec)) == codec)
        #expect(AVDTP.mediaCodec(in: [1, 0, 7, 12, 0, 0xFF]) == nil)  // cut off
    }

    @Test func packetsCarrySequenceAndTime() {
        var packetizer = L2HCPacketizer()
        let frame = [UInt8](repeating: 7, count: 400)
        let first = frame.withUnsafeBufferPointer { packetizer.packets(for: $0, mtu: 895) }
        #expect(first.count == 1)
        #expect(Array(first[0].prefix(14)) == [0x80, 0x60, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 7])
        #expect(first[0].count == 413)
        packetizer.skipFrame()
        // Split over a small MTU: one time, consecutive numbers, the flag only on the first.
        let split = frame.withUnsafeBufferPointer { packetizer.packets(for: $0, mtu: 213) }
        #expect(split.map(\.count) == [213, 213])
        #expect(split.map { $0[3] } == [1, 2])
        #expect(split.map { Array($0[4..<8]) } == [[0, 0, 3, 0xC0], [0, 0, 3, 0xC0]])
        #expect(split.map { $0[12] } == [1, 0])
    }

    /// Sounds decoded again, a block and what the window looks ahead later. Louder than `noise` (dB below
    /// the sound) is a mistake.
    @Test(arguments: [(660, 62.0), (320, 40.0), (1200, 75.0), (120, 5.0)])
    func encoderKeepsTheSound(bytes: Int, noise: Double) throws {
        let encoder = try #require(l2hc_encoder_create())
        defer { l2hc_encoder_destroy(encoder) }
        // Chords on the left, one note and some hiss on the right.
        var seed: UInt32 = 23
        let pcm = (0..<(12 * 480)).flatMap { index -> [Float] in
            let time = Float(index) * 2 * .pi / 48000
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let hiss = Float(Int32(bitPattern: seed)) / 2_147_483_648 * 0.002
            return [0.2 * sin(440 * time) + 0.15 * sin(554.4 * time) + 0.1 * sin(5000 * time), 0.3 * sin(660 * time) + hiss]
        }
        var decoder = L2HCDecoder(), decoded: [Double] = []
        for start in stride(from: 0, to: pcm.count, by: 960) {
            var frame = [UInt8](repeating: 0xFF, count: bytes)
            #expect(l2hc_encoder_encode(encoder, Array(pcm[start..<(start + 960)]), Int32(bytes), &frame))
            let block = decoder.decode(frame)
            decoded += try #require(block)
        }
        let late = 2 * (480 - 194)
        var sound = 0.0, error = 0.0
        for index in 1920..<(decoded.count - 960) {
            let original = Double(pcm[index - late])
            sound += original * original
            error += (decoded[index] - original) * (decoded[index] - original)
        }
        #expect(10 * log10(sound / error) > noise)
    }

    /// Any sound at any size makes a frame that holds together.
    @Test func encoderFitsEverySize() throws {
        let encoder = try #require(l2hc_encoder_create())
        defer { l2hc_encoder_destroy(encoder) }
        var random = SystemRandomNumberGenerator()
        for bytes in stride(from: 120, through: 1200, by: 27) {
            let level = Float.random(in: 0...1, using: &random), isTone = bytes.isMultiple(of: 2)
            let block = (0..<960).map { isTone ? ($0 / 48 % 2 == 0 ? 1 : -1) : level * .random(in: -1...1, using: &random) }
            var frame = [UInt8](repeating: 0xFF, count: bytes)
            #expect(l2hc_encoder_encode(encoder, block, Int32(bytes), &frame))
            #expect(L2HCDecoder.values(in: frame) != nil)
        }
    }

    @Test func encoderRefusesWhatItCannotEncode() throws {
        let encoder = try #require(l2hc_encoder_create())
        defer { l2hc_encoder_destroy(encoder) }
        var frame = [UInt8](repeating: 0, count: 1200)
        let silence = [Float](repeating: 0, count: 960)
        #expect(l2hc_encoder_encode(encoder, silence, 400, &frame))
        #expect(!l2hc_encoder_encode(encoder, silence, 119, &frame))
        #expect(!l2hc_encoder_encode(encoder, silence, 1201, &frame))
        #expect(!l2hc_encoder_encode(encoder, [.nan] + silence.dropFirst(), 400, &frame))
    }

    @Test func encoderStartsAfreshAfterAReset() throws {
        let encoder = try #require(l2hc_encoder_create())
        defer { l2hc_encoder_destroy(encoder) }
        let tone = (0..<960).map { sin(Float($0 / 2) * 0.1) / 2 }
        func encode() -> [UInt8] {
            var frame = [UInt8](repeating: 0, count: 320)
            #expect(l2hc_encoder_encode(encoder, tone, 320, &frame))
            return frame
        }
        let first = encode()
        #expect(encode() != first)  // overlaps the frame before
        l2hc_encoder_reset(encoder)
        #expect(encode() == first)
    }

    @Test func bitrateFollowsTheLink() {
        var bitrate = BitrateLadder(.auto([528, 256]), sampleRate: 48000)
        func run(_ waiting: Int, _ frames: Int) {
            for _ in 0..<frames { bitrate.observe(waiting: waiting * 480, after: 480) }
        }
        run(2, 1000)
        #expect(bitrate.kbps == 528)
        run(3, 1)
        #expect(bitrate.kbps == 256)
        // Up after 8 clear seconds in a row.
        run(0, 799)
        run(1, 1)
        run(0, 799)
        #expect(bitrate.kbps == 256)
        run(0, 1)
        #expect(bitrate.kbps == 528)
        // Busy again at once: it takes twice as long.
        run(5, 1)
        run(0, 1599)
        #expect(bitrate.kbps == 256)
        run(0, 1)
        #expect(bitrate.kbps == 528)
    }

    /// Frames of the bitrates in use take one Bluetooth packet each.
    @Test(arguments: [(528, 679), (256, 367)])
    func framesFitOneRadioPacket(kbps: Int, room: Int) throws {
        #expect(L2HCCodec().qualities[0].steps.contains(kbps))
        let encoder = try #require(L2HCBlockEncoder(mtu: 895))
        let packets = try #require(encoder.encode([Float](repeating: 0, count: 960), kbps: kbps))
        #expect(packets.count == 1)
        #expect(packets[0].count + 4 <= room)
    }

    @Test func queueKeepsOrderWhenTheSocketIsBusy() {
        var queue = SendQueue(sampleRate: 48000)
        var out: [UInt8] = []
        var room = 0
        func send(_ bytes: ArraySlice<UInt8>) -> Int {
            let taken = min(room, bytes.count)
            out += bytes.prefix(taken)
            room -= taken
            return taken == 0 ? -1 : taken
        }
        func append(_ packets: [[UInt8]]) -> Int { queue.append(packets, samples: 480) }
        #expect(append([[1, 2, 3], [4]]) == 0)
        #expect(append([[5, 6]]) == 0)
        #expect(queue.flush(send) == 0)
        room = 2
        #expect(queue.flush(send) == 0)
        room = 3
        #expect(queue.flush(send) == 1)
        #expect(out == [1, 2, 3, 4, 5])
        // Too many waiting: the oldest go, except the one already begun.
        for value in UInt8(10)..<39 { #expect(append([[value]]) == 0) }
        #expect(append([[39]]) == 25)
        #expect(queue.samples == 6 * 480)
        room = 100
        #expect(queue.flush(send) == 6)
        #expect(out == [1, 2, 3, 4, 5, 6, 35, 36, 37, 38, 39])
        // Stopping keeps only what has begun.
        #expect(queue.isEmpty && queue.samples == 0)
        _ = append([[20, 21]])
        _ = append([[22]])
        room = 1
        _ = queue.flush(send)
        queue.clear()
        #expect(queue.samples == 480)
    }

    /// bluetoothd reads up to an MTU from the socket, a byte stream, and sends that as one packet:
    /// two of ours waiting there would be cut in the wrong place.
    @MainActor @Test func eachReadIsOnePacket() throws {
        var fds: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer { close(fds[1]) }
        let socket = L2CAPSocket(fd: fds[0], outMTU: 895)
        defer { socket.close() }
        let encoder = try #require(L2HCBlockEncoder(mtu: 895))
        let sender = HeadphoneSender(socket: socket, encoder: encoder, sampleRate: 48000, quality: .auto([528, 256]))
        defer { sender.stop() }
        sender.begin(sampleRate: 48000)
        sender.setOpen(true)
        // Ten frames at once, while nobody reads.
        let silence = [Float](repeating: 0, count: 4800)
        sender.push(left: silence, leftStride: 1, right: silence, rightStride: 1, count: silence.count)
        usleep(50_000)
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fds[1], SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        var buffer = [UInt8](repeating: 0, count: 895)
        for sequence in UInt8(0)..<10 {
            let count = recv(fds[1], &buffer, buffer.count, 0)
            #expect(count == 13 + 660 || count == 13 + 320)
            #expect(Array(buffer[0..<4]) == [0x80, 0x60, 0, sequence])
        }
    }

    @Test func resamplesTo48kHz() {
        var resampler = Resampler(rate: 48000)
        var output: [Float] = []
        let step = 2 * Float.pi * 440 / 96000
        for block in 0..<100 {
            output += resampler.convert((0..<960).flatMap { index -> [Float] in
                let value = sin(Float(block * 960 + index) * step) * 0.5
                return [value, -value]
            }, from: 96000)
        }
        #expect(abs(output.count / 2 - 48000) < 200)
        let middle = output[20000..<80000]
        #expect(abs((middle.max() ?? 0) - 0.5) < 0.01)
        #expect(stride(from: 20000, to: 80000, by: 2).allSatisfy { abs(output[$0] + output[$0 + 1]) < 0.001 })
    }

    @Test func findsTheAddressInADevicesUID() {
        #expect(BluetoothAddress.of(deviceUID: "00-11-22-AA-BB-CC:output") == "00-11-22-AA-BB-CC")
        #expect(BluetoothAddress.of(deviceUID: "00-11-22-aa-bb-cc-tacl") == "00-11-22-AA-BB-CC")
        #expect(BluetoothAddress.of(deviceUID: "BuiltInSpeakerDevice") == nil)
        #expect(BluetoothAddress.of(deviceUID: "00-11-22-AA-BB-ZZ:output") == nil)
        #expect(BluetoothAddress.of(deviceUID: "00-11-22-AA-BB-CCD:output") == nil)
    }

    /// With a sink, the mix goes there and the output device stays silent.
    @Test func mixerSendsToTheSink() {
        final class Sink: SystemAudioSink, @unchecked Sendable {
            var samples: [Float] = []
            func begin(sampleRate: Double) {}
            func end() {}
            func push(left: UnsafePointer<Float>, leftStride: Int, right: UnsafePointer<Float>, rightStride: Int, count: Int) {
                for index in 0..<count { samples += [left[index * leftStride], right[index * rightStride]] }
            }
        }
        let sink = Sink()
        let mixer = AppMixer(gains: [AppGain(0.5), AppGain(1)], levels: Levels(), sampleRate: 48000, sink: sink)
        func list(_ buffers: Int, _ value: Float, channels: UInt32 = 2) -> UnsafeMutableAudioBufferListPointer {
            let list = AudioBufferList.allocate(maximumBuffers: buffers)
            for index in 0..<buffers {
                let data = UnsafeMutablePointer<Float>.allocate(capacity: 8)
                data.initialize(repeating: value, count: 8)
                list[index] = AudioBuffer(mNumberChannels: channels, mDataByteSize: channels * 16, mData: data)
            }
            return list
        }
        let input = list(2, 0.2), output = list(1, 0), mono = list(1, 0, channels: 1)
        defer {
            for list in [input, output, mono] {
                list.forEach { $0.mData?.deallocate() }
                free(list.unsafeMutablePointer)
            }
        }
        mixer.render(input: input, output: output)
        #expect(sink.samples.count == 8)
        #expect(sink.samples.allSatisfy { abs($0 - 0.3) < 0.0001 })
        let played = UnsafeBufferPointer(start: output[0].mData!.assumingMemoryBound(to: Float.self), count: 8)
        #expect(played.allSatisfy { $0 == 0 })
        // In stereo even if the output has one channel.
        sink.samples = []
        for tap in input {
            let samples = tap.mData!.assumingMemoryBound(to: Float.self)
            for frame in 0..<4 { samples[frame * 2 + 1] = -0.2 }
        }
        mixer.render(input: input, output: mono)
        #expect(sink.samples.count == 8)
        #expect(sink.samples.enumerated().allSatisfy { abs($1 - ($0 % 2 == 0 ? 0.3 : -0.3)) < 0.0001 })
    }

    @Test func separatesMessagesThatArriveTogether() {
        // SET_CONFIGURATION accepted, then a delay report of 150 ms, then START accepted.
        let messages = AVDTP.messages(in: [0x52, 0x03, 0x10, 0x0D, 100, 0x05, 0xDC, 0x62, 0x07])
        #expect(messages.map(\.label) == [5, 1, 6])
        #expect(messages.map(\.signal) == [3, 13, 7])
        #expect(messages[0].body.isEmpty)
        #expect(AVDTP.delay(in: messages[1].body) == 150)
        // Capabilities run to the end; a cut-off or fragmented message does no harm.
        #expect(AVDTP.messages(in: [0x12, 0x02, 1, 0, 7, 0]).map(\.body) == [[1, 0, 7, 0]])
        #expect(AVDTP.messages(in: [0x10, 0x0D, 100]).map(\.body) == [[100]])
        #expect(AVDTP.messages(in: [0x14, 0x02, 1]).isEmpty)
        #expect(AVDTP.messages(in: []).isEmpty)
        // A refusal of something else, as some headphones send first, then the answer.
        let refused = AVDTP.messages(in: [0x33, 0x02, 0x12, 0x32, 0x01, 0x04, 0x08])
        #expect(refused.map(\.kind) == [.reject, .accept])
        #expect(refused.map(\.body) == [[0x12], [0x04, 0x08]])
        // A refused configuration also tells the part it is about.
        #expect(AVDTP.messages(in: [0x43, 0x03, 7, 0x29, 0x62, 0x07]).map(\.body) == [[7, 0x29], []])
    }

    @Test func readsDelayReports() {
        let codec: [UInt8] = [1, 0, 7, 3, 0, 0xFF, 0x7D]
        #expect(!AVDTP.reportsDelay(in: codec))
        #expect(AVDTP.reportsDelay(in: codec + [8, 0]))
        #expect(!AVDTP.reportsDelay(in: [7, 2, 8, 0]))  // an 8 inside another part
        #expect(AVDTP.delay(in: [100, 0x09, 0x60]) == 240)  // as FreeClip 2 reported with AAC
        #expect(AVDTP.delay(in: [100, 9]) == nil)
    }

    /// Messages from OpenFreebuds' tests, and one recorded from FreeClip 2 (another setting).
    @Test func lowLatencyMessages() {
        #expect(HuaweiSettings.readLowLatency == [0x5A, 0, 5, 0, 0x2B, 0x6C, 2, 0, 0xB8, 0x20])
        #expect(HuaweiSettings.setLowLatency(true) == [0x5A, 0, 6, 0, 0x2B, 0x6C, 1, 1, 1, 0xA4, 0x11])
        let other: [UInt8] = [0x5A, 0, 9, 0, 0x2B, 0xA3, 1, 1, 1, 2, 1, 0, 0xA6, 0x02]
        let off: [UInt8] = [0x5A, 0, 6, 0, 0x2B, 0x6C, 2, 1, 0, 0xED, 0x60]
        #expect(HuaweiSettings.lowLatency(in: off) == false)
        #expect(HuaweiSettings.lowLatency(in: [1, 0x5A] + other + off) == false)
        #expect(HuaweiSettings.lowLatency(in: other) == nil)
        #expect(HuaweiSettings.lowLatency(in: off.dropLast()) == nil)
        var damaged = off
        damaged[8] = 1
        #expect(HuaweiSettings.lowLatency(in: damaged) == nil)
    }
}

/// Reads the part of L2HC the encoder writes, from the format's description.
private struct L2HCDecoder {
    private static let edges = [0, 1, 2, 4, 6, 10, 14, 18, 26, 34, 42, 50, 62, 74, 86, 98, 112, 128, 144, 160, 176, 196, 216,
                                236, 256, 280, 304, 328, 352, 384, 416, 448, 480]
    private static let window: [Double] = {
        func ramp(_ x: Double, _ start: Double, _ length: Double) -> Double { pow(sin(.pi / 2 * min(max((x - start) / length, 0), 1)), 2) }
        let w = (0..<960).map { index in
            let x = Double(index) + 0.5
            return (0.5 * ramp(x, 144, 58) + 0.5 * ramp(x, 202, 72)) * (1 - 0.5 * ramp(x, 682, 84) - 0.5 * ramp(x, 702, 50))
        }
        return w.indices.map { index in
            let i = index % 480
            return w[index] / (w[i] * w[959 - i] + w[480 + i] * w[479 - i]).squareRoot()
        }
    }()
    /// One turn in 1920 steps.
    private static let cosines = (0..<3840).map { cos(Double($0) * .pi / 1920) }
    private var tail = [Double](repeating: 0, count: 960)

    /// Left and right values by frequency; nil if the frame is wrong.
    static func values(in frame: [UInt8]) -> [[Double]]? {
        var position = 0
        func read(_ count: Int) -> Int {
            var value = 0
            for _ in 0..<count {
                value = value << 1 | (position < frame.count * 8 ? Int(frame[position / 8] >> (7 - position % 8) & 1) : 0)
                position += 1
            }
            return value
        }
        guard read(8) == 0x2E << 1 else { return nil }
        let isMidSide = read(1) == 1, gain = read(5), eighths = read(3)
        guard read(3) == 4, read(1) == 0 else { return nil }
        let bands = edges.indices.dropLast(), widths = bands.map { edges[$0 + 1] - edges[$0] }
        var depths: [[Int]] = [], steps: [[Int]] = []
        for _ in 0..<2 {
            var depth = bands.map { _ in max(read(5) - gain, 0) }, step = bands.map { _ in gain - 8 }
            var coarser = bands.reduce(0) { $0 + (depth[$1] > 0 ? widths[$1] : 0) } * eighths / 8
            for band in bands.reversed() where coarser > 0 && depth[band] > 0 {
                depth[band] -= 1
                step[band] += 1
                coarser -= widths[band]
            }
            depths.append(depth)
            steps.append(step)
        }
        guard read(12) == 3 << 6 | 3, !depths.joined().contains(2) else { return nil }
        var values: [[Double]] = []
        for (depth, step) in zip(depths, steps) {
            var sizes = [Int](repeating: 0, count: 480)
            for band in bands where depth[band] >= 3 { for k in edges[band]..<edges[band + 1] { sizes[k] = read(3) << (depth[band] - 3) } }
            for band in bands where depth[band] > 3 { for k in edges[band]..<edges[band + 1] { sizes[k] |= read(depth[band] - 3) } }
            for band in bands where depth[band] == 1 { for k in edges[band]..<edges[band + 1] { sizes[k] = read(1) } }
            values.append(bands.flatMap { band in
                (edges[band]..<edges[band + 1]).map { k in
                    sizes[k] == 0 ? 0 : (read(1) == 1 ? 1 : -1) * Double(sizes[k]) * pow(2, Double(step[band]))
                }
            })
        }
        guard position <= frame.count * 8 else { return nil }
        while position < frame.count * 8 { guard read(1) == 0 else { return nil } }
        guard isMidSide else { return values }
        return [zip(values[0], values[1]).map(+), zip(values[0], values[1]).map(-)]
    }

    /// The next 480 samples of both sides.
    mutating func decode(_ frame: [UInt8]) -> [Double]? {
        guard let values = Self.values(in: frame) else { return nil }
        var pcm = [Double](repeating: 0, count: 960)
        for side in 0..<2 {
            var wave = [Double](repeating: 0, count: 960)
            for (k, value) in values[side].enumerated() where value != 0 {
                for n in 0..<960 { wave[n] += value * Self.cosines[(2 * n + 481) * (2 * k + 1) % 3840] }
            }
            for n in 0..<480 {
                pcm[2 * n + side] = (tail[2 * n + side] + wave[n] * Self.window[959 - n]) * 2 / 8_388_608
                tail[2 * n + side] = wave[480 + n] * Self.window[479 - n]
            }
        }
        return pcm
    }
}
