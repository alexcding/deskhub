import Foundation

/// A codec DeskHub can play to headphones with. Setting up the stream, sending and the Headphones
/// tab go only by what is declared here, so another codec is one more type in `HeadphoneCodecs.all`.
protocol HeadphoneCodec: Sendable {
    /// Kept in the settings.
    var id: String { get }
    var name: String { get }
    /// What the user can choose from; the first is the default.
    var qualities: [CodecQuality] { get }
    /// Whether to offer the codec for a pair of headphones.
    func isOffered(for headphones: HeadphoneTraits) -> Bool
    /// Whether the headphones have it only for those that greet them like a Huawei phone.
    var needsHuaweiHandshake: Bool { get }
    /// Endpoints to ask about besides the `listed` ones.
    func unlistedEndpoints(listed: [UInt8]) -> [UInt8]
    /// The stream to ask for, given the codec part of an endpoint's capabilities (from the media
    /// type on); nil if it is for another codec, or lacks a format this one can send. `rate` is the
    /// Mac's own sample rate, best kept.
    func stream(for capabilities: [UInt8], rate: Double) -> CodecStream?
    /// nil if there is no memory for it.
    func makeEncoder(for stream: CodecStream, mtu: Int) -> (any HeadphoneEncoder)?
}

extension HeadphoneCodec {
    var needsHuaweiHandshake: Bool { false }

    func unlistedEndpoints(listed: [UInt8]) -> [UInt8] { [] }

    /// If the headphones have told they have it. Before that all but Apple's may: being wrong costs
    /// a failed attempt.
    func isOffered(for headphones: HeadphoneTraits) -> Bool {
        guard let capabilities = headphones.capabilities else { return !headphones.isApple }
        return capabilities.contains { stream(for: $0, rate: 48000) != nil }
    }
}

/// What tells the codecs a pair of headphones may have.
struct HeadphoneTraits {
    let name: String
    /// The maker's Bluetooth number, if they tell it.
    let maker: Int?
    /// The codec part of each endpoint's capabilities. nil until DeskHub has played to them once: macOS
    /// doesn't tell, and asking them means taking them over from it.
    let capabilities: [[UInt8]]?

    /// The second is Apple's USB number, which some give instead.
    var isApple: Bool { maker == 0x004C || maker == 0x05AC }
    /// By maker, or by name for those that don't tell it.
    var isHuawei: Bool {
        maker == 0x027D || ["huawei", "freeclip", "freebuds"].contains { name.localizedCaseInsensitiveContains($0) }
    }
}

/// A bitrate choice.
struct CodecQuality: Identifiable, Equatable, Sendable {
    /// Kept in the settings.
    let id: String
    let name: String
    /// The bitrates to use, in kbps, highest first: with several, lower ones while the link is busy.
    let steps: [Int]
    /// The one of them to begin with.
    let start: Int

    static func auto(_ steps: [Int], from start: Int? = nil) -> CodecQuality {
        CodecQuality(id: "auto", name: "Auto", steps: steps, start: start ?? steps[0])
    }
    static func fixed(_ kbps: Int) -> CodecQuality {
        CodecQuality(id: "\(kbps)", name: "\(kbps) kbps", steps: [kbps], start: kbps)
    }
}

struct CodecStream: Equatable, Sendable {
    /// The codec part of SET_CONFIGURATION, from the media type on.
    let configuration: [UInt8]
    let sampleRate: Double
    /// The sample size the codec is made for; nil if it has none, like AAC.
    var bitDepth: Int?
}

/// Used on the sending thread only.
protocol HeadphoneEncoder: AnyObject {
    /// Samples per channel in a block.
    var blockSize: Int { get }
    /// What the last block was encoded at, in kbps. It differs from what was asked for where the
    /// codec's bitrates go with the sample rate, or the headphones take less.
    var bitrate: Int { get }
    /// Encodes one block of interleaved stereo (-1...1) into the packets to send, with their
    /// headers: none while a packet has room for the next block too. nil if it can't; the block's time
    /// passes all the same.
    func encode(_ pcm: UnsafePointer<Float>, kbps: Int) -> [[UInt8]]?
    /// Forgets the sound so far, for a new stream.
    func reset()
}

enum HeadphoneCodecs {
    /// In the order the Headphones tab lists them.
    static let all: [any HeadphoneCodec] = [
        L2HCCodec(), LDACCodec(), AptXCodec(isHD: true), AptXCodec(isHD: false), AACCodec(), SBCCodec(),
    ]
    /// The most bytes that go over the air in one piece at 2 Mbps: a 2-DH5 packet holds 679, with a
    /// 4-byte header. One byte more takes a second packet.
    static let largestPacket = 675
}

// MARK: - What the codecs share

/// A sample rate, and the bit that stands for it in a codec's capabilities.
struct RateBit {
    let bit: UInt8
    let rate: Double

    init(_ bit: UInt8, _ rate: Double) {
        self.bit = bit
        self.rate = rate
    }
}

extension [RateBit] {
    /// The rate to play at, of those set in `capabilities`: the Mac's own, else the first here.
    func choose(from capabilities: UInt8, for rate: Double) -> RateBit? {
        let offered = filter { capabilities & $0.bit != 0 }
        return offered.first { $0.rate == rate } ?? offered.first
    }
}

/// Makes the RTP headers most codecs' packets begin with: the packet's number and the time of its
/// first sample.
struct PacketHeader {
    static let size = 12
    private var sequence: UInt16 = 0
    private var time: UInt32 = 0

    /// The next packet's.
    mutating func next(isMarked: Bool = false) -> [UInt8] {
        defer { sequence &+= 1 }
        return [
            0x80, isMarked ? 0xE0 : 0x60, UInt8(sequence >> 8), UInt8(sequence & 0xFF),
            UInt8(time >> 24), UInt8(time >> 16 & 0xFF), UInt8(time >> 8 & 0xFF), UInt8(time & 0xFF),
            0, 0, 0, 1,
        ]
    }

    mutating func advance(by samples: Int) { time &+= UInt32(samples) }
}
