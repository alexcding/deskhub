import CoreAudio
import Foundation
import os

/// Goes to the system log (subsystem local.deskhub.app), and to stdout with --log.
enum Log {
    static var enabled = false

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static let system = Logger(subsystem: "local.deskhub.app", category: "app")

    /// For the headphones' stream: readable in the system log, to find out why sound dropped.
    static func stream(_ message: String) { write(message, isPublic: true) }

    /// The system log hides the text unless `isPublic`, which is for messages that can't name an
    /// app, a device or an address.
    static func write(_ message: String, isPublic: Bool = false) {
        if isPublic {
            system.notice("\(message, privacy: .public)")
        } else {
            system.notice("\(message, privacy: .private)")
        }
        guard enabled else { return }
        print("\(clock.string(from: Date()))  \(message)")
    }
}

func formatSampleRate(_ rate: Double) -> String {
    rate.truncatingRemainder(dividingBy: 1000) == 0
        ? "\(Int(rate / 1000)) kHz"
        : String(format: "%.1f kHz", rate / 1000)
}

/// Keeps the redirect running to match the settings: starts, stops and restarts the audio path
/// as settings, devices and permissions change. Main thread only.
@MainActor
final class Redirector {
    enum State: Equatable {
        case off
        case waiting(String)
        case running(String)

        var text: String {
            switch self {
            case .off: return "Redirect is off"
            case .waiting(let reason): return reason
            case .running(let route): return route
            }
        }
    }

    enum Permission {
        case unknown, granted, denied
    }

    private struct Session {
        let ioDevice: AudioDeviceID
        let aggregate: AudioDeviceID?
        /// CoreAudio's IO proc ID, kept as raw bits. The ID is an opaque token (it can be a small
        /// number such as 0xA), not a real function pointer, and Swift treats a function-pointer
        /// field holding such a value as "no value", which breaks copies of the enclosing struct.
        let ioProcBits: UInt
        let input: AudioDevice
        let output: AudioDevice
        var lastSequence: UInt64
        var lastProgress: Date

        var ioProc: AudioDeviceIOProcID? { unsafeBitCast(ioProcBits, to: AudioDeviceIOProcID?.self) }
    }

    let levels = Levels()
    var onStateChange: (() -> Void)?
    var permission = Permission.unknown

    private(set) var state = State.off {
        didSet {
            guard state != oldValue else { return }
            Log.write("state: \(state.text)")
            onStateChange?()
        }
    }

    private let settings: Settings
    private let controls = Controls()
    private var session: Session?
    private var retryCountdown = 0

    init(settings: Settings) {
        self.settings = settings
    }

    var isRunning: Bool { session != nil }

    /// Brings the audio path in line with the current settings and connected devices.
    func reconcile(forceRestart: Bool = false) {
        controls.set(gainDB: settings.gainDB, ceilingDB: settings.ceilingDB)

        guard settings.enabled else {
            stop()
            state = .off
            return
        }
        guard permission == .granted else {
            stop()
            state = .waiting(permission == .denied
                ? "Microphone access denied"
                : "Waiting for microphone permission")
            return
        }
        guard let inputUID = settings.inputUID,
              let input = AudioSystem.device(uid: inputUID), input.inputChannels > 0 else {
            stop()
            state = .waiting("Input not connected: \(settings.inputName ?? "none selected")")
            return
        }
        guard let outputUID = settings.outputUID,
              let output = AudioSystem.device(uid: outputUID), output.outputChannels > 0 else {
            stop()
            state = .waiting("Output not connected: \(settings.outputName ?? "none selected")")
            return
        }

        if let session, !forceRestart, session.input == input, session.output == output,
           AudioSystem.deviceIDs().contains(session.ioDevice) {
            return
        }
        stop()
        start(input: input, output: output)
    }

    /// Call once a second: restarts a stalled audio path and retries while waiting.
    func tick() {
        if var current = session {
            let sequence = levels.sequence.load(ordering: .acquiring)
            if sequence != current.lastSequence {
                current.lastSequence = sequence
                current.lastProgress = Date()
                session = current
            } else if Date().timeIntervalSince(current.lastProgress) > 3 {
                Log.write("audio stalled, restarting")
                reconcile(forceRestart: true)
            }
        } else if case .waiting = state {
            retryCountdown -= 1
            if retryCountdown <= 0 {
                retryCountdown = 3
                reconcile()
            }
        }
    }

    /// Sample rates both selected devices support.
    func availableSampleRates() -> [Double] {
        guard let input = settings.inputUID.flatMap(AudioSystem.device(uid:)),
              let output = settings.outputUID.flatMap(AudioSystem.device(uid:)) else { return [] }
        let outputRates = Set(AudioSystem.availableSampleRates(output.id))
        return AudioSystem.availableSampleRates(input.id).filter(outputRates.contains)
    }

    /// The input device's current sample rate, if it is connected.
    func currentSampleRate() -> Double? {
        settings.inputUID.flatMap(AudioSystem.device(uid:)).map { AudioSystem.sampleRate($0.id) }
    }

    func setSampleRate(_ rate: Double) {
        guard let input = settings.inputUID.flatMap(AudioSystem.device(uid:)),
              let output = settings.outputUID.flatMap(AudioSystem.device(uid:)) else { return }
        stop()
        let outputOK = AudioSystem.setSampleRate(output.id, rate)
        let inputOK = AudioSystem.setSampleRate(input.id, rate)
        Log.write("sample rate \(formatSampleRate(rate)): input \(inputOK ? "ok" : "FAILED"), "
            + "output \(outputOK ? "ok" : "FAILED")")
        reconcile()
    }

    func stop() {
        guard let session else { return }
        AudioDeviceStop(session.ioDevice, session.ioProc)
        if let ioProc = session.ioProc {
            AudioDeviceDestroyIOProcID(session.ioDevice, ioProc)
        }
        if let aggregate = session.aggregate {
            AudioSystem.destroyAggregate(aggregate)
        }
        self.session = nil
    }

    private func start(input: AudioDevice, output: AudioDevice) {
        var aggregate: AudioDeviceID?
        if input.id != output.id {
            aggregate = AudioSystem.createAggregate(input: input, output: output)
            guard aggregate != nil else {
                state = .waiting("Could not combine \(input.name) and \(output.name), retrying")
                return
            }
        }
        let ioDevice = aggregate ?? input.id
        func abandon(_ reason: String) {
            if let aggregate { AudioSystem.destroyAggregate(aggregate) }
            state = .waiting(reason)
        }

        let rate = AudioSystem.sampleRate(ioDevice)
        guard rate > 0 else { return abandon("Device reports no sample rate, retrying") }

        let passthrough = Passthrough(levels: levels, controls: controls, sampleRate: rate)
        var ioProc: AudioDeviceIOProcID?
        var status = AudioDeviceCreateIOProcIDWithBlock(&ioProc, ioDevice, nil) { _, inputData, _, outputData, _ in
            passthrough.render(
                input: UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData)),
                output: UnsafeMutableAudioBufferListPointer(outputData))
        }
        guard status == noErr, let ioProc else {
            return abandon("Could not install audio callback (error \(status)), retrying")
        }
        status = AudioDeviceStart(ioDevice, ioProc)
        guard status == noErr else {
            AudioDeviceDestroyIOProcID(ioDevice, ioProc)
            return abandon("Could not start audio (error \(status)), retrying")
        }

        session = Session(
            ioDevice: ioDevice,
            aggregate: aggregate,
            ioProcBits: unsafeBitCast(ioProc, to: UInt.self),
            input: input,
            output: output,
            lastSequence: levels.sequence.load(ordering: .acquiring),
            lastProgress: Date())
        state = .running("\(input.name) → \(output.name) · \(formatSampleRate(rate))")
    }
}
