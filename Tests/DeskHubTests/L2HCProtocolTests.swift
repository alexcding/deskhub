import CoreAudio
import ClassicBluetooth
import Foundation
import L2HCEncoder
import Synchronization
import Testing
@testable import DeskHub

@Suite("L2HC protocol")
struct L2HCProtocolTests {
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
        let listed = AVDTP.freeSinks(in: [0x04, 0x08, 0x24, 0x08])
        #expect(listed == [1, 9])
        #expect(L2HCCodec().unlistedEndpoints(listed: listed) == [25])
        #expect(L2HCCodec().unlistedEndpoints(listed: [2, 10]) == [26])
        #expect(L2HCCodec().unlistedEndpoints(listed: []) == [])
    }

    @Test func skipsEndpointsInUseAndSources() {
        #expect(AVDTP.freeSinks(in: [0x06, 0x08, 0x24, 0x00, 0x28]) == [])
    }

    @Test func choosesThe48kHzConfiguration() throws {
        let codec = try #require(AVDTP.mediaCodec(in: [1, 0, 7, 12, 0, 0xFF, 0x7D, 2, 0, 0, 0x37, 0x4C, 2, 0x14, 1, 0x60]))
        let stream = L2HCCodec().stream(for: codec)
        #expect(stream?.sampleRate == 48000)
        #expect(stream?.configuration == [0, 0xFF, 0x7D, 2, 0, 0, 0x37, 0x4C, 2, 4, 1, 0x60])
    }

    @Test(arguments: [
        [0, 2, 0x80, 1, 0x8C, 0x82, 0xEE, 0],                        // AAC
        [0, 0xFF, 0x7D, 2, 0, 0, 0x36, 0x4C, 1, 4, 1, 0xF0],          // the older L2HC
        [0, 0xFF, 0x7D, 2, 0, 0, 0x37, 0x4C, 2, 0x10, 1, 0x60],       // 96 kHz only
    ] as [[UInt8]])
    func refusesOtherCodecs(codec: [UInt8]) {
        #expect(L2HCCodec().stream(for: codec) == nil)
    }

    @Test func truncatedCapabilitiesHaveNoCodec() {
        #expect(AVDTP.mediaCodec(in: [1, 0, 7, 12, 0, 0xFF]) == nil)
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

    /// The checksums open-l2hc publishes for its benchmark, whose pseudorandom input this repeats.
    @Test(arguments: [
        (400, 0xFFDB_7911_D6E2_D004), (660, 0x5690_E5D6_5BEE_0EED), (800, 0xDC4A_53DA_C158_705D),
        (880, 0x6694_DCD4_3FDD_4446), (1200, 0x340D_01F1_ABDD_DE50),
    ] as [(Int, UInt64)])
    func encoderMatchesItsOriginal(bytes: Int, checksum: UInt64) throws {
        let encoder = try #require(l2hc_encoder_create())
        defer { l2hc_encoder_destroy(encoder) }
        // The seed runs on through the sizes, 500 frames each.
        var seed: UInt32 = 23
        func block() -> [Float] {
            (0..<960).map { _ in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return Float(Int32(bitPattern: seed)) / 4_294_967_296
            }
        }
        for _ in 0..<(500 * [400, 660, 800, 880, 1200].firstIndex(of: bytes)!) { _ = block() }
        var frame = [UInt8](repeating: 0, count: bytes)
        var hash: UInt64 = 0
        for _ in 0..<500 {
            #expect(l2hc_encoder_encode(encoder, block(), Int32(bytes), &frame))
            for byte in frame { hash = (hash << 5 | hash >> 59) ^ UInt64(byte) }
        }
        #expect(hash == checksum)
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
        var bitrate = BitrateLadder(steps: [528, 256], blocksPerSecond: 100)
        func run(_ waiting: Int, _ frames: Int) { for _ in 0..<frames { bitrate.observe(waiting: waiting) } }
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
        var queue = SendQueue(blocksPerSecond: 100)
        var out: [UInt8] = []
        var room = 0
        func send(_ bytes: ArraySlice<UInt8>) -> Int {
            let taken = min(room, bytes.count)
            out += bytes.prefix(taken)
            room -= taken
            return taken == 0 ? -1 : taken
        }
        #expect(queue.append([[1, 2, 3], [4]]) == 0)
        #expect(queue.append([[5, 6]]) == 0)
        #expect(queue.flush(send) == 0)
        room = 2
        #expect(queue.flush(send) == 0)
        room = 3
        #expect(queue.flush(send) == 1)
        #expect(out == [1, 2, 3, 4, 5])
        // Too many waiting: the oldest go, except the one already begun.
        for value in UInt8(10)..<25 { #expect(queue.append([[value]]) == 0) }
        #expect(queue.append([[25]]) == 11)
        #expect(queue.count == 6)
        room = 100
        #expect(queue.flush(send) == 6)
        #expect(out == [1, 2, 3, 4, 5, 6, 21, 22, 23, 24, 25])
        // Stopping keeps only what has begun.
        _ = queue.append([[20, 21]])
        _ = queue.append([[22]])
        room = 1
        _ = queue.flush(send)
        queue.clear()
        #expect(queue.count == 1)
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
        let sender = HeadphoneSender(socket: socket, encoder: encoder, sampleRate: 48000, steps: [528, 256])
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

    @Test func recognisesHuaweiHeadphones() {
        #expect(L2HCHeadphones.address(ofDeviceUID: "00-11-22-AA-BB-CC:output") == "00-11-22-AA-BB-CC")
        #expect(L2HCHeadphones.address(ofDeviceUID: "00-11-22-aa-bb-cc-tacl") == "00-11-22-AA-BB-CC")
        #expect(L2HCHeadphones.address(ofDeviceUID: "BuiltInSpeakerDevice") == nil)
        #expect(L2HCHeadphones.address(ofDeviceUID: "00-11-22-AA-BB-ZZ:output") == nil)
        #expect(L2HCHeadphones.isSupported(.make(1, "00-11-22-AA-BB-CC:output", name: "HUAWEI FreeClip 2", outputs: 2), isHuawei: { _ in false }))
        #expect(!L2HCHeadphones.isSupported(.make(1, "00-11-22-AA-BB-CC:output", name: "AirPods Pro", outputs: 2), isHuawei: { _ in false }))
        #expect(L2HCHeadphones.isSupported(.make(1, "00-11-22-AA-BB-CC:output", name: "My earbuds", outputs: 2),
                                           isHuawei: { $0 == "00-11-22-AA-BB-CC" }))
        #expect(!L2HCHeadphones.isSupported(.make(1, "usb", name: "HUAWEI USB Headset", outputs: 2), isHuawei: { _ in false }))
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
        func list(_ buffers: Int, _ value: Float) -> UnsafeMutableAudioBufferListPointer {
            let list = AudioBufferList.allocate(maximumBuffers: buffers)
            for index in 0..<buffers {
                let data = UnsafeMutablePointer<Float>.allocate(capacity: 8)
                data.initialize(repeating: value, count: 8)
                list[index] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 32, mData: data)
            }
            return list
        }
        let input = list(2, 0.2), output = list(1, 0)
        defer {
            for list in [input, output] {
                list.forEach { $0.mData?.deallocate() }
                free(list.unsafeMutablePointer)
            }
        }
        mixer.render(input: input, output: output)
        #expect(sink.samples.count == 8)
        #expect(sink.samples.allSatisfy { abs($0 - 0.3) < 0.0001 })
        let played = UnsafeBufferPointer(start: output[0].mData!.assumingMemoryBound(to: Float.self), count: 8)
        #expect(played.allSatisfy { $0 == 0 })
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
