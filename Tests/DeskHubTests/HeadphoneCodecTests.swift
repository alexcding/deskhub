import AptXEncoder
import AVFAudio
import ClassicBluetooth
import Foundation
import Synchronization
import Testing
@testable import DeskHub

/// Bytes as the log writes them.
private func bytes(_ hex: String) -> [UInt8] { hex.split(separator: " ").map { UInt8($0, radix: 16)! } }

/// What headphones tell of their codecs; FreeClip 2's as read from them.
private enum Told {
    static let freeClip = ["00 00 3f ff 02 23", "00 02 80 01 8c 82 ee 00", "00 ff 7d 02 00 00 37 4c 02 14 01 60"]
    /// By the codec for it.
    static let codec = [
        "l2hc": freeClip[2],
        "ldac": "00 ff 2d 01 00 00 aa 00 3c 07",
        "aptx-hd": "00 ff d7 00 00 00 24 00 32 00 00 00 00",
        "aptx": "00 ff 4f 00 00 00 01 00 32",
        "aac-320": "00 02 80 01 8c 84 e2 00",
        "sbc-xq": "00 00 3f ff 02 35",
    ]
}

/// Unlike the real ones: two blocks make two packets, which tell their number and bitrate.
private final class MadeUpEncoder: HeadphoneEncoder {
    let blockSize = 256
    private(set) var bitrate = 0
    private var blocks = 0

    func encode(_ pcm: UnsafePointer<Float>, kbps: Int) -> [[UInt8]]? {
        blocks += 1
        bitrate = kbps
        let number = UInt8(blocks / 2)
        return blocks.isMultiple(of: 2) ? [[number, 1, UInt8(kbps / 10)], [number, 2]] : []
    }

    func reset() { blocks = 0 }
}

/// One test at a time: the SBC encoder keeps its state in global variables.
@Suite("Headphone codecs", .serialized)
struct HeadphoneCodecTests {
    private func codec(_ id: String) throws -> any HeadphoneCodec {
        try #require(HeadphoneCodecs.all.first { $0.id == id })
    }

    private func encoder(_ id: String, rate: Double = 48000, mtu: Int = 895) throws -> (any HeadphoneEncoder)? {
        let codec = try codec(id), told = bytes(try #require(Told.codec[id]))
        return codec.makeEncoder(for: try #require(codec.stream(for: told, rate: rate)), mtu: mtu)
    }

    /// The packets a second of sound makes: a tone of 1000 Hz at half volume on the left, 1500 Hz at a
    /// quarter on the right.
    private func play(to encoder: any HeadphoneEncoder, rate: Double = 48000, kbps: Int) -> [[UInt8]] {
        stride(from: 0, to: Int(rate), by: encoder.blockSize).flatMap { start -> [[UInt8]] in
            let pcm = (start..<(start + encoder.blockSize)).flatMap { index -> [Float] in
                let time = 2 * Double.pi * Double(index) / rate
                return [Float(sin(1000 * time) / 2), Float(sin(1500 * time) / 4)]
            }
            return encoder.encode(pcm, kbps: kbps) ?? []
        }
    }

    private func expectTones(left: [Double], right: [Double]) {
        for (sound, tone, volume) in [(left, 1000.0, 0.5), (right, 1500.0, 0.25)] {
            let middle = sound.dropFirst(9600).prefix(24000)  // whole periods
            #expect(middle.count == 24000)
            var x = 0.0, y = 0.0, power = 0.0
            for (index, sample) in middle.enumerated() {
                let phase = 2 * Double.pi * tone * Double(index) / 48000
                x += sample * sin(phase)
                y += sample * cos(phase)
                power += sample * sample
            }
            let count = Double(middle.count), level = 2 * (x * x + y * y).squareRoot() / count
            #expect(abs(level - volume) < 0.005)
            #expect(power / count - level * level / 2 < 1e-5)  // and nothing else
        }
    }

    // MARK: Choosing

    @Test func everyCodecIsUsable() {
        let codecs = HeadphoneCodecs.all
        #expect(Set(codecs.map(\.id)).count == codecs.count && Set(codecs.map(\.name)).count == codecs.count)
        for codec in codecs {
            #expect(!codec.qualities.isEmpty)
            #expect(Set(codec.qualities.map(\.id)).count == codec.qualities.count)
            for quality in codec.qualities {
                #expect(quality.steps == quality.steps.sorted(by: >) && quality.steps.contains(quality.start))
            }
        }
    }

    /// The Mac's own rate is kept if they have it.
    @Test(arguments: [
        ("l2hc", 44100, "00 ff 7d 02 00 00 37 4c 02 04 01 60", 48000, 24),
        ("ldac", 48000, "00 ff 2d 01 00 00 aa 00 10 01", 48000, 24),
        ("ldac", 96000, "00 ff 2d 01 00 00 aa 00 04 01", 96000, 24),
        ("ldac", 192000, "00 ff 2d 01 00 00 aa 00 10 01", 48000, 24),
        ("aptx-hd", 44100, "00 ff d7 00 00 00 24 00 22 00 00 00 00", 44100, 24),
        ("aptx", 48000, "00 ff 4f 00 00 00 01 00 12", 48000, 16),
        ("aac-320", 48000, "00 02 80 00 84 84 e2 00", 48000, nil),
        ("aac-320", 44100, "00 02 80 01 04 84 e2 00", 44100, nil),
        ("sbc-xq", 96000, "00 00 14 15 02 26", 48000, 16),
    ] as [(String, Double, String, Double, Int?)])
    func asksForAFormatTheyHave(id: String, rate: Double, configuration: String, streamRate: Double, bitDepth: Int?) throws {
        let told = bytes(try #require(Told.codec[id]))
        #expect(try codec(id).stream(for: told, rate: rate)
            == CodecStream(configuration: bytes(configuration), sampleRate: streamRate, bitDepth: bitDepth))
    }

    @Test(arguments: [
        ("l2hc", "00 ff 7d 02 00 00 36 4c 01 04 01 f0"),  // the older one
        ("l2hc", "00 ff 7d 02 00 00 37 4c 02 10 01 60"),  // 96 kHz only
        ("ldac", "00 ff 2d 01 00 00 aa 00 3c 06"),        // no stereo
        ("ldac", "00 ff 2d 01 00 00 aa"),                 // cut off
        ("aptx", "00 ff 4f 00 00 00 01 00 31"),           // mono only
        ("aptx-hd", "00 ff 4f 00 00 00 01 00 32"),        // plain aptX
        ("aac-320", "00 02 80 01 8c 82 ee 00"),           // 192 kbps at most
        ("aac-320", "00 02 80 01 8c 04 e2 00"),           // one fixed bitrate only
        ("sbc-xq", "00 00 3b ff 02 35"),                  // no dual channel
        ("sbc-xq", "00 00 3f ff 02 1c"),                  // too low a bitrate to gain anything
    ])
    func refusesWhatItCannotPlay(id: String, told: String) throws {
        #expect(try codec(id).stream(for: bytes(told), rate: 48000) == nil)
    }

    @Test func offersWhatAPairMayHave() {
        func offered(_ name: String, maker: Int? = nil, told: [String]? = nil) -> [String] {
            let traits = HeadphoneTraits(name: name, maker: maker, capabilities: told?.map(bytes))
            return HeadphoneCodecs.all.filter { $0.isOffered(for: traits) }.map(\.id)
        }
        let all = HeadphoneCodecs.all.map(\.id)
        #expect(offered("Some Buds") == all.filter { $0 != "l2hc" })
        #expect(offered("HUAWEI FreeClip 2") == all)
        #expect(offered("My earbuds", maker: 0x027D) == all)
        #expect(offered("AirPods Pro", maker: 0x004C) == [])
        // Once they have told: what they have. Huawei's don't list L2HC.
        #expect(offered("Some Buds", told: [Told.codec["sbc-xq"]!, Told.codec["ldac"]!]) == ["ldac", "sbc-xq"])
        #expect(offered("HUAWEI FreeClip 2", told: Array(Told.freeClip.prefix(2))) == ["l2hc", "sbc-xq"])
    }

    // MARK: Encoding

    /// Each packet takes one trip over the air, has whole frames, and tells the right number and time.
    @Test(arguments: [
        ("ldac", 48000, 990, 256, 673), ("ldac", 48000, 660, 384, 673), ("ldac", 48000, 492, 512, 669),
        ("ldac", 48000, 396, 640, 673), ("ldac", 48000, 330, 768, 673), ("ldac", 96000, 990, 512, 673),
        ("aptx-hd", 48000, 576, 416, 636), ("sbc-xq", 48000, 492, 512, 669), ("sbc-xq", 48000, 396, 640, 673),
        ("sbc-xq", 48000, 324, 768, 661),
    ] as [(String, Double, Int, Int, Int)])
    func packetsAreFullAndInOrder(id: String, rate: Double, kbps: Int, samples: Int, size: Int) throws {
        let encoder = try #require(try encoder(id, rate: rate))
        let packets = play(to: encoder, rate: rate, kbps: kbps)
        #expect(size <= HeadphoneCodecs.largestPacket && packets.allSatisfy { $0.count == size })
        #expect(abs(packets.count - Int(rate) / samples) <= 1)
        #expect(encoder.bitrate == kbps)
        for (number, packet) in packets.enumerated() {
            let time = number * samples
            #expect(Array(packet[..<12]) == [0x80, 0x60, 0, UInt8(number)] + [24, 16, 8, 0].map { UInt8(time >> $0 & 0xFF) } + [0, 0, 0, 1])
            guard let start: UInt8 = ["ldac": 0xAA, "sbc-xq": 0x9C][id] else { continue }
            let frames = Int(packet[12])
            #expect(frames * (rate > 48000 ? 256 : 128) == samples)
            #expect(stride(from: 13, to: size, by: (size - 13) / frames).allSatisfy { packet[$0] == start })
        }
    }

    /// The bitrate goes down in the middle without a packet lost or cut.
    @Test(arguments: ["ldac", "sbc-xq"])
    func bitrateChangesWhilePlaying(id: String) throws {
        let encoder = try #require(try encoder(id)), steps = try codec(id).qualities[0].steps
        let packets = (steps + steps).flatMap { play(to: encoder, kbps: $0) }
        #expect(packets.enumerated().allSatisfy { Int($1[2]) << 8 | Int($1[3]) == $0 })
        #expect(Set(packets.map { $0[12] }) == (id == "ldac" ? [2, 3, 4, 5, 6] : [4, 5, 6]))
        #expect(packets.map { Int($0[12]) }.reduce(0, +) * 128 > (2 * steps.count) * 48000 - 1024)
    }

    /// FreeClip 2 take less than the most SBC can do.
    @Test func sbcStaysWithinWhatTheyTake() throws {
        let stream = try #require(SBCCodec().stream(for: bytes(Told.freeClip[0]), rate: 48000))
        #expect(stream.configuration == bytes("00 00 14 15 02 23"))
        let encoder = try #require(SBCCodec().makeEncoder(for: stream, mtu: 895))
        #expect(play(to: encoder, kbps: 492).allSatisfy { $0[15] == 0x23 && $0.count == 621 })
        #expect(encoder.bitrate == 456)
    }

    /// Of the sound, all but the numbers and times in the packets' headers.
    @Test(arguments: HeadphoneCodecs.all.map(\.id))
    func startsAnewAfterAPause(id: String) throws {
        let encoder = try #require(try encoder(id)), kbps = try codec(id).qualities[0].start
        func sound() -> [[UInt8]] { play(to: encoder, kbps: kbps).map { Array($0.dropFirst(id == "aptx" ? 0 : 12)) } }
        let first = sound()
        #expect(!first.isEmpty)
        _ = encoder.encode([Float](repeating: 0.1, count: encoder.blockSize * 2), kbps: kbps)
        encoder.reset()
        #expect(sound() == first)
    }

    @Test(arguments: [true, false])
    func aptXSoundsAsItWent(isHD: Bool) throws {
        let encoder = try #require(AptXBlockEncoder(isHD: isHD, sampleRate: 48000, mtu: 895))
        let decoder = try #require(aptx_init(isHD ? 1 : 0))
        defer { aptx_finish(decoder) }
        var left: [Double] = [], right: [Double] = []
        for packet in play(to: encoder, kbps: 0) {
            #expect(packet.count == (isHD ? 636 : 672))
            let words = Array(packet.dropFirst(isHD ? 12 : 0))
            var pcm = [UInt8](repeating: 0, count: encoder.blockSize * 6), written = 0
            try #require(aptx_decode(decoder, words, words.count, &pcm, pcm.count, &written) == words.count)
            let samples = stride(from: 0, to: written, by: 3).map { index in
                Double(Int32(pcm[index]) << 8 | Int32(pcm[index + 1]) << 16 | Int32(bitPattern: UInt32(pcm[index + 2]) << 24)) / 2_147_483_648
            }
            for index in stride(from: 0, to: samples.count, by: 2) {
                left.append(samples[index])
                right.append(samples[index + 1])
            }
        }
        expectTones(left: left, right: right)
    }

    @Test func aacSoundsAsItWent() throws {
        let packets = play(to: try #require(AACBlockEncoder(sampleRate: 48000, mtu: 895)), kbps: 320)
        let aac = try #require(AVAudioFormat(settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2]))
        let pcm = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let input = AVAudioCompressedBuffer(format: aac, packetCapacity: UInt32(packets.count), maximumPacketSize: 1536)
        for (number, packet) in packets.enumerated() {
            #expect(packet.count - 12 <= 853 && packet[1] == 0xE0 && packet[3] == UInt8(number))  // 320 kbps
            #expect(Array(packet[12..<21]) == bytes("47 fc 00 00 b0 8c 80 03 00"))
            // The sound's length: all bytes up to the first below 255.
            let end = try #require(packet[21...].firstIndex { $0 < 255 })
            let sound = Array(packet[(end + 1)...])
            #expect(sound.count == packet[21...end].reduce(0) { $0 + Int($1) })
            input.data.advanced(by: Int(input.byteLength)).copyMemory(from: sound, byteCount: sound.count)
            input.packetDescriptions?[number] = AudioStreamPacketDescription(
                mStartOffset: Int64(input.byteLength), mVariableFramesInPacket: 0, mDataByteSize: UInt32(sound.count))
            input.byteLength += UInt32(sound.count)
            input.packetCount += 1
        }
        let output = try #require(AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 40000))
        let converter = try #require(AVAudioConverter(from: aac, to: pcm))
        #expect(converter.convert(to: output, error: nil) { _, status in
            status.pointee = .haveData
            return input
        } == .haveData)
        let channels = try #require(output.floatChannelData)
        func sound(_ channel: Int) -> [Double] { UnsafeBufferPointer(start: channels[channel], count: 40000).map(Double.init) }
        expectTones(left: sound(0), right: sound(1))
    }

    /// Of SBC frames that ffmpeg decoded as they should be.
    @Test func sbcEncodesAsWhenItWasChecked() throws {
        let encoder = try #require(try encoder("sbc-xq"))
        var seed: UInt32 = 23
        var hash: UInt64 = 0
        for block in 0..<2000 {
            let noise = (0..<256).map { _ -> Float in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return Float(Int32(bitPattern: seed)) / 4_294_967_296
            }
            for byte in (encoder.encode(noise, kbps: [492, 396, 324][block / 100 % 3]) ?? []).joined() {
                hash = (hash << 5 | hash >> 59) ^ UInt64(byte)
            }
        }
        #expect(hash == 0x233D_BB21_59C3_6ACF)
    }

    /// libldac needs 679 bytes.
    @Test func ldacRefusesSmallPackets() throws {
        #expect(try encoder("ldac", mtu: 600) == nil)
    }

    // MARK: Sending

    /// A sender with the far end of its socket, where each read gets one packet as bluetoothd's do.
    private func withSender(_ encoder: any HeadphoneEncoder, rate: Double, quality: CodecQuality,
                            _ body: (HeadphoneSender, _ receive: () -> [UInt8]) -> Void) throws {
        var fds: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer { close(fds[1]) }
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fds[1], SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        let socket = L2CAPSocket(fd: fds[0], outMTU: 895)
        defer { socket.close() }
        let sender = HeadphoneSender(socket: socket, encoder: encoder, sampleRate: rate, quality: quality)
        defer { sender.stop() }
        sender.setOpen(true)
        body(sender) {
            var bytes = [UInt8](repeating: 0, count: 895)
            let count = recv(fds[1], &bytes, bytes.count, 0)
            return Array(bytes.prefix(max(0, count)))
        }
    }

    /// The sender follows the encoder's rate, block size, packets and bitrates.
    @MainActor @Test func sendsWhatAnyCodecMakes() throws {
        try withSender(MadeUpEncoder(), rate: 96000, quality: .fixed(990)) { sender, receive in
            sender.begin(sampleRate: 96000)
            let silence = [Float](repeating: 0, count: 1024)
            sender.push(left: silence, leftStride: 1, right: silence, rightStride: 1, count: 1024)
            #expect((0..<4).map { _ in receive() } == [[1, 1, 99], [1, 2], [2, 1, 99], [2, 2]])
            #expect(sender.kbps.load(ordering: .relaxed) == 990)
            sender.setQuality(.fixed(330))
            sender.push(left: silence, leftStride: 1, right: silence, rightStride: 1, count: 512)
            #expect((0..<2).map { _ in receive() } == [[3, 1, 33], [3, 2]])
        }
    }

    /// Too loud, or not even numbers: no codec may stumble over it.
    @MainActor @Test(arguments: HeadphoneCodecs.all.map(\.id))
    func brokenSoundDoesNoHarm(id: String) throws {
        let encoder = try #require(try encoder(id))
        try withSender(encoder, rate: 48000, quality: try codec(id).qualities[0]) { sender, receive in
            sender.begin(sampleRate: 48000)
            let sound = (0..<4096).map { [Float.nan, .infinity, -.infinity, 7, -1e30, 0.5][$0 % 6] }
            sender.push(left: sound, leftStride: 1, right: sound, rightStride: 1, count: sound.count)
            #expect(!receive().isEmpty && !receive().isEmpty)
            #expect(sender.dropped.load(ordering: .relaxed) == 0)
        }
    }

    // MARK: Following the link

    @Test func ladderGoesDownStepByStepAndBackUp() {
        // Blocks of 256 at 96 kHz: busy is 12 waiting, a step gets 75 to help, 3000 clear ones to go up.
        var ladder = BitrateLadder(.auto([990, 660, 330]), sampleRate: 96000)
        func run(_ waiting: Int, _ blocks: Int) {
            for _ in 0..<blocks { ladder.observe(waiting: waiting * 256, after: 256) }
        }
        run(11, 1000)
        #expect(ladder.kbps == 990)
        run(12, 1)
        #expect(ladder.kbps == 660)
        run(12, 74)
        #expect(ladder.kbps == 660)
        run(12, 1)
        #expect(ladder.kbps == 330)
        run(12, 1000)
        #expect(ladder.kbps == 330)
        run(0, 3000)
        #expect(ladder.kbps == 660)
        run(0, 3000)
        #expect(ladder.kbps == 990)
    }

    /// LDAC's highest bitrate has to show that the link has room for it.
    @Test func ladderBeginsWhereItIsTold() {
        var ladder = BitrateLadder(LDACCodec().qualities[0], sampleRate: 48000)
        #expect(ladder.kbps == 660)
        ladder.observe(waiting: 0, after: 8 * 48000)
        #expect(ladder.kbps == 990)
        ladder.observe(waiting: 1440, after: 384)
        #expect(ladder.kbps == 660)
        ladder = BitrateLadder(LDACCodec().qualities[0], sampleRate: 48000)
        ladder.observe(waiting: 1440, after: 384)
        #expect(ladder.kbps == 492)
    }

    @Test func aFixedBitrateStays() {
        var ladder = BitrateLadder(.fixed(528), sampleRate: 48000)
        for _ in 0..<100 { ladder.observe(waiting: 4800, after: 480) }
        #expect(ladder.kbps == 528)
    }
}
