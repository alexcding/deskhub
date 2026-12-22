import Foundation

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
