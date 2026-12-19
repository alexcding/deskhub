import SwiftUI

// The "DeskHub Settings" window: everything that needs typing or pop-up lists, which do not
// work reliably inside the menu bar panel. Standard grouped-form look; native controls.

/// The window's content. The section follows `model.settingsSection`, so the panel can open a given page.
struct SettingsView: View {
    let model: AppViewModel

    var body: some View {
        VStack(spacing: 0) {
            SettingsSectionPicker(model: model)
            Divider()
            SettingsSectionContent(model: model)
        }
        // Resizable: starts at the ideal size, never smaller than the minimum.
        .frame(minWidth: 600, idealWidth: 620, maxWidth: .infinity,
               minHeight: 440, idealHeight: 760, maxHeight: .infinity)
    }
}

private struct SettingsSectionPicker: View {
    let model: AppViewModel

    var body: some View {
        @Bindable var model = model
        Picker("Section", selection: $model.settingsSection) {
            ForEach(SettingsSection.allCases) { section in
                Label(section.title, systemImage: section.symbol).tag(section)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .padding(.vertical, 12)
    }
}

private struct SettingsSectionContent: View {
    let model: AppViewModel

    var body: some View {
        switch model.settingsSection {
        case .general:
            GeneralSettings(model: model)
        case .redirect:
            RedirectSettings(redirect: model.redirect)
        case .displays:
            DisplaySettings(model: model, displays: model.displays.displays)
        case .lightBar:
            LightBarSettingsPage(lightBar: model.lightBar, hue: model.hue,
                                 isAutomationBlocked: model.isLampAutomationBlocked)
        case .pcs:
            PCSettings(pcs: model.pcs)
        }
    }
}

/// Grey explanatory text under a group.
private struct FootnoteText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    let model: AppViewModel

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Start at Login", isOn: $model.startAtLogin)
            } footer: {
                FootnoteText(text: "Opens DeskHub in the menu bar when you log in.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Redirect

private struct RedirectSettings: View {
    let redirect: RedirectViewModel

    var body: some View {
        @Bindable var redirect = redirect
        Form {
            Section {
                Picker("From", selection: $redirect.inputUID) {
                    ForEach(redirect.inputChoices) { choice in
                        Text(choice.name).tag(choice.id)
                    }
                }
                Picker("To", selection: $redirect.outputUID) {
                    ForEach(redirect.outputChoices) { choice in
                        Text(choice.name).tag(choice.id)
                    }
                }
            } header: {
                Text("Devices")
            } footer: {
                FootnoteText(text: "DeskHub takes the audio arriving at From and plays it on To.")
            }
            Section {
                if !redirect.sampleRates.isEmpty {
                    Picker("Sample rate", selection: $redirect.sampleRate) {
                        // Doubles are not Identifiable; the rates are unique, so the value is a stable id.
                        ForEach(redirect.sampleRates, id: \.self) { rate in
                            Text(formatSampleRate(rate)).tag(rate)
                        }
                    }
                }
                Picker("Limiter ceiling", selection: $redirect.ceilingDB) {
                    ForEach(RedirectViewModel.ceilingChoices, id: \.self) { ceiling in
                        Text(ceilingText(ceiling)).tag(ceiling)
                    }
                }
            } header: {
                Text("Processing")
            } footer: {
                FootnoteText(text: redirect.sampleRates.isEmpty
                    ? "The sample rate can be chosen once both devices are connected. The limiter keeps boosted audio from clipping."
                    : "Both devices run at the chosen sample rate. The limiter keeps boosted audio from clipping.")
            }
        }
        .formStyle(.grouped)
    }
}

/// "−12 dB" with a real minus sign.
private func ceilingText(_ value: Double) -> String {
    let rounded = Int(value.rounded())
    return rounded < 0 ? "\u{2212}\(-rounded) dB" : "\(rounded) dB"
}

// MARK: - Displays

private struct DisplaySettings: View {
    let model: AppViewModel
    let displays: [DisplayRowViewModel]

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Brightness Keys") {
                Toggle("Adjust the display under the pointer", isOn: $model.brightnessKeysFollowPointer)
                if model.brightnessKeysFollowPointer && !model.brightnessKeysHaveAccess {
                    LabeledContent {
                        Button("Open Accessibility Settings…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    } label: {
                        Text("DeskHub needs Accessibility access to catch the brightness keys.")
                            .foregroundStyle(.secondary)
                    }
                }
                FootnoteText(text: "Hold Option and Shift for smaller steps. Works with the brightness keys of Apple keyboards and of keyboards that send F14 and F15 for brightness.")
            }
            Section {
                FootnoteText(text: "Give inputs names such as “Mac” or “Switch”; they appear on the Home tab. Turn off Show for inputs you never use.")
            }
            if displays.isEmpty {
                Section {
                    Text("No displays connected")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(displays) { row in
                DisplayInputSettings(row: row)
            }
        }
        .formStyle(.grouped)
    }
}

private struct DisplayInputSettings: View {
    let row: DisplayRowViewModel

    var body: some View {
        Section(row.name) {
            if row.allInputs.isEmpty {
                Text(row.control == .probing ? "Checking this display…" : "This display has no switchable inputs.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(row.allInputs) { input in
                    InputSettingsLine(row: row, input: input)
                }
            }
        }
    }
}

private struct InputSettingsLine: View {
    let row: DisplayRowViewModel
    let input: DisplayInput

    var body: some View {
        @Bindable var row = row
        HStack(spacing: 12) {
            Text(input.standardName)
                .frame(width: 110, alignment: .leading)
            TextField("Name", text: $row[nameOf: input.value], prompt: Text(input.standardName))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Name for \(input.standardName)")
            Toggle("Show", isOn: $row[shown: input.value])
                .toggleStyle(.checkbox)
                .help("Show this input in the menu")
        }
    }
}

// MARK: - PCs

/// What the add/edit form holds. Shared by the saved list (Edit) and the scan results (fill in).
private struct PCDraft: Equatable {
    var editingID: String?
    var name = ""
    var mac = ""
    var broadcast = ""
}

private struct PCSettings: View {
    let pcs: PCsViewModel
    @State private var draft = PCDraft()

    var body: some View {
        Form {
            SavedPCsSection(pcs: pcs, draft: $draft)
            PCFormSection(pcs: pcs, draft: $draft)
            NetworkScanSection(pcs: pcs, draft: $draft)
        }
        .formStyle(.grouped)
        .onChange(of: draft) {
            if pcs.formError != nil { pcs.clearFormError() }
        }
    }
}

private struct SavedPCsSection: View {
    let pcs: PCsViewModel
    @Binding var draft: PCDraft

    var body: some View {
        Section("Saved PCs") {
            if pcs.rows.isEmpty {
                Text("No PCs saved yet. Add one below, or scan the network to find it.")
                    .foregroundStyle(.secondary)
            }
            ForEach(pcs.rows) { row in
                SavedPCLine(row: row, pcs: pcs, draft: $draft, isEditing: draft.editingID == row.id)
            }
        }
    }
}

private struct SavedPCLine: View {
    let row: PCRowViewModel
    let pcs: PCsViewModel
    @Binding var draft: PCDraft
    let isEditing: Bool

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
                .accessibilityLabel(statusText)
                .help(statusText)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .fontWeight(.medium)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(row.mac)
                        .font(.caption.monospaced())
                    if let ip = row.ip {
                        Text(ip)
                            .font(.caption.monospacedDigit())
                    }
                }
                .foregroundStyle(.secondary)
                if let note = row.note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button("Wake") { pcs.wake(row) }
                .help("Send a Wake-on-LAN signal")
            Button("Edit") { edit() }
                .disabled(isEditing)
            Button(role: .destructive) {
                remove()
            } label: {
                Image(systemName: "trash")
            }
            .help("Remove \(row.name)")
            .accessibilityLabel("Remove \(row.name)")
        }
        .contextMenu {
            Button("Wake") { pcs.wake(row) }
            Button("Edit") { edit() }
            Divider()
            Button("Remove", role: .destructive) { remove() }
        }
    }

    private func edit() {
        draft = PCDraft(editingID: row.id, name: row.name, mac: row.mac, broadcast: row.broadcast)
    }

    private func remove() {
        if isEditing { draft = PCDraft() }
        pcs.remove(row)
    }

    private var statusColor: Color {
        switch row.status {
        case .online: return .green
        case .offline: return .red
        case .unknown: return .secondary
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

private struct PCFormSection: View {
    let pcs: PCsViewModel
    @Binding var draft: PCDraft

    var body: some View {
        Section {
            TextField("Name", text: $draft.name, prompt: Text("Gaming PC"))
            TextField("MAC address", text: $draft.mac, prompt: Text("AA:BB:CC:DD:EE:FF"))
            TextField("Broadcast address", text: $draft.broadcast, prompt: Text(pcs.defaultBroadcast))
            HStack {
                if let error = pcs.formError {
                    Text(error)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if draft.editingID != nil {
                    Button("Cancel") { draft = PCDraft() }
                        .keyboardShortcut(.cancelAction)
                }
                Button(draft.editingID == nil ? "Add PC" : "Save") { submit() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        } header: {
            Text(draft.editingID == nil ? "Add a PC" : "Edit PC")
        } footer: {
            FootnoteText(text: "Leave the broadcast address empty to use \(pcs.defaultBroadcast). The PC must have Wake-on-LAN turned on.")
        }
    }

    private func submit() {
        let succeeded: Bool
        if let id = draft.editingID, let row = pcs.rows.first(where: { $0.id == id }) {
            succeeded = pcs.update(row, name: draft.name, mac: draft.mac, broadcast: draft.broadcast)
        } else {
            succeeded = pcs.add(name: draft.name, mac: draft.mac, broadcast: draft.broadcast)
        }
        if succeeded { draft = PCDraft() }
    }
}

private struct NetworkScanSection: View {
    let pcs: PCsViewModel
    @Binding var draft: PCDraft

    var body: some View {
        Section {
            HStack(spacing: 10) {
                Button("Scan Network") { pcs.scan() }
                    .disabled(pcs.isScanning)
                if pcs.isScanning {
                    ProgressView()
                        .controlSize(.small)
                    Text("Scanning… this can take about 12 seconds.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            if pcs.discovered.isEmpty && !pcs.isScanning {
                Text("No devices found yet. Scan to list the devices on your network.")
                    .foregroundStyle(.secondary)
            }
            ForEach(pcs.discovered) { device in
                DiscoveredDeviceLine(device: device, isSaved: pcs.isSaved(device), draft: $draft)
            }
        } header: {
            Text("Find on Network")
        } footer: {
            FootnoteText(text: "Click a device to fill in its name and MAC address above. The PC must be on to be found.")
        }
    }
}

private struct DiscoveredDeviceLine: View {
    let device: DiscoveredDevice
    let isSaved: Bool
    @Binding var draft: PCDraft

    var body: some View {
        Button {
            if !device.name.isEmpty { draft.name = device.name }
            draft.mac = device.mac
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "desktopcomputer")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name.isEmpty ? "Unknown" : device.name)
                        .foregroundStyle(device.name.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Text(device.ip)
                            .font(.caption.monospacedDigit())
                        Text(device.mac)
                            .font(.caption.monospaced())
                    }
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Text(isSaved ? "Saved" : "Use")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isSaved ? Color.secondary : Color.accentColor)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isSaved)
        .help(isSaved ? "Already saved" : "Fill the form with this device")
    }
}
