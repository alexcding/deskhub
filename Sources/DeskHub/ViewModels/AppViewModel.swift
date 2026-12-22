import Foundation
import Observation

/// The app's state, one view model per feature, plus navigation and the login item. Owned by
/// the app delegate; views take it (or one of its feature models) as a plain `let`.
///
/// Lifecycle: nothing is read from the system until a presenter (the panel window or the Settings
/// window) appears. While at least one is visible this object runs the only timer: a full
/// refresh every second, skipped while a mouse button is down (a refresh takes long enough on
/// the main thread to make a slider drag stutter). Feature view models have no timers of their own.
@MainActor
@Observable
final class AppViewModel: AssignsChanges {
    let redirect: RedirectViewModel
    let sound: SoundViewModel
    /// Per-app volume, on the Sound tab.
    let appVolumes: AppVolumesViewModel
    /// DeskHub's own Bluetooth stream to headphones.
    let headphoneStream: HeadphoneStreamViewModel
    /// Connected Bluetooth headphones and their codecs.
    let headphones: HeadphonesViewModel
    let displays: DisplaysViewModel
    /// The monitor light bar; check `lightBar.isConnected` before showing its controls.
    let lightBar: LightBarModel
    /// Philips Hue lights that follow the light bar.
    let hue: HueViewModel
    /// Saved PCs with Wake-on-LAN.
    let pcs: PCsViewModel

    /// True while another program (iScreen Menu) is running that automates the lamp. DeskHub
    /// holds its own lamp automation back until that program quits.
    private(set) var isLampAutomationBlocked = false

    /// The section the Settings window shows.
    var settingsSection = SettingsSection.redirect
    private var storedTab: PanelTab
    private var storedStartAtLogin = false
    private var storedBrightnessKeysFollowPointer = true
    /// False while the brightness keys are on but macOS hasn't given DeskHub Accessibility
    /// access, which catching them needs. Set by the app.
    var brightnessKeysHaveAccess = true
    /// Set by the app: called when the brightness-keys setting changes.
    @ObservationIgnored var onBrightnessKeysChange: (() -> Void)?

    /// Set by the app: shows the Settings window (and closes the panel first).
    @ObservationIgnored var onShowSettings: (() -> Void)?

    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let loginItem: any LoginItemService
    @ObservationIgnored private let isOtherLampAppRunning: @MainActor () -> Bool
    @ObservationIgnored private let isMouseDown: @MainActor () -> Bool
    @ObservationIgnored private var presenters = 0
    @ObservationIgnored private var refreshTimer: Timer?
    /// Refreshes skipped in a row while the mouse is down (see `maxSkippedRefreshes`).
    @ObservationIgnored private var skippedRefreshes = 0
    /// A refresh is never put off longer than this many seconds, even if the button is held.
    static let maxSkippedRefreshes = 3

    init(
        settings: Settings,
        redirector: any RedirectControlling,
        appVolumeService: any AppVolumeService,
        audioRouter: any SystemAudioRouting,
        headphoneLink: any HeadphoneLink,
        audio: any AudioDeviceService = LiveAudioDeviceService(),
        displayService: any DisplayService = LiveDisplayService(),
        network: any PCNetworkService = LivePCNetworkService(),
        loginItem: any LoginItemService = LiveLoginItemService(),
        lightBar: LightBarModel? = nil,
        hue: HueViewModel? = nil,
        isOtherLampAppRunning: @escaping @MainActor () -> Bool = SystemActions.isOtherLampAppRunning,
        isMouseDown: @escaping @MainActor () -> Bool = SystemActions.isMouseDown,
        now: @escaping () -> Date = Date.init,
        runAfter: @escaping RunAfter = SystemActions.runAfter,
        openPrivacySettings: @escaping @MainActor () -> Void = SystemActions.openMicrophonePrivacySettings,
        bluetoothAudioInfo: @escaping @MainActor (String) -> BluetoothAudioInfo = SystemActions.bluetoothAudioInfo,
        bluetoothHeadphones: any BluetoothHeadphoneService,
        readMacOSCodecs: @escaping @Sendable () async -> [String: MacOSCodec] = { [:] }
    ) {
        self.settings = settings
        self.loginItem = loginItem
        self.isOtherLampAppRunning = isOtherLampAppRunning
        self.isMouseDown = isMouseDown
        let lightBar = lightBar ?? LightBarModel()
        let hue = hue ?? HueViewModel()
        self.lightBar = lightBar
        self.hue = hue
        // Hue lights follow whatever the lamp does, whether DeskHub or the lamp's own buttons changed it.
        lightBar.onBrightnessChange = { [weak hue] in hue?.lampBrightnessChanged($0) }
        lightBar.onTemperatureChange = { [weak hue] in hue?.lampTemperatureChanged($0) }
        redirect = RedirectViewModel(
            settings: settings, redirector: redirector, audio: audio, openPrivacySettings: openPrivacySettings)
        sound = SoundViewModel(audio: audio, settings: settings)
        appVolumes = AppVolumesViewModel(service: appVolumeService, now: now)
        headphoneStream = HeadphoneStreamViewModel(audio: audio, link: headphoneLink, router: audioRouter, settings: settings, now: now, runAfter: runAfter)
        headphoneStream.onQuietReturn = { [weak sound] in sound?.expect($0) }
        headphones = HeadphonesViewModel(audio: audio, stream: headphoneStream, sound: sound, bluetooth: bluetoothHeadphones,
                                         runAfter: runAfter, settings: settings, readMacOSCodecs: readMacOSCodecs,
                                         info: bluetoothAudioInfo)
        displays = DisplaysViewModel(settings: settings, service: displayService, now: now, runAfter: runAfter)
        pcs = PCsViewModel(settings: settings, network: network, now: now, runAfter: runAfter)
        // The Redirect tab became part of Sound.
        storedBrightnessKeysFollowPointer = settings.brightnessKeysFollowPointer
        storedTab = settings.panelTab.flatMap { PanelTab(rawValue: $0 == "redirect" ? "sound" : $0) } ?? .home
    }

    // MARK: Navigation and app settings

    /// The tab being shown; remembered between launches.
    var tab: PanelTab {
        get { storedTab }
        set {
            storedTab = newValue
            settings.panelTab = newValue.rawValue
            if newValue == .sound { appVolumes.refresh() }
            if newValue == .headphones { headphones.refresh() }
        }
    }

    var startAtLogin: Bool {
        get { storedStartAtLogin }
        set {
            do {
                try loginItem.setEnabled(newValue)
            } catch {
                Log.write("login item change failed: \(error)")
            }
            settings.loginItemConfigured = true
            storedStartAtLogin = loginItem.isEnabled
        }
    }

    /// The brightness keys change the display under the pointer.
    var brightnessKeysFollowPointer: Bool {
        get { storedBrightnessKeysFollowPointer }
        set {
            storedBrightnessKeysFollowPointer = newValue
            settings.brightnessKeysFollowPointer = newValue
            onBrightnessKeysChange?()
        }
    }

    /// Opens the Settings window on a section. Used for everything that needs typing or
    /// longer lists, which have more room there.
    func showSettings(_ section: SettingsSection) {
        settingsSection = section
        onShowSettings?()
    }

    // MARK: Lamp automation

    /// Starts the lamp's background automation (sleep sync, brightness follow, auto colour,
    /// ambient rules) unless another lamp program is running. Safe to call repeatedly: it is
    /// called at launch and on every refresh, so automation begins once the other program quits.
    func startLampAutomationIfPossible() {
        let blocked = isOtherLampAppRunning()
        assign(\.isLampAutomationBlocked, blocked)
        guard !blocked, !lightBar.isAutomationRunning else { return }
        lightBar.startAutomation()
    }

    // MARK: Lifecycle (called by the status item controller and the Settings window)

    /// True while the panel or the Settings window is on screen (live updates are running).
    var isPresented: Bool { presenters > 0 }

    /// Start live updates while the panel is on screen.
    func panelDidOpen() {
        presenterAppeared()
    }

    func panelDidClose() {
        presenterDisappeared()
    }

    /// The Settings window was shown or closed; it needs the same live updates as the panel.
    func settingsDidOpen() {
        presenterAppeared()
    }

    func settingsDidClose() {
        presenterDisappeared()
    }

    /// The redirect's state changed; refresh the status line.
    func stateChanged() {
        redirect.stateChanged()
    }

    /// Forget display rows so they are probed again (displays were added or removed).
    func displaysChanged() {
        displays.displaysChanged()
    }

    /// Re-reads everything from the system.
    func refresh() {
        redirect.refresh()
        assign(\.storedStartAtLogin, loginItem.isEnabled)
        sound.refresh()
        // Listing apps reads every audio process; only the Sound tab shows them.
        if tab == .sound { appVolumes.refresh() }
        headphoneStream.refresh()
        if tab == .headphones { headphones.refresh() }
        displays.refresh()
        lightBar.refresh()
        startLampAutomationIfPossible()
        pcs.refresh()
    }

    private func presenterAppeared() {
        presenters += 1
        refresh()
        guard presenters == 1 else { return }
        refreshTimer = repeating(every: 1) { $0.refreshTick() }
    }

    /// The once-a-second refresh, put off while the mouse is down (a slider being dragged) so
    /// it doesn't make the drag stutter; the first tick after release catches up.
    func refreshTick() {
        if isMouseDown() && skippedRefreshes < Self.maxSkippedRefreshes {
            skippedRefreshes += 1
            return
        }
        skippedRefreshes = 0
        refresh()
    }

    private func presenterDisappeared() {
        presenters = max(0, presenters - 1)
        guard presenters == 0 else { return }
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    /// A repeating timer in the common run-loop modes, so it also fires while a menu is open.
    /// It stops itself if this object goes away.
    private func repeating(every interval: TimeInterval, _ body: @escaping @MainActor (AppViewModel) -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {
                    timer.invalidate()
                    return
                }
                body(self)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
