import Foundation
import SBCEncoder

/// SBC, which all headphones have, in dual channel mode: each channel gets its own share of the
/// bitrate, which allows about 500 kbps where the usual joint stereo ends at 345. Known as SBC XQ.
struct SBCCodec: HeadphoneCodec {
    let id = "sbc-xq"
    let name = "SBC XQ"
    /// The bitpools 38, 30 and 24, for which 4, 5 and 6 frames fill a Bluetooth packet.
    let qualities: [CodecQuality] = [.auto([492, 396, 324])]

    private static let rates = [RateBit(0x10, 48000), RateBit(0x20, 44100)]
    private static let dualChannel: UInt8 = 0x04
    /// 16 blocks of 8 subbands, bits given out by loudness.
    private static let format: UInt8 = 0x10 | 0x04 | 0x01
    private static let largestBitpool: UInt8 = 38
    /// With less than this, joint stereo sounds as good.
    private static let smallestUsefulBitpool: UInt8 = 30

    func stream(for codec: [UInt8], rate: Double) -> CodecStream? {
        guard codec.count >= 6, codec[0] == 0, codec[1] == 0, codec[2] & Self.dualChannel != 0,
              codec[3] & Self.format == Self.format, codec[5] >= Self.smallestUsefulBitpool,
              let chosen = Self.rates.choose(from: codec[2], for: rate) else { return nil }
        return CodecStream(configuration: [0, 0, chosen.bit | Self.dualChannel, Self.format, codec[4], min(codec[5], Self.largestBitpool)],
                           sampleRate: chosen.rate, bitDepth: 16)
    }

    func makeEncoder(for stream: CodecStream, mtu: Int) -> (any HeadphoneEncoder)? {
        SBCBlockEncoder(sampleRate: stream.sampleRate, largestBitpool: Int(stream.configuration[5]), mtu: mtu)
    }
}

/// Puts frames of 128 samples together until the next no longer fits the packet. The encoder keeps
/// the sound before a frame in global variables, so there can be only one of these at a time.
final class SBCBlockEncoder: HeadphoneEncoder {
    let blockSize = 128
    private(set) var bitrate = 0
    private let sampleRate: Double
    private let largestBitpool: Int
    private let room: Int
    private var parameters = SBC_ENC_PARAMS()
    private var header = PacketHeader()
    private var input: [Int16]
    /// The packet's frames so far.
    private var frames: [UInt8] = []
    private var count = 0
    private var bitpool = 0

    init(sampleRate: Double, largestBitpool: Int, mtu: Int) {
        self.sampleRate = sampleRate
        self.largestBitpool = largestBitpool
        room = min(mtu, HeadphoneCodecs.largestPacket) - PacketHeader.size - 1
        input = [Int16](repeating: 0, count: blockSize * 2)
        parameters.s16SamplingFreq = Int16(sampleRate == 48000 ? SBC_sf48000 : SBC_sf44100)
        parameters.s16ChannelMode = Int16(SBC_DUAL)
        parameters.s16NumOfSubBands = Int16(SUB_BANDS_8)
        parameters.s16NumOfBlocks = Int16(SBC_BLOCK_3)
        parameters.s16AllocationMethod = Int16(SBC_LOUDNESS)
        SBC_Encoder_Init(&parameters)
    }

    func encode(_ pcm: UnsafePointer<Float>, kbps: Int) -> [[UInt8]]? {
        // The frames of a packet are all alike. 12 bytes of each are header and scale factors; at
        // 48 kHz a byte per frame is 3 kbps.
        if count == 0 { bitpool = min((kbps / 3 - 12) / 4, largestBitpool) }
        let length = 12 + 4 * bitpool
        bitrate = length * Int(sampleRate) / 16000
        for index in input.indices { input[index] = Int16((pcm[index] * 32767).rounded()) }
        parameters.s16BitPool = Int16(bitpool)
        // Quiet sound needs less than the frame's length; the rest stays 0.
        var frame = [UInt8](repeating: 0, count: 1024)
        _ = SBC_Encode(&parameters, &input, &frame)
        frames += frame[..<length]
        count += 1
        guard count == 15 || frames.count + length > room else { return [] }
        defer {
            header.advance(by: count * blockSize)
            frames = []
            count = 0
        }
        return [header.next() + [UInt8(count)] + frames]
    }

    func reset() {
        frames = []
        count = 0
        SBC_Encoder_Init(&parameters)
    }
}
