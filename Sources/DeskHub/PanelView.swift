import AppKit
import SwiftUI

// The DeskHub panel: the top item of the menu bar menu. Header and tab bar on every tab; the
// content of the selected tab below. Styled after the "Grouped" mockup: grey panel, white tiles
// with a hairline border, small uppercase group headers, one blue accent.
// Each section and row is its own view so a change (a meter tick, a slider drag) redraws only
// the view that reads it.

/// The panel's entry point. Fixed width; height follows the selected tab.
struct PanelView: View {
    let model: PanelModel

    var body: some View {
        VStack(spacing: 0) {
            HeaderView(model: model)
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
        .frame(width: 380)
        .background(Palette.panel)
        .controlSize(.large)
        .tint(Palette.accent)
    }
}

// MARK: - Style

/// Light/dark colour pairs. Light values come from the Grouped mockup.
private enum Palette {
    static let panel = Color(light: 0xF4F4F6, dark: 0x1F1F22)
    static let tile = Color(light: 0xFFFFFF, dark: 0x2B2B2F)
    static let tileBorder = Color(light: 0xE1E1E6, dark: 0x3A3A40)
    static let accent = Color(light: 0x1F5BD6, dark: 0x3A78F2)
    static let iconSquare = Color(light: 0xECECF0, dark: 0x3A3A40)
    static let iconInk = Color(light: 0x3C3C43, dark: 0xD4D4DA)
    static let track = Color(light: 0xE4E4E9, dark: 0x3A3A40)
    static let selectedTab = Color(light: 0xFFFFFF, dark: 0x55555C)
    static let pill = Color(light: 0xE8EFFC, dark: 0x22345A)
    static let pillInk = Color(light: 0x1F5BD6, dark: 0x9DBDFF)
    static let secondaryText = Color(light: 0x5F5F68, dark: 0xA0A0A8)
    static let radioBorder = Color(light: 0x8E8E96, dark: 0x8E8E96)
    static let online = Color(light: 0x1E8A4A, dark: 0x34C46A)
}

private extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255,
                           alpha: 1)
        })
    }
}

/// White tile with a hairline border.
private struct TileBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Palette.tile, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.tileBorder, lineWidth: 1))
    }
}

private extension View {
    func tile() -> some View { modifier(TileBackground()) }
}

/// Slight press feedback for tile-shaped buttons.
private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}

/// A rounded pill button at least 36 pt tall. Prominent = solid accent.
private struct PillButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .foregroundStyle(prominent ? Color.white : Palette.pillInk)
            .background(prominent ? Palette.accent : Palette.pill, in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

/// A rounded icon square: solid accent when active, grey otherwise.
private struct IconSquare: View {
    let symbol: String
    let isActive: Bool
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .medium))
            .foregroundStyle(isActive ? Color.white : Palette.iconInk)
            .frame(width: size, height: size)
            .background(isActive ? Palette.accent : Palette.iconSquare, in: .rect(cornerRadius: size / 3.5))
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
            .foregroundStyle(.tertiary)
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

/// A 28 pt tall slider: rounded track, accent fill, drag or click anywhere along it.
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
                    .fill(Palette.accent)
                    .frame(width: width * fraction)
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(width * fraction > 30 ? Color.white : Palette.secondaryText)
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
    let model: PanelModel

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IconSquare(symbol: "slider.horizontal.3", isActive: true, size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text("DeskHub")
                        .font(.system(size: 16, weight: .semibold))
                    HStack(spacing: 6) {
                        Circle()
                            .fill(model.isRunning ? Palette.online : Palette.radioBorder)
                            .frame(width: 7, height: 7)
                        Text(model.statusText)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(model.isRunning ? "Running, \(model.statusText)" : model.statusText)
                }
                Spacer(minLength: 8)
                Toggle("Redirect", isOn: $model.enabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .help("Turn the redirect on or off")
            }
            if model.permissionDenied {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("Microphone access is off.")
                        .font(.callout)
                    Spacer(minLength: 4)
                    Button("Open Settings…") { model.openPrivacySettings() }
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
    let model: PanelModel

    var body: some View {
        HStack(spacing: 2) {
            ForEach(PanelTab.allCases) { tab in
                TabButton(model: model, tab: tab, isSelected: model.tab == tab)
            }
        }
        .padding(2)
        .background(Palette.track, in: .rect(cornerRadius: 10))
        .padding(.horizontal, 14)
    }
}

private struct TabButton: View {
    let model: PanelModel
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
                .background(isSelected ? Palette.selectedTab : Color.clear, in: .rect(cornerRadius: 8))
                .shadow(color: .black.opacity(isSelected ? 0.12 : 0), radius: 1, y: 1)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The groups of the selected tab; switching tabs redraws only this view.
private struct TabContent: View {
    let model: PanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.tab {
            case .home:
                AudioGroup(model: model)
                ScreenGroup(displays: model.displays)
                LightGroup(lightBar: model.lightBar)
                PCGroup(pcs: model.pcs)
            case .redirect:
                RedirectGroup(model: model)
            case .sound:
                AudioDevicesGroup(model: model, title: "Outputs", rows: model.outputs)
                AudioDevicesGroup(model: model, title: "Inputs", rows: model.inputs)
            case .displays:
                DisplaysGroup(displays: model.displays)
                LightBarGroup(lightBar: model.lightBar)
            case .pcs:
                PCsGroup(pcs: model.pcs)
                AddPCGroup(pcs: model.pcs)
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
            .fill(isOn ? Palette.accent : Palette.track)
            .frame(width: 34, height: 20)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.2), radius: 0.5, y: 0.5)
                    .padding(2)
            }
            .accessibilityHidden(true)
    }
}

/// A drawn radio check inside a tile.
private struct CheckIndicator: View {
    let isOn: Bool

    var body: some View {
        Circle()
            .strokeBorder(isOn ? Color.clear : Palette.radioBorder, lineWidth: 1.5)
            .background(isOn ? Palette.accent : Color.clear, in: .circle)
            .overlay {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.white)
                    .opacity(isOn ? 1 : 0)
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
    }
}

/// AUDIO: the redirect switch and the default speaker's volume.
private struct AudioGroup: View {
    let model: PanelModel

    var body: some View {
        GroupSection(title: "Audio") {
            RedirectTile(model: model)
            if let output = model.defaultOutput {
                VolumeTile(row: output)
            }
        }
    }
}

private struct RedirectTile: View {
    let model: PanelModel

    var body: some View {
        Button {
            model.enabled.toggle()
        } label: {
            HomeTileLabel(symbol: "arrow.triangle.branch", title: "Redirect",
                          state: model.enabled ? "On" : "Off", isActive: model.enabled) {
                SwitchIndicator(isOn: model.enabled)
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Redirect")
        .accessibilityValue(model.enabled ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

private struct VolumeTile: View {
    let row: AudioRowModel

    var body: some View {
        @Bindable var row = row
        if row.hasVolume {
            SliderTile(label: "Volume", value: $row.volume, range: 0...1,
                       readout: percentText(row.volume),
                       symbol: row.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        }
    }
}

/// SCREEN: monitor input tiles, then one brightness slider per display.
private struct ScreenGroup: View {
    let displays: [DisplayRowModel]

    private static let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        if hasContent {
            GroupSection(title: "Screen") {
                LazyVGrid(columns: Self.columns, spacing: 8) {
                    ForEach(displays) { row in
                        ScreenInputTiles(row: row)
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
}

/// One tile per visible input of a DDC monitor (none for other displays).
private struct ScreenInputTiles: View {
    let row: DisplayRowModel

    var body: some View {
        if row.control == .brightnessAndInputs {
            ForEach(row.inputs) { input in
                ScreenInputTile(row: row, input: input, isSelected: row.selectedInput == input.value)
            }
        }
    }
}

private struct ScreenInputTile: View {
    let row: DisplayRowModel
    let input: DisplayInput
    let isSelected: Bool

    var body: some View {
        Button {
            row.select(input)
        } label: {
            HomeTileLabel(symbol: "display", title: input.name,
                          state: isSelected ? "Showing" : "Tap to show", isActive: isSelected) {
                CheckIndicator(isOn: isSelected)
            }
        }
        .buttonStyle(PressableStyle())
        .help("Switch \(row.name) to \(input.name)")
        .accessibilityLabel("\(row.name): \(input.name)")
        .accessibilityValue(isSelected ? "Showing" : "Not showing")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ScreenBrightnessTile: View {
    let row: DisplayRowModel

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
            .help(lightBar.isAutoLight ? "The lamp is setting its own brightness (Auto)" : "")
    }
}

/// PC: one wake tile per saved PC.
private struct PCGroup: View {
    let pcs: PCListModel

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
    let row: PCRowModel
    let pcs: PCListModel

    var body: some View {
        Button {
            pcs.wake(row)
        } label: {
            HomeTileLabel(symbol: "power", title: row.name, state: row.note ?? pcStatusLine(row.status),
                          isActive: row.status == .online) {
                Text("Wake")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.pillInk)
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
    let model: PanelModel

    var body: some View {
        GroupSection(title: "Levels") {
            MeterView(meter: model.meter)
                .padding(12)
                .tile()
        }
        GroupSection(title: "Route") {
            RedirectControls(model: model)
                .padding(12)
                .tile()
        }
    }
}

private struct RedirectControls: View {
    let model: PanelModel

    var body: some View {
        @Bindable var model = model
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                ControlLabel(text: "From")
                Picker("From", selection: $model.inputUID) {
                    ForEach(model.inputChoices) { choice in
                        Text(choice.name).tag(choice.id)
                    }
                }
                .labelsHidden()
            }
            GridRow {
                ControlLabel(text: "To")
                Picker("To", selection: $model.outputUID) {
                    ForEach(model.outputChoices) { choice in
                        Text(choice.name).tag(choice.id)
                    }
                }
                .labelsHidden()
            }
            if !model.sampleRates.isEmpty {
                GridRow {
                    ControlLabel(text: "Rate")
                    Picker("Sample Rate", selection: $model.sampleRate) {
                        // Doubles are not Identifiable; the rates are unique, so the value is a stable id.
                        ForEach(model.sampleRates, id: \.self) { rate in
                            Text(formatSampleRate(rate)).tag(rate)
                        }
                    }
                    .labelsHidden()
                }
            }
            GridRow {
                ControlLabel(text: "Ceiling")
                Picker("Limiter Ceiling", selection: $model.ceilingDB) {
                    ForEach(PanelModel.ceilingChoices, id: \.self) { ceiling in
                        Text(decibelText(ceiling)).tag(ceiling)
                    }
                }
                .labelsHidden()
                .help("Limiter ceiling: the loudest the redirected audio may get")
            }
            GridRow {
                ControlLabel(text: "Gain")
                HStack(spacing: 8) {
                    ThickSlider(value: $model.gainDB, range: PanelModel.gainRange, label: "Gain",
                                valueText: decibelText(model.gainDB), symbol: "plus.circle.fill")
                    Readout(text: decibelText(model.gainDB))
                }
            }
        }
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
    let meter: MeterModel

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
                        .fill(Palette.accent)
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
    let model: PanelModel
    let title: String
    let rows: [AudioRowModel]

    var body: some View {
        GroupSection(title: title) {
            VStack(spacing: 0) {
                if rows.isEmpty {
                    NoteText(text: "No devices")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 12)
                }
                ForEach(rows) { row in
                    AudioRowView(model: model, row: row)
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
    let model: PanelModel
    let row: AudioRowModel

    var body: some View {
        @Bindable var row = row
        VStack(alignment: .leading, spacing: 4) {
            Button {
                model.makeDefault(row)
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
                        .foregroundStyle(row.isDefault ? Palette.pillInk : Palette.secondaryText)
                }
                .frame(minHeight: 36)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(row.isDefault ? "Mac default \(row.isInput ? "input" : "output")"
                                : "Make this the Mac default \(row.isInput ? "input" : "output")")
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
                    .help(row.isMuted ? "Unmute" : "Mute")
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
    let displays: [DisplayRowModel]

    var body: some View {
        GroupSection(title: "Displays") {
            if displays.isEmpty {
                NoteText(text: "No displays")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 12)
                    .tile()
            }
            ForEach(displays) { row in
                DisplayCard(row: row)
            }
        }
    }
}

private struct DisplayCard: View {
    let row: DisplayRowModel
    @State private var isEditing = false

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
                        isEditing.toggle()
                    } label: {
                        Label(isEditing ? "Done" : "Edit Inputs", systemImage: isEditing ? "checkmark" : "pencil")
                    }
                    .buttonStyle(PillButtonStyle(prominent: isEditing))
                    .help("Rename or hide this monitor's inputs")
                }
            }
            switch row.control {
            case .probing:
                EmptyView()
            case .brightness:
                DisplayBrightnessSlider(row: row)
            case .brightnessAndInputs:
                DisplayBrightnessSlider(row: row)
                if isEditing {
                    InputEditList(row: row)
                } else {
                    DisplayInputButtons(row: row)
                }
            case .unsupported:
                NoteText(text: "Not controllable")
            }
        }
        .padding(12)
        .tile()
    }
}

private struct DisplayBrightnessSlider: View {
    let row: DisplayRowModel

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
    let row: DisplayRowModel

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
    let row: DisplayRowModel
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
            .background(Palette.iconSquare.opacity(isSelected ? 0 : 0.6), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? Palette.accent : Color.clear, lineWidth: 1.5))
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(PressableStyle())
        .help("Switch this display to \(input.name)")
        .accessibilityLabel(input.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Every input the monitor lists, to rename or hide.
private struct InputEditList: View {
    let row: DisplayRowModel

    var body: some View {
        VStack(spacing: 8) {
            ForEach(row.allInputs) { input in
                InputEditLine(row: row, input: input, isShown: !row.hiddenInputs.contains(input.value))
            }
        }
    }
}

private struct InputEditLine: View {
    let row: DisplayRowModel
    let input: DisplayInput
    let isShown: Bool
    @State private var draft: String
    @State private var shown: Bool
    @FocusState private var isFocused: Bool

    init(row: DisplayRowModel, input: DisplayInput, isShown: Bool) {
        self.row = row
        self.input = input
        self.isShown = isShown
        _draft = State(initialValue: input.name)
        _shown = State(initialValue: isShown)
    }

    var body: some View {
        HStack(spacing: 10) {
            TextField(input.standardName, text: $draft)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(commit)
                .accessibilityLabel("Name for \(input.standardName)")
            Toggle("Show", isOn: $shown)
                .toggleStyle(.switch)
                .font(.system(size: 12))
        }
        .onChange(of: isFocused) { _, focused in
            if !focused { commit() }
        }
        .onChange(of: shown) { _, newValue in
            if newValue != isShown { row.setHidden(input, !newValue) }
        }
        .onChange(of: isShown) { _, newValue in
            shown = newValue
        }
    }

    private func commit() {
        if draft != input.name {
            row.rename(input, to: draft)
        }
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
                        .toggleStyle(.switch)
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
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
            }
        }
    }
}

// MARK: - PCs tab

private struct PCsGroup: View {
    let pcs: PCListModel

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
                    if row.id != pcs.rows.last?.id {
                        Divider().padding(.leading, 12)
                    }
                }
            }
            .tile()
        }
    }
}

private struct PCRowView: View {
    let row: PCRowModel
    let pcs: PCListModel

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 9, height: 9)
                .accessibilityLabel(pcStatusText(row.status))
                .help(pcStatusText(row.status))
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
                .help("Send a Wake-on-LAN signal to \(row.name)")
            Button {
                pcs.remove(row)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondaryText)
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Remove \(row.name)")
            .accessibilityLabel("Remove \(row.name)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contextMenu {
            Button("Wake") { pcs.wake(row) }
            Button("Remove", role: .destructive) { pcs.remove(row) }
        }
    }

    private var statusColor: Color {
        switch row.status {
        case .online: return Palette.online
        case .offline: return .red
        case .unknown: return Palette.radioBorder
        }
    }
}

private struct AddPCGroup: View {
    let pcs: PCListModel

    var body: some View {
        GroupSection(title: "Add a PC") {
            AddPCForm(pcs: pcs)
                .padding(12)
                .tile()
        }
    }
}

private struct AddPCForm: View {
    let pcs: PCListModel
    @State private var name = ""
    @State private var mac = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Name", text: $name)
                    .frame(width: 100)
                TextField("MAC address", text: $mac)
                    .font(.system(size: 13).monospaced())
                    .onSubmit(add)
            }
            .textFieldStyle(.roundedBorder)
            HStack {
                if let error = pcs.addError {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("Add PC", action: add)
                    .buttonStyle(PillButtonStyle(prominent: true))
            }
        }
    }

    private func add() {
        if pcs.add(name: name, mac: mac) {
            name = ""
            mac = ""
        }
    }
}
