import SwiftUI
import UniformTypeIdentifiers

// The Settings window's "Light Bar" page: every lamp feature beyond the panel's basic controls,
// plus Philips Hue sync. One grouped Form that scrolls inside the window.

/// The Light Bar page. The lamp groups stay visible but disabled while no lamp is connected.
struct LightBarSettingsPage: View {
    let lightBar: LightBarViewModel
    let hue: HueViewModel
    /// iScreen Menu (the lamp's own app) is running, so DeskHub's lamp automation is paused.
    let isAutomationBlocked: Bool

    var body: some View {
        Form {
            LampStatusSection(lightBar: lightBar, isAutomationBlocked: isAutomationBlocked)
            Group {
                LampBasicsSection(lightBar: lightBar, autoTemperature: lightBar.autoTemperature)
                DisplaySyncSection(displaySync: lightBar.displaySync)
                AutoTemperatureSection(autoTemperature: lightBar.autoTemperature)
                AmbientSection(ambient: lightBar.ambient)
                PresenceSection(presence: lightBar.presence)
                ModesSection(modes: lightBar.modes)
            }
            .disabled(!lightBar.isConnected)
            HueSection(hue: hue)
        }
        .formStyle(.grouped)
    }
}

/// Grey explanatory text.
private struct LampFootnote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A one-line state note with an icon, for paused / held / warning states.
private struct LampNote: View {
    let text: String
    var symbol = "info.circle"
    var isWarning = false

    var body: some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(isWarning ? Color.orange : Color.secondary)
        }
        .font(.callout)
        .foregroundStyle(isWarning ? Color.primary : Color.secondary)
    }
}

// MARK: - Status

private struct LampStatusSection: View {
    let lightBar: LightBarViewModel
    let isAutomationBlocked: Bool

    var body: some View {
        Section("Status") {
            LabeledContent("Lamp") {
                Text(lampState)
                    .foregroundStyle(lightBar.isConnected ? Color.primary : Color.secondary)
            }
            if !lightBar.isConnected {
                LampNote(text: "Connect the BenQ iScreenBar to change these settings. They stay saved meanwhile.",
                         symbol: "cable.connector.slash")
            }
            if let problem = lightBar.problem {
                LampNote(text: problem, symbol: "exclamationmark.triangle.fill", isWarning: true)
            }
            if isAutomationBlocked {
                LampNote(text: "iScreen Menu is running. DeskHub's lamp automation is paused until it quits.",
                         symbol: "pause.circle.fill", isWarning: true)
            }
        }
    }

    private var lampState: String {
        guard lightBar.isConnected else { return "Not connected" }
        return lightBar.isHealthy ? "Connected" : "Connected · needs attention"
    }
}

// MARK: - Basics

private struct LampBasicsSection: View {
    let lightBar: LightBarViewModel
    let autoTemperature: LightBarAutoTemperatureViewModel

    var body: some View {
        @Bindable var lightBar = lightBar
        Section("Basics") {
            Toggle("Power", isOn: $lightBar.isOn)
            LabeledContent("Brightness") {
                HStack {
                    Slider(value: $lightBar.brightness, in: LightBarViewModel.brightnessRange)
                        .labelsHidden()
                    Text(verbatim: "\(Int(lightBar.brightness))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                }
            }
            LabeledContent("Colour temperature") {
                HStack {
                    Image(systemName: "flame.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Slider(value: $lightBar.temperature, in: LightBarViewModel.temperatureRange)
                        .labelsHidden()
                    Image(systemName: "snowflake")
                        .foregroundStyle(.cyan)
                        .accessibilityHidden(true)
                    Text(verbatim: "\(Int(lightBar.temperature)) K")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .trailing)
                }
            }
            .disabled(autoTemperature.isControllingTemperature)
            if autoTemperature.isControllingTemperature {
                LampNote(text: "Auto colour temperature is setting the temperature.")
            }
            Toggle(isOn: $lightBar.isAutoLight) {
                Text("Auto light")
                Text("The lamp sets its own brightness from its light sensor. Turns brightness follow off.")
            }
            .disabled(!lightBar.canChangeAutoLight)
            if lightBar.isAutoLightPaused {
                LampNote(text: "Auto light is paused while an ambient rule holds the lamp off; it resumes by itself.",
                         symbol: "pause.circle")
            }
            Toggle("Video mode", isOn: $lightBar.isVideoMode)
        }
    }
}

// MARK: - Studio Display

private struct DisplaySyncSection: View {
    let displaySync: LightBarDisplaySyncViewModel

    var body: some View {
        @Bindable var displaySync = displaySync
        Section {
            Toggle(isOn: $displaySync.isSleepSyncEnabled) {
                Text("Sleep sync")
                Text("Turns the lamp off when the Studio Display sleeps, and back on at wake if it turned it off.")
            }
            Toggle(isOn: $displaySync.isBrightnessFollowEnabled) {
                Text("Brightness follow")
                Text("Keeps the lamp at a fixed difference from the display's brightness. Turns auto light off.")
            }
            if displaySync.isBrightnessFollowEnabled {
                LabeledContent("Offset", value: offsetText)
            }
            LabeledContent("Studio Display",
                           value: displaySync.isStudioDisplayConnected
                               ? (displaySync.isDisplayAsleep ? "Connected · asleep" : "Connected · awake")
                               : "Not found")
            if displaySync.isHoldingLampOff {
                LampNote(text: "Sleep sync is keeping the lamp off.", symbol: "moon.fill")
            }
        } header: {
            Text("Studio Display")
        }
        .disabled(!displaySync.canChange)
    }

    private var offsetText: String {
        guard let offset = displaySync.brightnessOffset else { return "Locking…" }
        return offset >= 0 ? "+\(offset) points" : "\u{2212}\(-offset) points"
    }
}

// MARK: - Auto colour temperature

private struct AutoTemperatureSection: View {
    let autoTemperature: LightBarAutoTemperatureViewModel

    var body: some View {
        @Bindable var autoTemperature = autoTemperature
        Section {
            Picker("Mode", selection: $autoTemperature.mode) {
                ForEach(LightBarAutoTemperatureMode.allCases, id: \.rawValue) { mode in
                    Text(Self.title(mode)).tag(mode)
                }
            }
            .pickerStyle(.radioGroup)
            if autoTemperature.isPausedForApp {
                LampNote(text: "Paused while an app with a bound mode is in front.", symbol: "pause.circle")
            }
        } header: {
            Text("Auto Colour Temperature")
        } footer: {
            LampFootnote(text: "Auto Color follows the time of day (3000 K at night, 5500 K midday). Auto Tone matches the Studio Display's white point (True Tone and Night Shift). Applying a preset turns both off.")
        }
        .disabled(!autoTemperature.canChange)
    }

    private static func title(_ mode: LightBarAutoTemperatureMode) -> String {
        switch mode {
        case .off: return "Off"
        case .time: return "Auto Color (time of day)"
        case .trueTone: return "Auto Tone (display white point)"
        }
    }
}

// MARK: - Ambient light rules

private struct AmbientSection: View {
    let ambient: LightBarAmbientViewModel

    var body: some View {
        @Bindable var ambient = ambient
        Section {
            Toggle("Automatic on/off", isOn: $ambient.isEnabled)
                .disabled(!ambient.canEnable)
            LabeledContent("Current reading", value: ambient.currentReading.map(String.init) ?? "No sensor")
            AmbientPointRow(ambient: ambient, isOffPoint: true)
            AmbientPointRow(ambient: ambient, isOffPoint: false)
            HStack {
                Text(ambient.statusText)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Clear Points", role: .destructive) { ambient.clearPoints() }
                    .disabled(ambient.offPoint == nil && ambient.onPoint == nil)
            }
            if ambient.thresholdsOverlap {
                LampNote(text: "The turn-on point is at or above the turn-off point, so the lamp may toggle repeatedly.",
                         symbol: "exclamationmark.triangle.fill", isWarning: true)
            }
            if ambient.isHoldingLampOff {
                LampNote(text: "The ambient rules turned the lamp off and are holding it off.", symbol: "sun.max.fill")
            }
            if ambient.isSuspendingLampFeatures {
                LampNote(text: "Auto light and presence detection are suspended until the hold releases.",
                         symbol: "lock.fill")
            }
        } header: {
            Text("Ambient Light")
        } footer: {
            LampFootnote(text: "Uses the Studio Display's light sensor. Above the turn-off point for 30 s the lamp turns off; below the turn-on point for about 30 s it turns back on. Capture each point when the room looks right.")
        }
    }
}

/// The bright turn-off point or the dim turn-on point, with its capture button.
private struct AmbientPointRow: View {
    let ambient: LightBarAmbientViewModel
    let isOffPoint: Bool

    var body: some View {
        let point = isOffPoint ? ambient.offPoint : ambient.onPoint
        LabeledContent(isOffPoint ? "Turn off above" : "Turn on below") {
            HStack {
                Text(point.map(String.init) ?? "Not set")
                    .monospacedDigit()
                    .foregroundStyle(point == nil ? Color.secondary : Color.primary)
                Button("Use Current") {
                    if isOffPoint { ambient.captureOffPoint() } else { ambient.captureOnPoint() }
                }
                .disabled(!ambient.canCapture)
            }
        }
    }
}

// MARK: - Presence

private struct PresenceSection: View {
    let presence: LightBarPresenceViewModel

    var body: some View {
        @Bindable var presence = presence
        Section {
            Toggle(isOn: $presence.isEnabled) {
                Text("Presence detection")
                Text("Turns the lamp off when nobody is at the desk.")
            }
            .disabled(!presence.canChange)
            if presence.isPaused {
                LampNote(text: "Paused by an ambient rule or sleep sync; it resumes by itself.", symbol: "pause.circle")
            }
            Group {
                Picker("Turn off after", selection: $presence.awayTimeSeconds) {
                    // Plain Int seconds are not Identifiable; the options are unique.
                    ForEach(LightBarPresenceViewModel.awayTimeOptions, id: \.self) { seconds in
                        Text("\(seconds / 60) minutes").tag(seconds)
                    }
                }
                Picker("Sensitivity", selection: $presence.sensitivity) {
                    ForEach(LightBarPresenceSensitivity.allCases, id: \.rawValue) { level in
                        Text(level.name).tag(level)
                    }
                }
            }
            .disabled(!presence.canChangeOptions)
        } header: {
            Text("Presence")
        }
    }
}

// MARK: - Presets and Mode Center

private struct ModesSection: View {
    let modes: LightBarModesViewModel

    var body: some View {
        Section {
            LabeledContent("Current mode", value: modes.currentName.isEmpty ? "None" : modes.currentName)
            ForEach(modes.presets, id: \.name) { preset in
                PresetRow(modes: modes, preset: preset)
            }
            SaveModeRow(modes: modes)
        } header: {
            Text("Presets")
        }
        Section {
            if modes.appBindings.isEmpty {
                Text("No apps have a bound mode.")
                    .foregroundStyle(.secondary)
            }
            ForEach(modes.appBindings) { binding in
                AppBindingRow(modes: modes, binding: binding)
            }
            BindAppRow(modes: modes)
        } header: {
            Text("Mode Center")
        } footer: {
            LampFootnote(text: "A bound mode is applied whenever its app comes to the front; automatic colour temperature waits meanwhile.")
        }
    }
}

/// "80% · 4000 K · Video".
private func modeSummary(_ mode: LightBarMode) -> String {
    "\(mode.brightness)% · \(mode.temperature) K" + (mode.videoMode ? " · Video" : "")
}

private struct PresetRow: View {
    let modes: LightBarModesViewModel
    let preset: LightBarMode

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(preset.name)
                Text(modeSummary(preset))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if preset.name == modes.currentName {
                Image(systemName: "checkmark")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Current")
            }
            Button("Apply") {
                // The view model applies by position; names are unique, so look the preset up.
                if let index = modes.presets.firstIndex(of: preset) { modes.apply(at: index) }
            }
        }
    }
}

private struct SaveModeRow: View {
    let modes: LightBarModesViewModel
    @State private var name = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Save current as", text: $name, prompt: Text("My Mode"))
                    .onSubmit(save)
                Button("Save", action: save)
            }
            if failed {
                Text("The lamp has not reported its state yet.")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
        .onChange(of: name) { failed = false }
    }

    private func save() {
        if modes.saveCurrent(named: name) {
            name = ""
            failed = false
        } else {
            failed = true
        }
    }
}

private struct AppBindingRow: View {
    let modes: LightBarModesViewModel
    let binding: LightBarAppBinding

    var body: some View {
        HStack {
            Image(systemName: "app.badge")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(binding.mode.name)
                Text("\(modeSummary(binding.mode)) · \(binding.bundleID)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("Remove", role: .destructive) { modes.removeBinding(bundleID: binding.bundleID) }
        }
        .contextMenu {
            Button("Remove", role: .destructive) { modes.removeBinding(bundleID: binding.bundleID) }
        }
    }
}

private struct BindAppRow: View {
    let modes: LightBarModesViewModel
    @State private var isChoosing = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Spacer()
                Button("Bind Current Mode to an App…") { isChoosing = true }
            }
            if failed {
                Text("That app or the lamp's current state could not be read.")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.applicationBundle]) { result in
            guard case let .success(url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            failed = !modes.bindCurrentMode(toAppAt: url)
        }
    }
}

// MARK: - Philips Hue

private struct HueSection: View {
    let hue: HueViewModel

    var body: some View {
        Group {
            HueBridgeSection(hue: hue)
            if !hue.needsSetup {
                HueOptionsSection(hue: hue)
                HueLightsSections(hue: hue)
            }
        }
        .onAppear { hue.settingsDidAppear() }
        .onDisappear { hue.settingsDidDisappear() }
    }
}

private struct HueBridgeSection: View {
    let hue: HueViewModel

    var body: some View {
        @Bindable var hue = hue
        Section {
            Toggle(isOn: $hue.isEnabled) {
                Text("Sync with Hue")
                Text("Hue lights follow the lamp's colour temperature and, if chosen, its brightness.")
            }
            LabeledContent("Bridge", value: hue.statusText.isEmpty ? "–" : hue.statusText)
            HueBridgeActions(hue: hue, state: hue.bridgeState)
            if let pairing = hue.pairingText {
                LampNote(text: pairing, symbol: "hand.point.up.left.fill")
            }
            if let error = hue.errorText {
                Text(error)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Philips Hue")
        }
    }
}

private struct HueBridgeActions: View {
    let hue: HueViewModel
    let state: HueViewModel.BridgeState

    var body: some View {
        HStack(spacing: 8) {
            switch state {
            case .searching:
                ProgressView()
                    .controlSize(.small)
                Text("Searching the network…")
                    .foregroundStyle(.secondary)
                Spacer()
            case .notFound:
                Text("No bridge found")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Search") { hue.search() }
            case let .needsPairing(address):
                Text("Found at \(address)")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Pair") { hue.pair() }
                    .buttonStyle(.borderedProminent)
            case let .pairing(secondsLeft):
                ProgressView(value: Double(secondsLeft), total: Double(HueViewModel.pairingDuration))
                    .frame(maxWidth: 160)
                Text("\(secondsLeft) s")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { hue.cancelPairing() }
            case let .paired(address):
                Text(address.map { "Paired · \($0)" } ?? "Paired · not reachable")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Search") { hue.search() }
                Button("Forget Bridge", role: .destructive) { hue.forgetBridge() }
            }
        }
    }
}

private struct HueOptionsSection: View {
    let hue: HueViewModel

    var body: some View {
        @Bindable var hue = hue
        Section("Hue Options") {
            Toggle("Sync colour temperature", isOn: $hue.syncsColorTemperature)
            Toggle("Sync brightness", isOn: $hue.syncsBrightness)
            LabeledContent("Hue level") {
                HStack {
                    Slider(value: $hue.brightnessScale, in: HueViewModel.brightnessScaleRange, step: 0.05)
                        .labelsHidden()
                    Text(verbatim: "\(Int((hue.brightnessScale * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                }
            }
            .disabled(!hue.syncsBrightness)
            LampFootnote(text: "Hue brightness = lamp brightness × Hue level, capped at 100%. \(hue.brightnessScaleHint)")
        }
    }
}

private struct HueLightsSections: View {
    let hue: HueViewModel

    var body: some View {
        if hue.sections.isEmpty {
            Section("Hue Lights") {
                Text("No lights loaded.")
                    .foregroundStyle(.secondary)
            }
        }
        ForEach(hue.sections) { section in
            Section(section.name) {
                ForEach(section.lights) { light in
                    HueLightRow(hue: hue, light: light)
                }
            }
        }
        Section {
            HStack {
                Text(hue.syncingSummary)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Refresh Lights") { hue.refreshLights() }
            }
        }
    }
}

/// A checkbox row; the view model only offers `setLight(_:selected:)`, so this is a button.
private struct HueLightRow: View {
    let hue: HueViewModel
    let light: HueViewModel.Light

    var body: some View {
        Button {
            hue.setLight(light.id, selected: !light.isSelected)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: light.isSelected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(light.isSelected ? Color.accentColor : Color.secondary)
                    .font(.system(size: 15))
                Text(light.name)
                    .foregroundStyle(light.isReachable ? Color.primary : Color.secondary)
                if !light.supportsColorTemperature {
                    Text("Brightness only")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(light.stateText)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sync \(light.name)")
        .accessibilityValue(light.isSelected ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}
