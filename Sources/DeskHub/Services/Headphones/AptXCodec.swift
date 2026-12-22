import AptXEncoder
import Foundation

/// aptX (16-bit) and aptX HD (24-bit) at 48 or 44.1 kHz. Each has one bitrate, whatever the sound.
struct AptXCodec: HeadphoneCodec {
    let isHD: Bool
    var id: String { isHD ? "aptx-hd" : "aptx" }
    var name: String { isHD ? "aptX HD" : "aptX" }
    var qualities: [CodecQuality] { [.fixed(isHD ? 576 : 384)] }

    /// Audio, vendor codec, then APT (0x004F) with aptX (0x0001), or Qualcomm (0x00D7) with aptX HD
    /// (0x0024).
    private var identifier: [UInt8] {
        isHD ? [0x00, 0xFF, 0xD7, 0x00, 0x00, 0x00, 0x24, 0x00] : [0x00, 0xFF, 0x4F, 0x00, 0x00, 0x00, 0x01, 0x00]
    }
    private static let rates = [RateBit(0x10, 48000), RateBit(0x20, 44100)]
    private static let stereo: UInt8 = 0x02

    func stream(for codec: [UInt8], rate: Double) -> CodecStream? {
        guard codec.count >= 9, codec.starts(with: identifier), codec[8] & Self.stereo != 0,
              let chosen = Self.rates.choose(from: codec[8], for: rate) else { return nil }
        // HD's ends with four reserved bytes.
        return CodecStream(configuration: identifier + [chosen.bit | Self.stereo] + (isHD ? [0, 0, 0, 0] : []),
                           sampleRate: chosen.rate, bitDepth: isHD ? 24 : 16)
    }

    func makeEncoder(for stream: CodecStream, mtu: Int) -> (any HeadphoneEncoder)? {
        AptXBlockEncoder(isHD: isHD, sampleRate: stream.sampleRate, mtu: mtu)
    }
}

/// A block fills one packet. Every 4 samples take a word of 4 bytes, or 6 with HD; only HD's packets
/// have a header.
final class AptXBlockEncoder: HeadphoneEncoder {
    let blockSize: Int
    let bitrate: Int
    private let encoder: OpaquePointer
    private let isHD: Bool
    private var header = PacketHeader()
    private var input: [UInt8]
    private var output: [UInt8]

    init?(isHD: Bool, sampleRate: Double, mtu: Int) {
        guard let encoder = aptx_init(isHD ? 1 : 0) else { return nil }
        self.encoder = encoder
        self.isHD = isHD
        let size = isHD ? 6 : 4
        // Every eighth word is marked, which decoders go by: a multiple of 8 keeps them in step when a
        // packet is lost.
        let count = (min(mtu, HeadphoneCodecs.largestPacket) - (isHD ? PacketHeader.size : 0)) / size / 8 * 8
        blockSize = count * 4
        bitrate = Int(sampleRate) / 4 * size * 8 / 1000
        input = [UInt8](repeating: 0, count: blockSize * 6)
        output = [UInt8](repeating: 0, count: count * size)
    }

    deinit { aptx_finish(encoder) }

    func encode(_ pcm: UnsafePointer<Float>, kbps: Int) -> [[UInt8]]? {
        defer { header.advance(by: blockSize) }
        // Packed 24-bit samples, low byte first.
        for index in 0..<(blockSize * 2) {
            let sample = Int32((pcm[index] * 8_388_607).rounded())
            input[index * 3] = UInt8(truncatingIfNeeded: sample)
            input[index * 3 + 1] = UInt8(truncatingIfNeeded: sample >> 8)
            input[index * 3 + 2] = UInt8(truncatingIfNeeded: sample >> 16)
        }
        var written = 0
        guard aptx_encode(encoder, input, input.count, &output, output.count, &written) == input.count,
              written == output.count else { return nil }
        return [isHD ? header.next() + output : output]
    }

    func reset() { aptx_reset(encoder) }
}
