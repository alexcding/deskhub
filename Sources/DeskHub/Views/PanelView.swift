import AppKit
import SwiftUI

// The DeskHub panel, shown in the window under the menu bar icon (PanelWindow). Header and
// tab bar on every tab; the content of the selected tab below. Grouped layout drawn as
// see-through cards on menu glass, light or dark, with small uppercase group headers,
// neutral colours, and the "on" colour (Palette.active) for what is on.
// Each section and row is its own view so a change (a meter tick, a slider drag) redraws only
// the view that reads it.

/// The panel's entry point. Fixed width; height follows the selected tab.
struct PanelView: View {
    let model: AppViewModel
    /// The tallest the whole panel may be (what the screen allows); a longer tab scrolls.
    var maxHeight: CGFloat = 900
    @State private var headerHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                HeaderView(model: model, redirect: model.redirect)
                TabBar(model: model, select: select)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            // Sized to the current tab; scrolls only if that won't fit on screen.
            ScrollView {
                TabContent(model: model)
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    // A little more than the sides, so the last card doesn't sit on the edge.
                    .padding(.bottom, 20)
            }
            .scrollBounceBehavior(.basedOnSize)
            // No soft edge: it tints the bottom of the scroll area, which shows as a band.
            .scrollEdgeEffectHidden(true, for: .all)
            .frame(maxHeight: max(maxHeight - headerHeight, 200))
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: PanelMetrics.width)
        .background(Color.clear)
        .controlSize(.large)
    }

    /// Switches tab. The content and the window's height change at once (StatusController);
    /// only the tab highlight slides.
    private func select(_ tab: PanelTab) {
        guard tab != model.tab else { return }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            model.tab = tab
        }
    }
}

// MARK: - Style

/// Neutral colours on the panel's menu glass, and one "on" colour for things that are on:
/// selected chips, active icons, switches, slider and meter fills. Everything that is off stays
/// neutral. Other hues are functional status (running / online / offline) and the
/// colour-temperature hints.
private enum Palette {
    /// Group cards: the same faint light fill as the tab bar's track.
    static let card = Color.primary.opacity(0.06)
    /// The tab bar's track.
    static let tabTrack = Color.primary.opacity(0.06)
    /// The selected tab's pill, raised as a segmented control's: white with a faint shadow; in
    /// dark mode a lighter grey, no shadow.
    static let tabSelected = adaptive(light: .white, dark: NSColor(white: 1, alpha: 0.2))
    static let tabSelectedShadow = adaptive(light: NSColor(white: 0, alpha: 0.12), dark: .clear)
    /// Resting card and tile fill.
    static let tile = Color.primary.opacity(0.06)
    /// Pressed tile overlay (tile + this ≈ 0.10).
    static let pressed = Color.primary.opacity(0.04)
    /// "On": selected chips and active icons. White in dark mode; the accent colour in light
    /// mode, where white wouldn't show on the light glass.
    static let active = adaptive(light: .controlAccentColor, dark: .white)
    /// Text on an `active` chip: black on white; on the accent, white, or black on a light
    /// accent (yellow, orange, green) that white would be hard to read on.
    static let onChipText = Color(nsColor: NSColor(name: nil) { appearance in
        isDark(appearance) || accentIsLight ? .black : .white
    })
    static let iconInk = Color.secondary
    /// Slider and meter track; and the filled part.
    static let track = Color.primary.opacity(0.10)
    static let fill = active
    static let switchOn = active
    /// A switch's knob when on: white on the accent track, dark on the white one.
    static let switchOnKnob = adaptive(light: .white, dark: NSColor(white: 0.3, alpha: 1))
    static let switchOff = Color.primary.opacity(0.15)
    static let pill = Color.primary.opacity(0.10)
    static let secondaryText = Color.secondary
    static let radioBorder = Color.secondary
    static let online = Color.green

    /// A colour that follows the panel's appearance.
    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in isDark(appearance) ? dark : light })
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// Whether the user's accent colour is light enough that white text on it would be hard to read.
    private static var accentIsLight: Bool {
        guard let rgb = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return false }
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.35
    }
}

/// A group's card: a faint see-through fill (as the tab bar's) on the panel's glass;
/// no blur, no border.
/// Inside a joined group the group is the card, so its rows draw none of their own.
private struct TileBackground: ViewModifier {
    @Environment(\.inJoinedGroup) private var inJoinedGroup

    func body(content: Content) -> some View {
        if inJoinedGroup {
            content
        } else {
            content.background(Palette.card, in: .rect(cornerRadius: 12, style: .continuous))
        }
    }
}

private extension EnvironmentValues {
    /// True inside a `GroupSection` whose rows share one card.
    @Entry var inJoinedGroup = false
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

/// A rounded pill button at least 36 pt tall.
private struct PillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .foregroundStyle(Color.primary)
            .background(Palette.pill, in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

/// A row's icon: the glyph alone, no background; the "on" colour when active, grey otherwise.
private struct RowIcon: View {
    static let width: CGFloat = 22

    let symbol: String
    let isActive: Bool

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(isActive ? Palette.active : Palette.iconInk)
            .frame(width: Self.width, height: 28)
            .accessibilityHidden(true)
    }
}

/// Small uppercase header over a group of tiles. Joined: the rows share one card, with a
/// divider between each, instead of a tile each.
private struct GroupSection<Content: View>: View {
    let title: String
    var joined = false
    /// A small control at the right end of the header, such as a display's edit button.
    var accessory: AnyView?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title.uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                if let accessory {
                    Spacer(minLength: 4)
                    accessory
                }
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 14)
            if joined {
                VStack(spacing: 0) {
                    Group(subviews: content) { rows in
                        ForEach(rows.indices, id: \.self) { index in
                            if index > 0 {
                                Divider().padding(.leading, 12)
                            }
                            rows[index]
                        }
                    }
                }
                .environment(\.inJoinedGroup, true)
                .tile()
            } else {
                content
            }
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

/// The label in front of every slider: what it sets, at a fixed width so the sliders line up.
/// 100 pt on its own; less when an icon comes first, so the sliders still line up.
private struct SliderLabel: View {
    let text: String
    var width: CGFloat = 100

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(width: width, alignment: .leading)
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

/// A thin slider with a round knob, like System Settings: a 6 pt track with the "on" fill, or a
/// gradient for colour temperature. 28 pt tall to grab; drag or click anywhere along it.
private struct PanelSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String
    let valueText: String
    /// When set, the track shows this gradient in place of the "on" fill.
    var gradient: [Color]?
    @Environment(\.isEnabled) private var isEnabled

    private static let trackHeight: CGFloat = 6
    private static let knob: CGFloat = 18

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let fraction = Self.fraction(of: value, in: range)
            let travel = max(width - Self.knob, 0)
            ZStack(alignment: .leading) {
                if let gradient {
                    Capsule()
                        .fill(LinearGradient(colors: gradient, startPoint: .leading, endPoint: .trailing))
                        .frame(height: Self.trackHeight)
                } else {
                    Capsule()
                        .fill(Palette.track)
                        .frame(height: Self.trackHeight)
                    Capsule()
                        .fill(Palette.fill)
                        .frame(width: Self.knob / 2 + travel * fraction, height: Self.trackHeight)
                }
                Circle()
                    .fill(Color.white)
                    .frame(width: Self.knob, height: Self.knob)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
                    .offset(x: travel * fraction)
            }
            .frame(width: width, height: proxy.size.height)
            .contentShape(.rect)
            .gesture(dragGesture(width: width))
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

    /// Maps the pointer to the knob's centre, which travels from knob/2 to width − knob/2, so
    /// the knob stays under the pointer and a click on the knob doesn't move it.
    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                guard isEnabled, width > 0 else { return }
                let travel = max(width - Self.knob, 1)
                let fraction = min(max((drag.location.x - Self.knob / 2) / travel, 0), 1)
                value = range.lowerBound + fraction * (range.upperBound - range.lowerBound)
            }
    }

    private static func fraction(of value: Double, in range: ClosedRange<Double>) -> Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(max((value - range.lowerBound) / span, 0), 1)
    }
}

/// Warm (yellow) through white to cool (blue), left to right, for colour temperature.
private let temperatureColors: [Color] = [
    Color(red: 1.00, green: 0.73, blue: 0.33),
    Color(red: 1.00, green: 0.97, blue: 0.92),
    Color(red: 0.62, green: 0.80, blue: 1.00),
]

/// A slider on its own tile: label, slider, readout (the Home layout).
private struct SliderTile: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let readout: String
    var gradient: [Color]?

    var body: some View {
        HStack(spacing: 10) {
            SliderLabel(text: label)
            PanelSlider(value: $value, range: range, label: label, valueText: readout,
                        gradient: gradient)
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
    let model: AppViewModel
    let redirect: RedirectViewModel

    var body: some View {
        @Bindable var redirect = redirect
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("DeskHub")
                    .font(.system(size: 16, weight: .semibold))
                Spacer(minLength: 8)
                PlainIconButton(symbol: "gearshape", label: "Settings", help: "Settings… (⌘,)") {
                    model.showSettings(model.settingsSection)
                }
                PlainIconButton(symbol: "power", label: "Quit DeskHub", help: "Quit DeskHub (⌘Q)") {
                    NSApp.terminate(nil)
                }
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

/// A round, flat icon button for the header: no fill at rest, a soft one under the pointer.
private struct PlainIconButton: View {
    let symbol: String
    let label: String
    let help: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isHovered ? Color.primary : Palette.secondaryText)
                .frame(width: 30, height: 30)
                .background(isHovered ? Palette.tile : Color.clear, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(PressableStyle())
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(label)
    }
}

/// The tabs as a segmented control: a faint track, the selected tab on a raised pill (white;
/// a lighter grey in dark mode) that slides sideways to the new one. Each tab is as wide as
/// its label plus an equal share of the room left, so a long label like "Light Bar" isn't
/// squeezed to the width of "PCs".
private struct TabBar: View {
    let model: AppViewModel
    let select: (PanelTab) -> Void
    /// The tab the pill sits under; follows model.tab with its own sideways animation.
    @State private var lensTab: PanelTab?
    /// Where each tab was laid out, in the bar's own coordinates.
    @State private var frames: [PanelTab: CGRect] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TabsLayout(spacing: 2) {
            ForEach(PanelTab.allCases) { tab in
                TabButton(tab: tab, isSelected: model.tab == tab) { select(tab) }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: {
                        frames[tab] = $0
                    }
            }
        }
        .coordinateSpace(.named(Self.space))
        .background(alignment: .topLeading) {
            if let frame = frames[lensTab ?? model.tab] {
                // A raised pill under the selected tab, as a macOS segmented control has.
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Palette.tabSelected)
                    .shadow(color: Palette.tabSelectedShadow, radius: 1, y: 0.5)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
            }
        }
        .padding(2)
        .background(Palette.tabTrack, in: .rect(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 14)
        // Start under the current tab, so the first change slides from it rather than jumping.
        .onAppear { lensTab = model.tab }
        .onChange(of: model.tab) { _, tab in
            withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82)) {
                lensTab = tab
            }
        }
    }

    private static let space = "tabs"
}

/// Lays the tabs out in a row: each gets its ideal width, then the room left over is shared
/// equally, so every gap around a label is the same.
private struct TabsLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideals = subviews.map { $0.sizeThatFits(.unspecified) }
        let natural = ideals.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(subviews.count - 1, 0))
        return CGSize(width: proposal.width ?? natural, height: ideals.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let ideals = subviews.map { $0.sizeThatFits(.unspecified).width }
        let used = ideals.reduce(0, +) + spacing * CGFloat(subviews.count - 1)
        let extra = (bounds.width - used) / CGFloat(subviews.count)
        var x = bounds.minX
        for (subview, ideal) in zip(subviews, ideals) {
            let width = max(ideal + extra, 0)
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

private struct TabButton: View {
    let tab: PanelTab
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // Sized for the bold label either way, so selecting a tab doesn't shift the others.
            Text(tab.title)
                .font(.system(size: 12, weight: .semibold))
                .hidden()
                .overlay {
                    Text(tab.title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.primary : Palette.secondaryText)
                }
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 34)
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
                AudioGroup(sound: model.sound)
                ScreenGroup(displays: model.displays.displays)
                LightGroup(lightBar: model.lightBar)
                PCGroup(pcs: model.pcs)
            case .sound:
                AudioDevicePicker(model: model, title: "Output", rows: model.sound.outputs, showsAutoSwitch: true)
                AudioDevicePicker(model: model, title: "Input", rows: model.sound.inputs)
                RedirectGroup(model: model, redirect: model.redirect)
            case .displays:
                DisplaysGroup(model: model, displays: model.displays.displays)
            case .lightBar:
                LightBarTab(model: model, lightBar: model.lightBar, hue: model.hue)
            case .pcs:
                PCsGroup(model: model, pcs: model.pcs)
            }
        }
    }
}

// MARK: - Home

/// A Home tile: a grey icon, title, state line and a trailing indicator (switch, check or pill).
private struct HomeTileLabel<Accessory: View>: View {
    let symbol: String
    let title: String
    let state: String
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 8) {
            RowIcon(symbol: symbol, isActive: false)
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
                    .fill(isOn ? Palette.switchOnKnob : Color.white)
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

/// AUDIO: the default output's volume. Redirect, its switch included, is on the Sound tab.
private struct AudioGroup: View {
    let sound: SoundViewModel

    var body: some View {
        if let output = sound.defaultOutput, output.hasVolume {
            GroupSection(title: "Audio", joined: true) {
                VolumeTile(row: output)
            }
        }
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
                        RowIcon(symbol: row.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                isActive: row.isMuted)
                            .frame(height: 36)
                            .contentShape(.rect)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(row.isMuted ? "Unmute" : "Mute")
                }
                SliderLabel(text: "Volume", width: row.hasMute ? 100 - RowIcon.width - 10 : 100)
                PanelSlider(value: $row.volume, range: 0...1, label: "Volume",
                            valueText: percentText(row.volume))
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
/// SCREEN: one brightness slider per display. Input switching is on the Displays tab.
private struct ScreenGroup: View {
    let displays: [DisplayRowViewModel]

    var body: some View {
        // Only displays with brightness: a row that drew nothing would still get a divider.
        let rows = displays.filter { $0.control == .brightness || $0.control == .brightnessAndInputs }
        if !rows.isEmpty {
            GroupSection(title: "Screen", joined: true) {
                ForEach(rows) { row in
                    ScreenBrightnessTile(row: row)
                }
            }
        }
    }
}

private struct ScreenBrightnessTile: View {
    let row: DisplayRowViewModel

    var body: some View {
        @Bindable var row = row
        SliderTile(label: row.name, value: $row.brightness, range: 0...1,
                   readout: percentText(row.brightness))
    }
}

/// LIGHT: the lamp switch and brightness.
private struct LightGroup: View {
    let lightBar: LightBarModel

    var body: some View {
        if lightBar.isConnected {
            GroupSection(title: "Light", joined: true) {
                LampTile(lightBar: lightBar)
                LampBrightnessTile(lightBar: lightBar)
                LampColourTile(lightBar: lightBar)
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
            HomeTileLabel(symbol: "lamp.desk.fill", title: "Lamp",
                          state: lightBar.isOn ? "On · \(Int(lightBar.brightness))%" : "Off") {
                SwitchIndicator(isOn: lightBar.isOn)
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Lamp")
        .accessibilityValue(lightBar.isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

private struct LampColourTile: View {
    let lightBar: LightBarModel

    var body: some View {
        @Bindable var lightBar = lightBar
        SliderTile(label: "Colour", value: $lightBar.temperature, range: LightBarModel.temperatureRange,
                   readout: "\(Int(lightBar.temperature)) K", gradient: temperatureColors)
    }
}

private struct LampBrightnessTile: View {
    let lightBar: LightBarModel

    var body: some View {
        @Bindable var lightBar = lightBar
        SliderTile(label: "Brightness", value: $lightBar.brightness, range: LightBarModel.brightnessRange,
                   readout: "\(Int(lightBar.brightness))%")
            .disabled(lightBar.isAutoLight)
    }
}

/// PC: one wake tile per saved PC.
private struct PCGroup: View {
    let pcs: PCsViewModel

    var body: some View {
        if !pcs.rows.isEmpty {
            GroupSection(title: "PC", joined: true) {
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
            HomeTileLabel(symbol: "power", title: row.name, state: row.note ?? pcStatusLine(row.status)) {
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

/// The Sound tab's redirect card, kept short: its status (with the route) beside the switch,
/// the meters and the gain. Devices, sample rate and ceiling are set in Settings (the gear in the header).
private struct RedirectGroup: View {
    let model: AppViewModel
    let redirect: RedirectViewModel

    var body: some View {
        @Bindable var redirect = redirect
        GroupSection(title: "Redirect", accessory: AnyView(SectionHeaderButton(
            symbol: "gearshape", label: "Redirect settings", help: "Devices, sample rate and ceiling",
            hint: "Opens DeskHub Settings to choose the redirect's devices, sample rate and ceiling") {
                model.showSettings(.redirect)
            })) {
            VStack(spacing: 0) {
                // One line: a status dot and the redirect's state (its route while running), then the switch.
                HStack(spacing: 8) {
                    Circle()
                        .fill(redirect.isRunning ? Palette.online : Palette.radioBorder)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(redirect.statusText)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityLabel(redirect.isRunning ? "Running, \(redirect.statusText)" : redirect.statusText)
                    Spacer(minLength: 8)
                    Toggle("Redirect", isOn: $redirect.enabled)
                        .toggleStyle(NeutralSwitchStyle())
                        .labelsHidden()
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                Divider().padding(.leading, 12)
                VStack(spacing: 10) {
                    MeterView(meter: redirect.meter)
                    HStack(spacing: 10) {
                        SliderLabel(text: "Gain", width: 28)
                        PanelSlider(value: $redirect.gainDB, range: RedirectViewModel.gainRange, label: "Gain",
                                    valueText: decibelText(redirect.gainDB))
                        Readout(text: decibelText(redirect.gainDB))
                    }
                }
                .padding(12)
            }
            .tile()
        }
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

/// One direction of the Sound tab: a pop-up of devices that sets the system default, the
/// chosen device's mute and volume, then one-line links to its format (and, for outputs, auto
/// switch), which are set in Settings.
private struct AudioDevicePicker: View {
    let model: AppViewModel
    let title: String
    let rows: [AudioDeviceRowViewModel]
    /// Adds the auto-switch line (outputs only).
    var showsAutoSwitch = false

    private var sound: SoundViewModel { model.sound }

    private var current: AudioDeviceRowViewModel? {
        rows.first(where: \.isDefault)
    }

    private var selection: Binding<String> {
        Binding {
            current?.id ?? ""
        } set: { id in
            if let row = rows.first(where: { $0.id == id }) {
                sound.makeDefault(row)
            }
        }
    }

    var body: some View {
        GroupSection(title: title) {
            VStack(alignment: .leading, spacing: 10) {
                if rows.isEmpty {
                    NoteText(text: "No devices")
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                } else {
                    Picker(title, selection: selection) {
                        if current == nil {
                            Text("None").tag("")
                        }
                        ForEach(rows) { row in
                            Text(row.name).tag(row.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .buttonSizing(.flexible)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("\(title) device")
                    if let current {
                        AudioVolumeControls(row: current)
                    }
                }
                if current != nil || showsAutoSwitch {
                    Divider()
                }
                VStack(spacing: 0) {
                    if let current {
                        SettingsLinkRow(label: "Format", value: formatText(current)) {
                            model.showSettings(.sound)
                        }
                    }
                    if showsAutoSwitch {
                        SettingsLinkRow(label: "Auto switch", value: sound.autoSwitchOutput?.name ?? "Off") {
                            model.showSettings(.sound)
                        }
                    }
                }
            }
            .padding(12)
            .tile()
        }
    }
}

/// "48 kHz · 24-bit", or what is known of it.
@MainActor
private func formatText(_ row: AudioDeviceRowViewModel) -> String {
    let parts = [row.sampleRate > 0 ? formatSampleRate(row.sampleRate) : nil, row.bitDepth?.name].compactMap(\.self)
    return parts.isEmpty ? "–" : parts.joined(separator: " · ")
}

/// A one-line link to a setting: its name, its current value and a chevron. Opens Settings.
private struct SettingsLinkRow: View {
    let label: String
    let value: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            SettingsLinkLabel(label: label, value: value)
                .frame(minHeight: 30)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("\(label), \(value)")
        .accessibilityHint("Opens DeskHub Settings")
    }
}

/// Name, value and a chevron, for a line that opens Settings.
private struct SettingsLinkLabel: View {
    let label: String
    let value: String

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(Color.primary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.secondaryText)
        }
        .contentShape(.rect)
    }
}

/// Mute button and volume slider for one device.
private struct AudioVolumeControls: View {
    let row: AudioDeviceRowViewModel

    var body: some View {
        @Bindable var row = row
        HStack(spacing: 8) {
            if row.hasMute {
                Button {
                    row.isMuted.toggle()
                } label: {
                    RowIcon(symbol: muteSymbol, isActive: row.isMuted)
                        .frame(height: 36)
                        .contentShape(.rect)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Mute \(row.name)")
                .accessibilityValue(row.isMuted ? "Muted" : "Not muted")
                .accessibilityAddTraits(.isToggle)
            }
            if row.hasVolume {
                SliderLabel(text: "Volume", width: row.hasMute ? 100 - RowIcon.width - 8 : 100)
                PanelSlider(value: $row.volume, range: 0...1, label: "\(row.name) volume",
                            valueText: percentText(row.volume))
                Readout(text: percentText(row.volume))
            } else {
                NoteText(text: "No volume control")
                Spacer(minLength: 0)
            }
        }
        .frame(minHeight: 36)
    }

    private var muteSymbol: String {
        row.isInput
            ? (row.isMuted ? "mic.slash.fill" : "mic.fill")
            : (row.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
    }
}

// MARK: - Displays tab

/// One section per display, headed by its name, so the name isn't repeated inside the card.
private struct DisplaysGroup: View {
    let model: AppViewModel
    let displays: [DisplayRowViewModel]

    var body: some View {
        if displays.isEmpty {
            GroupSection(title: "Displays") {
                NoteText(text: "No displays")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 12)
                    .tile()
            }
        }
        ForEach(displays) { row in
            GroupSection(title: row.name, accessory: editButton(for: row)) {
                DisplayCard(row: row)
            }
        }
    }

    /// A small pencil at the right of a DDC monitor's header: opens Settings to rename or hide
    /// its inputs.
    private func editButton(for row: DisplayRowViewModel) -> AnyView? {
        guard row.control == .brightnessAndInputs && !row.allInputs.isEmpty else { return nil }
        return AnyView(SectionHeaderButton(
            symbol: "pencil", label: "Edit \(row.name) inputs", help: "Rename or hide this monitor's inputs",
            hint: "Opens DeskHub Settings to rename or hide this monitor's inputs") {
                model.showSettings(.displays)
            })
    }
}

/// A small icon button at the right end of a section header, in the header's grey.
private struct SectionHeaderButton: View {
    let symbol: String
    let label: String
    let help: String
    let hint: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.secondaryText)
                .frame(width: 20, height: 14)
                .contentShape(.rect)
        }
        .buttonStyle(PressableStyle())
        .help(help)
        .accessibilityLabel(label)
        .accessibilityHint(hint)
    }
}

/// A display's controls: brightness, and for a DDC monitor its input buttons.
private struct DisplayCard: View {
    let row: DisplayRowViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch row.control {
            case .probing:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    NoteText(text: "Checking display…")
                }
                .frame(minHeight: 28)
            case .brightness:
                DisplayBrightnessSlider(row: row)
            case .brightnessAndInputs:
                DisplayBrightnessSlider(row: row)
                DisplayInputButtons(row: row)
            case .unsupported:
                NoteText(text: "Not controllable")
                    .frame(minHeight: 28)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile()
    }
}

private struct DisplayBrightnessSlider: View {
    let row: DisplayRowViewModel

    var body: some View {
        @Bindable var row = row
        HStack(spacing: 10) {
            SliderLabel(text: "Brightness")
            PanelSlider(value: $row.brightness, range: 0...1, label: "\(row.name) brightness",
                        valueText: percentText(row.brightness))
            Readout(text: percentText(row.brightness))
        }
    }
}

private struct DisplayInputButtons: View {
    let row: DisplayRowViewModel

    private static let columns = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]

    var body: some View {
        if row.inputs.isEmpty {
            NoteText(text: "All inputs hidden")
        }
        LazyVGrid(columns: Self.columns, spacing: 6) {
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
        // A plain chip: the selected input in the "on" colour.
        Button {
            row.select(input)
        } label: {
            Text(input.name)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(isSelected ? Palette.onChipText : Color.primary)
                .lineLimit(1)
                // Long names like "USB-C / DP 1" shrink a little before they cut off.
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(isSelected ? Palette.active : Palette.tile,
                            in: .rect(cornerRadius: 8, style: .continuous))
                .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(input.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Light bar (Displays tab)

/// The Light Bar tab: the lamp's status, power, brightness and colour in one card, then its
/// automatic modes as chips and the preset. Everything else (presence, ambient light, modes,
/// Hue) is in Settings, behind the gear in the header. Greyed out while no lamp is connected.
private struct LightBarTab: View {
    let model: AppViewModel
    let lightBar: LightBarModel
    let hue: HueViewModel

    var body: some View {
        @Bindable var lightBar = lightBar
        GroupSection(title: "iScreenBar", accessory: AnyView(SectionHeaderButton(
            symbol: "gearshape", label: "Light bar settings", help: "Presence, ambient light, modes and Hue",
            hint: "Opens DeskHub Settings for the light bar") {
                model.showSettings(.lightBar)
            })) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(status)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Toggle("Light bar power", isOn: $lightBar.isOn)
                        .toggleStyle(NeutralSwitchStyle())
                        .labelsHidden()
                        .disabled(!lightBar.isConnected)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                Divider().padding(.leading, 12)
                VStack(spacing: 8) {
                    HStack(spacing: 10) {
                        SliderLabel(text: "Brightness")
                        PanelSlider(value: $lightBar.brightness, range: LightBarModel.brightnessRange,
                                    label: "Light bar brightness", valueText: "\(Int(lightBar.brightness))%")
                        Readout(text: "\(Int(lightBar.brightness))%")
                    }
                    .disabled(lightBar.isAutoLight)
                    HStack(spacing: 10) {
                        SliderLabel(text: "Colour")
                        PanelSlider(value: $lightBar.temperature, range: LightBarModel.temperatureRange,
                                    label: "Light bar colour temperature",
                                    valueText: "\(Int(lightBar.temperature)) kelvin", gradient: temperatureColors)
                        Readout(text: "\(Int(lightBar.temperature)) K")
                    }
                    .disabled(lightBar.autoTemperature.isControllingTemperature)
                }
                .padding(12)
                .disabled(!lightBar.isConnected)
            }
            .tile()
        }
        GroupSection(title: "Automatic") {
            VStack(spacing: 0) {
                LampToggleGrid(lightBar: lightBar, hue: hue)
                    .padding(12)
                Divider().padding(.leading, 12)
                PresetMenu(model: model, modes: lightBar.modes)
                    .padding(.horizontal, 12)
            }
            .tile()
        }
        .disabled(!lightBar.isConnected)
    }

    private var dotColor: Color {
        guard lightBar.isConnected else { return Palette.radioBorder }
        return lightBar.isHealthy ? Palette.online : .orange
    }

    private var status: String {
        guard lightBar.isConnected else { return "Not connected" }
        guard lightBar.isHealthy else { return "Sync problem" }
        return lightBar.isOn ? "On" : "Off"
    }
}

/// The switches, two per row: automatic ones on the left, syncing ones on the right.
private struct LampToggleGrid: View {
    let lightBar: LightBarModel
    let hue: HueViewModel

    private static let columns = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]

    var body: some View {
        @Bindable var lightBar = lightBar
        @Bindable var displaySync = lightBar.displaySync
        @Bindable var presence = lightBar.presence
        @Bindable var hue = hue
        let auto = lightBar.autoTemperature
        LazyVGrid(columns: Self.columns, spacing: 6) {
            LampToggle(title: "Auto Light", note: "From lamp sensor", isOn: $lightBar.isAutoLight)
                .disabled(!lightBar.canChangeAutoLight)
            LampToggle(title: "Follow Display", note: "Keeps the offset",
                       isOn: $displaySync.isBrightnessFollowEnabled)
                .disabled(!displaySync.canChange)
            LampToggle(title: "Auto Color", note: "By time of day",
                       isOn: modeBinding(auto, .time))
                .disabled(!auto.canChange)
            LampToggle(title: "Sleep Sync", note: "Off on sleep",
                       isOn: $displaySync.isSleepSyncEnabled)
                .disabled(!displaySync.canChange)
            LampToggle(title: "Auto Tone", note: "Display white point",
                       isOn: modeBinding(auto, .trueTone))
                .disabled(!auto.canChange)
            LampToggle(title: "Hue Sync", note: "Hue follows", isOn: $hue.isEnabled)
                .disabled(hue.needsSetup)
            LampToggle(title: "Presence", note: "Off when away",
                       isOn: $presence.isEnabled)
                .disabled(!presence.canChange)
            LampToggle(title: "Video Mode", note: nil, isOn: $lightBar.isVideoMode)
        }
    }

    /// On while auto temperature is in `mode`; turning it on switches to that mode, off to off.
    private func modeBinding(_ auto: LightBarAutoTemperatureViewModel,
                             _ mode: LightBarAutoTemperatureMode) -> Binding<Bool> {
        Binding {
            auto.mode == mode
        } set: { isOn in
            auto.mode = isOn ? mode : .off
        }
    }
}

/// A switch as a plain chip, the same as a display's input chip: its title on a faint fill, or
/// in the "on" colour while on. The note shows as its tooltip.
private struct LampToggle: View {
    let title: String
    let note: String?
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .foregroundStyle(isOn ? Palette.onChipText : Color.primary)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(isOn ? Palette.active : Palette.tile, in: .rect(cornerRadius: 8, style: .continuous))
                .opacity(isEnabled ? 1 : 0.45)
                .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(PressableStyle())
        .help(note ?? title)
        .accessibilityLabel(title)
        .accessibilityHint(note ?? "")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// The light preset as one line that opens a menu of presets, plus Mode Center in Settings.
private struct PresetMenu: View {
    let model: AppViewModel
    let modes: LightBarModesViewModel

    var body: some View {
        Menu {
            ForEach(Array(modes.presets.enumerated()), id: \.element.name) { index, preset in
                Toggle(isOn: Binding(get: { preset.name == modes.currentName },
                                     set: { _ in modes.apply(at: index) })) {
                    Text("\(preset.name)  \(preset.brightness)% · \(preset.temperature)K")
                }
            }
            Divider()
            Button("Mode Center…") { model.showSettings(.lightBar) }
        } label: {
            HStack(spacing: 8) {
                Text("Preset")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                Text(modes.currentName.isEmpty ? "None" : modes.currentName)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.secondaryText)
            }
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Preset, \(modes.currentName.isEmpty ? "None" : modes.currentName)")
    }
}

// MARK: - PCs tab

/// Saved PCs, one row each with Wake. Adding and editing is in Settings (the gear).
private struct PCsGroup: View {
    let model: AppViewModel
    let pcs: PCsViewModel

    var body: some View {
        GroupSection(title: "Saved PCs", joined: !pcs.rows.isEmpty, accessory: AnyView(SectionHeaderButton(
            symbol: "gearshape", label: "Manage PCs", help: "Add, edit or remove PCs",
            hint: "Opens DeskHub Settings to add, edit or remove PCs") {
                model.showSettings(.pcs)
            })) {
            if pcs.rows.isEmpty {
                Button {
                    model.showSettings(.pcs)
                } label: {
                    SettingsLinkLabel(label: "No PCs saved", value: "Add…")
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .tile()
                }
                .buttonStyle(PressableStyle())
                .accessibilityHint("Opens DeskHub Settings to add a PC")
            } else {
                ForEach(pcs.rows) { row in
                    PCRowView(row: row, pcs: pcs)
                }
            }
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
