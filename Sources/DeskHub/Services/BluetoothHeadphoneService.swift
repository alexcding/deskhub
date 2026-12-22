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
    /// Connects paired headphones; `done` tells whether they answered. macOS sets up their audio
    /// after that.
    func connect(address: String, done: @escaping @MainActor (Bool) -> Void)
    func disconnect(address: String)
}

@MainActor
final class LiveBluetoothHeadphoneService: BluetoothHeadphoneService {
    /// Requests under way, kept until they are answered.
    private var requests: Set<Request> = []

    func paired() -> [PairedHeadphones] {
        (IOBluetoothDevice.pairedDevices() ?? []).compactMap { item in
            guard let device = item as? IOBluetoothDevice, let address = device.addressString,
                  device.deviceClassMajor == kBluetoothDeviceClassMajorAudio,
                  device.deviceClassMinor != kBluetoothDeviceClassMinorAudioLoudspeaker else { return nil }
            return PairedHeadphones(id: address.uppercased(), name: device.name ?? address)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func connect(address: String, done: @escaping @MainActor (Bool) -> Void) {
        guard let device = IOBluetoothDevice(addressString: address) else { return done(false) }
        let request = Request()
        request.onAnswer = { [weak self] status in
            self?.requests.remove(request)
            if status != kIOReturnSuccess { Log.write("bluetooth: connecting headphones failed, \(status)") }
            done(status == kIOReturnSuccess)
        }
        requests.insert(request)
        let status = device.openConnection(request)
        if status != kIOReturnSuccess { request.answer(status) }
    }

    func disconnect(address: String) {
        guard let device = IOBluetoothDevice(addressString: address) else { return }
        let status = device.closeConnection()
        if status != kIOReturnSuccess { Log.write("bluetooth: disconnecting headphones failed, \(status)") }
    }

    /// The target IOBluetooth reports to, on the main thread.
    private final class Request: NSObject {
        var onAnswer: (@MainActor (IOReturn) -> Void)?

        @objc func connectionComplete(_ device: IOBluetoothDevice?, status: IOReturn) {
            MainActor.assumeIsolated { answer(status) }
        }

        @MainActor func answer(_ status: IOReturn) {
            let handler = onAnswer
            onAnswer = nil
            handler?(status)
        }
    }
}
