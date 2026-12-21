import CoreAudio
import Foundation
import Testing
@testable import DeskHub

@Suite("AudioApp grouping")
struct AudioAppGroupingTests {
    private func process(_ object: AudioObjectID, _ bundleID: String?, playing: Bool = false) -> AudioClientProcess {
        AudioClientProcess(object: object, isPlaying: playing, app: bundleID.map {
            .init(bundleID: $0, name: $0.split(separator: ".").last.map(String.init) ?? $0, bundleURL: nil)
        })
    }

    @Test func helpersJoinTheirAppAndAnyPlayingProcessMakesItPlaying() {
        let apps = AudioApp.group([
            process(10, "com.google.Chrome"),
            process(12, "com.google.Chrome", playing: true),
            process(11, "com.apple.Music"),
            process(13, nil, playing: true),
        ])
        #expect(apps.map(\.id) == ["com.google.Chrome", "com.apple.Music"])
        #expect(apps[0].processes == [10, 12])
        #expect(apps[0].isPlaying)
        #expect(!apps[1].isPlaying)
    }

    @Test func excludedAppsAreLeftOut() {
        let apps = AudioApp.group([process(1, "local.deskhub.app", playing: true), process(2, "com.apple.Music")],
                                  excluding: ["local.deskhub.app"])
        #expect(apps.map(\.id) == ["com.apple.Music"])
    }
}

@Suite("Simulators")
struct SimulatorsTests {
    /// A process's arguments as `KERN_PROCARGS2` returns them.
    private func procArgs(_ arguments: [String], _ environment: [String]) -> ArraySlice<UInt8> {
        var bytes = withUnsafeBytes(of: Int32(arguments.count)) { Array($0) }
        bytes += Array("/path/to/App".utf8) + [0, 0, 0, 0]
        for string in arguments + environment { bytes += Array(string.utf8) + [0] }
        return bytes[...]
    }

    @Test func environmentIsReadPastTheArguments() {
        let environment = ProcessEnvironment.parse(procArgs(
            ["App", "", "SIMULATOR_UDID=argument"], ["HOME=/Users/me", "FLAGS=a=b", "EMPTY="]))
        #expect(environment == ["HOME": "/Users/me", "FLAGS": "a=b", "EMPTY": ""])
        #expect(ProcessEnvironment.parse([]).isEmpty)
        #expect(ProcessEnvironment.parse([1, 0, 0, 0, 65]).isEmpty)
    }

    @Test func processesWithASimulatorUDIDAreSimulated() {
        #expect(Simulators.isSimulated(["SIMULATOR_UDID": "3D93"]))
        #expect(!Simulators.isSimulated(["HOME": "/Users/me"]))
        #expect(!Simulators.isSimulated(["SIMULATOR_UDID": ""]))
    }

    @Test func allSimulatorsShareOneApp() {
        let apps = AudioApp.group([
            AudioClientProcess(object: 1, isPlaying: false, app: Simulators.app),
            AudioClientProcess(object: 2, isPlaying: true, app: Simulators.app),
        ])
        #expect(apps.map(\.id) == ["simulator"])
        #expect(apps.first?.name == "Simulator")
        #expect(apps.first?.processes == [1, 2])
        #expect(apps.first?.isPlaying == true)
    }
}

@MainActor
@Suite("AppVolumesViewModel")
struct AppVolumesViewModelTests {
    let service = FakeAppVolumeService()
    let clock = TestClock()

    @Test func showsPlayingAndAdjustedAppsOnly() {
        service.appList = [
            .make("music", "Music", playing: true),
            .make("mail", "Mail"),
            .make("chrome", "Chrome"),
        ]
        service.volumes = ["chrome": 0.4]
        let model = AppVolumesViewModel(service: service, now: clock.now)
        model.refresh()
        #expect(model.rows.map(\.id) == ["music", "chrome"])
        #expect(model.rows[1].volume == 0.4)
        #expect(model.rows[0].isPlaying)
    }

    @Test func aPausedAppStaysForAMinute() {
        service.appList = [.make("music", "Music", playing: true)]
        let model = AppVolumesViewModel(service: service, now: clock.now)
        model.refresh()
        service.appList = [.make("music", "Music", playing: false)]
        clock.advance(30)
        model.refresh()
        #expect(model.rows.map(\.id) == ["music"])
        clock.advance(31)
        model.refresh()
        #expect(model.rows.isEmpty)
    }

    @Test func rowsSurviveARefreshAndSetTheAppsVolume() throws {
        service.appList = [.make("music", "Music", playing: true)]
        let model = AppVolumesViewModel(service: service, now: clock.now)
        model.refresh()
        let row = try #require(model.rows.first)
        row.volume = 0.25
        model.refresh()
        #expect(model.rows.first === row)
        #expect(row.volume == 0.25)
        #expect(service.setVolumeCalls.map(\.volume) == [0.25])
    }

    @Test func reportsDeniedAccessAndOpensSettings() {
        var opened = 0
        service.access = .denied
        let model = AppVolumesViewModel(service: service, now: clock.now, openPrivacySettings: { opened += 1 })
        model.refresh()
        #expect(model.access == .denied)
        model.openPrivacySettings()
        #expect(opened == 1)
    }
}

@Suite("AppMixer")
struct AppMixerTests {
    /// Runs one buffer through a mixer: `taps` are interleaved stereo tap buffers after
    /// `leadingInputs` other input streams; the output is one interleaved stereo stream.
    /// `levels`, if given, gets a report after every buffer.
    private func mix(taps: [[Float]], gains: [Float], leadingInputs: Int = 0, frames: Int,
                     levels: Levels? = nil) -> [Float] {
        let mixer = AppMixer(gains: gains.map(AppGain.init), levels: levels ?? Levels(),
                             sampleRate: levels == nil ? 48000 : 1)
        let inputCount = leadingInputs + taps.count
        let input = AudioBufferList.allocate(maximumBuffers: inputCount)
        let output = AudioBufferList.allocate(maximumBuffers: 1)
        defer {
            input.unsafeMutablePointer.deallocate()
            output.unsafeMutablePointer.deallocate()
        }
        var storage: [UnsafeMutablePointer<Float>] = []
        defer { storage.forEach { $0.deallocate() } }
        func buffer(_ samples: [Float], channels: Int) -> AudioBuffer {
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: samples.count)
            pointer.initialize(from: samples, count: samples.count)
            storage.append(pointer)
            return AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(samples.count * 4), mData: pointer)
        }
        for index in 0..<leadingInputs {
            input[index] = buffer(Array(repeating: 9, count: frames), channels: 1)
        }
        for (index, tap) in taps.enumerated() {
            input[leadingInputs + index] = buffer(tap, channels: 2)
        }
        output[0] = buffer(Array(repeating: 0, count: frames * 2), channels: 2)
        mixer.render(input: input, output: output)
        let out = output[0].mData!.assumingMemoryBound(to: Float.self)
        return Array(UnsafeBufferPointer(start: out, count: frames * 2))
    }

    @Test func eachTapIsScaledByItsGainAndSummed() {
        let out = mix(taps: [[1, -1, 1, -1], [0.5, 0.5, 0.5, 0.5]], gains: [0.5, 1], frames: 2)
        #expect(out == [1, 0, 1, 0])
    }

    @Test func inputsBeforeTheTapsAreIgnored() {
        let out = mix(taps: [[0.2, 0.4]], gains: [1], leadingInputs: 1, frames: 1)
        #expect(out == [0.2, 0.4])
    }

    @Test func inputLevelIsTheAverageTapNotTheSum() {
        let levels = Levels()
        // Two taps, both at a steady 0.5: the input reads 0.5, the mix at unity gain 1.0.
        _ = mix(taps: [[0.5, 0.5, 0.5, 0.5], [0.5, 0.5, 0.5, 0.5]], gains: [1, 1], frames: 2, levels: levels)
        let snapshot = levels.snapshot()
        #expect(abs(snapshot.inputRMS - 0.5) < 1e-6)
        #expect(abs(snapshot.outputRMS - 1.0) < 1e-6)
    }
}
