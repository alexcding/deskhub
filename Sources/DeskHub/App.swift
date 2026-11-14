import AppKit
import AVFoundation
import ServiceManagement

// Launch arguments:
//   --log        print state changes and one level line per second to stdout
//   --selftest   exercise gain and sample-rate switching once, then keep running (implies --log)
//   --render DIR write panel.png of the panel into DIR (with --selftest)
//   --menutest   open the menu, step through the tabs, log the menu size per tab (implies --log);
//                with --render DIR also saves one PNG per tab

@main
enum Main {
    @MainActor
    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = Settings()
    private lazy var redirector = Redirector(settings: settings)
    private lazy var panelModel = PanelModel(settings: settings, redirector: redirector)
    private var statusController: StatusController?
    private var tickTimer: Timer?
    private var pendingDeviceChange: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = CommandLine.arguments
        Log.enabled = arguments.contains("--log") || arguments.contains("--selftest")
            || arguments.contains("--menutest")

        if let bundleID = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
            Log.write("already running, exiting")
            NSApp.terminate(nil)
            return
        }

        settings.adoptSystemDefaultsIfNeeded()
        let controller = StatusController(model: panelModel, redirector: redirector)
        statusController = controller
        redirector.onStateChange = { [weak controller] in controller?.stateChanged() }

        AudioSystem.onDevicesChanged { [weak self] in
            MainActor.assumeIsolated { self?.devicesChanged() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.after(2) { $0.redirector.reconcile(forceRestart: true) } }
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.panelModel.displaysChanged() }
        }

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer

        registerLoginItemOnFirstLaunch()
        requestPermission()

        let renderDirectory = arguments.firstIndex(of: "--render").flatMap {
            arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil
        }
        if arguments.contains("--selftest") {
            runSelfTest(renderDirectory: renderDirectory)
        }
        if arguments.contains("--menutest") {
            after(3) { $0.statusController?.runMenuTest(directory: renderDirectory) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        redirector.stop()
    }

    // MARK: Permission and login item

    /// macOS guards every audio input behind the microphone permission.
    private func requestPermission() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            permissionResolved(granted: true)
        case .notDetermined:
            redirector.reconcile()
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                MainThread.run { self.permissionResolved(granted: granted) }
            }
        default:
            permissionResolved(granted: false)
        }
    }

    private func permissionResolved(granted: Bool) {
        Log.write("microphone permission: \(granted ? "granted" : "denied")")
        redirector.permission = granted ? .granted : .denied
        redirector.reconcile()
        statusController?.stateChanged()
    }

    /// Registers the login item once, and only from /Applications so the item has a stable path.
    private func registerLoginItemOnFirstLaunch() {
        guard !settings.loginItemConfigured, Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        do {
            try SMAppService.mainApp.register()
            settings.loginItemConfigured = true
            Log.write("registered as login item")
        } catch {
            Log.write("login item registration failed: \(error)")
        }
    }

    // MARK: Keeping the redirect alive

    private func devicesChanged() {
        pendingDeviceChange?.invalidate()
        pendingDeviceChange = MainThread.run(after: 0.5) { [weak self] in self?.redirector.reconcile() }
    }

    private func tick() {
        redirector.tick()
        guard Log.enabled, redirector.isRunning else { return }
        let levels = redirector.levels.snapshot()
        func dB(_ linear: Double) -> String {
            linear > 0 ? String(format: "%6.1f", 20 * log10(linear)) : "  -inf"
        }
        Log.write("in \(dB(levels.inputRMS)) rms \(dB(levels.inputPeak)) peak  |  "
            + "out \(dB(levels.outputRMS)) rms \(dB(levels.outputPeak)) peak")
    }

    private func after(_ seconds: Double, _ body: @escaping @MainActor (AppDelegate) -> Void) {
        MainThread.run(after: seconds) { [weak self] in
            if let self { body(self) }
        }
    }

    // MARK: Self-test

    /// Drives the same code paths as the menu: gain change, sample-rate switch and back.
    private func runSelfTest(renderDirectory: String?) {
        let originalGain = settings.gainDB
        after(5) { app in
            Log.write("selftest: gain \(originalGain) -> \(originalGain - 10) dB")
            app.settings.gainDB = originalGain - 10
            app.redirector.reconcile()
        }
        after(8) { app in
            app.settings.gainDB = originalGain
            app.redirector.reconcile()
            let rates = app.redirector.availableSampleRates()
            let current = app.redirector.currentSampleRate()
            Log.write("selftest: gain restored; rates \(rates.map(formatSampleRate)), "
                + "current \(current.map(formatSampleRate) ?? "?")")
            guard let current, let other = rates.first(where: { $0 != current }) else {
                Log.write("selftest: no alternative sample rate to try")
                return
            }
            app.redirector.setSampleRate(other)
            app.after(4) { app in
                Log.write("selftest: switching back to \(formatSampleRate(current))")
                app.redirector.setSampleRate(current)
            }
        }
        after(16) { app in
            if let renderDirectory {
                app.statusController?.renderPanel(to: "\(renderDirectory)/panel.png")
            }
            Log.write("selftest: done")
        }
    }
}
