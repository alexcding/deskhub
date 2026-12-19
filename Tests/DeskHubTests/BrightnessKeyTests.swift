import CoreGraphics
import Foundation
import Testing
@testable import DeskHub

@MainActor
@Suite("DisplaysViewModel brightness keys")
final class BrightnessKeyTests {
    let store = TestDefaults()
    let service = FakeDisplayService()
    let clock = TestClock()
    let delayed = DelayedWork()

    let studio = ConnectedDisplay(id: 1, name: "Studio Display", settingsKey: "UUID-STUDIO")
    let dell = ConnectedDisplay(id: 2, name: "DELL U2720Q", settingsKey: "UUID-DELL")

    init() {
        service.displays = [studio, dell]
        service.appleDisplays = [studio.id]
        service.appleBrightnessValues[studio.id] = 0.5
    }

    func makeModel() -> DisplaysViewModel {
        DisplaysViewModel(settings: store.settings, service: service, now: clock.now, runAfter: delayed.runAfter)
    }

    @Test func stepsOnlyTheDisplayItIsGiven() {
        let model = makeModel()
        let value = model.stepBrightness(ofDisplay: studio.id, up: true, steps: 16)
        #expect(value == 9.0 / 16)
        #expect(service.setAppleBrightnessCalls.map(\.display) == [studio.id])
        #expect(service.writes.isEmpty)
    }

    @Test func stepsAMonitorOverDDCOnceItHasAnswered() throws {
        let model = makeModel()
        model.refresh()
        service.answerRead(DDC.Reading(current: 50, maximum: 100))
        let value = try #require(model.stepBrightness(ofDisplay: dell.id, up: false, steps: 16))
        #expect(value == 7.0 / 16)
        #expect(service.writes.last?.code == DDC.brightnessCode)
        #expect(service.writes.last?.value == UInt16(7.0 / 16 * 100))
        #expect(service.setAppleBrightnessCalls.isEmpty)
    }

    @Test func aMonitorStillBeingProbedIsLeftToMacOS() {
        let model = makeModel()
        #expect(model.stepBrightness(ofDisplay: dell.id, up: true, steps: 16) == nil)
        #expect(service.writes.isEmpty)
    }

    @Test func anUnknownDisplayIsLeftToMacOS() {
        let model = makeModel()
        #expect(model.stepBrightness(ofDisplay: 99, up: true, steps: 16) == nil)
        #expect(!model.canStepBrightness(ofDisplay: 99))
    }

    @Test func onlyControllableDisplaysTakeTheKeys() {
        let model = makeModel()
        model.refresh()
        #expect(model.canStepBrightness(ofDisplay: studio.id))
        #expect(!model.canStepBrightness(ofDisplay: dell.id))  // still being probed
    }

    @Test func snapsToTheStepGridAndStopsAtTheEnds() {
        service.appleBrightnessValues[studio.id] = 0.97
        let model = makeModel()
        #expect(model.stepBrightness(ofDisplay: studio.id, up: true, steps: 16) == 1)
        service.appleBrightnessValues[studio.id] = 0.02
        #expect(model.stepBrightness(ofDisplay: studio.id, up: false, steps: 16) == 0)
    }

    @Test func fineStepsAreSmaller() {
        let model = makeModel()
        #expect(model.stepBrightness(ofDisplay: studio.id, up: true, steps: 64) == 33.0 / 64)
    }

    @Test func readsTheCurrentLevelFirst() {
        let model = makeModel()
        model.refresh()
        service.appleBrightnessValues[studio.id] = 0.25  // changed in Control Center meanwhile
        #expect(model.stepBrightness(ofDisplay: studio.id, up: true, steps: 16) == 5.0 / 16)
    }
}
