import AppKit
import CoreAudio

/// An app with audio connections, gathered from all its processes: browsers and Electron apps
/// play from helper processes, Safari from a WebKit process. All simulators count as one app.
struct AudioApp: Equatable, Identifiable {
    /// The app's bundle ID; "simulator" for simulators.
    let id: String
    let name: String
    let bundleURL: URL?
    /// The app's CoreAudio process objects, its own and its helpers'.
    let processes: [AudioObjectID]
    /// True while any of its processes is playing.
    let isPlaying: Bool
}

/// One CoreAudio client process and the app it belongs to.
struct AudioClientProcess: Equatable {
    let object: AudioObjectID
    let isPlaying: Bool
    /// The app responsible for the process, or `Simulators.app` if it runs in a simulator;
    /// nil for daemons and other processes with neither.
    let app: AppIdentity?

    struct AppIdentity: Equatable {
        let bundleID: String
        let name: String
        let bundleURL: URL?
    }
}

extension AudioApp {
    /// Groups processes by app, leaving out processes with no app and the excluded bundle IDs.
    /// Sorted by name.
    static func group(_ processes: [AudioClientProcess], excluding excluded: Set<String> = []) -> [AudioApp] {
        var order: [String] = []
        var byApp: [String: (app: AudioClientProcess.AppIdentity, objects: [AudioObjectID], playing: Bool)] = [:]
        for process in processes {
            guard let app = process.app, !excluded.contains(app.bundleID) else { continue }
            if var entry = byApp[app.bundleID] {
                entry.objects.append(process.object)
                entry.playing = entry.playing || process.isPlaying
                byApp[app.bundleID] = entry
            } else {
                order.append(app.bundleID)
                byApp[app.bundleID] = (app, [process.object], process.isPlaying)
            }
        }
        return order.compactMap { id in
            byApp[id].map {
                AudioApp(id: id, name: $0.app.name, bundleURL: $0.app.bundleURL,
                         processes: $0.objects.sorted(), isPlaying: $0.playing)
            }
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Reads CoreAudio's client processes and finds the app behind each.
@MainActor
enum AudioProcesses {
    /// The responsible app per process object, kept until the object goes away (a process's
    /// app never changes). A process with no app found is looked up again after
    /// `retryLookup`: a helper can open audio before macOS has registered its app.
    private static var appCache: [AudioObjectID: (app: AudioClientProcess.AppIdentity?, checked: Date)] = [:]
    private static let retryLookup: TimeInterval = 2

    /// DeskHub's own process object; nil until it has used audio.
    static var own: AudioObjectID? {
        (try? AudioHardwareSystem.shared.process(for: getpid()))?.id
    }

    static func current() -> [AudioClientProcess] {
        let processes = (try? AudioHardwareSystem.shared.processes) ?? []
        let live = Set(processes.map(\.id))
        appCache = appCache.filter { live.contains($0.key) }
        let now = Date()
        return processes.map { process in
            let app: AudioClientProcess.AppIdentity?
            if let cached = appCache[process.id],
               cached.app != nil || now.timeIntervalSince(cached.checked) < retryLookup {
                app = cached.app
            } else {
                app = (try? process.pid).flatMap { responsibleApp($0) ?? Simulators.app(for: $0) }
                appCache[process.id] = (app, now)
            }
            return AudioClientProcess(
                object: process.id, isPlaying: (try? process.isRunningOutput) ?? false, app: app)
        }
    }

    /// The app (regular or menu bar) responsible for a process: itself, or the app that launched
    /// it, as macOS tracks for privacy prompts.
    private static func responsibleApp(_ pid: pid_t) -> AudioClientProcess.AppIdentity? {
        let owner = responsiblePID(pid)
        let app = NSRunningApplication(processIdentifier: owner) ?? NSRunningApplication(processIdentifier: pid)
        guard let app, app.activationPolicy != .prohibited, let bundleID = app.bundleIdentifier else { return nil }
        return .init(bundleID: bundleID, name: app.localizedName ?? bundleID, bundleURL: app.bundleURL)
    }

    private typealias ResponsiblePIDFunction = @convention(c) (pid_t) -> pid_t

    /// `responsibility_get_pid_responsible_for_pid`, private to libSystem; nil if it is gone.
    private static let responsibleFunction: ResponsiblePIDFunction? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        else { return nil }
        return unsafeBitCast(symbol, to: ResponsiblePIDFunction.self)
    }()

    private static func responsiblePID(_ pid: pid_t) -> pid_t {
        guard let responsibleFunction else { return pid }
        let owner = responsibleFunction(pid)
        return owner > 0 ? owner : pid
    }
}

/// Whether DeskHub may capture other apps' audio ("System Audio Recording Only" in Privacy &
/// Security), which taps need.
enum AudioCaptureAccess: Equatable {
    case granted, denied, unknown
}

/// The audio capture permission, through the private TCC framework: macOS has no public way to
/// check it, and a tap made without it is silent, which would silence the app being tapped.
enum AudioCapturePermission {
    private static let service = "kTCCServiceAudioCapture" as CFString
    private typealias PreflightFunction = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias RequestFunction = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static let framework = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let preflight: PreflightFunction? = framework
        .flatMap { dlsym($0, "TCCAccessPreflight") }
        .map { unsafeBitCast($0, to: PreflightFunction.self) }
    private static let request: RequestFunction? = framework
        .flatMap { dlsym($0, "TCCAccessRequest") }
        .map { unsafeBitCast($0, to: RequestFunction.self) }

    static var status: AudioCaptureAccess {
        // Without the private calls, assume access: making a tap then asks macOS's own prompt.
        guard let preflight else { return .granted }
        switch preflight(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    /// Shows macOS's prompt if the user hasn't answered it yet; `done` runs on the main thread.
    static func requestAccess(_ done: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard let request else {
            MainThread.run { done(true) }
            return
        }
        request(service, nil) { granted in
            MainThread.run { done(granted) }
        }
    }
}
