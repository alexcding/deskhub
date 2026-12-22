import ClassicBluetooth
import CoreAudio
import Foundation
import Synchronization
import Testing
@testable import DeskHub

/// A codec unlike L2HC in everything that could be taken for granted: 96 kHz, short blocks, two
/// packets for each, more bitrates, and offered for other headphones too.
struct MadeUpCodec: HeadphoneCodec {
    let id = "made-up"
    let name = "Made Up"
    let qualities: [CodecQuality] = [.auto([990, 660, 330]), .fixed(990), .fixed(660), .fixed(330)]

    func isExpected(on device: AudioDevice, isHuawei: (_ address: String) -> Bool) -> Bool { device.outputChannels == 2 }
    func unlistedEndpoints(listed: [UInt8]) -> [UInt8] { [] }
    func stream(for capabilities: [UInt8]) -> CodecStream? {
        capabilities.first == 9 ? CodecStream(configuration: [9, 1], sampleRate: 96000) : nil
    }
    func makeEncoder(for stream: CodecStream, mtu: Int) -> (any HeadphoneEncoder)? { Encoder() }

    final class Encoder: HeadphoneEncoder {
        let blockSize = 256
        private var count: UInt8 = 0
        func encode(_ pcm: UnsafePointer<Float>, kbps: Int) -> [[UInt8]]? {
            count += 1
            return [[count, 1, UInt8(kbps / 10)], [count, 2]]
        }
        func reset() { count = 0 }
    }
}

@Suite("Headphone codecs")
@MainActor
struct HeadphoneCodecTests {
    @Test func everyCodecIsUsable() {
        let codecs = HeadphoneCodecs.all
        #expect(Set(codecs.map(\.id)).count == codecs.count)
        for codec in codecs {
            #expect(!codec.qualities.isEmpty)
            #expect(Set(codec.qualities.map(\.id)).count == codec.qualities.count)
            for quality in codec.qualities {
                #expect(!quality.steps.isEmpty && quality.steps == quality.steps.sorted(by: >))
            }
        }
    }

    @Test func ladderGoesDownStepByStepAndBackUp() {
        // 375 blocks a second: busy is 11 waiting, a step gets 75 blocks to help, 3000 clear ones to go up.
        var ladder = BitrateLadder(steps: [990, 660, 330], blocksPerSecond: 375)
        func run(_ waiting: Int, _ blocks: Int) { for _ in 0..<blocks { ladder.observe(waiting: waiting) } }
        run(10, 1000)
        #expect(ladder.kbps == 990)
        run(11, 1)
        #expect(ladder.kbps == 660)
        run(11, 74)
        #expect(ladder.kbps == 660)
        run(11, 1)
        #expect(ladder.kbps == 330)
        run(11, 1000)
        #expect(ladder.kbps == 330)
        run(0, 3000)
        #expect(ladder.kbps == 660)
        run(0, 3000)
        #expect(ladder.kbps == 990)
    }

    @Test func aFixedBitrateStays() {
        var ladder = BitrateLadder(steps: [528], blocksPerSecond: 100)
        for _ in 0..<100 { ladder.observe(waiting: 9) }
        #expect(ladder.kbps == 528)
    }

    /// The sender follows the encoder's rate, block size, packets and bitrates.
    @Test func sendsWhatAnyCodecMakes() throws {
        var fds: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer { close(fds[1]) }
        let socket = L2CAPSocket(fd: fds[0], outMTU: 895)
        defer { socket.close() }
        let codec = MadeUpCodec()
        let encoder = try #require(codec.makeEncoder(for: CodecStream(configuration: [], sampleRate: 96000), mtu: 895))
        let sender = HeadphoneSender(socket: socket, encoder: encoder, sampleRate: 96000, steps: [990])
        defer { sender.stop() }
        sender.begin(sampleRate: 96000)
        sender.setOpen(true)
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fds[1], SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        /// Each read gets one packet, as bluetoothd's do.
        func receive(_ packets: Int) -> [[UInt8]] {
            (0..<packets).map { _ in
                var bytes = [UInt8](repeating: 0, count: 895)
                let count = recv(fds[1], &bytes, bytes.count, 0)
                return Array(bytes.prefix(max(0, count)))
            }
        }
        let silence = [Float](repeating: 0, count: 512)
        sender.push(left: silence, leftStride: 1, right: silence, rightStride: 1, count: 512)
        #expect(receive(4) == [[1, 1, 99], [1, 2], [2, 1, 99], [2, 2]])
        #expect(sender.kbps.load(ordering: .relaxed) == 990)
        sender.setSteps([330])
        sender.push(left: silence, leftStride: 1, right: silence, rightStride: 1, count: 256)
        #expect(receive(2) == [[3, 1, 33], [3, 2]])
    }
}
