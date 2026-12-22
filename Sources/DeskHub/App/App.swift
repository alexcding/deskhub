import AppKit
import AVFoundation

// Launch arguments:
//   --log        print state changes and one level line per second to stdout
//   --selftest   exercise gain and sample-rate switching once, then keep running (implies --log)
//   --render DIR write panel.png of the panel into DIR (with --selftest)
//   --menutest   open the panel, step through the tabs, log the panel size per tab (implies --log);
//                with --render DIR also saves one PNG per tab
//   --scantest   run one network scan and log how many devices and names were found (implies --log)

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
    private lazy var appVolumes = AppVolumeEngine(settings: settings)
    private lazy var appModel = AppViewModel(settings: settings, redirector: redirector, appVolumeService: appVolumes,
                                               audioRouter: appVolumes, headphoneLink: BluetoothHeadphoneLink(),
                                               bluetoothHeadphones: LiveBluetoothHeadphoneService(),
                                               readMacOSCodecs: { await MacOSCodecLog.read() })
    private var statusController: StatusController?
    private lazy var settingsWindow = SettingsWindowController(model: appModel)
    private var tickTimer: Timer?
    private var pendingDeviceChange: Timer?
    private let brightnessKeys = BrightnessKeys()
    /// Checks the brightness keys again: every few seconds while Accessibility access is
    /// missing, and now and then once running, in case access was taken away.
    private var brightnessKeysRetry: Timer?
    private var brightnessKeysStarted = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = CommandLine.arguments
        Log.enabled = arguments.contains("--log") || arguments.contains("--selftest")
            || arguments.contains("--menutest") || arguments.contains("--scantest")

        if let bundleID = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
            Log.write("already running, exiting")
            NSApp.terminate(nil)
            return
        }

        settings.adoptSystemDefaultsIfNeeded()
        settings.importWakeMenuPCsIfNeeded()
        settings.importIScreenMenuSettingsIfNeeded()
        let controller = StatusController(model: appModel, redirector: redirector)
        statusController = controller
        redirector.onStateChange = { [weak controller] in controller?.stateChanged() }
        appModel.onShowSettings = { [weak self] in
            self?.statusController?.closePanel()
            self?.settingsWindow.show()
        }

        appModel.sound.startWatchingDevices()
        appVolumes.start()
        appModel.headphoneStream.onButton = SystemActions.press
        appModel.headphoneStream.onPlay = SystemActions.play
        appModel.headphoneStream.onPause = { SystemActions.press(.pause) }
        appModel.headphoneStream.start()
        AudioSystem.onSystemChange(kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
            MainThread.run(after: 0.7) {
                // It must know of any device that came or went with it, which `devicesChanged` may not
                // have told yet: that waits for the changes to end.
                self?.appModel.headphoneStream.devicesChanged()
                self?.appModel.headphoneStream.outputChanged()
            }
        }
        AudioSystem.onDevicesChanged { [weak self] in
            MainActor.assumeIsolated { self?.devicesChanged() }
        }
        // `queue: nil` plus MainThread.run: the main operation queue is not drained while a
        // menu is tracking, so a monitor plugged in then would go unnoticed until it closed.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainThread.run {
                MainThread.run(after: 2) {
                    self?.redirector.reconcile(forceRestart: true)
                    self?.appVolumes.reconcile(forceRebuild: true)
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainThread.run { self?.appModel.displaysChanged() }
        }

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer

        registerLoginItemOnFirstLaunch()
        requestPermission()
        setUpBrightnessKeys()
        appModel.startLampAutomationIfPossible()

        let renderDirectory = arguments.firstIndex(of: "--render").flatMap {
            arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil
        }
        if arguments.contains("--selftest") {
            runSelfTest(renderDirectory: renderDirectory)
        }
        if arguments.contains("--scantest") {
            MainThread.run(after: 2) { [weak self] in self?.runScanTest() }
        }
        if arguments.contains("--menutest") {
            MainThread.run(after: 3) { [weak self] in self?.statusController?.runMenuTest(directory: renderDirectory) }
        }
    }

    /// Headphones DeskHub plays to, or on the way there or back, are given back to macOS before it goes.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard appModel.headphoneStream.needsShutDown else { return .terminateNow }
        Task {
            await appModel.headphoneStream.shutDown()
            // Until macOS has surely kept the headphones' volume it was told.
            await MainThread.pause(HeadphoneStreamViewModel.volumeCheckTime + 0.2)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        redirector.stop()
        appVolumes.teardown()
        // Gives the keyboards their brightness keys back.
        brightnessKeys.stop()
    }

    // MARK: Brightness keys

    /// The brightness keys act on the display under the pointer: one step per press (finer
    /// with ⌥⇧), with the system's pop-up on that display.
    private func setUpBrightnessKeys() {
        brightnessKeys.onKey = { [weak self] up, fine, display in
            guard let value = self?.appModel.displays.stepBrightness(ofDisplay: display, up: up, steps: fine ? 64 : 16)
            else {
                Log.write("brightness key: display \(display) can't be set")
                return
            }
            Log.write("brightness key: display \(display) \(up ? "up" : "down") to \(Int((value * 100).rounded()))%")
            BrightnessHUD.show(value, on: display)
        }
        brightnessKeys.canHandle = { [weak self] display in
            guard let model = self?.appModel, model.brightnessKeysFollowPointer else { return false }
            return model.displays.canStepBrightness(ofDisplay: display)
        }
        // The volume keys set the headphones' volume while DeskHub plays to them.
        brightnessKeys.onVolumeKey = { [weak self] key, fine in
            guard let stream = self?.appModel.headphoneStream, stream.isActive else { return false }
            let step = fine ? 1.0 / 64 : 1.0 / 16
            switch key {
            case .up: stream.volume += step
            case .down: stream.volume -= step
            case .mute: stream.toggleMute()
            }
            if let display = BrightnessKeys.displayUnderPointer() {
                BrightnessHUD.show(stream.isMuted ? 0 : stream.volume, on: display, image: stream.isMuted ? .muted : .volume)
            }
            return true
        }
        appModel.onBrightnessKeysChange = { [weak self] in self?.applyBrightnessKeys(askForAccess: true) }
        appModel.headphoneStream.onEnabledChange = { [weak self] in
            guard let self else { return }
            self.applyBrightnessKeys(askForAccess: self.appModel.headphoneStream.isEnabled)
        }
        applyBrightnessKeys(askForAccess: !settings.brightnessKeysAccessRequested)
    }

    /// Starts or stops catching the keys: for the setting, or for the volume keys to set the volume
    /// of headphones DeskHub plays to. Without Accessibility access it asks macOS for it (if
    /// `askForAccess`) and tries again every few seconds until granted.
    private func applyBrightnessKeys(askForAccess: Bool) {
        brightnessKeysRetry?.invalidate()
        brightnessKeysRetry = nil
        guard appModel.brightnessKeysFollowPointer || appModel.headphoneStream.isEnabled else {
            brightnessKeysStarted = false
            brightnessKeys.stop()
            appModel.brightnessKeysHaveAccess = true
            return
        }
        if AXIsProcessTrusted(), brightnessKeys.start() {
            if !brightnessKeysStarted {
                appModel.displays.refresh()  // probe the monitors now, so the first press works
                Log.write("brightness keys: on")
            }
            appModel.brightnessKeysHaveAccess = true
            brightnessKeysStarted = true
            // Access can be taken away later; check now and then, and stop if it was.
            scheduleBrightnessKeysCheck(after: 10)
            return
        }
        brightnessKeysStarted = false
        brightnessKeys.stop()
        appModel.brightnessKeysHaveAccess = false
        if askForAccess {
            settings.brightnessKeysAccessRequested = true
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        }
        scheduleBrightnessKeysCheck(after: 3)
    }

    private func scheduleBrightnessKeysCheck(after seconds: TimeInterval) {
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyBrightnessKeys(askForAccess: false) }
        }
        RunLoop.main.add(timer, forMode: .common)
        brightnessKeysRetry = timer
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
            try LiveLoginItemService().setEnabled(true)
            settings.loginItemConfigured = true
            Log.write("registered as login item")
        } catch {
            Log.write("login item registration failed: \(error)")
        }
    }

    // MARK: Keeping the redirect alive

    private func devicesChanged() {
        pendingDeviceChange?.invalidate()
        pendingDeviceChange = MainThread.run(after: 0.5) { [weak self] in
            self?.appModel.sound.devicesChanged()
            self?.appModel.headphoneStream.devicesChanged()
            self?.redirector.reconcile()
        }
    }

    private func tick() {
        redirector.tick()
        appVolumes.tick()
        if Log.enabled, appVolumes.isRunning {
            let levels = appVolumes.levels.snapshot()
            Log.write(String(format: "apps in %.4f rms  out %.4f rms", levels.inputRMS, levels.outputRMS))
        }
        guard Log.enabled, redirector.isRunning else { return }
        let levels = redirector.levels.snapshot()
        func dB(_ linear: Double) -> String {
            linear > 0 ? String(format: "%6.1f", 20 * log10(linear)) : "  -inf"
        }
        Log.write("in \(dB(levels.inputRMS)) rms \(dB(levels.inputPeak)) peak  |  "
            + "out \(dB(levels.outputRMS)) rms \(dB(levels.outputPeak)) peak")
    }


    // MARK: Self-test

    /// Runs the PCs network scan once and logs what it found, without listing addresses.
    private func runScanTest() {
        let pcs = appModel.pcs
        Log.write("scantest: scanning (up to about 12 s)")
        pcs.scan()
        func report(attempt: Int) {
            MainThread.run(after: 1) {
                if pcs.isScanning, attempt < 30 {
                    report(attempt: attempt + 1)
                    return
                }
                Log.write("scantest: \(pcs.discovered.count) devices found")
                // Names arrive afterwards as reverse DNS and NetBIOS answer.
                MainThread.run(after: 6) {
                    let named = pcs.discovered.filter { !$0.name.isEmpty }.count
                    let saved = pcs.discovered.filter { pcs.isSaved($0) }.count
                    Log.write("scantest: \(named) of \(pcs.discovered.count) have names, \(saved) already saved; done")
                }
            }
        }
        report(attempt: 0)
    }

    /// Drives the same code paths as the panel: gain change, sample-rate switch and back.
    private func runSelfTest(renderDirectory: String?) {
        let originalGain = settings.gainDB
        MainThread.run(after: 5) { [weak self] in
            guard let self else { return }
            Log.write("selftest: gain \(originalGain) -> \(originalGain - 10) dB")
            self.settings.gainDB = originalGain - 10
            self.redirector.reconcile()
        }
        MainThread.run(after: 8) { [weak self] in
            guard let self else { return }
            self.settings.gainDB = originalGain
            self.redirector.reconcile()
            let rates = self.redirector.availableSampleRates()
            let current = self.redirector.currentSampleRate()
            Log.write("selftest: gain restored; rates \(rates.map(formatSampleRate)), "
                + "current \(current.map(formatSampleRate) ?? "?")")
            guard let current, let other = rates.first(where: { $0 != current }) else {
                Log.write("selftest: no alternative sample rate to try")
                return
            }
            self.redirector.setSampleRate(other)
            MainThread.run(after: 4) { [weak self] in
                Log.write("selftest: switching back to \(formatSampleRate(current))")
                self?.redirector.setSampleRate(current)
            }
        }
        MainThread.run(after: 16) { [weak self] in
            if let renderDirectory {
                self?.statusController?.renderPanel(to: "\(renderDirectory)/panel.png")
            }
            Log.write("selftest: done")
        }
    }
}
