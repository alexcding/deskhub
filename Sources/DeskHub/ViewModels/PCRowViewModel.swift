import Foundation
import Observation

/// One saved PC with its online state.
@MainActor
@Observable
final class PCRowViewModel: Identifiable {
    nonisolated let id: String
    let name: String
    /// The MAC address as the user entered it.
    let mac: String
    /// Where the wake packet is sent; normally the subnet's broadcast address.
    let broadcast: String
    private(set) var status = PCStatus.unknown
    /// The PC's current address while it is online; nil otherwise.
    private(set) var ip: String?
    /// Short feedback after a wake attempt ("Wake signal sent" or an error); nil otherwise.
    private(set) var note: String?
    /// The saved entry this row shows.
    @ObservationIgnored let pc: SavedPC

    init(pc: SavedPC) {
        id = pc.id
        name = pc.name
        mac = pc.mac
        broadcast = pc.broadcast
        self.pc = pc
    }

    /// Sets the online state from a status check.
    func update(status: PCStatus, ip: String?) {
        if self.status != status { self.status = status }
        if self.ip != ip { self.ip = ip }
    }

    func setNote(_ note: String?) {
        if self.note != note { self.note = note }
    }
}
