import Foundation

/// A codec DeskHub can play to headphones with. Setting up the stream, sending and the Headphones
/// tab go only by what is declared here, so another codec is one more type in `HeadphoneCodecs.all`.
protocol HeadphoneCodec: Sendable {
    /// Kept in the settings.
    var id: String { get }
    var name: String { get }
    /// What the user can choose from; the first is the default.
    var qualities: [CodecQuality] { get }
    /// Whether to offer the codec for headphones connected to macOS, which doesn't tell what they
    /// support. Being wrong costs a failed attempt.
    func isExpected(on device: AudioDevice, isHuawei: (_ address: String) -> Bool) -> Bool
    /// Endpoints to ask about besides the `listed` ones.
    func unlistedEndpoints(listed: [UInt8]) -> [UInt8]
    /// The stream to ask for, given the codec part of an endpoint's capabilities (from the media
    /// type on); nil if it is for another codec, or lacks a format this one can send.
    func stream(for capabilities: [UInt8]) -> CodecStream?
    /// nil if there is no memory for it.
    func makeEncoder(for stream: CodecStream, mtu: Int) -> (any HeadphoneEncoder)?
}

/// A bitrate choice.
struct CodecQuality: Identifiable, Equatable, Sendable {
    /// Kept in the settings.
    let id: String
    let name: String
    /// The bitrates to use, in kbps, highest first: with several, lower ones while the link is busy.
    let steps: [Int]

    static func auto(_ steps: [Int]) -> CodecQuality { CodecQuality(id: "auto", name: "Auto", steps: steps) }
    static func fixed(_ kbps: Int) -> CodecQuality { CodecQuality(id: "\(kbps)", name: "\(kbps) kbps", steps: [kbps]) }
}

struct CodecStream: Equatable, Sendable {
    /// The codec part of SET_CONFIGURATION, from the media type on.
    let configuration: [UInt8]
    let sampleRate: Double
}

/// Used on the sending thread only.
protocol HeadphoneEncoder: AnyObject {
    /// Samples per channel in a block.
    var blockSize: Int { get }
    /// Encodes one block of interleaved stereo (-1...1) into the packets to send, with their
    /// headers. nil if it can't; its time passes all the same.
    func encode(_ pcm: UnsafePointer<Float>, kbps: Int) -> [[UInt8]]?
    /// Forgets the sound so far, for a new stream.
    func reset()
}

enum HeadphoneCodecs {
    static let all: [any HeadphoneCodec] = [L2HCCodec()]
}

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

    func isExpected(on device: AudioDevice, isHuawei: (_ address: String) -> Bool) -> Bool {
        L2HCHeadphones.isSupported(device, isHuawei: isHuawei)
    }

    /// Huawei headphones keep L2HC without listing it. They number endpoints 8 × codec +
    /// connection, L2HC being codec 3.
    func unlistedEndpoints(listed: [UInt8]) -> [UInt8] {
        listed.first.map { [24 + $0 % 8] } ?? []
    }

    /// Takes the bitrates the headphones declare as they are.
    func stream(for codec: [UInt8]) -> CodecStream? {
        guard codec.count >= 12, Array(codec.prefix(8)) == Self.identifier,
              codec[8] & 0x02 != 0, codec[9] & 0x04 != 0, codec[10] & 0x01 != 0 else { return nil }
        return CodecStream(configuration: Self.identifier + [0x02, 0x04, 0x01, codec[11]], sampleRate: 48000)
    }

    func makeEncoder(for stream: CodecStream, mtu: Int) -> (any HeadphoneEncoder)? { L2HCBlockEncoder(mtu: mtu) }
}
