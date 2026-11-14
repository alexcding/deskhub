import CoreGraphics
import Foundation
import Testing
@testable import DeskHub

@MainActor
@Suite("DisplayRowViewModel")
final class DisplayRowViewModelTests {
    let store = TestDefaults()
    let service = FakeDisplayService()
    let clock = TestClock()
    let delayed = DelayedWork()

    let studio = ConnectedDisplay(id: 1, name: "Studio Display", settingsKey: "UUID-STUDIO")
    let dell = ConnectedDisplay(id: 2, name: "DELL U2720Q", settingsKey: "UUID-DELL")

    func makeRow(_ display: ConnectedDisplay) -> DisplayRowViewModel {
        DisplayRowViewModel(display: display, settings: store.settings, service: service, now: clock.now, runAfter: delayed.runAfter)
    }

    /// A DDC row that has answered the probe (max 100) and listed HDMI 1, HDMI 2 and USB-C / DP 1.
    func makeReadyDDCRow() -> DisplayRowViewModel {
        let row = makeRow(dell)
        row.refresh()
        service.answerRead(DDC.Reading(current: 50, maximum: 100))
        service.answerInputs([0x11, 0x12, 0x0F], advertised: true)
        return row
    }

    // MARK: Apple displays

    @Test func anAppleDisplayReportsBrightnessControlAndWritesThroughTheService() {
        service.appleDisplays = [studio.id]
        service.appleBrightnessValues[studio.id] = 0.6
        let row = makeRow(studio)
        #expect(row.control == .probing)

        row.refresh()
        #expect(row.control == .brightness)
        #expect(row.brightness == 0.6)
        #expect(service.readRequests.isEmpty)

        row.brightness = 0.25
        #expect(service.setAppleBrightnessCalls.map(\.value) == [0.25])
        #expect(service.setAppleBrightnessCalls.map(\.display) == [studio.id])
        #expect(service.writes.isEmpty)
    }

    @Test func rowIdCombinesNameAndDisplayID() {
        #expect(DisplayRowViewModel.id(for: dell) == "DELL U2720Q#2")
    }

    // MARK: DDC displays

    @Test func aDDCDisplayGoesFromProbingToBrightnessAndInputs() {
        let row = makeRow(dell)
        row.refresh()
        #expect(row.control == .probing)
        #expect(service.readRequests.map(\.code) == [DDC.brightnessCode])
        #expect(service.readRequests.map(\.display) == ["DELL U2720Q"])

        // A second refresh while the probe is in flight sends nothing.
        row.refresh()
        #expect(service.readRequests.count == 1)

        service.answerRead(DDC.Reading(current: 30, maximum: 60))
        #expect(row.control == .brightnessAndInputs)
        #expect(row.brightness == 0.5)
        #expect(service.inputRequests == ["DELL U2720Q"])

        service.answerInputs([0x0F, 0x11], advertised: true)
        #expect(row.inputs.map(\.value) == [0x0F, 0x11])
        #expect(row.allInputs.map(\.name) == ["USB-C / DP 1", "HDMI 1"])
        #expect(delayed.items.isEmpty)

        // Once known, refresh does not probe again.
        row.refresh()
        #expect(service.readRequests.count == 1)
    }

    @Test func ddcBrightnessIsScaledByTheReportedMaximum() {
        let row = makeRow(dell)
        row.refresh()
        service.answerRead(DDC.Reading(current: 30, maximum: 60))

        row.brightness = 1.0
        row.brightness = 0.5
        #expect(service.writes.map(\.code) == [DDC.brightnessCode, DDC.brightnessCode])
        #expect(service.writes.map(\.value) == [60, 30])
        #expect(service.writes.map(\.display) == ["DELL U2720Q", "DELL U2720Q"])
        #expect(service.setAppleBrightnessCalls.isEmpty)
    }

    @Test func brightnessIsNotSentWhileProbing() {
        let row = makeRow(dell)
        row.refresh()
        row.brightness = 0.7
        #expect(service.writes.isEmpty)
        #expect(service.setAppleBrightnessCalls.isEmpty)
    }

    @Test func selectingAnInputWritesItAndRemembersIt() throws {
        let row = makeReadyDDCRow()
        let hdmi2 = try #require(row.inputs.first { $0.value == 0x12 })
        row.select(hdmi2)
        #expect(service.writes.last?.code == DDC.inputCode)
        #expect(service.writes.last?.value == 0x12)
        #expect(row.selectedInput == 0x12)
        #expect(store.settings.displayInputs["UUID-DELL"] == 0x12)

        // A new row for the same display starts with the remembered input.
        #expect(makeRow(dell).selectedInput == 0x12)
    }

    // MARK: Probe retry

    @Test func aFailedProbeBecomesUnsupportedAndIsRetriedAfterTheBackoff() {
        let row = makeRow(dell)
        row.refresh()
        service.answerRead(nil)
        #expect(row.control == .unsupported)

        // First failure: wait 5 s.
        clock.advance(4.9)
        row.refresh()
        #expect(service.readRequests.count == 1)
        clock.advance(0.2)
        row.refresh()
        #expect(service.readRequests.count == 2)
        service.answerRead(DDC.Reading(current: 0, maximum: 0))   // a zero maximum also fails
        #expect(row.control == .unsupported)

        // Second failure: wait 10 s.
        clock.advance(9.9)
        row.refresh()
        #expect(service.readRequests.count == 2)
        clock.advance(0.2)
        row.refresh()
        #expect(service.readRequests.count == 3)

        // A later success recovers.
        service.answerRead(DDC.Reading(current: 80, maximum: 100))
        #expect(row.control == .brightnessAndInputs)
        #expect(row.brightness == 0.8)
    }

    @Test func theProbeBackoffIsCappedAtAMinute() {
        let row = makeRow(dell)
        row.refresh()
        service.answerRead(nil)
        // Fail until the doubled wait (5, 10, 20, 40, 80…) passes the cap.
        for wait in [5.0, 10, 20, 40] {
            clock.advance(wait + 0.1)
            row.refresh()
            service.answerRead(nil)
        }
        #expect(service.readRequests.count == 5)
        clock.advance(59.9)
        row.refresh()
        #expect(service.readRequests.count == 5)
        clock.advance(0.2)
        row.refresh()
        #expect(service.readRequests.count == 6)
    }

    @Test func aNonAdvertisedInputListIsRetriedThroughTheDelayedClosure() {
        let row = makeRow(dell)
        row.refresh()
        service.answerRead(DDC.Reading(current: 50, maximum: 100))
        service.answerInputs([0x0F, 0x10, 0x11, 0x12], advertised: false)
        // The standard set is shown meanwhile.
        #expect(row.inputs.count == 4)
        #expect(delayed.delays == [5])

        delayed.fire(delay: 5)
        #expect(service.inputRequests.count == 2)
        service.answerInputs([0x11, 0x0F], advertised: true)
        #expect(row.inputs.map(\.value) == [0x11, 0x0F])
        #expect(delayed.items.isEmpty)
    }

    @Test func inputListRetriesStopAfterFourAttempts() {
        let row = makeRow(dell)
        row.refresh()
        service.answerRead(DDC.Reading(current: 50, maximum: 100))
        for _ in 0..<6 where service.pendingInputCount > 0 {
            service.answerInputs([0x0F], advertised: false)
            delayed.fireAll()
        }
        #expect(service.inputRequests.count == 4)
        #expect(delayed.items.isEmpty)
        _ = row
    }

    // MARK: Input preferences

    @Test func renamePersistsPerDisplayAndAnEmptyNameRestoresTheStandardOne() throws {
        let row = makeReadyDDCRow()
        let hdmi1 = try #require(row.allInputs.first { $0.value == 0x11 })
        row.rename(hdmi1, to: "  Mac  ")
        #expect(store.settings.displayInputNames["UUID-DELL"] == ["17": "Mac"])
        #expect(row.inputs.first { $0.value == 0x11 }?.name == "Mac")
        #expect(row.allInputs.first { $0.value == 0x11 }?.customName == "Mac")

        row.rename(hdmi1, to: " ")
        #expect(store.settings.displayInputNames["UUID-DELL"] == [:])
        #expect(row.inputs.first { $0.value == 0x11 }?.name == "HDMI 1")
    }

    @Test func hideAndShowPersistAndUpdateTheInputLists() throws {
        let row = makeReadyDDCRow()
        let hdmi2 = try #require(row.allInputs.first { $0.value == 0x12 })
        row.setHidden(hdmi2, true)
        #expect(store.settings.displayHiddenInputs["UUID-DELL"] == [0x12])
        #expect(row.hiddenInputs == [0x12])
        #expect(row.inputs.map(\.value) == [0x11, 0x0F])
        #expect(row.allInputs.map(\.value) == [0x11, 0x12, 0x0F])

        row.setHidden(hdmi2, false)
        #expect(store.settings.displayHiddenInputs["UUID-DELL"] == nil)
        #expect(row.hiddenInputs.isEmpty)
        #expect(row.inputs.map(\.value) == [0x11, 0x12, 0x0F])
    }

    @Test func preferencesAreAppliedWhenTheInputListArrives() {
        store.settings.displayInputNames["UUID-DELL"] = ["15": "Switch"]
        store.settings.displayHiddenInputs["UUID-DELL"] = [0x12]
        let row = makeReadyDDCRow()
        #expect(row.inputs.map(\.name) == ["HDMI 1", "Switch"])
        #expect(row.hiddenInputs == [0x12])
    }

    @Test func hidingTheSelectedInputClearsTheSelection() throws {
        let row = makeReadyDDCRow()
        let hdmi1 = try #require(row.inputs.first { $0.value == 0x11 })
        row.select(hdmi1)
        row.setHidden(hdmi1, true)
        #expect(row.selectedInput == nil)
        #expect(store.settings.displayInputs["UUID-DELL"] == nil)
    }

    @Test func hidingAnotherInputKeepsTheSelection() throws {
        let row = makeReadyDDCRow()
        row.select(try #require(row.inputs.first { $0.value == 0x11 }))
        row.setHidden(try #require(row.inputs.first { $0.value == 0x12 }), true)
        #expect(row.selectedInput == 0x11)
    }

    @Test func theSettableSubscriptsRenameAndHide() {
        let row = makeReadyDDCRow()
        #expect(row[shown: 0x12])
        #expect(row[nameOf: 0x12] == "")

        row[shown: 0x12] = false
        #expect(!row[shown: 0x12])
        #expect(store.settings.displayHiddenInputs["UUID-DELL"] == [0x12])

        row[nameOf: 0x12] = "Console"
        #expect(row[nameOf: 0x12] == "Console")
        #expect(store.settings.displayInputNames["UUID-DELL"] == ["18": "Console"])

        row[shown: 0x12] = true
        #expect(row[shown: 0x12])

        // Values the monitor does not list are ignored.
        row[shown: 0x30] = false
        row[nameOf: 0x30] = "Nope"
        #expect(row.hiddenInputs.isEmpty)
        #expect(row[nameOf: 0x30] == "")
        #expect(store.settings.displayInputNames["UUID-DELL"] == ["18": "Console"])
    }

    @Test func preferencesOfTwoDisplaysAreKeptApart() throws {
        let other = ConnectedDisplay(id: 3, name: "DELL U2720Q", settingsKey: "UUID-DELL-2")
        let first = makeReadyDDCRow()
        first.rename(try #require(first.allInputs.first), to: "Mac")
        let second = makeRow(other)
        second.refresh()
        service.answerRead(DDC.Reading(current: 50, maximum: 100))
        service.answerInputs([0x11], advertised: true)
        #expect(second.allInputs.first?.customName == nil)
    }
}

@MainActor
@Suite("DisplaysViewModel")
final class DisplaysViewModelTests {
    let store = TestDefaults()
    let service = FakeDisplayService()
    let clock = TestClock()
    let delayed = DelayedWork()

    func makeModel() -> DisplaysViewModel {
        DisplaysViewModel(settings: store.settings, service: service, now: clock.now, runAfter: delayed.runAfter)
    }

    @Test func refreshMakesOneRowPerDisplayAndKeepsRowsAcrossRefreshes() throws {
        service.displays = [
            ConnectedDisplay(id: 1, name: "Studio Display", settingsKey: "A"),
            ConnectedDisplay(id: 2, name: "DELL", settingsKey: "B"),
        ]
        service.appleDisplays = [1]
        let model = makeModel()
        model.refresh()
        #expect(model.displays.map(\.name) == ["Studio Display", "DELL"])
        #expect(model.displays.first?.control == .brightness)
        let first = try #require(model.displays.first)

        model.refresh()
        #expect(model.displays.first === first)

        service.displays.removeLast()
        model.refresh()
        #expect(model.displays.map(\.name) == ["Studio Display"])
        #expect(model.displays.first === first)
    }

    @Test func displaysChangedResetsDDCAndRebuildsRows() throws {
        service.displays = [ConnectedDisplay(id: 1, name: "Studio Display", settingsKey: "A")]
        service.appleDisplays = [1]
        let model = makeModel()
        model.refresh()
        let before = try #require(model.displays.first)
        model.displaysChanged()
        #expect(service.resetCount == 1)
        #expect(model.displays.count == 1)
        #expect(model.displays.first !== before)
    }

    @Test func preferencesMigrateFromTheNameKeyToThePerDisplayKey() throws {
        store.settings.displayInputs["DELL U2720Q"] = 0x11
        store.settings.displayInputNames["DELL U2720Q"] = ["17": "Mac"]
        store.settings.displayHiddenInputs["DELL U2720Q"] = [0x12]
        service.displays = [ConnectedDisplay(id: 2, name: "DELL U2720Q", settingsKey: "UUID-DELL")]

        let model = makeModel()
        model.refresh()

        #expect(store.settings.displayInputs == ["UUID-DELL": 0x11])
        #expect(store.settings.displayInputNames == ["UUID-DELL": ["17": "Mac"]])
        #expect(store.settings.displayHiddenInputs == ["UUID-DELL": [0x12]])
        let row = try #require(model.displays.first)
        #expect(row.selectedInput == 0x11)
    }

    @Test func migrationDoesNotOverwriteExistingPerDisplayPreferences() {
        let settings = store.settings
        settings.displayInputs = ["DELL": 0x11, "UUID": 0x0F]
        settings.migrateDisplayPreferences(from: "DELL", to: "UUID")
        #expect(settings.displayInputs == ["DELL": 0x11, "UUID": 0x0F])

        settings.migrateDisplayPreferences(from: "UUID", to: "UUID")
        #expect(settings.displayInputs["UUID"] == 0x0F)
    }
}
