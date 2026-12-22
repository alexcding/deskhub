import Testing
@testable import DeskHub

@Suite("macOS codec log")
struct MacOSCodecLogTests {
    private func line(_ thread: String, _ message: String) -> String {
        "2026-12-21 22:47:50.015 Df bluetoothd[450:\(thread)] [com.apple.bluetooth:Server.A2DP] \(message)\n"
    }
    private let aac = "A2DP configured at 44.1 KHz. Codec: AAC-LC, VBR max: 192 kbps. 1 frames * (12+558) bytes = 570 per RTP (max=879) every 23.22 ms"
    private let sbc = "A2DP configured at 48.0 KHz. Codec: SBC, Bitpool: 53 (345 kbps). 5 frames * 119 bytes = 595 per RTP (max=879) every 13.33 ms"

    @Test func findsTheCodecOfEachPair() {
        // Two pairs at once, on different threads.
        let log = "Timestamp               Ty Process[PID:TID]\n"
            + line("a1", "Configuring A2DP audio device 00:11:22:AA:BB:CC MTU=895, RTP_len=879")
            + line("b2", "Configuring A2DP audio device 00:11:22:AA:BB:DD MTU=895, RTP_len=879")
            + line("a1", aac) + line("b2", sbc)
        #expect(MacOSCodecLog.codecs(in: log) == [
            "00-11-22-AA-BB-CC": MacOSCodec(name: "AAC", kbps: 192, isMaximum: true),
            "00-11-22-AA-BB-DD": MacOSCodec(name: "SBC", kbps: 345, isMaximum: false),
        ])
    }

    @Test func theLatestCounts() {
        let start = line("a1", "Configuring A2DP audio device 00:11:22:AA:BB:CC MTU=895, RTP_len=879")
        #expect(MacOSCodecLog.codecs(in: start + line("a1", sbc) + start + line("a1", aac))["00-11-22-AA-BB-CC"]?.name == "AAC")
    }

    @Test func ignoresWhatItDoesNotKnow() {
        #expect(MacOSCodecLog.codecs(in: "").isEmpty)
        #expect(MacOSCodecLog.codecs(in: line("a1", aac)).isEmpty)  // whose?
        #expect(MacOSCodecLog.codecs(in: line("a1", "Configuring A2DP audio device 00:11:22:AA:BB:CC MTU=895")
            + line("a1", "A2DP configured somehow")).isEmpty)
    }
}
