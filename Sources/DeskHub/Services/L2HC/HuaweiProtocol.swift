import Foundation
import L2HCEncoder

/// The messages Huawei phones exchange with Huawei headphones inside Bluetooth echo requests
/// ("Hiecho"). The headphones answer for L2HC only after these.
enum HuaweiHandshake {
    /// `3F, service, command, fields, CRC`.
    static func frame(service: UInt8, command: UInt8, fields: [(type: UInt8, value: [UInt8])]) -> [UInt8] {
        var bytes: [UInt8] = [0x3F, service, command]
        for field in fields {
            bytes += [field.type, UInt8(field.value.count & 0xFF), UInt8(field.value.count >> 8)] + field.value
        }
        let crc = crc16(bytes)
        return bytes + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
    }

    /// CRC-16, polynomial 0x8005, starting at 0.
    static func crc16(_ bytes: [UInt8]) -> UInt16 {
        bytes.reduce(UInt16(0)) { crc, byte in
            (0..<8).reduce(crc ^ UInt16(byte) << 8) { value, _ in
                value & 0x8000 != 0 ? (value << 1) ^ 0x8005 : value << 1
            }
        }
    }

    /// Describes this end's audio profile. Sent before connecting audio and once more after.
    static let profile = frame(service: 5, command: 1, fields: [(9, [0x00, 0x01, 0x5A, 0x81, 0xE8, 0x03, 0x01, 0x02, 0x05])])

    /// Sent in order, a moment apart, before the audio channel is opened.
    static let opening: [[UInt8]] = [
        // The services this end has.
        frame(service: 1, command: 1, fields: [(1, Array(1...10))]),
        profile,
        frame(service: 9, command: 1, fields: [(35, [1])]),
        audioCapability,
    ]

    /// What this end's audio can do, absolute volume, and its delays: 385 ms for joining and none
    /// for music and the rest. Huawei phones say 280; FreeClip 2 play the same with anything from
    /// 1 to 280.
    private static let audioCapability = frame(service: 8, command: 10, fields: [
        (1, [0x13, 0, 0, 0]), (2, [1]), (3, [0x81, 0x01]), (4, [0, 0, 0, 0, 0, 0]),
    ])
}

/// The messages for Huawei headphones' settings, on their serial channel:
/// `5A, length, 0, command, fields, CRC`.
enum HuaweiSettings {
    /// The serial channel they are on.
    static let channel: UInt8 = 1
    private static let lowLatency: [UInt8] = [0x2B, 0x6C]

    static let readLowLatency = message(lowLatency, fields: [2, 0])
    static func setLowLatency(_ isOn: Bool) -> [UInt8] { message(lowLatency, fields: [1, 1, isOn ? 1 : 0]) }

    /// The low latency setting, if a message in `bytes` tells it.
    static func lowLatency(in bytes: [UInt8]) -> Bool? {
        var index = 0
        while index + 8 <= bytes.count {
            let end = index + 3 + (Int(bytes[index + 1]) << 8 | Int(bytes[index + 2]))
            guard bytes[index] == 0x5A, end >= index + 6, end + 2 <= bytes.count,
                  crc16(bytes[index..<end]) == UInt16(bytes[end]) << 8 | UInt16(bytes[end + 1]) else {
                index += 1
                continue
            }
            if Array(bytes[(index + 4)..<(index + 6)]) == lowLatency {
                var field = index + 6
                while field + 1 < end {
                    let next = field + 2 + Int(bytes[field + 1])
                    if bytes[field] == 2, next == field + 3, next <= end { return bytes[field + 2] == 1 }
                    field = next
                }
            }
            index = end + 2
        }
        return nil
    }

    private static func message(_ command: [UInt8], fields: [UInt8]) -> [UInt8] {
        let body = [0] + command + fields
        let bytes = [0x5A, UInt8(body.count >> 8), UInt8(body.count & 0xFF)] + body
        let crc = crc16(bytes[...])
        return bytes + [UInt8(crc >> 8), UInt8(crc & 0xFF)]
    }

    /// CRC-16, polynomial 0x1021, starting at 0.
    private static func crc16(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        bytes.reduce(UInt16(0)) { crc, byte in
            (0..<8).reduce(crc ^ UInt16(byte) << 8) { value, _ in
                value & 0x8000 != 0 ? (value << 1) ^ 0x1021 : value << 1
            }
        }
    }
}

/// The parts of AVDTP (the Bluetooth protocol that sets up audio streams) needed to start one.
enum AVDTP {
    enum Signal: UInt8 {
        case discover = 1, getCapabilities, setConfiguration, getConfiguration, reconfigure, open, start, close
        case suspend, abort, securityControl, getAllCapabilities, delayReport
    }

    /// A single-packet message: a command, or the answer to one.
    struct Message: Equatable {
        enum Kind: UInt8 { case command = 0, generalReject, accept, reject }
        let label: UInt8
        let kind: Kind
        let signal: UInt8
        let body: [UInt8]

        init(label: UInt8, kind: Kind, signal: UInt8, body: [UInt8] = []) {
            self.label = label
            self.kind = kind
            self.signal = signal
            self.body = body
        }

        /// nil if it is too short or is part of a longer message.
        init?(_ bytes: [UInt8]) {
            guard bytes.count >= 2, bytes[0] & 0x0C == 0, let kind = Kind(rawValue: bytes[0] & 3) else { return nil }
            self.init(label: bytes[0] >> 4, kind: kind, signal: bytes[1] & 0x3F, body: Array(bytes.dropFirst(2)))
        }

        var bytes: [UInt8] { [label << 4 | kind.rawValue, signal] + body }
    }

    /// The messages in `bytes`: the signaling channel is a byte stream, so two may arrive together.
    /// Messages don't tell their length, but those that may be followed by another have a fixed one.
    static func messages(in bytes: [UInt8]) -> [Message] {
        var messages: [Message] = []
        var rest = bytes[...]
        while let header = Message(Array(rest)) {
            let length = length(of: header).map { min($0, rest.count) } ?? rest.count
            messages.append(Message(label: header.label, kind: header.kind, signal: header.signal,
                                    body: Array(rest.prefix(length).dropFirst(2))))
            rest = rest.dropFirst(length)
        }
        return messages
    }

    private static func length(of message: Message) -> Int? {
        switch (message.kind, Signal(rawValue: message.signal)) {
        case (.accept, .setConfiguration), (.accept, .reconfigure), (.accept, .open), (.accept, .start),
             (.accept, .close), (.accept, .suspend), (.accept, .abort), (.accept, .delayReport), (.command, .discover): 2
        case (.command, .getCapabilities), (.command, .getAllCapabilities), (.command, .getConfiguration),
             (.command, .open), (.command, .close), (.command, .abort): 3
        case (.command, .delayReport): 5
        default: nil
        }
    }

    /// The endpoint numbers in a DISCOVER answer that receive audio and aren't in use.
    static func freeSinks(in body: [UInt8]) -> [UInt8] {
        stride(from: 0, to: body.count - 1, by: 2).compactMap { index in
            let isInUse = body[index] & 2 != 0, isAudio = body[index + 1] >> 4 == 0, isSink = body[index + 1] & 8 != 0
            return !isInUse && isAudio && isSink ? body[index] >> 2 : nil
        }
    }

    /// The media codec part of a capabilities answer: media type, codec type and codec details.
    static func mediaCodec(in body: [UInt8]) -> [UInt8]? { part(7, of: body) }

    /// Whether an answer to GET_ALL_CAPABILITIES offers to report the delay.
    static func reportsDelay(in body: [UInt8]) -> Bool { part(delayReporting, of: body) != nil }
    static let delayReporting: UInt8 = 8

    /// The delay, in ms, in a DELAYREPORT: the endpoint, then tenths of a ms.
    static func delay(in body: [UInt8]) -> Int? {
        body.count >= 3 ? (Int(body[1]) << 8 | Int(body[2])) / 10 : nil
    }

    private static func part(_ category: UInt8, of body: [UInt8]) -> [UInt8]? {
        var index = 0
        while index + 1 < body.count {
            let end = index + 2 + Int(body[index + 1])
            guard end <= body.count else { return nil }
            if body[index] == category { return Array(body[(index + 2)..<end]) }
            index = end
        }
        return nil
    }
}

/// Wraps encoded frames in the RTP packets the headphones expect.
struct L2HCPacketizer {
    static let samplesPerFrame: UInt32 = 480
    static let headerSize = 13
    private var sequence: UInt16 = 0
    private var timestamp: UInt32 = 0

    /// One frame's packets, none larger than `mtu`; each begins with a 12-byte RTP header and a
    /// byte that is 1 on the frame's first packet.
    mutating func packets(for frame: UnsafeBufferPointer<UInt8>, mtu: Int) -> [[UInt8]] {
        defer { timestamp &+= Self.samplesPerFrame }
        let limit = mtu - Self.headerSize
        guard limit > 0, !frame.isEmpty else { return [] }
        // Even parts, so none of them needs one more radio packet for a small rest.
        let count = (frame.count + limit - 1) / limit
        let room = (frame.count + count - 1) / count
        return stride(from: 0, to: frame.count, by: room).map { start in
            defer { sequence &+= 1 }
            var packet: [UInt8] = [
                0x80, 0x60, UInt8(sequence >> 8), UInt8(sequence & 0xFF),
                UInt8(timestamp >> 24), UInt8(timestamp >> 16 & 0xFF), UInt8(timestamp >> 8 & 0xFF), UInt8(timestamp & 0xFF),
                0, 0, 0, 1, start == 0 ? 1 : 0,
            ]
            packet.append(contentsOf: frame[start..<min(start + room, frame.count)])
            return packet
        }
    }

    /// Keeps time for a frame that wasn't sent.
    mutating func skipFrame() {
        timestamp &+= Self.samplesPerFrame
    }
}

/// Encodes L2HC in 10 ms blocks of 48 kHz sound.
final class L2HCBlockEncoder: HeadphoneEncoder {
    let blockSize = Int(L2HC_SAMPLES)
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
        return frame.withUnsafeBufferPointer {
            packetizer.packets(for: UnsafeBufferPointer(rebasing: $0[..<length]), mtu: mtu)
        }
    }

    func reset() { l2hc_encoder_reset(encoder) }
}
