import Foundation
import Testing
@testable import DeskHub

@MainActor
@Suite("PCsViewModel")
final class PCsViewModelTests {
    let store = TestDefaults()
    let network = FakePCNetworkService()
    let clock = TestClock()
    let delayed = DelayedWork()

    func makeModel() -> PCsViewModel {
        PCsViewModel(settings: store.settings, network: network, now: clock.now, runAfter: delayed.runAfter)
    }

    // MARK: add

    @Test func addRejectsAnEmptyName() {
        let model = makeModel()
        #expect(!model.add(name: "   ", mac: "aa:bb:cc:dd:ee:ff"))
        #expect(model.formError == "Enter a name.")
        #expect(model.rows.isEmpty)
        #expect(store.settings.savedPCs.isEmpty)
    }

    @Test func addRejectsAnInvalidMAC() {
        let model = makeModel()
        #expect(!model.add(name: "Desktop", mac: "aa:bb:cc"))
        #expect(model.formError == "Enter a MAC address like AA:BB:CC:DD:EE:FF.")
        #expect(model.rows.isEmpty)
    }

    @Test func addRejectsTheSameMACInADifferentNotation() {
        let model = makeModel()
        #expect(model.add(name: "Desktop", mac: "AA:BB:CC:DD:EE:FF"))
        #expect(!model.add(name: "Other", mac: "aabb.ccdd.eeff"))
        #expect(model.formError == "That MAC address is already saved.")
        #expect(model.rows.count == 1)
        #expect(store.settings.savedPCs.count == 1)
    }

    @Test func addAcceptsAValidEntryPersistsItAndUsesTheDefaultBroadcast() {
        let model = makeModel()
        #expect(model.add(name: " Desktop ", mac: " AA-BB-CC-DD-EE-FF "))
        #expect(model.formError == nil)
        let expected = SavedPC(name: "Desktop", mac: "AA-BB-CC-DD-EE-FF", broadcast: "192.168.1.255", port: 9, address: nil)
        #expect(store.settings.savedPCs == [expected])
        #expect(model.rows.map(\.pc) == [expected])
        #expect(model.rows.first?.id == "aa:bb:cc:dd:ee:ff")
        // Adding forces a status check.
        #expect(network.checkCalls.count == 1)
    }

    @Test func addKeepsAnExplicitBroadcast() {
        let model = makeModel()
        model.add(name: "Desktop", mac: "aabbccddeeff", broadcast: "10.0.0.255")
        #expect(store.settings.savedPCs.first?.broadcast == "10.0.0.255")
    }

    @Test func aSuccessfulAddClearsAnEarlierError() {
        let model = makeModel()
        model.add(name: "", mac: "aabbccddeeff")
        #expect(model.formError != nil)
        model.add(name: "Desktop", mac: "aabbccddeeff")
        #expect(model.formError == nil)
    }

    @Test func savedPCsAreLoadedAsRows() {
        store.settings.savedPCs = [SavedPC(name: "A", mac: "11:22:33:44:55:66")]
        let model = makeModel()
        #expect(model.rows.map(\.name) == ["A"])
    }

    // MARK: update / remove

    @Test func updateChangesARowAndPersistsIt() throws {
        let model = makeModel()
        model.add(name: "Desktop", mac: "aa:bb:cc:dd:ee:ff")
        model.add(name: "Laptop", mac: "11:22:33:44:55:66")
        let row = try #require(model.rows.first)

        #expect(model.update(row, name: "Gaming PC", mac: "aa:bb:cc:dd:ee:ff", broadcast: "10.0.0.255"))
        #expect(model.formError == nil)
        #expect(model.rows.map(\.name) == ["Gaming PC", "Laptop"])
        #expect(store.settings.savedPCs.map(\.name) == ["Gaming PC", "Laptop"])
        #expect(store.settings.savedPCs.first?.broadcast == "10.0.0.255")
    }

    @Test func updateRejectsAMACUsedByAnotherRow() throws {
        let model = makeModel()
        model.add(name: "Desktop", mac: "aa:bb:cc:dd:ee:ff")
        model.add(name: "Laptop", mac: "11:22:33:44:55:66")
        let laptop = try #require(model.rows.last)

        #expect(!model.update(laptop, name: "Laptop", mac: "AABBCCDDEEFF", broadcast: ""))
        #expect(model.formError == "That MAC address is already saved.")
        #expect(store.settings.savedPCs.map(\.mac) == ["aa:bb:cc:dd:ee:ff", "11:22:33:44:55:66"])
    }

    @Test func removeDeletesFromRowsAndSettings() throws {
        let model = makeModel()
        model.add(name: "Desktop", mac: "aa:bb:cc:dd:ee:ff")
        model.add(name: "Laptop", mac: "11:22:33:44:55:66")
        model.remove(try #require(model.rows.first))
        #expect(model.rows.map(\.name) == ["Laptop"])
        #expect(store.settings.savedPCs.map(\.name) == ["Laptop"])
    }

    // MARK: wake

    @Test func wakeSetsTheNoteAndTheDelayedClosureClearsIt() throws {
        let model = makeModel()
        model.add(name: "Desktop", mac: "aa:bb:cc:dd:ee:ff")
        let row = try #require(model.rows.first)

        model.wake(row)
        #expect(network.wakeCalls.map(\.name) == ["Desktop"])
        #expect(row.note == "Wake signal sent")
        #expect(delayed.delays.sorted() == [4, 15])

        delayed.fire(delay: 4)
        #expect(row.note == nil)
    }

    @Test func wakeShowsTheServiceError() throws {
        let model = makeModel()
        model.add(name: "Desktop", mac: "aa:bb:cc:dd:ee:ff")
        network.wakeResult = "sendto() failed"
        let row = try #require(model.rows.first)
        model.wake(row)
        #expect(row.note == "sendto() failed")
    }

    @Test func wakeLooksAgainLaterEvenWithinTheThrottle() throws {
        let model = makeModel()
        model.add(name: "Desktop", mac: "aa:bb:cc:dd:ee:ff")
        network.answerCheck()
        model.wake(try #require(model.rows.first))
        delayed.fire(delay: 15)
        #expect(network.checkCalls.count == 2)
    }

    // MARK: refresh

    @Test func refreshAppliesStatusesAndAddresses() throws {
        let model = makeModel()
        model.add(name: "Desktop", mac: "aa:bb:cc:dd:ee:ff")
        model.add(name: "Laptop", mac: "11:22:33:44:55:66")
        // The second add's check was skipped while the first was in flight.
        #expect(network.checkCalls.count == 1)
        network.answerCheck(
            statuses: ["aa:bb:cc:dd:ee:ff": .online, "11:22:33:44:55:66": .offline],
            ips: ["aa:bb:cc:dd:ee:ff": "192.168.1.20", "11:22:33:44:55:66": "192.168.1.30"])

        let desktop = try #require(model.rows.first)
        let laptop = try #require(model.rows.last)
        #expect(desktop.status == .online)
        #expect(desktop.ip == "192.168.1.20")
        #expect(laptop.status == .offline)
        #expect(laptop.ip == nil)

        // Known addresses are passed to the next check.
        clock.advance(31)
        model.refresh()
        #expect(network.checkCalls.last?.lastIPs["aa:bb:cc:dd:ee:ff"] == "192.168.1.20")
    }

    @Test func refreshDoesNothingWithoutRows() {
        let model = makeModel()
        model.refresh(force: true)
        #expect(network.checkCalls.isEmpty)
    }

    @Test func refreshIsThrottledByTheInjectedClock() {
        let model = makeModel()
        model.add(name: "Desktop", mac: "aa:bb:cc:dd:ee:ff")
        network.answerCheck()
        #expect(network.checkCalls.count == 1)

        clock.advance(29)
        model.refresh()
        #expect(network.checkCalls.count == 1)

        model.refresh(force: true)
        #expect(network.checkCalls.count == 2)
        network.answerCheck()

        clock.advance(31)
        model.refresh()
        #expect(network.checkCalls.count == 3)
    }

    @Test func refreshAllowsASweepAtMostEvery45Seconds() {
        let model = makeModel()
        model.add(name: "Desktop", mac: "aa:bb:cc:dd:ee:ff")
        #expect(network.checkCalls.last?.allowSweep == true)
        network.answerCheck(didSweep: true)

        clock.advance(31)
        model.refresh()
        #expect(network.checkCalls.last?.allowSweep == false)
        network.answerCheck()

        clock.advance(31)
        model.refresh()
        #expect(network.checkCalls.last?.allowSweep == true)
    }

    // MARK: scan

    @Test func scanPublishesDevicesAndFillsNamesAsLookupsReturn() {
        let model = makeModel()
        model.scan()
        #expect(model.isScanning)
        model.scan()
        #expect(network.scanCount == 1)

        let devices = [
            DiscoveredDevice(ip: "192.168.1.2", mac: "aa:bb:cc:dd:ee:01", name: ""),
            DiscoveredDevice(ip: "192.168.1.10", mac: "aa:bb:cc:dd:ee:02", name: ""),
        ]
        network.answerScan(devices)
        #expect(!model.isScanning)
        #expect(model.discovered == devices)
        #expect(network.lookUpCalls == [devices])

        network.answerName(mac: "aa:bb:cc:dd:ee:02", name: "nas.local")
        #expect(model.discovered.map(\.name) == ["", "nas.local"])
        network.answerName(mac: "ff:ff:ff:ff:ff:ff", name: "ignored")
        #expect(model.discovered.map(\.name) == ["", "nas.local"])
    }

    @Test func isSavedMatchesScannedDevicesByCanonicalMAC() {
        let model = makeModel()
        model.add(name: "Desktop", mac: "AA-BB-CC-DD-EE-01")
        #expect(model.isSaved(DiscoveredDevice(ip: "192.168.1.2", mac: "aa:bb:cc:dd:ee:01", name: "")))
        #expect(!model.isSaved(DiscoveredDevice(ip: "192.168.1.3", mac: "aa:bb:cc:dd:ee:02", name: "")))
    }
}
