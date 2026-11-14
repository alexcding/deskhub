import SwiftUI

// The control panel shown from the menu bar: the redirect, every audio device and every display.
// Each section and row is its own view so a change (a meter tick, a slider drag) redraws only
// the view that reads it.

/// The panel's entry point. Fixed width; height follows the content, scrolling only past 640 pt.
struct PanelView: View {
    let model: PanelModel

    var body: some View {
        VStack(spacing: 0) {
            HeaderView(model: model)
            TabBar(model: model)
            Divider()
            // Sized to the current tab; the 640 pt cap is only a safety net for very long lists.
            ScrollView {
                TabContent(model: model)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 640)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            FooterView(model: model)
        }
        .frame(width: 360)
        .controlSize(.small)
    }
}

// MARK: - Tabs

private struct TabBar: View {
    let model: PanelModel

    var body: some View {
        @Bindable var model = model
        Picker("Section", selection: $model.tab) {
            ForEach(PanelTab.allCases) { tab in
                Label(tab.title, systemImage: tab.symbol).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }
}

/// The sections of the selected tab; switching tabs redraws only this view.
private struct TabContent: View {
    let model: PanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch model.tab {
            case .redirect:
                RedirectSection(model: model)
            case .sound:
                AudioDevicesSection(model: model, title: "Outputs", symbol: "hifispeaker.2", rows: model.outputs)
                AudioDevicesSection(model: model, title: "Inputs", symbol: "mic", rows: model.inputs)
            case .displays:
                DisplaysSection(displays: model.displays)
                LightBarSection(lightBar: model.lightBar)
            case .pcs:
                PCsSection(pcs: model.pcs)
            }
        }
    }
}

// MARK: - Header and footer

private struct HeaderView: View {
    let model: PanelModel

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(model.isRunning ? Color.white : Color.secondary)
                    .frame(width: 30, height: 30)
                    .background(model.isRunning ? Color.accentColor : Color.secondary.opacity(0.15),
                                in: .rect(cornerRadius: 7))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("DeskHub")
                        .font(.headline)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(model.isRunning ? Color.green : Color.secondary.opacity(0.5))
                            .frame(width: 6, height: 6)
                        Text(model.statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
                    .controlSize(.regular)
                    .help("Turn the redirect on or off")
            }
            if model.permissionDenied {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("Microphone access is off.")
                        .font(.caption)
                    Spacer(minLength: 4)
                    Button("Open Privacy Settings…") { model.openPrivacySettings() }
                }
                .padding(8)
                .background(Color.orange.opacity(0.12), in: .rect(cornerRadius: 7))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

private struct FooterView: View {
    let model: PanelModel

    var body: some View {
        @Bindable var model = model
        HStack {
            Toggle("Start at Login", isOn: $model.startAtLogin)
                .toggleStyle(.checkbox)
            Spacer()
            Button("Quit") { model.quit() }
                .keyboardShortcut("q")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - Shared layout

/// A titled group with a rounded background, in the style of System Settings.
private struct PanelSection<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .background(.quinary, in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.quaternary, lineWidth: 0.5))
        }
    }
}

/// A muted one-line note used in place of a control the device lacks.
private struct NoteText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.tertiary)
    }
}

// MARK: - Redirect

private struct RedirectSection: View {
    let model: PanelModel

    var body: some View {
        PanelSection(title: "Redirect", symbol: "arrow.right.circle") {
            MeterView(meter: model.meter)
                .padding(10)
            Divider().padding(.leading, 10)
            RedirectControls(model: model)
                .padding(10)
        }
    }
}

private struct RedirectControls: View {
    let model: PanelModel

    var body: some View {
        @Bindable var model = model
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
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
                    Slider(value: $model.gainDB, in: PanelModel.gainRange)
                        .accessibilityLabel("Gain")
                        .accessibilityValue(decibelText(model.gainDB))
                    Text(decibelText(model.gainDB))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 42, alignment: .trailing)
                }
            }
        }
    }
}

private struct ControlLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }
}

/// "−12 dB" with a real minus sign.
private func decibelText(_ value: Double) -> String {
    let rounded = Int(value.rounded())
    return rounded < 0 ? "\u{2212}\(-rounded) dB" : "\(rounded) dB"
}

/// The only view that reads the meter, so its 10 Hz updates redraw nothing else.
private struct MeterView: View {
    let meter: MeterModel

    var body: some View {
        VStack(spacing: 6) {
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
        HStack(spacing: 8) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 26, alignment: .leading)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.quaternary)
                    LinearGradient(colors: [.green, .green, .yellow, .red],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: proxy.size.width)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: proxy.size.width * level)
                        }
                        .clipShape(Capsule())
                        .opacity(isActive ? 1 : 0)
                    Rectangle()
                        .fill(Color.primary.opacity(0.75))
                        .frame(width: 2)
                        .offset(x: max(proxy.size.width * peak - 1, 0))
                        .opacity(isActive && peak > 0 ? 1 : 0)
                }
            }
            .frame(height: 8)
            .animation(.linear(duration: 0.1), value: level)
            Text(text)
                .font(.caption.monospacedDigit())
                .foregroundStyle(isActive ? .secondary : .tertiary)
                .frame(width: 50, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) level")
        .accessibilityValue(isActive ? text : "Idle")
    }
}

// MARK: - Audio devices

private struct AudioDevicesSection: View {
    let model: PanelModel
    let title: String
    let symbol: String
    let rows: [AudioRowModel]

    var body: some View {
        PanelSection(title: title, symbol: symbol) {
            if rows.isEmpty {
                NoteText(text: "No devices")
                    .padding(10)
            }
            ForEach(rows) { row in
                AudioRowView(model: model, row: row)
                if row.id != rows.last?.id {
                    Divider().padding(.leading, 34)
                }
            }
        }
    }
}

private struct AudioRowView: View {
    let model: PanelModel
    let row: AudioRowModel

    var body: some View {
        @Bindable var row = row
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    model.makeDefault(row)
                } label: {
                    Image(systemName: row.isDefault ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(row.isDefault ? Color.accentColor : Color.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(row.isDefault ? "Mac default \(row.isInput ? "input" : "output")"
                                    : "Make this the Mac default \(row.isInput ? "input" : "output")")
                .accessibilityLabel("Default \(row.isInput ? "input" : "output")")
                .accessibilityValue(row.isDefault ? "On" : "Off")
                Text(row.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .fontWeight(row.isDefault ? .medium : .regular)
                Spacer(minLength: 4)
                if row.isDefault {
                    Text("Default")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: .capsule)
                }
            }
            HStack(spacing: 8) {
                if row.hasMute {
                    Toggle(isOn: $row.isMuted) {
                        Image(systemName: muteSymbol)
                            .frame(width: 16)
                    }
                    .toggleStyle(.button)
                    .buttonStyle(.borderless)
                    .foregroundStyle(row.isMuted ? Color.red : Color.secondary)
                    .help(row.isMuted ? "Unmute" : "Mute")
                    .accessibilityLabel("Mute \(row.name)")
                } else {
                    Image(systemName: row.isInput ? "mic" : "speaker.wave.2")
                        .foregroundStyle(.tertiary)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                }
                if row.hasVolume {
                    Slider(value: $row.volume, in: 0...1)
                        .accessibilityLabel("\(row.name) volume")
                        .opacity(row.isMuted ? 0.5 : 1)
                    Text(row.volume, format: .percent.precision(.fractionLength(0)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                } else {
                    NoteText(text: "No volume control")
                    Spacer(minLength: 0)
                }
            }
            .padding(.leading, 26)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var muteSymbol: String {
        row.isInput
            ? (row.isMuted ? "mic.slash.fill" : "mic.fill")
            : (row.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
    }
}

// MARK: - Displays

private struct DisplaysSection: View {
    let displays: [DisplayRowModel]

    var body: some View {
        PanelSection(title: "Displays", symbol: "display.2") {
            if displays.isEmpty {
                NoteText(text: "No displays")
                    .padding(10)
            }
            ForEach(displays) { row in
                DisplayRowView(row: row)
                if row.id != displays.last?.id {
                    Divider().padding(.leading, 34)
                }
            }
        }
    }
}

private struct DisplayRowView: View {
    let row: DisplayRowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "display")
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(row.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if row.control == .probing {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel("Checking display")
                }
            }
            switch row.control {
            case .probing:
                EmptyView()
            case .brightness:
                BrightnessSlider(row: row)
            case .brightnessAndInputs:
                BrightnessSlider(row: row)
                DisplayInputButtons(row: row)
            case .unsupported:
                NoteText(text: "Not controllable")
                    .padding(.leading, 26)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

private struct BrightnessSlider: View {
    let row: DisplayRowModel

    var body: some View {
        @Bindable var row = row
        HStack(spacing: 8) {
            Image(systemName: "sun.min")
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            Slider(value: $row.brightness, in: 0...1)
                .accessibilityLabel("\(row.name) brightness")
            Image(systemName: "sun.max")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.leading, 26)
    }
}

private struct DisplayInputButtons: View {
    let row: DisplayRowModel

    private static let columns = [GridItem(.adaptive(minimum: 92), spacing: 6)]

    var body: some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 6) {
            ForEach(row.inputs) { input in
                DisplayInputButton(row: row, input: input, isSelected: row.selectedInput == input.value)
            }
        }
        .padding(.leading, 26)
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
            Text(input.name)
                .font(.caption)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.14),
                            in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Switch this display to \(input.name)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Light bar

private struct LightBarSection: View {
    let lightBar: LightBarModel

    var body: some View {
        PanelSection(title: "Light Bar", symbol: "lamp.desk") {
            if lightBar.isConnected {
                LightBarControls(lightBar: lightBar)
                    .padding(10)
            } else {
                NoteText(text: "Light bar not connected")
                    .padding(10)
            }
        }
    }
}

private struct LightBarControls: View {
    let lightBar: LightBarModel

    var body: some View {
        @Bindable var lightBar = lightBar
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                ControlLabel(text: "Power")
                HStack {
                    Spacer()
                    Toggle("Light bar power", isOn: $lightBar.isOn)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
            }
            GridRow {
                ControlLabel(text: "Brightness")
                HStack(spacing: 8) {
                    Slider(value: $lightBar.brightness, in: LightBarModel.brightnessRange)
                        .accessibilityLabel("Light bar brightness")
                    Text(verbatim: "\(Int(lightBar.brightness))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 46, alignment: .trailing)
                }
                .disabled(lightBar.isAutoLight)
            }
            GridRow {
                ControlLabel(text: "Color")
                HStack(spacing: 6) {
                    Image(systemName: "flame.fill")
                        .foregroundStyle(Color.orange.opacity(0.85))
                        .accessibilityHidden(true)
                    Slider(value: $lightBar.temperature, in: LightBarModel.temperatureRange)
                        .accessibilityLabel("Light bar colour temperature")
                        .accessibilityValue("\(Int(lightBar.temperature)) kelvin")
                    Image(systemName: "snowflake")
                        .foregroundStyle(Color.cyan.opacity(0.85))
                        .accessibilityHidden(true)
                    Text(verbatim: "\(Int(lightBar.temperature)) K")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 46, alignment: .trailing)
                }
            }
            GridRow {
                ControlLabel(text: "Auto")
                HStack {
                    Text("Brightness from room light")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle("Auto brightness", isOn: $lightBar.isAutoLight)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
            }
        }
    }
}

// MARK: - PCs

private struct PCsSection: View {
    let pcs: PCListModel

    var body: some View {
        PanelSection(title: "PCs", symbol: "desktopcomputer") {
            if pcs.rows.isEmpty {
                NoteText(text: "No PCs saved")
                    .padding(10)
                Divider().padding(.leading, 10)
            }
            ForEach(pcs.rows) { row in
                PCRowView(row: row, pcs: pcs)
                Divider().padding(.leading, 28)
            }
            AddPCForm(pcs: pcs)
                .padding(10)
        }
    }
}

private struct PCRowView: View {
    let row: PCRowModel
    let pcs: PCListModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
                .accessibilityLabel(statusText)
                .help(statusText)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(row.mac)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                if let note = row.note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Button("Wake") { pcs.wake(row) }
                .help("Send a Wake-on-LAN signal to \(row.name)")
            Button {
                pcs.remove(row)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.tertiary)
            .help("Remove \(row.name)")
            .accessibilityLabel("Remove \(row.name)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .contextMenu {
            Button("Wake") { pcs.wake(row) }
            Button("Remove", role: .destructive) { pcs.remove(row) }
        }
    }

    private var statusColor: Color {
        switch row.status {
        case .online: return .green
        case .offline: return .red
        case .unknown: return .secondary.opacity(0.5)
        }
    }

    private var statusText: String {
        switch row.status {
        case .online: return "Online"
        case .offline: return "Offline"
        case .unknown: return "Status unknown"
        }
    }
}

private struct AddPCForm: View {
    let pcs: PCListModel
    @State private var name = ""
    @State private var mac = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField("Name", text: $name)
                    .frame(width: 96)
                TextField("MAC address", text: $mac)
                    .font(.callout.monospaced())
                    .onSubmit(add)
                Button("Add PC", action: add)
            }
            .textFieldStyle(.roundedBorder)
            if let error = pcs.addError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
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
