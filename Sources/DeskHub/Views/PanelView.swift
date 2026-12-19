import AppKit
import SwiftUI

// The DeskHub panel, shown in the window under the menu bar icon (PanelWindow). Header and
// tab bar on every tab; the content of the selected tab below. Grouped layout drawn as flat
// solid cards on a solid grey panel, with small uppercase group headers, neutral colours and the Mac's accent colour.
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

/// Neutral colours on the panel's solid grey, plus the Mac's accent colour
/// for things that are on: a soft accent tint behind active icons, and accent switches, checks
/// and slider fills. Everything that is off stays neutral. Other hues are functional status
/// (running / online / offline) and the colour-temperature hints.
private enum Palette {
    /// Group cards: solid white on the light grey panel; a step lighter than the panel in dark mode.
    static let card = Color.adaptive(light: 0xFFFFFF, dark: 0x2C2C2E)
    /// The tab bar's track, and its selected tab.
    static let tabTrack = Color.adaptive(light: 0xE6E6EA, dark: 0x2C2C2E)
    static let tabSelected = Color.adaptive(light: 0xFFFFFF, dark: 0x48484A)
    /// Resting card and tile fill.
    static let tile = Color.primary.opacity(0.06)
    /// Pressed tile overlay (tile + this ≈ 0.10).
    static let pressed = Color.primary.opacity(0.04)
    /// "On": checked radios, switch tracks and slider fills.
    static let active = Color.accentColor
    /// Active icon square: a soft accent tint under an accent glyph.
    static let activeSquare = Color.accentColor.opacity(0.16)
    /// Glyphs and knobs drawn on `active` / `fill`.
    static let inverse = Color.white
    static let iconSquare = Color.primary.opacity(0.08)
    static let iconInk = Color.secondary
    /// Slider and meter track; and the filled part.
    static let track = Color.primary.opacity(0.10)
    static let fill = Color.accentColor
    static let switchOn = Color.accentColor
    static let switchOff = Color.primary.opacity(0.15)
    static let selectedTab = Color.primary.opacity(0.12)
    static let pill = Color.primary.opacity(0.10)
    static let pillProminent = Color.primary.opacity(0.16)
    static let secondaryText = Color.secondary
    static let radioBorder = Color.secondary
    static let online = Color.green
}

/// A group's card: solid white (dark grey in dark mode) on the panel's solid grey; no border. Controls
/// are flat too. Inside a joined group the group is the card, so its
/// rows draw none of their own.
private struct TileBackground: ViewModifier {
    @Environment(\.inJoinedGroup) private var inJoinedGroup

    func body(content: Content) -> some View {
        if inJoinedGroup {
            content
        } else {
            content.background { GroupBackground(cornerRadius: 12) }
        }
    }
}

/// The background of groups: a solid card colour, no blur or translucency.
private struct GroupBackground: View {
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Palette.card)
    }
}

extension Color {
    /// A solid colour that follows the appearance: `light` in light mode, `dark` in dark mode.
    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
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

/// A rounded icon square: a soft accent tint with an accent glyph when active, faint otherwise.
private struct IconSquare: View {
    let symbol: String
    let isActive: Bool
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .medium))
            .foregroundStyle(isActive ? Palette.active : Palette.iconInk)
            .frame(width: size, height: size)
            .background(isActive ? Palette.activeSquare : Palette.iconSquare,
                        in: .rect(cornerRadius: size / 3.5, style: .continuous))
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
/// 100 pt on its own; 54 pt when an icon button comes first.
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

/// A thin slider with a round knob, like System Settings: a 6 pt track with an accent fill, or a
/// gradient for colour temperature. 28 pt tall to grab; drag or click anywhere along it.
private struct PanelSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String
    let valueText: String
    /// When set, the track shows this gradient in place of the accent fill.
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

/// A slider on its own white tile: label, slider, readout (the Home layout).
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

/// The tabs as a flat segmented control: a solid grey track, the selected tab a white pill
/// (lighter grey in dark mode), which slides sideways to the new one. Each tab is as wide as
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
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Palette.tabSelected)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
            }
        }
        .padding(2)
        .background(Palette.tabTrack, in: .rect(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 14)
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
                AudioDevicePicker(sound: model.sound, title: "Output", rows: model.sound.outputs, showsAutoSwitch: true)
                AudioDevicePicker(sound: model.sound, title: "Input", rows: model.sound.inputs)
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
                    .fill(Color.white)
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
                        IconSquare(symbol: row.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                   isActive: row.isMuted, size: 32)
                            .frame(width: 36, height: 36)
                            .contentShape(.rect)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(row.isMuted ? "Unmute" : "Mute")
                }
                SliderLabel(text: "Volume", width: row.hasMute ? 54 : 100)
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
        if hasContent {
            GroupSection(title: "Screen", joined: true) {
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

private struct ScreenBrightnessTile: View {
    let row: DisplayRowViewModel

    var body: some View {
        @Bindable var row = row
        if row.control == .brightness || row.control == .brightnessAndInputs {
            SliderTile(label: row.name, value: $row.brightness, range: 0...1,
                       readout: percentText(row.brightness))
        }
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
        @Bindable var redirect = redirect
        GroupSection(title: "Redirect") {
            VStack(spacing: 0) {
                // The on/off switch for redirect lives here, not in the panel's header.
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Redirect")
                            .font(.system(size: 13, weight: .semibold))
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
                .padding(.horizontal, 12)
                .frame(minHeight: 52)
                Divider().padding(.leading, 12)
                MeterView(meter: redirect.meter)
                    .padding(12)
                Divider().padding(.leading, 12)
                RedirectControls(model: model, redirect: redirect)
                    .padding(12)
            }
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
                        PanelSlider(value: $redirect.gainDB, range: RedirectViewModel.gainRange, label: "Gain",
                                    valueText: decibelText(redirect.gainDB))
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

/// One direction of the Sound tab: a pop-up of devices that sets the system default, then the
/// chosen device's mute and volume.
private struct AudioDevicePicker: View {
    let sound: SoundViewModel
    let title: String
    let rows: [AudioDeviceRowViewModel]
    /// Adds the auto-switch choices under the volume (outputs only).
    var showsAutoSwitch = false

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
                if showsAutoSwitch {
                    Divider()
                    AutoSwitchControls(sound: sound)
                }
            }
            .padding(12)
            .tile()
        }
    }
}

/// Auto switch, in the Output tile: the output to switch to when it connects, and the one to go
/// back to when it disconnects.
private struct AutoSwitchControls: View {
    let sound: SoundViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Auto switch")
                .font(.system(size: 13, weight: .semibold))
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    ControlLabel(text: "Connects")
                    OutputChoice(sound: sound, title: "Switch to when it connects", none: "Off",
                                 chosen: sound.autoSwitchOutput, choose: sound.setAutoSwitchOutput)
                }
                GridRow {
                    ControlLabel(text: "Default")
                    OutputChoice(sound: sound, title: "Default output, used when it disconnects", none: "Let macOS choose",
                                 chosen: sound.fallbackOutput, choose: sound.setFallbackOutput)
                        .disabled(sound.autoSwitchOutput == nil)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A pop-up of outputs plus a "none" item; a chosen output that is not connected stays listed.
private struct OutputChoice: View {
    let sound: SoundViewModel
    let title: String
    let none: String
    let chosen: RememberedDevice?
    let choose: (AudioDeviceRowViewModel?) -> Void

    private var selection: Binding<String> {
        Binding {
            chosen?.uid ?? ""
        } set: { uid in
            if uid.isEmpty {
                choose(nil)
            } else if let row = sound.outputs.first(where: { $0.id == uid }) {
                choose(row)
            }
        }
    }

    var body: some View {
        Picker(title, selection: selection) {
            Text(none).tag("")
            ForEach(sound.outputs) { row in
                Text(row.name).tag(row.id)
            }
            if let chosen, !sound.outputs.contains(where: { $0.id == chosen.uid }) {
                Text("\(chosen.name) (not connected)").tag(chosen.uid)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .buttonSizing(.flexible)
        .frame(maxWidth: .infinity)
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
                    IconSquare(symbol: muteSymbol, isActive: row.isMuted, size: 36)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Mute \(row.name)")
                .accessibilityValue(row.isMuted ? "Muted" : "Not muted")
                .accessibilityAddTraits(.isToggle)
            }
            if row.hasVolume {
                SliderLabel(text: "Volume", width: row.hasMute ? 54 : 100)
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
        return AnyView(
            Button {
                model.showSettings(.displays)
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.secondaryText)
                    .frame(width: 20, height: 14)
                    .contentShape(.rect)
            }
            .buttonStyle(PressableStyle())
            .help("Rename or hide this monitor's inputs")
            .accessibilityLabel("Edit \(row.name) inputs")
            .accessibilityHint("Opens DeskHub Settings to rename or hide this monitor's inputs")
        )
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
        // A plain chip: the selected input gets a light accent tint and accent text.
        Button {
            row.select(input)
        } label: {
            Text(input.name)
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Palette.active : Color.primary)
                .lineLimit(1)
                // Long names like "USB-C / DP 1" shrink a little before they cut off.
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(isSelected ? Palette.activeSquare : Palette.tile,
                            in: .rect(cornerRadius: 8, style: .continuous))
                .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(input.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Light bar (Displays tab)

/// The Light Bar tab, laid out as the iScreen Menu panel it replaces: the lamp's status and
/// power, brightness and colour, a two-column grid of switches, then menu rows for presence,
/// ambient light and presets. Greyed out while no lamp is connected.
private struct LightBarTab: View {
    let model: AppViewModel
    let lightBar: LightBarModel
    let hue: HueViewModel

    var body: some View {
        @Bindable var lightBar = lightBar
        LampHeader(lightBar: lightBar)
        Group {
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
            LampToggleGrid(lightBar: lightBar, hue: hue)
            LampMenuRows(model: model, lightBar: lightBar)
        }
        .disabled(!lightBar.isConnected)
    }
}

/// "iScreenBar", a status dot with the lamp's level, and the round power button.
private struct LampHeader: View {
    let lightBar: LightBarModel

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("iScreenBar")
                    .font(.system(size: 15, weight: .semibold))
                HStack(spacing: 5) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(status)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button {
                lightBar.isOn.toggle()
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(lightBar.isOn ? Palette.inverse : Color.primary)
                    .frame(width: 40, height: 40)
                    .background(lightBar.isOn ? Palette.fill : Palette.tile, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(PressableStyle())
            .disabled(!lightBar.isConnected)
            .accessibilityLabel("Light bar power")
            .accessibilityValue(lightBar.isOn ? "On" : "Off")
            .accessibilityAddTraits(.isToggle)
        }
    }

    private var dotColor: Color {
        guard lightBar.isConnected else { return Color.secondary.opacity(0.5) }
        return lightBar.isHealthy ? .green : .orange
    }

    private var status: String {
        guard lightBar.isConnected else { return "Not connected" }
        let state = lightBar.isHealthy ? "Connected" : "Sync problem"
        guard lightBar.isOn else { return "\(state) · Off" }
        return "\(state) · \(Int(lightBar.brightness))% · \(Int(lightBar.temperature))K"
    }
}

/// The switches, two per row: automatic ones on the left, syncing ones on the right.
private struct LampToggleGrid: View {
    let lightBar: LightBarModel
    let hue: HueViewModel

    private static let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        @Bindable var lightBar = lightBar
        @Bindable var displaySync = lightBar.displaySync
        @Bindable var presence = lightBar.presence
        @Bindable var hue = hue
        let auto = lightBar.autoTemperature
        LazyVGrid(columns: Self.columns, spacing: 8) {
            LampToggle(title: "Auto Light", symbol: "sun.max", note: "From lamp sensor", isOn: $lightBar.isAutoLight)
                .disabled(!lightBar.canChangeAutoLight)
            LampToggle(title: "Follow Display", symbol: "display", note: "Keeps the offset",
                       isOn: $displaySync.isBrightnessFollowEnabled)
                .disabled(!displaySync.canChange)
            LampToggle(title: "Auto Color", symbol: "circle.lefthalf.filled", note: "By time of day",
                       isOn: modeBinding(auto, .time))
                .disabled(!auto.canChange)
            LampToggle(title: "Sleep Sync", symbol: "moon.zzz", note: "Off on sleep",
                       isOn: $displaySync.isSleepSyncEnabled)
                .disabled(!displaySync.canChange)
            LampToggle(title: "Auto Tone", symbol: "circle.dashed.inset.filled", note: "Display white point",
                       isOn: modeBinding(auto, .trueTone))
                .disabled(!auto.canChange)
            LampToggle(title: "Hue Sync", symbol: "lightbulb.2", note: "Hue follows", isOn: $hue.isEnabled)
                .disabled(hue.needsSetup)
            LampToggle(title: "Presence", symbol: "figure.seated.side", note: "Off when away",
                       isOn: $presence.isEnabled)
                .disabled(!presence.canChange)
            LampToggle(title: "Video Mode", symbol: "video", note: nil, isOn: $lightBar.isVideoMode)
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

/// A Control Center style switch: an icon circle that fills with the accent when on, the
/// title, and a short note under it while on.
private struct LampToggle: View {
    let title: String
    let symbol: String
    let note: String?
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isOn ? Palette.inverse : Color.primary)
                    .frame(width: 30, height: 30)
                    .background(isOn ? Palette.fill : Palette.iconSquare, in: .circle)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if isOn, let note {
                        Text(note)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .tile()
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(.rect)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// Presence Settings, Ambient Light Calibration and Light Preset as menu rows, each opening a
/// menu of its options.
private struct LampMenuRows: View {
    let model: AppViewModel
    let lightBar: LightBarModel

    var body: some View {
        @Bindable var presence = lightBar.presence
        @Bindable var ambient = lightBar.ambient
        let modes = lightBar.modes
        VStack(alignment: .leading, spacing: 0) {
            Divider()
                .padding(.bottom, 5)
            MenuRow(title: "Presence Settings") {
                Picker("Away time", selection: $presence.awayTimeSeconds) {
                    ForEach(LightBarPresenceViewModel.awayTimeOptions, id: \.self) { seconds in
                        Text("\(seconds / 60) minutes").tag(seconds)
                    }
                }
                .pickerStyle(.inline)
                Picker("Sensitivity", selection: $presence.sensitivity) {
                    ForEach(LightBarPresenceSensitivity.allCases, id: \.rawValue) { level in
                        Text(level.name).tag(level)
                    }
                }
                .pickerStyle(.inline)
            }
            .disabled(!presence.canChangeOptions)
            MenuRow(title: "Ambient Light Calibration") {
                Toggle("Turn Light On/Off by Ambient Light", isOn: $ambient.isEnabled)
                    .disabled(!ambient.canEnable)
                Divider()
                Button("Set Current Light as Off Point") { ambient.captureOffPoint() }
                    .disabled(!ambient.canCapture)
                Button("Set Current Light as On Point") { ambient.captureOnPoint() }
                    .disabled(!ambient.canCapture)
                Divider()
                Text("Ambient now: \(ambient.currentReading.map(String.init) ?? "–")")
                Text("Off above \(ambient.offPoint.map(String.init) ?? "–") · On below \(ambient.onPoint.map(String.init) ?? "–")")
                Text(ambient.statusText)
            }
            MenuRow(title: "Light Preset: \(modes.currentName.isEmpty ? "None" : modes.currentName)") {
                ForEach(Array(modes.presets.enumerated()), id: \.element.name) { index, preset in
                    Toggle(isOn: Binding(get: { preset.name == modes.currentName },
                                         set: { _ in modes.apply(at: index) })) {
                        Text("\(preset.name)  \(preset.brightness)% · \(preset.temperature)K")
                    }
                }
                Divider()
                Button("Mode Center…") { model.showSettings(.lightBar) }
            }
        }
        // The highlight reaches a little past the tiles, as a menu's does past its text.
        .padding(.horizontal, -6)
    }
}

/// A menu-style row with a trailing chevron that opens a menu, highlighted under the pointer.
private struct MenuRow<Items: View>: View {
    let title: String
    @ViewBuilder let items: Items
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Menu {
            items
        } label: {
            HStack {
                Text(title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(isHovered && isEnabled ? Color.white : Color.primary)
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(isHovered && isEnabled ? Color.accentColor : Color.clear,
                        in: .rect(cornerRadius: 6, style: .continuous))
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { isHovered = $0 }
        .opacity(isEnabled ? 1 : 0.45)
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
