import Foundation
import L2HCEncoder

/// L2HC 2.0 at 24-bit 48 kHz, for Huawei headphones.
///
/// With 17 bytes of headers, a 10 ms block fits one Bluetooth packet at 2 Mbps at both bitrates:
/// 2-DH5 (679 bytes) and 2-DH3 (367). 640 and 960 kbps need more than one; to FreeClip 2 they lost
/// 8–12% and 22–27% of the blocks where 528 lost none.
struct L2HCCodec: HeadphoneCodec {
    let id = "l2hc"
    let name = "L2HC"
    let qualities: [CodecQuality] = [.auto([528, 256]), .fixed(528), .fixed(256)]

    /// Audio, vendor codec, Huawei (0x027D), L2HC 2.0 (0x4C37).
    private static let identifier: [UInt8] = [0x00, 0xFF, 0x7D, 0x02, 0x00, 0x00, 0x37, 0x4C]

    func isOffered(for headphones: HeadphoneTraits) -> Bool { headphones.isHuawei }

    let needsHuaweiHandshake = true

    /// Huawei headphones keep L2HC without listing it. They number endpoints 8 × codec +
    /// connection, L2HC being codec 3.
    func unlistedEndpoints(listed: [UInt8]) -> [UInt8] {
        listed.first.map { [24 + $0 % 8] } ?? []
    }

    /// Takes the bitrates the headphones declare as they are.
    func stream(for codec: [UInt8], rate: Double) -> CodecStream? {
        guard codec.count >= 12, codec.starts(with: Self.identifier),
              codec[8] & 0x02 != 0, codec[9] & 0x04 != 0, codec[10] & 0x01 != 0 else { return nil }
        return CodecStream(configuration: Self.identifier + [0x02, 0x04, 0x01, codec[11]], sampleRate: 48000, bitDepth: 24)
    }

    func makeEncoder(for stream: CodecStream, mtu: Int) -> (any HeadphoneEncoder)? { L2HCBlockEncoder(mtu: mtu) }
}

/// Wraps encoded blocks in the packets the headphones expect.
struct L2HCPacketizer {
    static let samplesPerFrame = 480
    static let headerSize = PacketHeader.size + 1
    private var header = PacketHeader()

    /// One frame's packets, none larger than `mtu`; after the header comes a byte that is 1 on the
    /// frame's first packet.
    mutating func packets(for frame: UnsafeBufferPointer<UInt8>, mtu: Int) -> [[UInt8]] {
        defer { skipFrame() }
        let limit = mtu - Self.headerSize
        guard limit > 0, !frame.isEmpty else { return [] }
        // Even parts, so none of them needs one more radio packet for a small rest.
        let count = (frame.count + limit - 1) / limit
        let room = (frame.count + count - 1) / count
        return stride(from: 0, to: frame.count, by: room).map { start in
            header.next() + [start == 0 ? 1 : 0] + frame[start..<min(start + room, frame.count)]
        }
    }

    /// Keeps time for a frame that wasn't sent.
    mutating func skipFrame() { header.advance(by: Self.samplesPerFrame) }
}

/// Encodes L2HC in 10 ms blocks of 48 kHz sound.
final class L2HCBlockEncoder: HeadphoneEncoder {
    let blockSize = Int(L2HC_SAMPLES)
    private(set) var bitrate = 0
    private let encoder: OpaquePointer
    private let mtu: Int
    private var packetizer = L2HCPacketizer()
    private var frame = [UInt8](repeating: 0, count: Int(L2HC_MAX_BYTES))

    init?(mtu: Int) {
        guard let encoder = l2hc_encoder_create() else { return nil }
        self.encoder = encoder
        self.mtu = mtu
    }

    deinit { l2hc_encoder_destroy(encoder) }

    func encode(_ pcm: UnsafePointer<Float>, kbps: Int) -> [[UInt8]]? {
        let length = kbps * 10 / 8
        guard l2hc_encoder_encode(encoder, pcm, Int32(length), &frame) else {
            packetizer.skipFrame()
            return nil
        }
        bitrate = kbps
        return frame.withUnsafeBufferPointer {
            packetizer.packets(for: UnsafeBufferPointer(rebasing: $0[..<length]), mtu: mtu)
        }
    }

    func reset() { l2hc_encoder_reset(encoder) }
}
