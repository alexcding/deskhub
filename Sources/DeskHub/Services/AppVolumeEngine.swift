import CoreAudio
import Foundation
import Synchronization

/// What the app volume view model needs. `AppVolumeEngine` is the live one.
@MainActor
protocol AppVolumeService: AnyObject {
    /// Apps connected to CoreAudio, grouped with their helper processes, sorted by name.
    func apps() -> [AudioApp]
    /// An app's volume, 0...1; 1 when it has none of its own.
    func volume(of appID: String) -> Double
    func setVolume(_ volume: Double, of appID: String)
    /// Whether DeskHub may capture app audio, which per-app volume needs.
    var access: AudioCaptureAccess { get }
}

/// Per-app volume. Every app below full volume gets a process tap that mutes it at the source;
/// one private aggregate device takes those taps as inputs and plays them to the Mac's output
/// device, each at its app's volume. Apps at full volume are not touched. Main thread only.
///
/// IO runs only while a tapped app plays (and for `idleStop` after), so an idle Mac can sleep
/// and the output device can rest. A tapped app is silent while IO is stopped, so the first
/// moment of a sound may be lost when it starts.
@MainActor
final class AppVolumeEngine: AppVolumeService, SystemAudioRouting {
    /// How long IO keeps running after the last tapped app stopped playing.
    static let idleStop: TimeInterval = 10
    /// How long after returning to full volume an app's tap is removed: a drag that touches
    /// the top of the slider shouldn't rebuild the audio path.
    static let untapDelay: TimeInterval = 1
    /// The longest wait before trying again to build a session that failed.
    static let maxRetryWait: TimeInterval = 60

    let levels = Levels()
    /// What `listen` hears; apart from `levels`, which also tell whether a session has stalled.
    private let heard = Levels()
    private(set) var access: AudioCaptureAccess

    private let settings: Settings
    private let ownBundleID = Bundle.main.bundleIdentifier
    private var gains: [String: AppGain] = [:]
    private var session: Session?
    /// Listeners on the tapped apps' processes, to start IO as soon as one starts playing.
    private var processListeners: [AudioObjectID: AnyObject] = [:]
    private var pendingReconcile: Timer?
    private var accessRequested = false
    /// Tapped apps put back to full volume, and when. Each keeps its tap for `untapDelay`.
    private var releasedAt: [String: Date] = [:]
    /// The last session that failed (fully or in part): what it was for (output and apps), the
    /// failures in a row, and when to try again. Building one can block for seconds, so a
    /// failing one isn't retried every tick.
    private var retry: (key: String, failures: Int, after: Date)?
    /// Where all of the Mac's sound goes instead of the output device; nil normally.
    private(set) var sink: (any SystemAudioSink)?

    init(settings: Settings) {
        self.settings = settings
        for (appID, volume) in settings.appVolumes {
            gains[appID] = AppGain(Float(min(max(volume, 0), 1)))
        }
        access = AudioCapturePermission.status
    }

    var isRunning: Bool { session?.isRunning ?? false }

    /// Starts following the system: processes coming and going, the default output, and a
    /// restarted audio server.
    func start() {
        AudioSystem.onSystemChange(kAudioHardwarePropertyProcessObjectList) { [weak self] in
            self?.scheduleReconcile(after: 0.2)
        }
        AudioSystem.onSystemChange(kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
            self?.scheduleReconcile(after: 0.2)
        }
        AudioSystem.onSystemChange(kAudioHardwarePropertyServiceRestarted) { [weak self] in
            self?.reconcile(forceRebuild: true)
        }
        // Volumes kept from an earlier launch need the permission too.
        if gains.values.contains(where: { $0.value < 1 }), AudioCapturePermission.status == .unknown {
            requestAccess()
        } else {
            reconcile()
        }
    }

    // MARK: AppVolumeService

    func apps() -> [AudioApp] {
        apps(from: AudioProcesses.current())
    }

    private func apps(from processes: [AudioClientProcess]) -> [AudioApp] {
        AudioApp.group(processes, excluding: ownBundleID.map { [$0] } ?? [])
    }

    func volume(of appID: String) -> Double {
        Double(gains[appID]?.value ?? 1)
    }

    func setVolume(_ volume: Double, of appID: String) {
        let value = min(max(volume, 0), 1)
        let wasAdjusted = isAdjusted(appID)
        if let gain = gains[appID] {
            gain.set(Float(value))
        } else {
            gains[appID] = AppGain(Float(value))
        }
        var saved = settings.appVolumes
        saved[appID] = value < 1 ? value : nil
        settings.appVolumes = saved
        let adjusted = isAdjusted(appID)
        guard adjusted != wasAdjusted else { return }
        if adjusted {
            releasedAt[appID] = nil
            if AudioCapturePermission.status == .unknown, !accessRequested {
                requestAccess()
                return
            }
            scheduleReconcile(after: 0)
        } else {
            if session?.appIDs.contains(appID) == true {
                releasedAt[appID] = Date()
            }
            // Just after the hold ends; the tick also catches it.
            scheduleReconcile(after: Self.untapDelay + 0.1)
        }
    }

    /// Sends all of the Mac's sound to `sink` instead of the output device, still at each app's
    /// volume; nil plays it on the output device again. DeskHub's own sound (the redirect)
    /// always stays on its device.
    func route(to sink: (any SystemAudioSink)?) {
        guard sink !== self.sink else { return }
        self.sink = sink
        reconcile(forceRebuild: true)
        // Nothing is playing yet: the sink can rest.
        if let sink, !isRunning { sink.end() }
    }

    func appSounds() -> [AudioObjectID: Bool] {
        let own = AudioProcesses.own
        let others = AudioProcesses.current().filter { $0.app != nil && $0.object != own }
        return Dictionary(others.map { ($0.object, $0.isPlaying) }, uniquingKeysWith: { a, _ in a })
    }

    var silence: TimeInterval { min(levels.silence, heard.silence) }

    func listen(for time: TimeInterval) {
        guard access == .granted else { return }
        SoundListener.listen(for: time, excluding: AudioProcesses.own.map { [$0] } ?? [], levels: heard)
    }

    func requestAccess(_ done: @escaping @MainActor (Bool) -> Void) {
        AudioCapturePermission.requestAccess { [weak self] granted in
            self?.access = AudioCapturePermission.status
            done(granted)
        }
    }

    // MARK: Keeping the taps in line

    /// Call once a second: restarts stalled audio, stops IO once tapped apps have been quiet a
    /// while, and notices a permission granted in System Settings.
    func tick() {
        guard session != nil || sink != nil || gains.values.contains(where: { $0.value < 1 }) else { return }
        if let session, session.isRunning {
            let sequence = levels.sequence.load(ordering: .acquiring)
            if sequence != session.lastSequence {
                session.lastSequence = sequence
                session.lastProgress = Date()
            } else if Date().timeIntervalSince(session.lastProgress) > 3 {
                Log.write("app volume: audio stalled, rebuilding")
                session.stalled = true
                reconcile(forceRebuild: true)
                return
            }
        }
        reconcile()
    }

    /// Brings taps, the aggregate device and IO in line with the apps' volumes and the output.
    /// `forceRebuild` builds a new session even if the current one looks fine, and skips any
    /// wait after a failure (wake, audio server restart, stalled audio).
    func reconcile(forceRebuild: Bool = false) {
        pendingReconcile?.invalidate()
        pendingReconcile = nil
        let now = Date()
        releasedAt = releasedAt.filter { now.timeIntervalSince($0.value) < Self.untapDelay }
        // Apps put back to full volume keep their tap a moment, but never get a new one.
        let held = Set(releasedAt.keys).intersection(session?.appIDs ?? [])
        let wanted = Set(gains.filter { $0.value.value < 1 }.map(\.key)).union(held)
        let isNeeded = !wanted.isEmpty || sink != nil
        let status = isNeeded ? AudioCapturePermission.status : access
        if status != access {
            access = status
            Log.write("app volume: audio capture access \(status)")
        }
        guard isNeeded, access == .granted else { return teardown() }

        let running = AudioProcesses.current()
        let targets = apps(from: running).filter { wanted.contains($0.id) }
        guard !targets.isEmpty || sink != nil,
              let current = AudioSystem.defaultDevice(input: false), current.outputChannels > 0,
              !current.uid.hasPrefix(AudioSystem.aggregateUIDPrefix) else { return teardown() }
        let output = sink == nil ? current : Self.clock(insteadOf: current)
        // With a sink, one more tap takes everything that isn't DeskHub or an app with its own tap.
        let own = AudioProcesses.own
        let others = running.filter { $0.object != own }
        let excluded = sink == nil ? [] : (targets.flatMap(\.processes) + (own.map { [$0] } ?? [])).sorted()
        listen(to: sink == nil ? targets.flatMap(\.processes) : others.map(\.object))

        var rebuild = forceRebuild
        if let session, session.output.uid == output.uid, session.appIDs == targets.map(\.id),
           session.sink === sink, AudioSystem.deviceIDs().contains(session.aggregate),
           sink == nil || AudioSystem.sampleRate(session.aggregate) == session.sampleRate {
            // Same apps and output: follow helpers starting and quitting in place.
            var processes = Dictionary(targets.map { ($0.id, $0.processes) }, uniquingKeysWith: { a, _ in a })
            processes[Session.restID] = excluded
            for tap in session.taps where !tap.failed {
                if let current = processes[tap.appID], current != tap.processes {
                    tap.update(processes: current)
                }
            }
            if session.isIncomplete || session.taps.contains(where: \.failed) {
                rebuild = true
            }
        } else {
            rebuild = true
        }
        if rebuild {
            let key = output.uid + (sink == nil ? "|" : "|all|") + targets.map(\.id).joined(separator: ",")
            if forceRebuild || retry == nil || retry?.key != key || now >= retry!.after {
                replaceSession(with: targets, excluded: excluded, output: output, key: key)
            }
        }
        guard let session else { return }

        if sink == nil ? targets.contains(where: \.isPlaying) : others.contains(where: \.isPlaying) {
            session.lastPlaying = now
            if !session.isRunning {
                session.startIO()
            }
        } else if session.isRunning, now.timeIntervalSince(session.lastPlaying) > Self.idleStop {
            session.stopIO()
        }
    }

    /// The device whose rate the sound for a sink is mixed at. One made for speech would take away
    /// the highs, and Bluetooth headphones may be about to go, so another stands in for these; it stays
    /// silent.
    private static func clock(insteadOf output: AudioDevice) -> AudioDevice {
        func isGood(_ device: AudioDevice) -> Bool {
            BluetoothAddress.of(deviceUID: device.uid) == nil && AudioSystem.sampleRate(device.id) >= 44100
        }
        if isGood(output) { return output }
        return AudioSystem.devices().first { $0.outputChannels > 0 && !$0.isVirtual && isGood($0) } ?? output
    }

    /// Stops IO and removes every tap, so all apps play as normal again.
    func teardown() {
        listen(to: [])
        retry = nil
        endSession()
    }

    /// Builds the new session before taking the old one down, so the apps stay muted at the
    /// source throughout: a rebuild is a brief gap, never a burst at full volume. If the new one
    /// can't be built, the old one stays while it still plays to this output (and hasn't stalled).
    private func replaceSession(with targets: [AudioApp], excluded: [AudioObjectID], output: AudioDevice, key: String) {
        let old = session
        guard let new = Session.make(for: targets, excluded: excluded, output: output, gain: gain(for:),
                                     levels: levels, sink: sink) else {
            noteFailure(key)
            if let old, old.stalled || old.sink !== sink || old.output.uid != output.uid
                || !AudioSystem.deviceIDs().contains(old.aggregate) {
                endSession()
            }
            return
        }
        if new.isIncomplete {
            noteFailure(key)
        } else {
            retry = nil
        }
        if let old {
            new.lastPlaying = old.lastPlaying
            let wasRunning = old.isRunning
            old.stopIO()
            if wasRunning {
                new.startIO()
            }
            old.destroy()
        }
        session = new
    }

    private func endSession() {
        guard let session else { return }
        session.destroy()
        self.session = nil
    }

    /// Waits 2, 4, 8 … up to `maxRetryWait` seconds before the same session is tried again.
    private func noteFailure(_ key: String) {
        let failures = retry?.key == key ? (retry?.failures ?? 0) + 1 : 1
        let wait = min(pow(2, Double(failures)), Self.maxRetryWait)
        retry = (key, failures, Date().addingTimeInterval(wait))
        Log.write("app volume: trying again in \(Int(wait)) s")
    }

    private func isAdjusted(_ appID: String) -> Bool {
        (gains[appID]?.value ?? 1) < 1
    }

    private func gain(for app: AudioApp) -> AppGain {
        if let gain = gains[app.id] { return gain }
        let gain = AppGain(1)
        gains[app.id] = gain
        return gain
    }

    private func scheduleReconcile(after delay: TimeInterval) {
        pendingReconcile?.invalidate()
        pendingReconcile = MainThread.run(after: delay) { [weak self] in self?.reconcile() }
    }

    private func requestAccess() {
        accessRequested = true
        AudioCapturePermission.requestAccess { [weak self] granted in
            Log.write("app volume: audio capture access \(granted ? "granted" : "denied")")
            self?.reconcile()
        }
    }

    /// Keeps a "started or stopped playing" listener on each of these processes.
    private func listen(to processes: [AudioObjectID]) {
        let wanted = Set(processes)
        processListeners = processListeners.filter { wanted.contains($0.key) }
        for process in wanted where processListeners[process] == nil {
            processListeners[process] = AudioSystem.observe(process, kAudioProcessPropertyIsRunningOutput) {
                [weak self] in self?.reconcile()
            }
        }
    }
}

// MARK: - Session

/// The taps, the aggregate device that plays them and its IO proc.
@MainActor
private final class Session {
    final class Tap {
        let appID: String
        let id: AudioObjectID
        let uid: String
        private(set) var processes: [AudioObjectID]
        /// Its process list couldn't be updated: not tried again, the session is rebuilt instead.
        private(set) var failed = false
        private let description: CATapDescription

        init(appID: String, id: AudioObjectID, uid: String, processes: [AudioObjectID], description: CATapDescription) {
            self.appID = appID
            self.id = id
            self.uid = uid
            self.processes = processes
            self.description = description
        }

        /// Follows the app's processes as helpers start and quit, without rebuilding.
        func update(processes: [AudioObjectID]) {
            description.processes = processes
            do {
                try AudioHardwareTap(id: id).setDescription(description)
                self.processes = processes
            } catch {
                failed = true
                Log.write("app volume: could not update the \(appID) tap: \(error)")
            }
        }
    }

    /// `Tap.appID` of the tap on everything without a tap of its own; its processes are the ones
    /// it leaves out.
    static let restID = ""

    let output: AudioDevice
    let aggregate: AudioDeviceID
    let sampleRate: Double
    /// Takes the mix in place of the output device.
    let sink: (any SystemAudioSink)?
    /// The apps the session was built for, in order; an app whose tap failed has none in `taps`.
    let appIDs: [String]
    let taps: [Tap]
    /// See `Redirector.Session.ioProcBits`.
    private let ioProcBits: UInt
    private(set) var isRunning = false
    var lastPlaying = Date()
    var lastSequence: UInt64 = 0
    var lastProgress = Date()
    /// Its audio stopped flowing; replaced, not kept, if a new session can't be built.
    var stalled = false

    private var ioProc: AudioDeviceIOProcID? { unsafeBitCast(ioProcBits, to: AudioDeviceIOProcID?.self) }

    var isIncomplete: Bool { taps.count < appIDs.count + (sink == nil ? 0 : 1) }

    private let levels: Levels

    private init(output: AudioDevice, aggregate: AudioDeviceID, appIDs: [String], taps: [Tap],
                 ioProc: AudioDeviceIOProcID, levels: Levels, sampleRate: Double, sink: (any SystemAudioSink)?) {
        self.levels = levels
        self.sampleRate = sampleRate
        self.sink = sink
        self.output = output
        self.aggregate = aggregate
        self.appIDs = appIDs
        self.taps = taps
        ioProcBits = unsafeBitCast(ioProc, to: UInt.self)
    }

    /// Taps the apps and wraps the taps and the output in an aggregate device with an IO proc
    /// installed (not started). An app that can't be tapped (it may have just quit) is left
    /// out (`isIncomplete`). nil, with nothing left behind, if no app could be tapped or a
    /// later step fails. With a `sink`, another tap takes everything but the `excluded`
    /// processes, and the mix goes to the sink instead of the output.
    static func make(for apps: [AudioApp], excluded: [AudioObjectID], output: AudioDevice,
                     gain: (AudioApp) -> AppGain, levels: Levels, sink: (any SystemAudioSink)?) -> Session? {
        var taps: [Tap] = []
        var gains: [AppGain] = []
        var tapped: [String] = []
        func fail(_ reason: String) -> Session? {
            Log.write("app volume: \(reason)")
            taps.forEach { AudioHardwareDestroyProcessTap($0.id) }
            return nil
        }
        func tap(_ description: CATapDescription, id: String, name: String, processes: [AudioObjectID], gain: AppGain) {
            description.name = "DeskHub \(name)"
            description.isPrivate = true
            description.muteBehavior = .muted
            var tapID = AudioObjectID(kAudioObjectUnknown)
            let status = AudioHardwareCreateProcessTap(description, &tapID)
            guard status == noErr, tapID != kAudioObjectUnknown else {
                Log.write("app volume: could not tap \(name) (error \(status))")
                return
            }
            let uid = (try? AudioHardwareTap(id: tapID).uid) ?? description.uuid.uuidString
            taps.append(Tap(appID: id, id: tapID, uid: uid, processes: processes, description: description))
            gains.append(gain)
            tapped.append(name)
        }
        for app in apps {
            tap(CATapDescription(stereoMixdownOfProcesses: app.processes), id: app.id, name: app.name,
                processes: app.processes, gain: gain(app))
        }
        if sink != nil {
            tap(CATapDescription(stereoGlobalTapButExcludeProcesses: excluded), id: restID, name: "all other sound",
                processes: excluded, gain: AppGain(1))
        }
        guard !taps.isEmpty else { return fail("no app could be tapped") }
        guard let aggregate = AudioSystem.createTapAggregate(output: output, tapUIDs: taps.map(\.uid)) else {
            return fail("could not combine the taps with \(output.name)")
        }

        let sampleRate = AudioSystem.sampleRate(aggregate)
        let mixer = AppMixer(gains: gains, levels: levels, sampleRate: sampleRate, sink: sink)
        var ioProc: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregate, nil) { _, inputData, _, outputData, _ in
            mixer.render(
                input: UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData)),
                output: UnsafeMutableAudioBufferListPointer(outputData))
        }
        guard status == noErr, let ioProc else {
            AudioSystem.destroyAggregate(aggregate)
            return fail("could not install the app volume callback (error \(status))")
        }
        // The output device's own inputs (a headset microphone) come first; leave them off so
        // the microphone isn't opened.
        AudioSystem.useOnlyLastInputStreams(aggregate, ioProc: ioProc, count: taps.count)

        let streams = (try? AudioHardwareDevice(id: aggregate).inputStreamConfiguration.map(\.mNumberChannels)) ?? []
        Log.write("app volume: tapping \(tapped.joined(separator: ", ")) → \(sink == nil ? output.name : "headphones") · "
            + "\(formatSampleRate(sampleRate)), input streams \(streams)")
        return Session(output: output, aggregate: aggregate, appIDs: apps.map(\.id), taps: taps, ioProc: ioProc,
                       levels: levels, sampleRate: sampleRate, sink: sink)
    }

    func startIO() {
        let status = AudioDeviceStart(aggregate, ioProc)
        isRunning = status == noErr
        lastSequence = levels.sequence.load(ordering: .acquiring)
        lastProgress = Date()
        if isRunning { sink?.begin(sampleRate: sampleRate) }
        Log.write(isRunning ? "app volume: playing" : "app volume: could not start (error \(status))")
    }

    func stopIO() {
        guard isRunning else { return }
        AudioDeviceStop(aggregate, ioProc)
        isRunning = false
        sink?.end()
        Log.write("app volume: idle")
    }

    func destroy() {
        stopIO()
        if let ioProc { AudioDeviceDestroyIOProcID(aggregate, ioProc) }
        AudioSystem.destroyAggregate(aggregate)
        taps.forEach { AudioHardwareDestroyProcessTap($0.id) }
        Log.write("app volume: taps removed")
    }
}

// MARK: - IO thread

/// One app's volume as a linear gain: set on the main thread, read by the IO thread.
final class AppGain: Sendable {
    private let bits: Atomic<UInt32>

    init(_ value: Float) {
        bits = Atomic(value.bitPattern)
    }

    var value: Float { Float(bitPattern: bits.load(ordering: .relaxed)) }

    func set(_ value: Float) {
        bits.store(value.bitPattern, ordering: .relaxed)
    }
}

/// Mixes the taps, the last input streams (one per app, stereo or mono), into the first two
/// output channels, each at its app's gain. A gain change ramps over one buffer so a slider
/// drag doesn't click. `render` runs on the CoreAudio IO thread: no locks, no allocation.
final class AppMixer: @unchecked Sendable {
    private let gains: [AppGain]
    private let levels: Levels
    private let framesPerReport: Int
    /// Takes the mix in place of the output, which is then left silent.
    private let sink: (any SystemAudioSink)?
    /// Where the mix for the sink is made: in stereo, whatever the output has.
    private let mix: UnsafeMutablePointer<Float>?
    private static let mixFrames = 16384
    /// The gain each tap ended the last buffer at.
    private let applied: UnsafeMutablePointer<Float>

    private var inputSum = 0.0, outputSum = 0.0
    private var inputPeak: Float = 0, outputPeak: Float = 0
    private var frames = 0
    /// Frames read across all taps, for the input average.
    private var inputFrames = 0

    init(gains: [AppGain], levels: Levels, sampleRate: Double, sink: (any SystemAudioSink)? = nil) {
        self.sink = sink
        mix = sink == nil ? nil : .allocate(capacity: Self.mixFrames * 2)
        self.gains = gains
        self.levels = levels
        framesPerReport = max(1, Int((sampleRate > 0 ? sampleRate : 48000) / 10))
        applied = .allocate(capacity: max(gains.count, 1))
        for (index, gain) in gains.enumerated() {
            applied[index] = gain.value
        }
    }

    deinit {
        applied.deallocate()
        mix?.deallocate()
    }

    func render(input: UnsafeMutableAudioBufferListPointer, output: UnsafeMutableAudioBufferListPointer) {
        let size = MemoryLayout<Float>.size
        let firstTap = input.count - gains.count
        guard firstTap >= 0 else { return }

        // The first two output channels, wherever they are; the output arrives zeroed.
        var left: (samples: UnsafeMutablePointer<Float>, stride: Int)?
        var right: (samples: UnsafeMutablePointer<Float>, stride: Int)?
        var frameCount = Int.max
        for buffer in output where buffer.mNumberChannels > 0 {
            guard let data = buffer.mData else { continue }
            let width = Int(buffer.mNumberChannels)
            frameCount = min(frameCount, Int(buffer.mDataByteSize) / (size * width))
            let samples = data.assumingMemoryBound(to: Float.self)
            for channel in 0..<width where right == nil {
                if left == nil { left = (samples + channel, width) } else { right = (samples + channel, width) }
            }
        }
        if let mix {
            left = (mix, 2)
            right = (mix + 1, 2)
            frameCount = frameCount == Int.max ? 0 : min(frameCount, Self.mixFrames)
            mix.update(repeating: 0, count: frameCount * 2)
        }
        guard let left, frameCount != Int.max, frameCount > 0 else { return }

        for tap in 0..<gains.count {
            let buffer = input[firstTap + tap]
            guard let data = buffer.mData, buffer.mNumberChannels > 0 else { continue }
            let width = Int(buffer.mNumberChannels)
            let count = min(frameCount, Int(buffer.mDataByteSize) / (size * width))
            guard count > 0 else { continue }
            let samples = data.assumingMemoryBound(to: Float.self)
            let target = gains[tap].value
            let step = (target - applied[tap]) / Float(count)
            var gain = applied[tap]
            inputFrames += count
            for index in 0..<count {
                gain += step
                let l = samples[index * width]
                let r = width > 1 ? samples[index * width + 1] : l
                inputSum += Double(l * l + r * r)
                inputPeak = max(inputPeak, abs(l), abs(r))
                if let right {
                    left.samples[index * left.stride] += l * gain
                    right.samples[index * right.stride] += r * gain
                } else {
                    left.samples[index * left.stride] += (l + r) * 0.5 * gain
                }
            }
            applied[tap] = target
        }

        // Meter what was written.
        for index in 0..<frameCount {
            let l = left.samples[index * left.stride]
            let r = right.map { $0.samples[index * $0.stride] } ?? l
            outputSum += Double(l * l + r * r)
            outputPeak = max(outputPeak, abs(l), abs(r))
        }
        if let sink, let right {
            sink.push(left: left.samples, leftStride: left.stride,
                      right: right.samples, rightStride: right.stride, count: frameCount)
        }
        frames += frameCount
        if frames >= framesPerReport {
            let samples = Double(frames * 2)
            levels.publish(Levels.Snapshot(
                // Per tap: the average app's level before its gain.
                inputRMS: (inputSum / Double(max(inputFrames, 1) * 2)).squareRoot(),
                inputPeak: Double(inputPeak),
                outputRMS: (outputSum / samples).squareRoot(),
                outputPeak: Double(outputPeak)))
            inputSum = 0
            outputSum = 0
            inputPeak = 0
            outputPeak = 0
            frames = 0
            inputFrames = 0
        }
    }
}
