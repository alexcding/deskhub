import Foundation
import Observation

/// What macOS knows about a Bluetooth audio device.
struct BluetoothAudioInfo: Equatable {
    var isSpeaker = false
    /// 0...100; nil if the device doesn't tell.
    var battery: Int?
}

/// Connected Bluetooth headphones, as the Headphones tab shows them.
struct BluetoothHeadphones: Identifiable, Equatable {
    /// The Bluetooth address, or the device UID of an auto-switch output that has none.
    let id: String
    /// The Core Audio device UID.
    let uid: String
    let name: String
    /// False for an auto-switch output that isn't connected Bluetooth headphones: it is listed
    /// only so that auto switch can be turned off.
    var hasDetails = true
    var isConnected = true
    /// The codecs the user can choose instead of macOS's own.
    var codecs: [CodecChoice] = []
    /// macOS's own; nil if not known.
    var macOSCodec: String?
    /// What they are playing with; nil if not known.
    var codec: String?
    /// In kbps; nil if not known.
    var bitrate: Int?
    /// The bitrate varies, up to `bitrate`.
    var isMaximumBitrate = false
    /// 0 if not playing.
    var sampleRate = 0.0
    /// nil if not known, or if the codec has none.
    var bitDepth: AudioBitDepth?
    /// The delay they report, in ms; nil if they don't.
    var delay: Int?
    /// 0...100; nil if the headphones don't tell.
    var battery: Int?
}

struct CodecChoice: Identifiable, Equatable {
    let id: String
    let name: String

    init(_ codec: any HeadphoneCodec) {
        id = codec.id
        name = codec.name
    }
}

/// A pair the user can choose in the Headphones tab.
struct HeadphoneChoice: Identifiable, Equatable {
    /// The Bluetooth address.
    let id: String
    let name: String
    let isConnected: Bool
}

/// The Headphones tab: the connected headphones, their codec, and auto switch.
@MainActor
@Observable
final class HeadphonesViewModel: AssignsChanges {
    enum Connecting: Equatable { case underWay, failed }

    private(set) var headphones: [BluetoothHeadphones] = []
    /// The pair the tab shows: the one being connected, else the one in use, else any connected,
    /// else the auto-switch pair; nil without any.
    private(set) var selected: BluetoothHeadphones?
    /// Whether the Mac's sound goes to `selected`.
    private(set) var isInUse = false
    /// All paired headphones, connected or not, by name.
    private(set) var choices: [HeadphoneChoice] = []
    /// Headphones the user asked to connect, by address.
    private(set) var connecting: [String: Connecting] = [:]

    let stream: HeadphoneStreamViewModel
    let sound: SoundViewModel
    @ObservationIgnored private let audio: any AudioDeviceService
    @ObservationIgnored private let info: @MainActor (_ address: String) -> BluetoothAudioInfo
    @ObservationIgnored private let bluetooth: any BluetoothHeadphoneService
    @ObservationIgnored private let runAfter: RunAfter
    @ObservationIgnored private let settings: Settings?
    /// Finds the codecs macOS uses, by address.
    @ObservationIgnored private let readMacOSCodecs: @Sendable () async -> [String: MacOSCodec]
    @ObservationIgnored private var macOSCodecs: [String: MacOSCodec]
    /// The pairs macOS plays to that were there at the last look: a new one means a new codec.
    @ObservationIgnored private var lookedUp: Set<String> = []
    /// The pair last asked to connect.
    @ObservationIgnored private var asked: PairedHeadphones?
    /// How often, and how many times, to look for the audio device of headphones that connected.
    private static let audioInterval: TimeInterval = 0.5
    private static let audioChecks = 20

    init(audio: any AudioDeviceService, stream: HeadphoneStreamViewModel, sound: SoundViewModel,
         bluetooth: any BluetoothHeadphoneService, runAfter: @escaping RunAfter = SystemActions.runAfter,
         settings: Settings? = nil, readMacOSCodecs: @escaping @Sendable () async -> [String: MacOSCodec] = { [:] },
         info: @escaping @MainActor (_ address: String) -> BluetoothAudioInfo) {
        self.bluetooth = bluetooth
        self.settings = settings
        self.readMacOSCodecs = readMacOSCodecs
        macOSCodecs = settings?.macOSCodecs ?? [:]
        self.runAfter = runAfter
        self.audio = audio
        self.stream = stream
        self.sound = sound
        self.info = info
    }

    func refresh() {
        var found: [BluetoothHeadphones] = []
        // While DeskHub has headphones, macOS doesn't list them; nor if it connected them without sound.
        if stream.isHolding || stream.lacksSound, let held = stream.headphones, let address = stream.headphoneAddress {
            found.append(BluetoothHeadphones(
                id: address, uid: held.uid, name: held.name, codecs: codecs(for: address, name: held.name),
                macOSCodec: macOSCodecs[address]?.name, codec: stream.hasHeadphones ? stream.codec?.name : nil,
                bitrate: stream.isActive ? stream.bitrate : nil, sampleRate: stream.sampleRate ?? 0,
                bitDepth: stream.bitDepth, delay: stream.delay, battery: stream.battery ?? info(address).battery))
        }
        var byMacOS: Set<String> = []
        for device in audio.devices() where device.outputChannels > 0 {
            guard let address = BluetoothAddress.of(deviceUID: device.uid),
                  !found.contains(where: { $0.id == address }) else { continue }
            let info = info(address)
            guard !info.isSpeaker else { continue }
            let known = macOSCodecs[address], rate = audio.sampleRate(device.id)
            // The codec known is the one for music.
            let inCall = HeadphoneStreamViewModel.isCallRate(rate)
            byMacOS.insert(address)
            found.append(BluetoothHeadphones(
                id: address, uid: device.uid, name: device.name, codecs: codecs(for: address, name: device.name),
                macOSCodec: known?.name, codec: inCall ? nil : known?.name, bitrate: known?.kbps,
                isMaximumBitrate: known?.isMaximum ?? false, sampleRate: rate,
                bitDepth: inCall ? nil : known?.bitDepth.map { AudioBitDepth(bits: $0, isFloat: false) },
                battery: info.battery))
        }
        let hasNew = !byMacOS.isSubset(of: lookedUp)
        lookedUp = byMacOS
        if hasNew { lookUpMacOSCodecs() }
        if let chosen = sound.autoSwitchOutput, !found.contains(where: { $0.uid == chosen.uid }) {
            found.append(BluetoothHeadphones(
                id: chosen.uid, uid: chosen.uid, name: chosen.name, hasDetails: false,
                isConnected: audio.device(uid: chosen.uid) != nil))
        }
        assign(\.headphones, found)
        // Connected after all, for example from the headphones themselves.
        let connected = Set(found.filter { $0.isConnected && $0.hasDetails }.map(\.id))
        // Or DeskHub plays to them already, whatever became of the request.
        let playing = stream.hasHeadphones ? stream.headphoneAddress : nil
        assign(\.connecting, connecting.filter { !($0.value == .failed && connected.contains($0.key)) && $0.key != playing })
        let away = bluetooth.paired().filter { !connected.contains($0.id) }
        assign(\.choices, (found.filter { connected.contains($0.id) }.map { HeadphoneChoice(id: $0.id, name: $0.name, isConnected: true) }
            + away.map { HeadphoneChoice(id: $0.id, name: $0.name, isConnected: false) })
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        select(from: found)
    }

    private func lookUpMacOSCodecs() {
        Task { [weak self, readMacOSCodecs] in
            let codecs = await readMacOSCodecs()
            guard let self else { return }
            let all = self.macOSCodecs.merging(codecs) { $1 }
            guard all != self.macOSCodecs else { return }
            self.macOSCodecs = all
            self.settings?.macOSCodecs = all
            self.refresh()
        }
    }

    private func codecs(for address: String, name: String) -> [CodecChoice] {
        stream.codecs(for: address, name: name).map(CodecChoice.init)
    }

    private func select(from found: [BluetoothHeadphones]) {
        let output = audio.defaultDevice(input: false)?.uid
        // While DeskHub plays to a pair, or is about to, the Mac's output is another device.
        let playing = stream.isHolding && stream.state != .paused ? stream.headphones?.uid : output
        let inUse = found.first { $0.uid == playing && $0.hasDetails }
        if let asked, connecting[asked.id] != nil {
            assign(\.selected, found.first { address(of: $0) == asked.id } ?? BluetoothHeadphones(
                id: asked.id, uid: asked.id + ":output", name: asked.name, hasDetails: false, isConnected: false))
            assign(\.isInUse, false)
        } else {
            assign(\.selected, inUse ?? found.first)  // connected ones come first
            assign(\.isInUse, inUse != nil)
        }
    }

    /// The line under the name of the pair shown.
    var summary: String {
        guard let row = selected else { return choices.isEmpty ? "No Bluetooth headphones paired" : "Not connected" }
        switch address(of: row).flatMap({ connecting[$0] }) {
        case .underWay: return "Connecting…"
        case .failed: return "Couldn't connect. Take them out of the case, and disconnect them from other devices."
        case nil: break
        }
        guard row.hasDetails else { return row.isConnected ? "Not Bluetooth headphones" : "Not connected" }
        var parts: [String] = []
        if let codec = row.codec, row.sampleRate > 0 {
            parts.append(row.bitrate.map { "\(codec) \(row.isMaximumBitrate ? "up to " : "")\($0) kbps" } ?? codec)
        }
        if row.sampleRate > 0 {
            parts.append(formatSampleRate(row.sampleRate))
            if let depth = row.bitDepth { parts.append(depth.name) }
        }
        if let delay = row.delay { parts.append("\(delay) ms delay") }
        return parts.isEmpty ? "Connected" : parts.joined(separator: " · ")
    }

    // MARK: Choosing

    /// Plays to a pair, connecting it first if need be.
    func choose(_ id: String) {
        if let asked, asked.id != id {
            // A failure is of no interest any more; a connection under way no longer takes the sound.
            if connecting[asked.id] == .failed { connecting[asked.id] = nil }
            self.asked = nil
        }
        if stream.hasHeadphones || stream.state == .connecting, stream.headphoneAddress == id {
            stream.resume()
        } else if let device = output(id) {
            use(device)
        } else if stream.lacksSound, stream.headphoneAddress == id {
            stream.retry()
        } else {
            asked = PairedHeadphones(id: id, name: choices.first { $0.id == id }?.name ?? selected?.name ?? id)
            if isGivingBack(id) {
                // On their way to macOS; connecting them here too would cut that off.
                connecting[id] = .underWay
                useOnceThere(id)
            } else {
                connect(id)
            }
        }
        refresh()
    }

    var canDisconnect: Bool {
        selected?.isConnected == true && selected?.hasDetails == true && stream.state != .connecting && stream.state != .handingBack
    }

    func disconnectSelected() {
        guard canDisconnect, let row = selected else { return }
        if stream.hasHeadphones, stream.headphones?.uid == row.uid { stream.release() }
        bluetooth.disconnect(address: row.id)
        refresh()
    }

    // MARK: Connecting

    /// The Bluetooth address; nil for an auto-switch output that has none.
    func address(of row: BluetoothHeadphones) -> String? { BluetoothAddress.of(deviceUID: row.uid) }

    /// Connects paired headphones and makes them the Mac's output.
    private func connect(_ address: String) {
        guard connecting[address] != .underWay else { return }
        connecting[address] = .underWay
        bluetooth.connect(address: address) { [weak self] answered in
            guard let self else { return }
            if answered {
                self.useOnceThere(address)
            } else {
                self.connecting[address] = self.asked?.id == address ? .failed : nil
                self.refresh()
            }
        }
    }

    private func isGivingBack(_ address: String) -> Bool {
        stream.state == .handingBack && stream.headphoneAddress == address
    }

    private func useOnceThere(_ address: String, check: Int = 1) {
        if asked?.id != address {
            connecting[address] = nil  // another pair was chosen meanwhile
        } else if stream.isHolding, stream.headphoneAddress == address, !isGivingBack(address) {
            connecting[address] = nil  // auto switch was faster, and DeskHub plays to them already
        } else if let device = output(address) {
            connecting[address] = nil
            use(device)
        } else if check < Self.audioChecks || isGivingBack(address) {
            return runAfter(Self.audioInterval) { [weak self] in self?.useOnceThere(address, check: check + 1) }
        } else {
            connecting[address] = .failed
        }
        refresh()
    }

    private func output(_ address: String) -> AudioDevice? {
        audio.devices().first { $0.outputChannels > 0 && BluetoothAddress.of(deviceUID: $0.uid) == address }
    }

    private func use(_ device: AudioDevice) {
        stream.pause()  // if it plays to others
        if audio.defaultDevice(input: false)?.uid != device.uid {
            audio.setDefaultDevice(device.id, input: false)
        }
        stream.outputChanged()
    }

    // MARK: Auto switch

    func autoSwitches(_ row: BluetoothHeadphones) -> Bool { sound.autoSwitchOutput?.uid == row.uid }

    /// An auto-switch output that isn't Bluetooth, set in an earlier version: no pair's switch
    /// shows it, so it needs one of its own.
    var otherAutoSwitch: RememberedDevice? {
        sound.autoSwitchOutput.flatMap {
            BluetoothAddress.of(deviceUID: $0.uid) == nil && $0.uid != selected?.uid ? $0 : nil
        }
    }

    func turnOffAutoSwitch() {
        sound.setAutoSwitchOutput(nil)
        refresh()
    }

    /// One output at a time can have auto switch: turning it on here turns it off elsewhere.
    func setAutoSwitches(_ isOn: Bool, for row: BluetoothHeadphones) {
        guard isOn != autoSwitches(row) else { return }
        sound.setAutoSwitchOutput(isOn ? RememberedDevice(uid: row.uid, name: row.name) : nil)
        refresh()
    }

    // MARK: Codec

    /// The codec chosen for a pair; nil for macOS's own.
    func codec(of row: BluetoothHeadphones) -> (any HeadphoneCodec)? { stream.codec(for: row.id) }

    /// Switches a pair to one of DeskHub's codecs, or with nil back to macOS's. DeskHub's play the
    /// Mac's sound, so the headphones also become its output.
    func setCodec(_ id: String?, for row: BluetoothHeadphones) {
        stream.setCodec(id, for: row.id)
        if id != nil, let device = output(row.id), audio.defaultDevice(input: false)?.uid != device.uid {
            audio.setDefaultDevice(device.id, input: false)
        }
        stream.outputChanged()
        refresh()
    }

    /// The line under a pair's codec; nil if there is nothing to say.
    func status(of row: BluetoothHeadphones) -> String? {
        if let status = stream.status(of: row.id) { return status }
        guard !row.codecs.isEmpty, codec(of: row) == nil, !stream.knowsCodecs(of: row.id) else { return nil }
        return "DeskHub finds out which of these they have when you choose one."
    }

    /// The low latency mode of a pair DeskHub plays to; nil if they have none.
    func lowLatency(of row: BluetoothHeadphones) -> Bool? {
        row.id == stream.headphoneAddress ? stream.lowLatency : nil
    }
}
