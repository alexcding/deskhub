import AudioToolbox
import Foundation

/// AAC at up to 320 kbps, for headphones that take more than the 256 at which macOS's own ends.
struct AACCodec: HeadphoneCodec {
    let id = "aac-320"
    let name = "AAC 320"
    /// Just one: macOS's encoder starts over when its bitrate is changed, and leaves a gap of 40 ms.
    let qualities: [CodecQuality] = [.fixed(320)]

    fileprivate static let largestBitrate = 320_000
    private static let mpeg2LC: UInt8 = 0x80, mpeg4LC: UInt8 = 0x40
    private static let at44100: UInt8 = 0x01, at48000: UInt8 = 0x80, stereo: UInt8 = 0x04
    /// The rest of its byte and the next two are the largest bitrate, 0 if not told.
    private static let variableBitrate: UInt8 = 0x80

    func stream(for codec: [UInt8], rate: Double) -> CodecStream? {
        guard codec.count >= 8, codec[0] == 0, codec[1] == 2, codec[2] & (Self.mpeg2LC | Self.mpeg4LC) != 0,
              codec[4] & Self.stereo != 0, codec[5] & Self.variableBitrate != 0 else { return nil }
        let largest = Int(codec[5] & 0x7F) << 16 | Int(codec[6]) << 8 | Int(codec[7])
        guard largest == 0 || largest >= Self.largestBitrate else { return nil }
        let takes44100 = codec[3] & Self.at44100 != 0, takes48000 = codec[4] & Self.at48000 != 0
        guard takes44100 || takes48000 else { return nil }
        let is44100 = takes44100 && (rate == 44100 || !takes48000)
        let bitrate = Self.largestBitrate
        return CodecStream(configuration: [
            0, 2, codec[2] & Self.mpeg2LC != 0 ? Self.mpeg2LC : Self.mpeg4LC,
            is44100 ? Self.at44100 : 0, (is44100 ? 0 : Self.at48000) | Self.stereo,
            Self.variableBitrate | UInt8(bitrate >> 16), UInt8(bitrate >> 8 & 0xFF), UInt8(bitrate & 0xFF),
        ], sampleRate: is44100 ? 44100 : 48000)
    }

    func makeEncoder(for stream: CodecStream, mtu: Int) -> (any HeadphoneEncoder)? {
        AACBlockEncoder(sampleRate: stream.sampleRate, mtu: mtu)
    }
}

/// Encodes AAC-LC with macOS's encoder, each block to a packet of its own. The bitrate varies with
/// the sound; a limit on the size of a packet keeps it at or under the largest.
final class AACBlockEncoder: HeadphoneEncoder {
    let blockSize = 1024
    /// Of the last second or so.
    var bitrate: Int { Int(averageSize * 8 * sampleRate / Double(blockSize) / 1000) }
    private let converter: AudioConverterRef
    private let sampleRate: Double
    private var averageSize = 0.0
    private var header = PacketHeader()
    private var output = [UInt8](repeating: 0, count: 1536)  // the most AAC allows
    /// What goes before each packet's sound (LATM): the format, always the same.
    private let format: [UInt8]

    init?(sampleRate: Double, mtu: Int) {
        var source = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagsNativeFloatPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var target = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        var converter: AudioConverterRef?
        guard AudioConverterNew(&source, &target, &converter) == noErr, let converter else { return nil }
        self.converter = converter
        self.sampleRate = sampleRate
        format = [0x47, 0xFC, 0x00, 0x00, 0xB0, sampleRate == 44100 ? 0x90 : 0x8C, 0x80, 0x03, 0x00]
        let packet = min(AACCodec.largestBitrate * blockSize / Int(sampleRate) / 8, mtu - PacketHeader.size)
        // The length of the sound takes a byte, and one more for every 255.
        let room = packet - format.count - 1, limit = room - room / 255
        guard limit > 0, set(kAudioCodecPropertyBitRateControlMode, kAudioCodecBitRateControlMode_Variable),
              set(kAudioConverterCodecQuality, kAudioConverterQuality_Max),
              set(kAudioCodecPropertyPacketSizeLimitForVBR, UInt32(limit * 8)) else { return nil }
    }

    deinit { AudioConverterDispose(converter) }

    private func set(_ property: AudioConverterPropertyID, _ value: UInt32) -> Bool {
        var value = value
        return AudioConverterSetProperty(converter, property, 4, &value) == noErr
    }

    private struct Input {
        let samples: UnsafeMutableRawPointer
        var count: UInt32
    }
    /// Ends a round of encoding once the block is used up.
    private static let isUsedUp: OSStatus = 1

    func encode(_ pcm: UnsafePointer<Float>, kbps: Int) -> [[UInt8]]? {
        var packets: [[UInt8]] = []
        var block = Input(samples: UnsafeMutableRawPointer(mutating: pcm), count: UInt32(blockSize))
        var status = noErr
        while status == noErr {
            var sound = AudioStreamPacketDescription()
            var count: UInt32 = 1
            status = output.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
                return AudioConverterFillComplexBuffer(converter, { _, count, list, _, block in
                    let block = block!.assumingMemoryBound(to: Input.self)
                    guard block.pointee.count > 0 else {
                        count.pointee = 0
                        return AACBlockEncoder.isUsedUp
                    }
                    count.pointee = block.pointee.count
                    list.pointee.mNumberBuffers = 1
                    list.pointee.mBuffers = AudioBuffer(mNumberChannels: 2, mDataByteSize: block.pointee.count * 8,
                                                        mData: block.pointee.samples)
                    block.pointee.count = 0
                    return noErr
                }, &block, &count, &list, &sound)
            }
            if count > 0, sound.mDataByteSize > 0 { packets.append(packet(output[..<Int(sound.mDataByteSize)])) }
        }
        guard status == Self.isUsedUp else {
            header.advance(by: blockSize)
            return nil
        }
        return packets
    }

    private func packet(_ sound: ArraySlice<UInt8>) -> [UInt8] {
        let length = [UInt8](repeating: 0xFF, count: sound.count / 255) + [UInt8(sound.count % 255)]
        let packet = header.next(isMarked: true) + format + length + sound
        header.advance(by: blockSize)
        averageSize += (Double(sound.count) - averageSize) * (averageSize == 0 ? 1 : 0.02)
        return packet
    }

    func reset() { AudioConverterReset(converter) }
}
