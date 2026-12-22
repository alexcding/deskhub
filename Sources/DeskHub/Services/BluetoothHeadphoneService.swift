import ClassicBluetooth
import Foundation
import IOBluetooth

/// Headphones paired with this Mac, connected or not.
struct PairedHeadphones: Equatable, Identifiable {
    /// The Bluetooth address, as in Core Audio's device UIDs ("00-11-22-AA-BB-CC").
    let id: String
    let name: String
}

enum BluetoothAddress {
    /// "00-11-22-AA-BB-CC" from the UID of an audio device, "00-11-22-AA-BB-CC:output"; nil for
    /// anything not Bluetooth.
    static func of(deviceUID uid: String) -> String? {
        let address = uid.prefix(17)
        guard address.count == 17, uid.dropFirst(17).first.map({ $0 == ":" || $0 == "-" }) ?? true,
              address.split(separator: "-", omittingEmptySubsequences: false)
                  .allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
        return address.uppercased()
    }
}

@MainActor
protocol BluetoothHeadphoneService: AnyObject {
    func paired() -> [PairedHeadphones]
    /// Connects paired headphones that macOS has no audio for; `done` tells whether they answered.
    /// macOS sets up their audio after that.
    func connect(address: String, done: @escaping @MainActor (Bool) -> Void)
    func disconnect(address: String)
}

@MainActor
final class LiveBluetoothHeadphoneService: BluetoothHeadphoneService {
    /// How long headphones get to answer.
    private static let answerTime: TimeInterval = 12
    /// bluetoothd's state for a device whose link is up.
    private static let connected: Int64 = 2

    func paired() -> [PairedHeadphones] {
        (IOBluetoothDevice.pairedDevices() ?? []).compactMap { item in
            guard let device = item as? IOBluetoothDevice, let address = device.addressString,
                  device.deviceClassMajor == kBluetoothDeviceClassMajorAudio,
                  device.deviceClassMinor != kBluetoothDeviceClassMinorAudioLoudspeaker else { return nil }
            return PairedHeadphones(id: address.uppercased(), name: device.name ?? address)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Asks bluetoothd itself: IOBluetooth may take a pair for connected long after it has gone, and
    /// not tell when it has connected.
    func connect(address: String, done: @escaping @MainActor (Bool) -> Void) {
        Task {
            let session = ClassicSession(label: "DeskHub")
            defer { session.invalidate() }
            let name = address.replacingOccurrences(of: "-", with: ":")
            guard await MainThread.wait(3, until: { session.ready }), let device = session.lookupAddress(name) else {
                Log.stream("bluetooth: connecting headphones failed, no answer")
                return done(false)
            }
            // Connected without audio: macOS sets that up only when a connection comes up.
            if session.linkState(forAddress: name) > 0 {
                session.cancelConnection(device)
                await MainThread.wait(6, every: 0.2) { session.linkState(forAddress: name) <= 0 }
            }
            session.connectDevice(device)
            let answered = await MainThread.wait(Self.answerTime, every: 0.2) {
                session.linkState(forAddress: name) == Self.connected
            }
            // Else the request stays, and gets them whenever they turn up.
            if !answered { session.cancelConnection(device) }
            Log.stream("bluetooth: headphones \(answered ? "connected" : "didn't answer")")
            done(answered)
        }
    }

    func disconnect(address: String) {
        guard let device = IOBluetoothDevice(addressString: address) else { return }
        let status = device.closeConnection()
        if status != kIOReturnSuccess { Log.write("bluetooth: disconnecting headphones failed, \(status)") }
    }
}
