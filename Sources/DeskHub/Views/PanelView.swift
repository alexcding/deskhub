import AppKit
import SwiftUI

// The DeskHub panel: the top item of the menu bar menu. Header and tab bar on every tab; the
// content of the selected tab below. Grouped layout drawn as translucent neutral tiles on the
// menu's own material, with small uppercase group headers and a near-monochrome palette.
// Each section and row is its own view so a change (a meter tick, a slider drag) redraws only
// the view that reads it.

/// The panel's entry point. Fixed width; height follows the selected tab.
struct PanelView: View {
    let model: AppViewModel

    var body: some View {
        VStack(spacing: 0) {
            HeaderView(redirect: model.redirect)
            TabBar(model: model)
            // Sized to the current tab; the 640 pt cap is only a safety net for very long lists.
            ScrollView {
                TabContent(model: model)
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, 14)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 640)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: PanelMetrics.width)
        .background(Color.clear)
        .controlSize(.large)
    }
}

// MARK: - Style

/// Neutral, near-monochrome colours layered on the menu's own translucent material.
/// Everything is built from label colours so it holds in light and dark; the only hues left
/// are functional status (running / online / offline) and the colour-temperature hints.
private enum Palette {
    /// Resting card and tile fill.
    static let tile = Color.primary.opacity(0.06)
    /// Pressed tile overlay (tile + this ≈ 0.10).
    static let pressed = Color.primary.opacity(0.04)
    /// The strong neutral for "on": active icon squares, checked radios.
    static let active = Color.primary.opacity(0.85)
    /// Glyphs drawn on `active` / `fill`: the window background, i.e. white in light, dark in dark.
    static let inverse = Color(nsColor: .windowBackgroundColor)
    static let iconSquare = Color.primary.opacity(0.08)
    static let iconInk = Color.secondary
    /// Slider and meter track; and the filled part.
    static let track = Color.primary.opacity(0.10)
    static let fill = Color.primary.opacity(0.75)
    static let switchOn = Color.primary.opacity(0.8)
    static let switchOff = Color.primary.opacity(0.15)
    static let selectedTab = Color.primary.opacity(0.12)
    static let pill = Color.primary.opacity(0.10)
    static let pillProminent = Color.primary.opacity(0.16)
    static let secondaryText = Color.secondary
    static let radioBorder = Color.secondary
    static let online = Color.green
}

/// A translucent card on the menu material; no border.
private struct TileBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Palette.tile, in: .rect(cornerRadius: 12, style: .continuous))
    }
}

private extension View {
    func tile() -> some View { modifier(TileBackground()) }
}

/// Slight press feedback for tile-shaped buttons.
private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(Palette.pressed.opacity(configuration.isPressed ? 1 : 0),
                     in: .rect(cornerRadius: 12, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}

/// A rounded pill button at least 36 pt tall. Prominent = a slightly stronger neutral fill.
private struct PillButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .foregroundStyle(Color.primary)
            .background(prominent ? Palette.pillProminent : Palette.pill, in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

/// A rounded icon square: strong neutral with an inverse glyph when active, faint otherwise.
private struct IconSquare: View {
    let symbol: String
    let isActive: Bool
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .medium))
            .foregroundStyle(isActive ? Palette.inverse : Palette.iconInk)
            .frame(width: size, height: size)
            .background(isActive ? Palette.active : Palette.iconSquare,
                        in: .rect(cornerRadius: size / 3.5, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Small uppercase header over a group of tiles.
private struct GroupSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Palette.secondaryText)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

/// A muted one-line note used in place of a control the device lacks.
private struct NoteText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
    }
}

/// The value readout at the end of a slider.
private struct Readout: View {
    let text: String
    var width: CGFloat = 44

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(Palette.secondaryText)
            .frame(width: width, alignment: .trailing)
            .accessibilityHidden(true)
    }
}

/// A 28 pt tall slider: rounded track, neutral fill, drag or click anywhere along it.
private struct ThickSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String
    let valueText: String
    var symbol: String?
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let fraction = Self.fraction(of: value, in: range)
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(Palette.track)
                Rectangle()
                    .fill(Palette.fill)
                    .frame(width: width * fraction)
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(width * fraction > 30 ? Palette.inverse : Palette.secondaryText)
                        .padding(.leading, 10)
                }
            }
            .clipShape(.capsule)
            .contentShape(.capsule)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard isEnabled, width > 0 else { return }
                        let fraction = min(max(drag.location.x / width, 0), 1)
                        value = range.lowerBound + fraction * (range.upperBound - range.lowerBound)
                    }
            )
        }
        .frame(height: 28)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(valueText)
        .accessibilityAddTraits(.allowsDirectInteraction)
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            let step = (range.upperBound - range.lowerBound) / 20
            switch direction {
            case .increment: value = min(value + step, range.upperBound)
            case .decrement: value = max(value - step, range.lowerBound)
            @unknown default: break
            }
        }
    }

    private static func fraction(of value: Double, in range: ClosedRange<Double>) -> Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(max((value - range.lowerBound) / span, 0), 1)
    }
}

/// A slider on its own white tile: label, thick slider, readout (the Home layout).
private struct SliderTile: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let readout: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 100, alignment: .leading)
            ThickSlider(value: $value, range: range, label: label, valueText: readout, symbol: symbol)
            Readout(text: readout)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .tile()
    }
}

private func percentText(_ fraction: Double) -> String {
    "\(Int((fraction * 100).rounded()))%"
}

/// "−12 dB" with a real minus sign.
private func decibelText(_ value: Double) -> String {
    let rounded = Int(value.rounded())
    return rounded < 0 ? "\u{2212}\(-rounded) dB" : "\(rounded) dB"
}

// MARK: - Header and tabs

private struct HeaderView: View {
    let redirect: RedirectViewModel

    var body: some View {
        @Bindable var redirect = redirect
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .frame(width: 34, height: 34)
                    .background(Palette.iconSquare, in: .rect(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("DeskHub")
                        .font(.system(size: 16, weight: .semibold))
                    HStack(spacing: 6) {
                        Circle()
                            .fill(redirect.isRunning ? Palette.online : Palette.radioBorder)
                            .frame(width: 7, height: 7)
                        Text(redirect.statusText)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(redirect.isRunning ? "Running, \(redirect.statusText)" : redirect.statusText)
                }
                Spacer(minLength: 8)
                Toggle("Redirect", isOn: $redirect.enabled)
                    .toggleStyle(NeutralSwitchStyle())
                    .labelsHidden()
            }
            if redirect.permissionDenied {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("Microphone access is off.")
                        .font(.callout)
                    Spacer(minLength: 4)
                    Button("Open Settings…") { redirect.openPrivacySettings() }
                        .buttonStyle(PillButtonStyle())
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .tile()
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }
}

private struct TabBar: View {
    let model: AppViewModel

    var body: some View {
        HStack(spacing: 2) {
            ForEach(PanelTab.allCases) { tab in
                TabButton(model: model, tab: tab, isSelected: model.tab == tab)
            }
        }
        .padding(2)
        .background(Palette.tile, in: .rect(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 14)
    }
}

private struct TabButton: View {
    let model: AppViewModel
    let tab: PanelTab
    let isSelected: Bool

    var body: some View {
        Button {
            model.tab = tab
        } label: {
            Text(tab.title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.primary : Palette.secondaryText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(isSelected ? Palette.selectedTab : Color.clear,
                            in: .rect(cornerRadius: 8, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The groups of the selected tab; switching tabs redraws only this view.
private struct TabContent: View {
    let model: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.tab {
            case .home:
                AudioGroup(redirect: model.redirect, sound: model.sound)
                ScreenGroup(displays: model.displays.displays)
                LightGroup(lightBar: model.lightBar)
                PCGroup(pcs: model.pcs)
            case .redirect:
                RedirectGroup(model: model, redirect: model.redirect)
            case .sound:
                AudioDevicesGroup(sound: model.sound, title: "Outputs", rows: model.sound.outputs)
                AudioDevicesGroup(sound: model.sound, title: "Inputs", rows: model.sound.inputs)
            case .displays:
                DisplaysGroup(model: model, displays: model.displays.displays)
                LightBarGroup(lightBar: model.lightBar)
            case .pcs:
                PCsGroup(model: model, pcs: model.pcs)
            }
        }
    }
}

// MARK: - Home

/// A Home tile: icon square, title, state line and a trailing indicator (switch, check or pill).
private struct HomeTileLabel<Accessory: View>: View {
    let symbol: String
    let title: String
    let state: String
    let isActive: Bool
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 8) {
            IconSquare(symbol: symbol, isActive: isActive, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(state)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            accessory
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 56)
        .tile()
        .contentShape(.rect(cornerRadius: 12))
    }
}

/// A drawn switch inside a tile (the whole tile is the button).
private struct SwitchIndicator: View {
    let isOn: Bool

    var body: some View {
        Capsule()
            .fill(isOn ? Palette.switchOn : Palette.switchOff)
            .frame(width: 34, height: 20)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    // On: the inverse colour (white in light, dark in dark) so it shows on the strong track.
                    .fill(isOn ? Palette.inverse : Color.white)
                    .shadow(color: .black.opacity(0.2), radius: 0.5, y: 0.5)
                    .padding(2)
            }
            .accessibilityHidden(true)
    }
}

/// The panel's switches: the same drawn neutral switch as the tiles, at native large size.
private struct NeutralSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            SwitchIndicator(isOn: configuration.isOn)
                .scaleEffect(1.15)
                .frame(width: 44, height: 28)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// A drawn radio check inside a tile.
private struct CheckIndicator: View {
    let isOn: Bool

    var body: some View {
        Circle()
            .strokeBorder(isOn ? Color.clear : Palette.radioBorder, lineWidth: 1.5)
            .background(isOn ? Palette.active : Color.clear, in: .circle)
            .overlay {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Palette.inverse)
                    .opacity(isOn ? 1 : 0)
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
    }
}

/// AUDIO: the redirect switch and the default speaker's volume.
private struct AudioGroup: View {
    let redirect: RedirectViewModel
    let sound: SoundViewModel

    var body: some View {
        GroupSection(title: "Audio") {
            RedirectTile(redirect: redirect)
            if let output = sound.defaultOutput {
                VolumeTile(row: output)
            }
        }
    }
}

private struct RedirectTile: View {
    let redirect: RedirectViewModel

    var body: some View {
        Button {
            redirect.enabled.toggle()
        } label: {
            HomeTileLabel(symbol: "arrow.triangle.branch", title: "Redirect",
                          state: redirect.enabled ? "On" : "Off", isActive: redirect.enabled) {
                SwitchIndicator(isOn: redirect.enabled)
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Redirect")
        .accessibilityValue(redirect.enabled ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

private struct VolumeTile: View {
    let row: AudioDeviceRowViewModel

    var body: some View {
        @Bindable var row = row
        if row.hasVolume {
            HStack(spacing: 10) {
                if row.hasMute {
                    Button {
                        row.isMuted.toggle()
                    } label: {
                        IconSquare(symbol: row.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                   isActive: row.isMuted, size: 32)
                            .frame(width: 36, height: 36)
                            .contentShape(.rect)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(row.isMuted ? "Unmute" : "Mute")
                }
                Text("Volume")
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .frame(width: row.hasMute ? 54 : 100, alignment: .leading)
                ThickSlider(value: $row.volume, range: 0...1, label: "Volume",
                            valueText: percentText(row.volume),
                            symbol: row.hasMute ? nil : "speaker.wave.2.fill")
                    .opacity(row.isMuted ? 0.55 : 1)
                Readout(text: row.isMuted ? "Muted" : percentText(row.volume))
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .tile()
        }
    }
}

/// SCREEN: monitor input tiles, then one brightness slider per display.
private struct ScreenGroup: View {
    let displays: [DisplayRowViewModel]

    private static let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        if hasContent {
            GroupSection(title: "Screen") {
                LazyVGrid(columns: Self.columns, spacing: 8) {
                    ForEach(displays) { row in
                        ScreenInputTiles(row: row, namesDisplay: inputDisplayCount > 1)
                    }
                }
                ForEach(displays) { row in
                    ScreenBrightnessTile(row: row)
                }
            }
        }
    }

    private var hasContent: Bool {
        displays.contains { $0.control == .brightness || $0.control == .brightnessAndInputs }
    }

    /// Displays that show input tiles; with more than one, each tile names its display.
    private var inputDisplayCount: Int {
        displays.reduce(0) { $0 + ($1.control == .brightnessAndInputs && !$1.inputs.isEmpty ? 1 : 0) }
    }
}

/// One tile per visible input of a DDC monitor (none for other displays).
private struct ScreenInputTiles: View {
    let row: DisplayRowViewModel
    let namesDisplay: Bool

    var body: some View {
        if row.control == .brightnessAndInputs {
            ForEach(row.inputs) { input in
                ScreenInputTile(row: row, input: input, isSelected: row.selectedInput == input.value,
                                namesDisplay: namesDisplay)
            }
        }
    }
}

private struct ScreenInputTile: View {
    let row: DisplayRowViewModel
    let input: DisplayInput
    let isSelected: Bool
    let namesDisplay: Bool

    var body: some View {
        Button {
            row.select(input)
        } label: {
            HomeTileLabel(symbol: "display", title: input.name, state: stateLine, isActive: isSelected) {
                CheckIndicator(isOn: isSelected)
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("\(row.name): \(input.name)")
        .accessibilityValue(isSelected ? "Showing" : "Not showing")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var stateLine: String {
        namesDisplay
            ? (isSelected ? "\(row.name) · Showing" : row.name)
            : (isSelected ? "Showing" : "Tap to show")
    }
}

private struct ScreenBrightnessTile: View {
    let row: DisplayRowViewModel

    var body: some View {
        @Bindable var row = row
        if row.control == .brightness || row.control == .brightnessAndInputs {
            SliderTile(label: row.name, value: $row.brightness, range: 0...1,
                       readout: percentText(row.brightness), symbol: "sun.max.fill")
        }
    }
}

/// LIGHT: the lamp switch and brightness.
private struct LightGroup: View {
    let lightBar: LightBarModel

    var body: some View {
        if lightBar.isConnected {
            GroupSection(title: "Light") {
                LampTile(lightBar: lightBar)
                LampBrightnessTile(lightBar: lightBar)
            }
        }
    }
}

private struct LampTile: View {
    let lightBar: LightBarModel

    var body: some View {
        Button {
            lightBar.isOn.toggle()
        } label: {
            HomeTileLabel(symbol: "lamp.desk", title: "Lamp",
                          state: lightBar.isOn ? "On · \(Int(lightBar.brightness))%" : "Off",
                          isActive: lightBar.isOn) {
                SwitchIndicator(isOn: lightBar.isOn)
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Lamp")
        .accessibilityValue(lightBar.isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

private struct LampBrightnessTile: View {
    let lightBar: LightBarModel

    var body: some View {
        @Bindable var lightBar = lightBar
        SliderTile(label: "Brightness", value: $lightBar.brightness, range: LightBarModel.brightnessRange,
                   readout: "\(Int(lightBar.brightness))%", symbol: "sun.max.fill")
            .disabled(lightBar.isAutoLight)
    }
}

/// PC: one wake tile per saved PC.
private struct PCGroup: View {
    let pcs: PCsViewModel

    var body: some View {
        if !pcs.rows.isEmpty {
            GroupSection(title: "PC") {
                ForEach(pcs.rows) { row in
                    PCWakeTile(row: row, pcs: pcs)
                }
            }
        }
    }
}

private struct PCWakeTile: View {
    let row: PCRowViewModel
    let pcs: PCsViewModel

    var body: some View {
        Button {
            pcs.wake(row)
        } label: {
            HomeTileLabel(symbol: "power", title: row.name, state: row.note ?? pcStatusLine(row.status),
                          isActive: row.status == .online) {
                Text("Wake")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 28)
                    .background(Palette.pill, in: .capsule)
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Wake \(row.name)")
        .accessibilityValue(row.note ?? pcStatusText(row.status))
    }
}

private func pcStatusLine(_ status: PCStatus) -> String {
    switch status {
    case .online: return "Online"
    case .offline: return "Offline · Wake"
    case .unknown: return "Checking…"
    }
}

private func pcStatusText(_ status: PCStatus) -> String {
    switch status {
    case .online: return "Online"
    case .offline: return "Offline"
    case .unknown: return "Status unknown"
    }
}

// MARK: - Redirect tab

private struct RedirectGroup: View {
    let model: AppViewModel
    let redirect: RedirectViewModel

    var body: some View {
        GroupSection(title: "Levels") {
            MeterView(meter: redirect.meter)
                .padding(12)
                .tile()
        }
        GroupSection(title: "Route") {
            RedirectControls(model: model, redirect: redirect)
                .padding(12)
                .tile()
        }
    }
}

private struct RedirectControls: View {
    let model: AppViewModel
    let redirect: RedirectViewModel

    var body: some View {
        @Bindable var redirect = redirect
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                ValueRow(label: "From", value: inputName)
                ValueRow(label: "To", value: outputName)
                if !redirect.sampleRates.isEmpty {
                    ValueRow(label: "Rate", value: redirect.sampleRate > 0 ? formatSampleRate(redirect.sampleRate) : "–")
                }
                ValueRow(label: "Ceiling", value: decibelText(redirect.ceilingDB))
                GridRow {
                    ControlLabel(text: "Gain")
                    HStack(spacing: 8) {
                        ThickSlider(value: $redirect.gainDB, range: RedirectViewModel.gainRange, label: "Gain",
                                    valueText: decibelText(redirect.gainDB), symbol: "plus.circle.fill")
                        Readout(text: decibelText(redirect.gainDB))
                    }
                }
            }
            HStack {
                Spacer()
                Button {
                    model.showSettings(.redirect)
                } label: {
                    Label("Change…", systemImage: "gearshape")
                }
                .buttonStyle(PillButtonStyle())
                .accessibilityHint("Opens DeskHub Settings to choose devices, sample rate and ceiling")
            }
        }
    }

    private var inputName: String {
        redirect.inputChoices.first { $0.id == redirect.inputUID }?.name ?? "Not chosen"
    }

    private var outputName: String {
        redirect.outputChoices.first { $0.id == redirect.outputUID }?.name ?? "Not chosen"
    }
}

/// A read-only label/value line; the value is changed in the Settings window.
private struct ValueRow: View {
    let label: String
    let value: String

    var body: some View {
        GridRow {
            ControlLabel(text: label)
            Text(value)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ControlLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Palette.secondaryText)
            .gridColumnAlignment(.trailing)
    }
}

/// The only view that reads the meter, so its 10 Hz updates redraw nothing else.
private struct MeterView: View {
    let meter: MeterViewModel

    var body: some View {
        VStack(spacing: 8) {
            MeterBar(label: "In", level: meter.inputLevel, peak: meter.inputPeak,
                     text: meter.inputText, isActive: meter.isActive)
            MeterBar(label: "Out", level: meter.outputLevel, peak: meter.outputPeak,
                     text: meter.outputText, isActive: meter.isActive)
        }
    }
}

private struct MeterBar: View {
    let label: String
    let level: Double
    let peak: Double
    let text: String
    let isActive: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.secondaryText)
                .frame(width: 28, alignment: .leading)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Palette.track)
                    Rectangle()
                        .fill(Palette.fill)
                        .frame(width: proxy.size.width * level)
                        .opacity(isActive ? 1 : 0)
                    Rectangle()
                        .fill(Color.primary.opacity(0.75))
                        .frame(width: 2)
                        .offset(x: max(proxy.size.width * peak - 1, 0))
                        .opacity(isActive && peak > 0 ? 1 : 0)
                }
                .clipShape(.capsule)
            }
            .frame(height: 10)
            .animation(.linear(duration: 0.1), value: level)
            Readout(text: text, width: 52)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) level")
        .accessibilityValue(isActive ? text : "Idle")
    }
}

// MARK: - Sound tab

private struct AudioDevicesGroup: View {
    let sound: SoundViewModel
    let title: String
    let rows: [AudioDeviceRowViewModel]

    var body: some View {
        GroupSection(title: title) {
            VStack(spacing: 0) {
                if rows.isEmpty {
                    NoteText(text: "No devices")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 12)
                }
                ForEach(rows) { row in
                    AudioRowView(sound: sound, row: row)
                    if row.id != rows.last?.id {
                        Divider().padding(.leading, 12)
                    }
                }
            }
            .tile()
        }
    }
}

private struct AudioRowView: View {
    let sound: SoundViewModel
    let row: AudioDeviceRowViewModel

    var body: some View {
        @Bindable var row = row
        VStack(alignment: .leading, spacing: 4) {
            Button {
                sound.makeDefault(row)
            } label: {
                HStack(spacing: 10) {
                    CheckIndicator(isOn: row.isDefault)
                    Text(row.name)
                        .font(.system(size: 13, weight: row.isDefault ? .semibold : .regular))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(row.isDefault ? "Default" : "Make default")
                        .font(.system(size: 11))
                        .foregroundStyle(row.isDefault ? Color.primary : Palette.secondaryText)
                }
                .frame(minHeight: 36)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(row.name), default \(row.isInput ? "input" : "output")")
            .accessibilityValue(row.isDefault ? "On" : "Off")
            HStack(spacing: 8) {
                if row.hasMute {
                    Button {
                        row.isMuted.toggle()
                    } label: {
                        IconSquare(symbol: muteSymbol, isActive: row.isMuted, size: 36)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("Mute \(row.name)")
                    .accessibilityValue(row.isMuted ? "Muted" : "Not muted")
                    .accessibilityAddTraits(.isToggle)
                }
                if row.hasVolume {
                    ThickSlider(value: $row.volume, range: 0...1, label: "\(row.name) volume",
                                valueText: percentText(row.volume))
                    Readout(text: percentText(row.volume))
                } else {
                    NoteText(text: "No volume control")
                    Spacer(minLength: 0)
                }
            }
            .frame(minHeight: 36)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var muteSymbol: String {
        row.isInput
            ? (row.isMuted ? "mic.slash.fill" : "mic.fill")
            : (row.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
    }
}

// MARK: - Displays tab

private struct DisplaysGroup: View {
    let model: AppViewModel
    let displays: [DisplayRowViewModel]

    var body: some View {
        GroupSection(title: "Displays") {
            if displays.isEmpty {
                NoteText(text: "No displays")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 12)
                    .tile()
            }
            ForEach(displays) { row in
                DisplayCard(model: model, row: row)
            }
        }
    }
}

private struct DisplayCard: View {
    let model: AppViewModel
    let row: DisplayRowViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IconSquare(symbol: "display", isActive: false)
                Text(row.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if row.control == .probing {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Checking display")
                }
                if row.control == .brightnessAndInputs && !row.allInputs.isEmpty {
                    Button {
                        model.showSettings(.displays)
                    } label: {
                        Label("Edit Inputs…", systemImage: "pencil")
                    }
                    .buttonStyle(PillButtonStyle())
                    .accessibilityHint("Opens DeskHub Settings to rename or hide this monitor's inputs")
                }
            }
            switch row.control {
            case .probing:
                EmptyView()
            case .brightness:
                DisplayBrightnessSlider(row: row)
            case .brightnessAndInputs:
                DisplayBrightnessSlider(row: row)
                DisplayInputButtons(row: row)
            case .unsupported:
                NoteText(text: "Not controllable")
            }
        }
        .padding(12)
        .tile()
    }
}

private struct DisplayBrightnessSlider: View {
    let row: DisplayRowViewModel

    var body: some View {
        @Bindable var row = row
        HStack(spacing: 8) {
            ThickSlider(value: $row.brightness, range: 0...1, label: "\(row.name) brightness",
                        valueText: percentText(row.brightness), symbol: "sun.max.fill")
            Readout(text: percentText(row.brightness))
        }
    }
}

private struct DisplayInputButtons: View {
    let row: DisplayRowViewModel

    private static let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        if row.inputs.isEmpty {
            NoteText(text: "All inputs hidden")
        }
        LazyVGrid(columns: Self.columns, spacing: 8) {
            ForEach(row.inputs) { input in
                DisplayInputButton(row: row, input: input, isSelected: row.selectedInput == input.value)
            }
        }
    }
}

private struct DisplayInputButton: View {
    let row: DisplayRowViewModel
    let input: DisplayInput
    let isSelected: Bool

    var body: some View {
        Button {
            row.select(input)
        } label: {
            HStack(spacing: 8) {
                CheckIndicator(isOn: isSelected)
                Text(input.name)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(isSelected ? Palette.selectedTab : Palette.tile,
                        in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(input.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Light bar (Displays tab)

private struct LightBarGroup: View {
    let lightBar: LightBarModel

    var body: some View {
        GroupSection(title: "Light Bar") {
            if lightBar.isConnected {
                LightBarControls(lightBar: lightBar)
                    .padding(12)
                    .tile()
            } else {
                NoteText(text: "Light bar not connected")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 12)
                    .tile()
            }
        }
    }
}

private struct LightBarControls: View {
    let lightBar: LightBarModel

    var body: some View {
        @Bindable var lightBar = lightBar
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 12) {
            GridRow {
                ControlLabel(text: "Power")
                HStack {
                    Text(lightBar.isOn ? "On" : "Off")
                        .font(.system(size: 13))
                    Spacer()
                    Toggle("Light bar power", isOn: $lightBar.isOn)
                        .toggleStyle(NeutralSwitchStyle())
                        .labelsHidden()
                }
            }
            GridRow {
                ControlLabel(text: "Brightness")
                HStack(spacing: 8) {
                    ThickSlider(value: $lightBar.brightness, range: LightBarModel.brightnessRange,
                                label: "Light bar brightness", valueText: "\(Int(lightBar.brightness))%",
                                symbol: "sun.max.fill")
                    Readout(text: "\(Int(lightBar.brightness))%", width: 46)
                }
                .disabled(lightBar.isAutoLight)
            }
            GridRow {
                ControlLabel(text: "Colour")
                HStack(spacing: 6) {
                    Image(systemName: "flame.fill")
                        .foregroundStyle(Color.orange.opacity(0.85))
                        .accessibilityHidden(true)
                    ThickSlider(value: $lightBar.temperature, range: LightBarModel.temperatureRange,
                                label: "Light bar colour temperature",
                                valueText: "\(Int(lightBar.temperature)) kelvin")
                    Image(systemName: "snowflake")
                        .foregroundStyle(Color.cyan.opacity(0.85))
                        .accessibilityHidden(true)
                    Readout(text: "\(Int(lightBar.temperature)) K", width: 46)
                }
            }
            GridRow {
                ControlLabel(text: "Auto")
                HStack {
                    Text("Brightness from room light")
                        .font(.system(size: 13))
                    Spacer()
                    Toggle("Auto brightness", isOn: $lightBar.isAutoLight)
                        .toggleStyle(NeutralSwitchStyle())
                        .labelsHidden()
                }
            }
        }
    }
}

// MARK: - PCs tab

private struct PCsGroup: View {
    let model: AppViewModel
    let pcs: PCsViewModel

    var body: some View {
        GroupSection(title: "Saved PCs") {
            VStack(spacing: 0) {
                if pcs.rows.isEmpty {
                    NoteText(text: "No PCs saved")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 12)
                }
                ForEach(pcs.rows) { row in
                    PCRowView(row: row, pcs: pcs)
                    Divider().padding(.leading, 12)
                }
                HStack {
                    Spacer()
                    Button {
                        model.showSettings(.pcs)
                    } label: {
                        Label("Manage PCs…", systemImage: "gearshape")
                    }
                    .buttonStyle(PillButtonStyle(prominent: pcs.rows.isEmpty))
                    .accessibilityHint("Opens DeskHub Settings to add, edit or remove PCs")
                }
                .padding(10)
            }
            .tile()
        }
    }
}

private struct PCRowView: View {
    let row: PCRowViewModel
    let pcs: PCsViewModel

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 9, height: 9)
                .accessibilityLabel(pcStatusText(row.status))
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(row.mac)
                    .font(.system(size: 11).monospaced())
                    .foregroundStyle(Palette.secondaryText)
                if let note = row.note {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.secondaryText)
                }
            }
            Spacer(minLength: 4)
            Button("Wake") { pcs.wake(row) }
                .buttonStyle(PillButtonStyle())
                .accessibilityLabel("Wake \(row.name)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var statusColor: Color {
        switch row.status {
        case .online: return Palette.online
        case .offline: return .red
        case .unknown: return Palette.radioBorder
        }
    }
}
