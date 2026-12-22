import Foundation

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
        case (.reject, .setConfiguration), (.reject, .reconfigure), (.reject, .start), (.reject, .suspend): 4
        case (.reject, _): 3
        case (.generalReject, _): 2
        default: nil
        }
    }

    /// The endpoints in a DISCOVER answer that receive audio. One in use may belong to another
    /// device's stream.
    static func sinks(in body: [UInt8]) -> [(number: UInt8, isInUse: Bool)] {
        stride(from: 0, to: body.count - 1, by: 2).compactMap { index in
            let isAudio = body[index + 1] >> 4 == 0, isSink = body[index + 1] & 8 != 0
            return isAudio && isSink ? (body[index] >> 2, body[index] & 2 != 0) : nil
        }
    }

    /// Capabilities, or a configuration: media transport (1), then the codec (7).
    static func capabilities(codec: [UInt8]) -> [UInt8] { [1, 0, 7, UInt8(codec.count)] + codec }

    /// What any audio source has: SBC in all its forms.
    static let commonCodec: [UInt8] = [0x00, 0x00, 0x3F, 0xFF, 2, 53]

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
