import Foundation
import LDACEncoder

/// LDAC at up to 24-bit 96 kHz, encoded by Sony's own library.
///
/// 990 kbps takes 70% of a 2 Mbps link before anything is sent again, so Auto begins at 660, as
/// Android does, and goes up only if the link stays clear.
struct LDACCodec: HeadphoneCodec {
    let id = "ldac"
    let name = "LDAC"
    let qualities: [CodecQuality] = [.auto([990, 660, 492, 396, 330], from: 660), .fixed(990), .fixed(660), .fixed(330)]

    /// Audio, vendor codec, Sony (0x012D), LDAC (0x00AA).
    private static let identifier: [UInt8] = [0x00, 0xFF, 0x2D, 0x01, 0x00, 0x00, 0xAA, 0x00]
    private static let rates = [RateBit(0x10, 48000), RateBit(0x20, 44100), RateBit(0x04, 96000), RateBit(0x08, 88200)]
    private static let stereo: UInt8 = 0x01

    func stream(for codec: [UInt8], rate: Double) -> CodecStream? {
        guard codec.count >= 10, codec.starts(with: Self.identifier), codec[9] & Self.stereo != 0,
              let chosen = Self.rates.choose(from: codec[8], for: rate) else { return nil }
        return CodecStream(configuration: Self.identifier + [chosen.bit, Self.stereo], sampleRate: chosen.rate, bitDepth: 24)
    }

    func makeEncoder(for stream: CodecStream, mtu: Int) -> (any HeadphoneEncoder)? {
        LDACBlockEncoder(sampleRate: stream.sampleRate, mtu: mtu)
    }
}

/// libldac puts frames of 128 samples (256 from 88.2 kHz up) together until a packet is full: 2 at
/// 990 kbps, 6 at 330. At 44.1 and 88.2 kHz the bitrates are 8% lower than their names.
final class LDACBlockEncoder: HeadphoneEncoder {
    let blockSize = Int(LDACBT_ENC_LSU)
    private(set) var bitrate = 0
    private let encoder: OpaquePointer
    private let sampleRate: Double
    private let mtu: Int
    private var kbps = 0
    private var header = PacketHeader()
    private var output = [UInt8](repeating: 0, count: Int(LDACBT_MAX_NBYTES))

    init?(sampleRate: Double, mtu: Int) {
        guard let encoder = ldacBT_get_handle() else { return nil }
        self.encoder = encoder
        self.sampleRate = sampleRate
        self.mtu = mtu
        guard start() else { return nil }  // `deinit` frees the encoder
    }

    deinit { ldacBT_free_handle(encoder) }

    private func start() -> Bool {
        kbps = 0
        return ldacBT_init_handle_encode(encoder, Int32(mtu), Int32(LDACBT_EQMID_SQ), Int32(LDACBT_CHANNEL_MODE_STEREO),
                                         LDACBT_SMPL_FMT_F32, Int32(sampleRate)) == 0
    }

    /// Takes effect with the next packet. The library takes three bitrates directly; the two between
    /// 660 and 330 are steps down from there.
    private func set(_ kbps: Int) {
        let (quality, stepsDown) = switch kbps {
        case 990: (LDACBT_EQMID_HQ, 0)
        case 660: (LDACBT_EQMID_SQ, 0)
        case 492: (LDACBT_EQMID_SQ, 1)
        case 396: (LDACBT_EQMID_SQ, 2)
        default: (LDACBT_EQMID_MQ, 0)
        }
        ldacBT_set_eqmid(encoder, Int32(quality))
        for _ in 0..<stepsDown { ldacBT_alter_eqmid_priority(encoder, LDACBT_EQMID_INC_CONNECTION) }
        self.kbps = kbps
    }

    func encode(_ pcm: UnsafePointer<Float>, kbps: Int) -> [[UInt8]]? {
        if kbps != self.kbps { set(kbps) }
        var used: Int32 = 0, length: Int32 = 0, frames: Int32 = 0
        guard ldacBT_encode(encoder, UnsafeMutableRawPointer(mutating: pcm), &used, &output, &length, &frames) == 0 else {
            _ = start()  // it doesn't go on after an error
            header.advance(by: blockSize)
            return nil
        }
        bitrate = Int(ldacBT_get_bitrate(encoder))
        guard length > 0 else { return [] }
        let packet = header.next() + [UInt8(frames)] + output[..<Int(length)]
        header.advance(by: Int(frames) * (sampleRate > 48000 ? 256 : 128))
        return [packet]
    }

    func reset() { _ = start() }
}
