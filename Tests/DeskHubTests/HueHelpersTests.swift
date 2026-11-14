import Foundation
import Testing
@testable import DeskHub

@Suite("HueConversion")
struct HueConversionTests {
    @Test func kelvinToMiredRoundsAndClampsToTheLightsRange() {
        #expect(HueConversion.mired(forKelvin: 4000, in: 153...500) == 250)
        #expect(HueConversion.mired(forKelvin: 6500, in: 153...500) == 154)
        #expect(HueConversion.mired(forKelvin: 2000, in: 153...454) == 454)
        #expect(HueConversion.mired(forKelvin: 10_000, in: 153...454) == 153)
    }

    @Test(arguments: [2700, 3000, 4000, 5000, 6500])
    func kelvinRoundTripsThroughMiredWithinOnePercent(_ kelvin: Int) {
        let back = HueConversion.kelvin(forMired: HueConversion.mired(forKelvin: kelvin, in: 1...1000))
        #expect(abs(back - kelvin) <= kelvin / 100)
    }

    @Test func kelvinForMiredNeverDividesByZero() {
        #expect(HueConversion.kelvin(forMired: 0) == 1_000_000)
        #expect(HueConversion.kelvin(forMired: 250) == 4000)
    }

    @Test(arguments: 1...100)
    func briRoundTripsThroughPercent(_ percent: Int) {
        #expect(HueConversion.percent(forBri: HueConversion.bri(forPercent: percent)) == percent)
    }

    @Test func briIsAtLeastOneAndAtMost254() {
        #expect(HueConversion.bri(forPercent: 0) == 1)
        #expect(HueConversion.bri(forPercent: 100) == 254)
    }

    @Test func hueBrightnessIsScaledThenClampedTo1Through100() {
        #expect(HueConversion.hueBrightnessPercent(forLamp: 50, scale: 1) == 50)
        #expect(HueConversion.hueBrightnessPercent(forLamp: 50, scale: 1.5) == 75)
        #expect(HueConversion.hueBrightnessPercent(forLamp: 80, scale: 3) == 100)
        #expect(HueConversion.hueBrightnessPercent(forLamp: 1, scale: 0.25) == 1)
    }

    @Test func scaleIsClampedAndStepped() {
        #expect(HueConversion.clampedScale(0.1) == 0.25)
        #expect(HueConversion.clampedScale(5) == 3)
        #expect(HueConversion.clampedScale(1.2) == 1.2)
        #expect(HueConversion.steppedScale(1.23) == 1.25)
        #expect(HueConversion.steppedScale(1.21) == 1.2)
    }
}

@Suite("HueSyncLogic")
struct HueSyncLogicTests {
    let start = Date(timeIntervalSinceReferenceDate: 0)

    @Test func sendDelayThrottlesToTheMinimumInterval() {
        #expect(HueSyncLogic.sendDelay(lastSentAt: start, now: start) == 0.3)
        #expect(abs(HueSyncLogic.sendDelay(lastSentAt: start, now: start + 0.1) - 0.2) < 1e-9)
        #expect(HueSyncLogic.sendDelay(lastSentAt: start, now: start + 0.3) == 0)
        #expect(HueSyncLogic.sendDelay(lastSentAt: start, now: start + 5) == 0)
        #expect(HueSyncLogic.sendDelay(lastSentAt: start, now: start + 0.5, minimumInterval: 1) == 0.5)
    }

    @Test func lightsRetryDelayDoublesUpToAMinute() {
        #expect(HueSyncLogic.nextLightsRetryDelay(after: 2) == 4)
        #expect(HueSyncLogic.nextLightsRetryDelay(after: 32) == 60)
        #expect(HueSyncLogic.nextLightsRetryDelay(after: 60) == 60)
    }

    @Test func discoveryTimeoutAndPairingCountdown() {
        #expect(HueSyncLogic.discoveryTimeout(hasKnownHost: true) == 5)
        #expect(HueSyncLogic.discoveryTimeout(hasKnownHost: false) == 15)
        #expect(HueSyncLogic.pairingSecondsLeft(deadline: start + 30, now: start + 0.5) == 30)
        #expect(HueSyncLogic.pairingSecondsLeft(deadline: start + 30, now: start + 29.9) == 1)
    }

    @Test func pendingSendsOnlyEnabledChangedNotRejectedItems() {
        let desired = HueLightState(kelvin: 4000, brightness: 60)
        // Nothing confirmed yet: both items.
        #expect(HueSyncLogic.pending(desired: desired, confirmed: nil, rejected: nil,
                                     syncsColor: true, supportsColorTemperature: true, syncsBrightness: true) == desired)
        // Already confirmed: nothing.
        #expect(HueSyncLogic.pending(desired: desired, confirmed: desired, rejected: nil,
                                     syncsColor: true, supportsColorTemperature: true, syncsBrightness: true) == HueLightState())
        // Just rejected: not resent.
        #expect(HueSyncLogic.pending(desired: desired, confirmed: nil, rejected: HueLightState(kelvin: 4000),
                                     syncsColor: true, supportsColorTemperature: true, syncsBrightness: true)
                == HueLightState(brightness: 60))
        // Colour off, or light without colour temperature: brightness only.
        #expect(HueSyncLogic.pending(desired: desired, confirmed: nil, rejected: nil,
                                     syncsColor: false, supportsColorTemperature: true, syncsBrightness: true)
                == HueLightState(brightness: 60))
        #expect(HueSyncLogic.pending(desired: desired, confirmed: nil, rejected: nil,
                                     syncsColor: true, supportsColorTemperature: false, syncsBrightness: false)
                == HueLightState())
    }

    @Test func recordFoldsAcceptedAndRejectedFields() {
        let sent = HueLightState(kelvin: 3000, brightness: 40)
        let both = HueSyncLogic.record(sent: sent, accepted: ["ct", "bri"], confirmed: nil, rejected: nil)
        #expect(both.confirmed == sent)
        #expect(both.rejected == nil)

        let onlyBri = HueSyncLogic.record(sent: sent, accepted: ["bri"], confirmed: HueLightState(kelvin: 2700), rejected: nil)
        #expect(onlyBri.confirmed == HueLightState(kelvin: 2700, brightness: 40))
        #expect(onlyBri.rejected == HueLightState(kelvin: 3000))
    }
}

@Suite("HueAPI")
struct HueAPITests {
    func json(_ text: String) -> Any? { HueAPI.parseJSON(Data(text.utf8)) }

    @Test func makeRequestBuildsAnHTTPSURLMethodAndBody() throws {
        let request = try #require(HueAPI.makeRequest(host: "192.168.1.5", method: "PUT",
                                                      path: HueAPI.statePath(username: "key", lightID: "7"),
                                                      body: ["bri": 100]))
        #expect(request.url?.absoluteString == "https://192.168.1.5/api/key/lights/7/state")
        #expect(request.httpMethod == "PUT")
        #expect(request.timeoutInterval == HueAPI.timeout)
        let body = try #require(request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Int])
        #expect(body == ["bri": 100])

        let get = try #require(HueAPI.makeRequest(host: "h", method: "GET", path: HueAPI.lightsPath(username: "u")))
        #expect(get.url?.absoluteString == "https://h/api/u/lights")
        #expect(get.httpBody == nil)
    }

    @Test func pathsAndPairingCall() {
        #expect(HueAPI.groupsPath(username: "u") == "/u/groups")
        let call = HueAPI.pairingCall()
        #expect(call.method == "POST")
        #expect(call.path == "")
        #expect(call.body["devicetype"] as? String == HueAPI.deviceType)
    }

    @Test func stateBodyIncludesCtOnlyForColourLightsAndScalesBrightness() {
        let state = HueLightState(kelvin: 4000, brightness: 50)
        let color = HueAPI.stateBody(for: state, miredRange: 153...500, brightnessScale: 2)
        #expect(color["transitiontime"] as? Int == HueSyncLogic.transitionTime)
        #expect(color["ct"] as? Int == 250)
        #expect(color["bri"] as? Int == 254)

        let white = HueAPI.stateBody(for: state, miredRange: nil, brightnessScale: 1)
        #expect(white["ct"] == nil)
        #expect(white["bri"] as? Int == 127)

        let colourOnly = HueAPI.stateBody(for: HueLightState(kelvin: 4000), miredRange: 153...500, brightnessScale: 1)
        #expect(colourOnly["bri"] == nil)
    }

    @Test func parseJSONReturnsNilForEmptyOrInvalidData() {
        #expect(HueAPI.parseJSON(nil) == nil)
        #expect(HueAPI.parseJSON(Data()) == nil)
        #expect(HueAPI.parseJSON(Data("<html>".utf8)) == nil)
    }

    @Test func pairingUsername() {
        #expect(HueAPI.pairingUsername(in: json(#"[{"success":{"username":"abc123"}}]"#)) == "abc123")
        #expect(HueAPI.pairingUsername(in: json(
            #"[{"error":{"type":101,"address":"","description":"link button not pressed"}}]"#)) == nil)
    }

    @Test func lightsParsesDimmableLightsSortedByNameAndSkipsPlugs() throws {
        let text = """
        {
          "1": {"name": "Desk lamp", "state": {"on": true, "bri": 200, "ct": 300, "reachable": true},
                "capabilities": {"control": {"ct": {"min": 153, "max": 454}}}},
          "2": {"name": "Plug", "state": {"on": true, "reachable": true}},
          "10": {"name": "Ceiling", "state": {"on": false, "bri": 10, "reachable": false}}
        }
        """
        let lights = try #require(HueAPI.lights(in: json(text)))
        #expect(lights == [
            HueLight(id: "10", name: "Ceiling", mired: nil, isOn: false, isReachable: false,
                     currentMired: nil, currentBrightness: 10),
            HueLight(id: "1", name: "Desk lamp", mired: 153...454, isOn: true, isReachable: true,
                     currentMired: 300, currentBrightness: 200),
        ])
        #expect(HueAPI.lights(in: json("[]")) == nil)
    }

    @Test func roomsAndSections() throws {
        let text = """
        {
          "1": {"name": "Office", "type": "Room", "lights": ["1"]},
          "2": {"name": "Zone", "type": "Zone", "lights": ["1", "10"]},
          "3": {"name": "Attic", "type": "Room", "lights": []}
        }
        """
        let rooms = try #require(HueAPI.rooms(in: json(text)))
        #expect(rooms == [HueRoom(name: "Attic", lightIDs: []), HueRoom(name: "Office", lightIDs: ["1"])])

        let desk = HueLight(id: "1", name: "Desk", mired: nil, isOn: true, isReachable: true, currentMired: nil, currentBrightness: 1)
        let hall = HueLight(id: "10", name: "Hall", mired: nil, isOn: true, isReachable: true, currentMired: nil, currentBrightness: 1)
        let sections = HueAPI.sections(lights: [desk, hall], rooms: rooms)
        #expect(sections.map(\.name) == ["Office", "Other"])
        #expect(sections.map { $0.lights.map(\.id) } == [["1"], ["10"]])
        #expect(HueAPI.sections(lights: [desk], rooms: []).map(\.name) == ["Lights"])
    }

    @Test func acceptedFieldsAndUnauthorized() {
        let put = json(#"""
        [{"success":{"/lights/1/state/ct":250}},
         {"error":{"type":201,"address":"/lights/1/state/bri","description":"device is off"}},
         {"success":{"/lights/1/state/transitiontime":3}}]
        """#)
        #expect(HueAPI.acceptedFields(in: put) == ["ct", "transitiontime"])
        #expect(!HueAPI.isUnauthorized(put))
        #expect(HueAPI.isUnauthorized(json(#"[{"error":{"type":1,"address":"/","description":"unauthorized user"}}]"#)))
        #expect(HueAPI.acceptedFields(in: nil).isEmpty)
    }

    @Test func addressHelpers() {
        #expect(!HueAPI.isUsableAddress("127.0.0.1"))
        #expect(HueAPI.isUsableAddress("192.168.1.5"))
        #expect(HueAPI.strippingZone("fe80::1%en0") == "fe80::1")
        #expect(HueAPI.strippingZone("192.168.1.5") == "192.168.1.5")
    }
}

@Suite("HueTrustPolicy")
struct HueTrustPolicyTests {
    @Test func otherHostsUseTheDefaultEvaluation() {
        let result = HueTrustPolicy.evaluate(challengeHost: "example.com", commonName: "x",
                                             pinnedHost: "192.168.1.5", pinnedBridgeID: nil)
        #expect(result.decision == .useDefault)
        #expect(result.learnedBridgeID == nil)
    }

    @Test func theFirstCommonNameIsLearntThenMustMatch() {
        let first = HueTrustPolicy.evaluate(challengeHost: "h", commonName: "abc", pinnedHost: "h", pinnedBridgeID: nil)
        #expect(first.decision == .accept)
        #expect(first.learnedBridgeID == "ABC")

        let same = HueTrustPolicy.evaluate(challengeHost: "h", commonName: "abc", pinnedHost: "h", pinnedBridgeID: "ABC")
        #expect(same.decision == .accept)
        #expect(same.learnedBridgeID == nil)

        let other = HueTrustPolicy.evaluate(challengeHost: "h", commonName: "xyz", pinnedHost: "h", pinnedBridgeID: "ABC")
        #expect(other.decision == .reject)

        let none = HueTrustPolicy.evaluate(challengeHost: "h", commonName: nil, pinnedHost: "h", pinnedBridgeID: "ABC")
        #expect(none.decision == .reject)
    }
}
