import Foundation
import Testing
@testable import DeskHub

@Suite("PC control helpers")
struct PCControlTests {
    @Test(arguments: ["aa:bb:cc:dd:ee:ff", "AA-BB-CC-DD-EE-FF", "aabb.ccdd.eeff", "AABBCCDDEEFF"])
    func parseMACAcceptsEveryNotation(_ text: String) {
        #expect(WakeOnLAN.parseMAC(text) == [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
    }

    @Test(arguments: ["", "aa:bb:cc:dd:ee", "aa:bb:cc:dd:ee:ff:00", "zz:bb:cc:dd:ee:ff"])
    func parseMACRejectsMalformedText(_ text: String) {
        #expect(WakeOnLAN.parseMAC(text) == nil)
    }

    @Test(arguments: [
        ("aa:bb:cc:dd:ee:ff", "aa:bb:cc:dd:ee:ff"),
        ("AA-BB-CC-DD-EE-FF", "aa:bb:cc:dd:ee:ff"),
        ("aabb.ccdd.eeff", "aa:bb:cc:dd:ee:ff"),
        ("AABBCCDDEEFF", "aa:bb:cc:dd:ee:ff"),
        ("0:1a:2:b:c:d", "00:1a:02:0b:0c:0d"),
    ])
    func canonMACNormalisesEveryNotation(_ text: String, _ canonical: String) {
        #expect(ARPTable.canonMAC(text) == canonical)
    }

    @Test(arguments: ["", "aa:bb:cc:dd:ee", "aaa:bb:cc:dd:ee:ff", "aabb.ccdd", "gg:bb:cc:dd:ee:ff", "aa::bb:cc:dd:ee"])
    func canonMACRejectsMalformedText(_ text: String) {
        #expect(ARPTable.canonMAC(text) == nil)
    }

    @Test func savedPCIdIsTheCanonicalMAC() {
        #expect(SavedPC(name: "A", mac: "AA-BB-CC-DD-EE-FF").id == "aa:bb:cc:dd:ee:ff")
        #expect(SavedPC(name: "A", mac: "Not A MAC").id == "not a mac")
    }

    @Test func magicPacketIs102BytesOfSyncThenSixteenCopiesOfTheMAC() {
        let mac: [UInt8] = [0x01, 0x23, 0x45, 0x67, 0x89, 0xAB]
        let packet = WakeOnLAN.magicPacket(mac)
        #expect(packet.count == 102)
        #expect(Array(packet[0..<6]) == [UInt8](repeating: 0xFF, count: 6))
        for copy in 0..<16 {
            let start = 6 + copy * 6
            #expect(Array(packet[start..<start + 6]) == mac)
        }
    }

    @Test func savedPCListRoundTrips() throws {
        let pcs = [
            SavedPC(name: "Desktop", mac: "aa:bb:cc:dd:ee:ff", broadcast: "192.168.1.255", port: 7, address: "10.0.0.2"),
            SavedPC(name: "Laptop", mac: "112233445566"),
        ]
        let data = try #require(SavedPC.encodeList(pcs))
        #expect(SavedPC.decodeList(data) == pcs)
    }

    @Test func decodesAWakeMenuStyleList() {
        let json = """
        [
          {"name": "Gaming PC", "mac": "AA:BB:CC:DD:EE:FF", "broadcast": "192.168.10.255", "port": 9},
          {"name": "NAS", "mac": "11-22-33-44-55-66", "broadcast": "255.255.255.255", "port": 7, "address": "nas.local"}
        ]
        """
        let pcs = SavedPC.decodeList(Data(json.utf8))
        #expect(pcs == [
            SavedPC(name: "Gaming PC", mac: "AA:BB:CC:DD:EE:FF", broadcast: "192.168.10.255", port: 9, address: nil),
            SavedPC(name: "NAS", mac: "11-22-33-44-55-66", broadcast: "255.255.255.255", port: 7, address: "nas.local"),
        ])
    }

    @Test func decodeListReturnsEmptyForGarbage() {
        #expect(SavedPC.decodeList(Data("not json".utf8)).isEmpty)
    }

    @Test func ipOrderingIsNumeric() {
        #expect(LANScanner.ipLess("192.168.1.2", "192.168.1.10"))
        #expect(!LANScanner.ipLess("192.168.1.10", "192.168.1.2"))
        #expect(LANScanner.ipLess("10.0.0.255", "192.168.0.1"))
        #expect(!LANScanner.ipLess("192.168.1.5", "192.168.1.5"))
        let sorted = ["192.168.1.100", "192.168.1.9", "192.168.1.20"].sorted(by: LANScanner.ipLess)
        #expect(sorted == ["192.168.1.9", "192.168.1.20", "192.168.1.100"])
    }
}

@Suite("DisplayInput")
struct DisplayInputTests {
    @Test(arguments: [
        (UInt8(0x0F), "USB-C / DP 1"),
        (0x10, "USB-C / DP 2"),
        (0x11, "HDMI 1"),
        (0x12, "HDMI 2"),
        (0x1B, "USB-C"),
        (0x03, "Input 0x03"),
        (0xAB, "Input 0xAB"),
    ])
    func standardNames(_ value: UInt8, _ name: String) {
        #expect(DisplayInput(value: value).name == name)
        #expect(DisplayInput(value: value).standardName == name)
    }

    @Test func aCustomNameReplacesTheStandardOne() {
        var input = DisplayInput(value: 0x11)
        input.customName = "PlayStation"
        #expect(input.name == "PlayStation")
        #expect(input.standardName == "HDMI 1")
        #expect(input.id == 0x11)
    }

    @Test func fallbackIsTheFourCommonInputs() {
        #expect(DisplayInput.fallback.map(\.value) == [0x0F, 0x10, 0x11, 0x12])
        #expect(DisplayInput.fallback.allSatisfy { DisplayInput.offered.contains($0.value) })
    }
}
