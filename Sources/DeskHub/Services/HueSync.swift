import Foundation
import Network
import Observation
import Security

// Philips Hue sync: Hue lights follow the BenQ iScreenBar's colour temperature and brightness.
// Ported from iScreenBar-StudioDisplay-Sync (MIT, see THIRD-PARTY-NOTICES.md).
//
// Layers, from the bottom up:
// - Pure functions (`HueConversion`, `HueSyncLogic`, `HueAPI`, `HueTrustPolicy`): no state, no I/O.
// - Small dependency protocols (`HueKeyValueStore`, `HueClock`, `HueTransport`, `HueBridgeDiscovery`)
//   with real implementations (`UserDefaults`, `HueSystemClock`, `HueURLSessionTransport`,
//   `HueBonjourDiscovery`) injected by default.
// - `HueSyncEngine`: the bridge client and sync state machine (discovery, pairing, lights, throttled sending).
// - `HueViewModel`: the observable facade a settings UI binds to.
//
// Uses the Hue bridge local API v1 over HTTPS. Every connection bypasses the system proxy (a proxy such as
// Surge would turn a LAN address into 127.0.0.1). The bridge certificate is self-signed; it is accepted only
// when its common name equals the bridge ID advertised over Bonjour (or learnt on first contact).

// MARK: - Values

/// A light on the bridge that can be synced (dimmable; colour temperature optional).
struct HueLight: Equatable, Sendable {
    let id: String
    let name: String
    /// Supported colour temperature range in mired; nil for dimmable white lights (brightness only).
    let mired: ClosedRange<Int>?
    let isOn: Bool
    let isReachable: Bool
    let currentMired: Int?
    /// Current Hue brightness, 1–254.
    let currentBrightness: Int?
}

/// A Hue app room and the IDs of the lights in it.
struct HueRoom: Equatable, Sendable {
    let name: String
    let lightIDs: [String]
}

/// What the engine is doing right now.
enum HueStatus: Equatable, Sendable {
    case idle
    case searching
    case notFound
    case pairing(secondsLeft: Int)
    case failed(String)
}

/// What to send to (or what was confirmed / rejected by) one light; nil means nothing for that item.
struct HueLightState: Equatable, Sendable {
    /// Lamp colour temperature in Kelvin.
    var kelvin: Int?
    /// Lamp brightness in percent (1–100), before the Hue level scale is applied.
    var brightness: Int?
}

/// The UserDefaults keys and defaults, identical to the reference app.
enum HueDefaultsKey {
    /// String: the app key returned by pairing. Absent = not paired.
    static let username = "hueUsername"
    /// String: the bridge's LAN IPv4 address.
    static let bridgeHost = "hueBridgeHost"
    /// String: the bridge ID (upper-case), checked against the certificate common name.
    static let bridgeID = "hueBridgeID"
    /// [String]: IDs of the lights selected for sync. Default empty.
    static let lightIDs = "hueLightIDs"
    /// Bool: master switch. Default true.
    static let syncEnabled = "hueSyncEnabled"
    /// Bool: sync colour temperature. Default true.
    static let syncColor = "hueSyncColor"
    /// Bool: sync brightness. Default false.
    static let syncBrightness = "hueSyncBrightness"
    /// Double: Hue level, Hue brightness = lamp brightness × scale (0.25–3). Default 1.
    static let brightnessScale = "hueBrightnessScale"
}

// MARK: - Pure functions

/// Unit conversions between the lamp and the Hue API.
enum HueConversion {
    /// The lamp's colour temperature range; readings outside it (e.g. 0) are ignored.
    static let lampKelvinRange = 2700...6500
    /// The lamp's brightness range in percent.
    static let lampBrightnessRange = 1...100
    /// Allowed Hue level (brightness scale).
    static let brightnessScaleRange = 0.25...3.0

    /// Kelvin → Hue `ct` (mired), clamped to the light's supported range.
    static func mired(forKelvin kelvin: Int, in range: ClosedRange<Int>) -> Int {
        let mired = Int((1_000_000 / Double(kelvin)).rounded())
        return min(max(mired, range.lowerBound), range.upperBound)
    }

    /// Hue mired → Kelvin, for display.
    static func kelvin(forMired mired: Int) -> Int {
        1_000_000 / max(mired, 1)
    }

    /// Lamp brightness (1–100 %) → Hue brightness percent: scaled, then limited to 1–100 %.
    static func hueBrightnessPercent(forLamp percent: Int, scale: Double) -> Int {
        Int(min(max(Double(percent) * scale, 1), 100).rounded())
    }

    /// Hue brightness percent → Hue `bri` (1–254).
    static func bri(forPercent percent: Int) -> Int {
        max(1, Int((Double(percent) * 2.54).rounded()))
    }

    /// Hue `bri` (1–254) → percent, for display.
    static func percent(forBri bri: Int) -> Int {
        Int((Double(bri) / 2.54).rounded())
    }

    /// Clamps a Hue level to 0.25–3.
    static func clampedScale(_ scale: Double) -> Double {
        min(max(scale, brightnessScaleRange.lowerBound), brightnessScaleRange.upperBound)
    }

    /// Rounds a Hue level to 5 % steps, as the reference's slider does.
    static func steppedScale(_ scale: Double) -> Double {
        (scale * 20).rounded() / 20
    }
}

/// Throttling, per-light bookkeeping and retry timing of the sync engine.
enum HueSyncLogic {
    /// Hue recommends at most about 10 light commands per second; one batch per 0.3 s, latest values only.
    static let minimumSendInterval: TimeInterval = 0.3
    /// Lights that rejected a value (usually switched off) are re-checked this often.
    static let catchUpInterval: TimeInterval = 30
    /// First retry delay after the light list fails to load; doubles up to `maximumLightsRetryDelay`.
    static let initialLightsRetryDelay: TimeInterval = 2
    static let maximumLightsRetryDelay: TimeInterval = 60
    /// How long the link button may take to be pressed, and how often pairing is attempted.
    static let pairingWindow: TimeInterval = 30
    static let pairingAttemptInterval: TimeInterval = 1
    /// Hue `transitiontime` in 100 ms units.
    static let transitionTime = 3

    /// How long to wait before the next batch may be sent.
    static func sendDelay(lastSentAt: Date, now: Date, minimumInterval: TimeInterval = minimumSendInterval) -> TimeInterval {
        max(0, minimumInterval - now.timeIntervalSince(lastSentAt))
    }

    /// The next light-list retry delay after `current` was used: doubles, at most 60 s.
    static func nextLightsRetryDelay(after current: TimeInterval) -> TimeInterval {
        min(current * 2, maximumLightsRetryDelay)
    }

    /// Bonjour wait: 15 s when no bridge was ever found (the first run waits for local network permission), else 5 s.
    static func discoveryTimeout(hasKnownHost: Bool) -> TimeInterval {
        hasKnownHost ? 5 : 15
    }

    /// Whole seconds left before the pairing deadline, rounded up.
    static func pairingSecondsLeft(deadline: Date, now: Date) -> Int {
        Int(deadline.timeIntervalSince(now).rounded(.up))
    }

    /// What a light still needs: an item is sent when it is enabled, differs from the confirmed value and is
    /// not the value this light just rejected.
    static func pending(desired: HueLightState, confirmed: HueLightState?, rejected: HueLightState?,
                        syncsColor: Bool, supportsColorTemperature: Bool, syncsBrightness: Bool) -> HueLightState {
        let done = confirmed ?? HueLightState()
        let refused = rejected ?? HueLightState()
        var state = HueLightState()
        if syncsColor, supportsColorTemperature, let kelvin = desired.kelvin, kelvin != done.kelvin, kelvin != refused.kelvin {
            state.kelvin = kelvin
        }
        if syncsBrightness, let brightness = desired.brightness, brightness != done.brightness,
           brightness != refused.brightness {
            state.brightness = brightness
        }
        return state
    }

    /// Folds one PUT result into a light's confirmed and rejected values. Returns nil for `rejected` when empty.
    static func record(sent state: HueLightState, accepted: Set<String>, confirmed: HueLightState?,
                       rejected: HueLightState?) -> (confirmed: HueLightState, rejected: HueLightState?) {
        var done = confirmed ?? HueLightState()
        var refused = rejected ?? HueLightState()
        if let kelvin = state.kelvin {
            if accepted.contains("ct") { done.kelvin = kelvin } else { refused.kelvin = kelvin }
        }
        if let brightness = state.brightness {
            if accepted.contains("bri") { done.brightness = brightness } else { refused.brightness = brightness }
        }
        return (done, refused == HueLightState() ? nil : refused)
    }
}

/// Builds requests for and parses responses from the Hue bridge local API (v1).
enum HueAPI {
    /// `devicetype` sent when pairing (kept from the reference app).
    static let deviceType = "iscreen_menu#mac"
    /// Per-request timeout.
    static let timeout: TimeInterval = 5

    /// `https://<host>/api<path>` with an optional JSON body; nil when the URL is invalid.
    static func makeRequest(host: String, method: String, path: String, body: [String: Any]? = nil) -> URLRequest? {
        guard let url = URL(string: "https://\(host)/api\(path)") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        if let body { request.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        return request
    }

    /// Path and body of the pairing request (POST).
    static func pairingCall() -> (method: String, path: String, body: [String: Any]) {
        ("POST", "", ["devicetype": deviceType])
    }

    /// Path of the light list (GET).
    static func lightsPath(username: String) -> String { "/\(username)/lights" }

    /// Path of the group list (GET), used for rooms.
    static func groupsPath(username: String) -> String { "/\(username)/groups" }

    /// Path of one light's state (PUT).
    static func statePath(username: String, lightID: String) -> String { "/\(username)/lights/\(lightID)/state" }

    /// The PUT body for one light: transition, `ct` (only if the light supports it) and `bri`.
    static func stateBody(for state: HueLightState, miredRange: ClosedRange<Int>?, brightnessScale: Double) -> [String: Any] {
        var body: [String: Any] = ["transitiontime": HueSyncLogic.transitionTime]
        if let kelvin = state.kelvin, let range = miredRange {
            body["ct"] = HueConversion.mired(forKelvin: kelvin, in: range)
        }
        // Scale first, then map onto the Hue range 1–254.
        if let brightness = state.brightness {
            body["bri"] = HueConversion.bri(forPercent: HueConversion.hueBrightnessPercent(forLamp: brightness, scale: brightnessScale))
        }
        return body
    }

    /// Decodes a response body; nil when empty or not JSON.
    static func parseJSON(_ data: Data?) -> Any? {
        data.flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    /// The app key from a pairing response, or nil (error 101 = link button not pressed yet).
    static func pairingUsername(in json: Any?) -> String? {
        let result = (json as? [[String: Any]])?.first
        return (result?["success"] as? [String: Any])?["username"] as? String
    }

    /// Lights that can be synced (dimmable, colour temperature optional), sorted by name; nil when the
    /// response is not a light list. On/off-only devices such as plugs are left out.
    static func lights(in json: Any?) -> [HueLight]? {
        guard let all = json as? [String: [String: Any]] else { return nil }
        return all.compactMap { id, info in
            guard let name = info["name"] as? String, let state = info["state"] as? [String: Any],
                  state["bri"] != nil else { return nil }
            let control = (info["capabilities"] as? [String: Any])?["control"] as? [String: Any]
            let ct = control?["ct"] as? [String: Int]
            let mired = ct.flatMap { ct in ct["min"].flatMap { min in ct["max"].map { min...$0 } } }
            return HueLight(id: id, name: name, mired: mired,
                            isOn: state["on"] as? Bool ?? false,
                            isReachable: state["reachable"] as? Bool ?? true,
                            currentMired: mired == nil ? nil : state["ct"] as? Int,
                            currentBrightness: state["bri"] as? Int)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Rooms from a group list, sorted by name; nil when the response is not a group list.
    static func rooms(in json: Any?) -> [HueRoom]? {
        guard let groups = json as? [String: [String: Any]] else { return nil }
        return groups.values.compactMap { info in
            guard info["type"] as? String == "Room", let name = info["name"] as? String,
                  let ids = info["lights"] as? [String] else { return nil }
            return HueRoom(name: name, lightIDs: ids)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Names of the fields a PUT set successfully (e.g. "ct", "bri"); the bridge answers per field.
    static func acceptedFields(in json: Any?) -> Set<String> {
        let entries = (json as? [[String: Any]]) ?? []
        return Set(entries.compactMap { entry in
            (entry["success"] as? [String: Any])?.keys.first?.split(separator: "/").last.map(String.init)
        })
    }

    /// True for "unauthorized user" (error type 1): the app key was revoked in the Hue app.
    static func isUnauthorized(_ json: Any?) -> Bool {
        guard let errors = json as? [[String: Any]] else { return false }
        return errors.contains { ($0["error"] as? [String: Any])?["type"] as? Int == 1 }
    }

    /// A bridge address is unusable when it is loopback (a proxy rewrote it).
    static func isUsableAddress(_ address: String) -> Bool {
        !address.hasPrefix("127.")
    }

    /// Drops an interface suffix such as "%en0" from a resolved address.
    static func strippingZone(_ address: String) -> String {
        guard let percent = address.firstIndex(of: "%") else { return address }
        return String(address[..<percent])
    }

    /// Groups lights by Hue room in room order; lights in no room go last under "Lights" (when there are no
    /// rooms) or "Other". Empty rooms are dropped.
    static func sections(lights: [HueLight], rooms: [HueRoom]) -> [(name: String, lights: [HueLight])] {
        let lightsByID = Dictionary(lights.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var sections: [(name: String, lights: [HueLight])] = rooms.map { room in
            (room.name, room.lightIDs.compactMap { lightsByID[$0] })
        }.filter { !$0.1.isEmpty }
        let grouped = Set(sections.flatMap { $0.lights.map(\.id) })
        let others = lights.filter { !grouped.contains($0.id) }
        if !others.isEmpty { sections.append((sections.isEmpty ? "Lights" : "Other", others)) }
        return sections
    }
}

/// Whether to trust the bridge's TLS certificate.
enum HueTrustPolicy {
    enum Decision: Equatable {
        /// Not the bridge's host: let the system decide.
        case useDefault
        case accept
        case reject
    }

    /// The certificate common name is the bridge ID. With no bridge ID known yet, the first common name seen
    /// is learnt (`learnedBridgeID`) and must match from then on.
    static func evaluate(challengeHost: String, commonName: String?, pinnedHost: String?,
                         pinnedBridgeID: String?) -> (decision: Decision, learnedBridgeID: String?) {
        guard let pinnedHost, pinnedHost == challengeHost else { return (.useDefault, nil) }
        let name = commonName?.uppercased()
        var bridgeID = pinnedBridgeID
        var learned: String?
        if bridgeID == nil, let name {
            bridgeID = name
            learned = name
        }
        guard let name, name == bridgeID else { return (.reject, learned) }
        return (.accept, learned)
    }
}

// MARK: - Dependencies

/// Persistent settings. `UserDefaults` conforms.
protocol HueKeyValueStore: AnyObject {
    func string(forKey key: String) -> String?
    func stringArray(forKey key: String) -> [String]?
    func object(forKey key: String) -> Any?
    func bool(forKey key: String) -> Bool
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
}

extension UserDefaults: HueKeyValueStore {}

/// Time source and delayed main-thread work, so tests can control throttling and retries.
@MainActor
protocol HueClock: AnyObject {
    func now() -> Date
    /// Runs `body` on the main thread after `delay` seconds.
    func schedule(after delay: TimeInterval, _ body: @escaping @MainActor () -> Void)
}

/// The real clock: `Date()` and common-mode run-loop timers (`MainThread.run(after:)`).
@MainActor
final class HueSystemClock: HueClock {
    func now() -> Date { Date() }

    func schedule(after delay: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        MainThread.run(after: delay, body)
    }
}

/// Sends one HTTP request to the bridge. `completion` runs on the main thread with the body (empty when
/// there is none) or the transport error.
protocol HueTransport: AnyObject {
    func send(_ request: URLRequest, completion: @escaping @MainActor (Result<Data, Error>) -> Void)
}

/// Finds Hue bridges on the local network. All callbacks run on the main thread.
@MainActor
protocol HueBridgeDiscovery: AnyObject {
    /// Starts looking. For each bridge seen once, `shouldResolve(advertisedBridgeID)` decides whether to
    /// resolve it; each resolved address is passed to `onResolved` (address without interface suffix, the
    /// advertised bridge ID upper-cased). `onAccessChange(true)` reports that local network access is denied.
    func start(shouldResolve: @escaping @MainActor (_ advertisedBridgeID: String?) -> Bool,
               onResolved: @escaping @MainActor (_ address: String, _ advertisedBridgeID: String?) -> Void,
               onAccessChange: @escaping @MainActor (_ denied: Bool) -> Void)
    /// Stops browsing and every pending resolution; no callbacks arrive afterwards.
    func stop()
}

/// The pinned bridge host and bridge ID, readable from the URLSession delegate queue.
final class HueBridgeTrust: @unchecked Sendable {
    private let lock = NSLock()
    private var storedHost: String?
    private var storedBridgeID: String?
    /// Called (on the delegate queue) when the bridge ID is learnt from a certificate.
    var onLearnBridgeID: (@Sendable (String) -> Void)?

    init(host: String?, bridgeID: String?) {
        storedHost = host
        storedBridgeID = bridgeID
    }

    var host: String? {
        get { lock.withLock { storedHost } }
        set { lock.withLock { storedHost = newValue } }
    }

    var bridgeID: String? {
        get { lock.withLock { storedBridgeID } }
        set { lock.withLock { storedBridgeID = newValue } }
    }

    /// Applies `HueTrustPolicy` atomically and remembers a learnt bridge ID.
    func evaluate(challengeHost: String, commonName: String?) -> HueTrustPolicy.Decision {
        let (decision, learned) = lock.withLock { () -> (HueTrustPolicy.Decision, String?) in
            let result = HueTrustPolicy.evaluate(challengeHost: challengeHost, commonName: commonName,
                                                 pinnedHost: storedHost, pinnedBridgeID: storedBridgeID)
            if let learned = result.learnedBridgeID { storedBridgeID = learned }
            return result
        }
        if let learned { onLearnBridgeID?(learned) }
        return decision
    }
}

/// The real transport: an ephemeral URLSession with proxies off, delegate work on a private serial queue,
/// certificate pinned to the bridge ID, results delivered with `MainThread.run`.
final class HueURLSessionTransport: NSObject, HueTransport, URLSessionDelegate, @unchecked Sendable {
    private let trust: HueBridgeTrust
    private var session: URLSession!

    init(trust: HueBridgeTrust) {
        self.trust = trust
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: false,
            kCFNetworkProxiesHTTPSEnable as String: false,
            "SOCKSEnable": false
        ]
        let queue = OperationQueue()
        queue.name = "DeskHub.HueTransport"
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    func send(_ request: URLRequest, completion: @escaping @MainActor (Result<Data, Error>) -> Void) {
        session.dataTask(with: request) { data, _, error in
            let result: Result<Data, Error> = error.map { .failure($0) } ?? .success(data ?? Data())
            MainThread.run { completion(result) }
        }.resume()
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust,
              let certificate = (SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate])?.first else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        var commonName: CFString?
        SecCertificateCopyCommonName(certificate, &commonName)
        switch trust.evaluate(challengeHost: challenge.protectionSpace.host, commonName: commonName as String?) {
        case .useDefault:
            completionHandler(.performDefaultHandling, nil)
        case .reject:
            Log.write("hue: bridge certificate does not match the paired bridge, connection refused")
            completionHandler(.cancelAuthenticationChallenge, nil)
        case .accept:
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
        }
    }
}

/// The real discovery: Bonjour browse for `_hue._tcp`, resolved to a LAN IPv4 address with proxies off.
/// Network callbacks run on a private queue and hop to the main thread with `MainThread.run`.
@MainActor
final class HueBonjourDiscovery: HueBridgeDiscovery {
    private let queue = DispatchQueue(label: "DeskHub.HueDiscovery")
    private var browser: NWBrowser?
    private var resolvers: [NWConnection] = []
    private var tried = Set<NWEndpoint>()
    /// Bumped by every start and stop; late callbacks from an older run are dropped.
    private var run = 0

    func start(shouldResolve: @escaping @MainActor (_ advertisedBridgeID: String?) -> Bool,
               onResolved: @escaping @MainActor (_ address: String, _ advertisedBridgeID: String?) -> Void,
               onAccessChange: @escaping @MainActor (_ denied: Bool) -> Void) {
        stop()
        let run = self.run
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_hue._tcp", domain: nil), using: .tcp)
        self.browser = browser
        browser.stateUpdateHandler = { [weak self] state in
            // Without local network permission the browser waits with a PolicyDenied error.
            let denied: Bool
            switch state {
            case let .waiting(error):
                guard case let .dns(code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) else { return }
                denied = true
            case .ready:
                // The user allowed local network access afterwards.
                denied = false
            default:
                return
            }
            MainThread.run {
                guard let self, self.run == run else { return }
                onAccessChange(denied)
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found: [(NWEndpoint, String?)] = results.map { result in
                var advertisedID: String?
                if case let .bonjour(txt) = result.metadata { advertisedID = txt["bridgeid"]?.uppercased() }
                return (result.endpoint, advertisedID)
            }
            MainThread.run {
                guard let self, self.run == run else { return }
                for (endpoint, advertisedID) in found where !self.tried.contains(endpoint) {
                    self.tried.insert(endpoint)
                    guard shouldResolve(advertisedID) else { continue }
                    self.resolve(endpoint, advertisedID: advertisedID, run: run, onResolved: onResolved)
                }
            }
        }
        browser.start(queue: queue)
    }

    func stop() {
        run += 1
        browser?.cancel()
        browser = nil
        resolvers.forEach { $0.cancel() }
        resolvers = []
        tried = []
    }

    private func resolve(_ endpoint: NWEndpoint, advertisedID: String?, run: Int,
                         onResolved: @escaping @MainActor (String, String?) -> Void) {
        let parameters = NWParameters.tcp
        parameters.preferNoProxies = true
        // IPv4 only: IPv6 often resolves to a link-local address that cannot be used without its interface.
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let connection = NWConnection(to: endpoint, using: parameters)
        resolvers.append(connection)
        connection.stateUpdateHandler = { [weak self] state in
            guard case .ready = state else { return }
            defer { connection.cancel() }
            guard case let .hostPort(host, _) = connection.currentPath?.remoteEndpoint else { return }
            let address = HueAPI.strippingZone("\(host)")
            MainThread.run {
                guard let self, self.run == run else { return }
                onResolved(address, advertisedID)
            }
        }
        connection.start(queue: queue)
    }
}

// MARK: - Engine

/// The Hue bridge client and sync engine: finds the bridge, pairs, lists lights and pushes the lamp's colour
/// temperature and brightness to the selected lights, throttled and confirmed per light. Main thread only.
@MainActor
final class HueSyncEngine {
    private(set) var lights: [HueLight] = []
    private(set) var rooms: [HueRoom] = []
    private(set) var selectedLightIDs: Set<String>
    /// Master switch: when off the selection is kept but nothing is sent.
    private(set) var isEnabled: Bool
    private(set) var status = HueStatus.idle { didSet { onChange?() } }
    /// Sync options: colour temperature on by default, brightness off.
    private(set) var syncsColor: Bool
    private(set) var syncsBrightness: Bool
    /// Hue brightness relative to the lamp's (0.25–3): room lights need different levels than a desk lamp.
    private(set) var brightnessScale: Double
    /// Called when the status, bridge address or light / room list changes. Selection and option changes made
    /// through the engine's own setters do not call it.
    var onChange: (() -> Void)?

    private let store: HueKeyValueStore
    private let clock: HueClock
    private let discovery: HueBridgeDiscovery
    private let transport: HueTransport
    private let trust: HueBridgeTrust
    private var username: String?

    // Discovery: every run bumps the generation; late results after a timeout or finish are ignored.
    private var isDiscovering = false
    private var discoveryGeneration = 0
    private var discoveryCallbacks: [() -> Void] = []
    /// Browsing was refused by the system (no local network permission).
    private var isLocalNetworkDenied = false

    // Pairing: every start or cancel bumps the generation, which ends an older retry chain.
    private var pairingGeneration = 0
    private var pairingDeadline: Date?

    // Sending: `desired` is the latest target; `confirmed` and `failed` hold, per light, what the bridge
    // accepted or rejected. An item is sent when it differs from `desired` and was not just rejected.
    private var desired = HueLightState()
    private var confirmed: [String: HueLightState] = [:]
    private var failed: [String: HueLightState] = [:]
    private var isSending = false
    /// Bumped when `confirmed` is reset, so a batch in flight does not write back stale results.
    private var confirmedEpoch = 0
    private var lastSentAt = Date.distantPast
    private var isSendScheduled = false
    /// While some light rejects values (usually off), the light list is refreshed to catch up when it is back.
    private var isCatchUpScheduled = false

    // At launch the network or local network permission may not be ready: retry loading the light list after
    // 2, 4, 8 … (at most 60) seconds until it works.
    private var isLoadingLights = false
    private var hasLoadedLights = false
    private var lightsRetryDelay = HueSyncLogic.initialLightsRetryDelay
    private var isLightsRetryScheduled = false

    /// Bridge LAN address, if known.
    private(set) var host: String? {
        get { trust.host }
        set { trust.host = newValue }
    }

    /// Bridge ID (certificate common name), if known.
    private(set) var bridgeID: String? {
        get { trust.bridgeID }
        set { trust.bridgeID = newValue }
    }

    var isPaired: Bool { username != nil }

    /// Selected lights that still exist on the bridge.
    var syncingLightCount: Int { selectedLights.count }

    /// True while pairing is waiting for the link button.
    var isPairingInProgress: Bool {
        if case .pairing = status { return true }
        return false
    }

    /// Loads the settings and, when paired, starts loading the light list. Each nil dependency gets its real
    /// implementation: `HueSystemClock`, `HueBonjourDiscovery`, and `HueURLSessionTransport` pinned to this
    /// engine's bridge.
    init(store: HueKeyValueStore = UserDefaults.standard,
         clock: HueClock? = nil,
         discovery: HueBridgeDiscovery? = nil,
         transport: HueTransport? = nil) {
        self.store = store
        self.clock = clock ?? HueSystemClock()
        self.discovery = discovery ?? HueBonjourDiscovery()
        username = store.string(forKey: HueDefaultsKey.username)
        let host = store.string(forKey: HueDefaultsKey.bridgeHost).flatMap { HueAPI.isUsableAddress($0) ? $0 : nil }
        let trust = HueBridgeTrust(host: host, bridgeID: store.string(forKey: HueDefaultsKey.bridgeID))
        self.trust = trust
        self.transport = transport ?? HueURLSessionTransport(trust: trust)
        selectedLightIDs = Set(store.stringArray(forKey: HueDefaultsKey.lightIDs) ?? [])
        isEnabled = store.object(forKey: HueDefaultsKey.syncEnabled) as? Bool ?? true
        syncsColor = store.object(forKey: HueDefaultsKey.syncColor) as? Bool ?? true
        syncsBrightness = store.bool(forKey: HueDefaultsKey.syncBrightness)
        brightnessScale = store.object(forKey: HueDefaultsKey.brightnessScale) as? Double ?? 1
        trust.onLearnBridgeID = { [weak self] bridgeID in
            MainThread.run { self?.store.set(bridgeID, forKey: HueDefaultsKey.bridgeID) }
        }
        if isPaired { refreshLights() }
    }

    // MARK: Settings

    /// Selects or deselects a light. A newly selected light is sent the current state.
    func setLight(_ id: String, selected: Bool) {
        if selected { selectedLightIDs.insert(id) } else { selectedLightIDs.remove(id) }
        store.set(Array(selectedLightIDs), forKey: HueDefaultsKey.lightIDs)
        if !selected { failed[id] = nil }
        if selected {
            confirmed[id] = nil
            failed[id] = nil
            confirmedEpoch += 1
            scheduleSend()
        }
    }

    /// Resends the given items to every light and voids the results of a batch in flight.
    private func resetConfirmed(kelvin: Bool, brightness: Bool) {
        for id in confirmed.keys {
            if kelvin { confirmed[id]?.kelvin = nil }
            if brightness { confirmed[id]?.brightness = nil }
        }
        failed = [:]
        confirmedEpoch += 1
        scheduleSend()
    }

    func setSyncsColor(_ enabled: Bool) {
        syncsColor = enabled
        store.set(enabled, forKey: HueDefaultsKey.syncColor)
        resetConfirmed(kelvin: true, brightness: false)
    }

    /// Sets the Hue level, clamped to 0.25–3.
    func setBrightnessScale(_ scale: Double) {
        brightnessScale = HueConversion.clampedScale(scale)
        store.set(brightnessScale, forKey: HueDefaultsKey.brightnessScale)
        resetConfirmed(kelvin: false, brightness: true)
    }

    /// The Hue brightness percent for a lamp brightness (1–100 %) at the current Hue level.
    func hueBrightness(forLamp percent: Int) -> Int {
        HueConversion.hueBrightnessPercent(forLamp: percent, scale: brightnessScale)
    }

    func setSyncsBrightness(_ enabled: Bool) {
        syncsBrightness = enabled
        store.set(enabled, forKey: HueDefaultsKey.syncBrightness)
        resetConfirmed(kelvin: false, brightness: true)
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        store.set(enabled, forKey: HueDefaultsKey.syncEnabled)
        if enabled { resetConfirmed(kelvin: true, brightness: true) }
        Log.write(enabled ? "hue: sync on" : "hue: sync off")
    }

    /// Unpairs and forgets the bridge (address and certificate ID) so another bridge can be paired.
    func unpair() {
        forgetPairing()
        host = nil
        bridgeID = nil
        selectedLightIDs = []
        [HueDefaultsKey.bridgeHost, HueDefaultsKey.bridgeID, HueDefaultsKey.lightIDs].forEach(store.removeObject(forKey:))
        Log.write("hue: bridge unpaired")
        status = .idle
    }

    private func forgetPairing() {
        username = nil
        lights = []
        rooms = []
        confirmed = [:]
        failed = [:]
        confirmedEpoch += 1
        hasLoadedLights = false
        store.removeObject(forKey: HueDefaultsKey.username)
    }

    // MARK: Pairing

    /// Once a bridge is known, tries to register once a second for 30 seconds while the user presses the link
    /// button. The countdown starts only after the bridge is found, so a first-run local network prompt does
    /// not eat into it.
    func pair() {
        pairingGeneration += 1
        let generation = pairingGeneration
        let start = { [weak self] in
            guard let self, generation == self.pairingGeneration else { return }
            guard self.host != nil else { return }
            self.pairingDeadline = self.clock.now().addingTimeInterval(HueSyncLogic.pairingWindow)
            self.status = .pairing(secondsLeft: Int(HueSyncLogic.pairingWindow))
            self.attemptPairing(generation: generation)
        }
        if host == nil { discover(completion: start) } else { start() }
    }

    func cancelPairing() {
        pairingGeneration += 1
        pairingDeadline = nil
        status = .idle
    }

    private func attemptPairing(generation: Int) {
        guard generation == pairingGeneration, let deadline = pairingDeadline else { return }
        let call = HueAPI.pairingCall()
        request(call.method, call.path, body: call.body) { [weak self] json in
            guard let self, generation == self.pairingGeneration else { return }
            if let username = HueAPI.pairingUsername(in: json) {
                self.pairingDeadline = nil
                self.username = username
                self.store.set(username, forKey: HueDefaultsKey.username)
                Log.write("hue: paired with the bridge")
                self.status = .idle
                self.refreshLights()
                return
            }
            let secondsLeft = HueSyncLogic.pairingSecondsLeft(deadline: deadline, now: self.clock.now())
            guard secondsLeft > 0 else {
                self.pairingDeadline = nil
                self.status = json == nil
                    ? .failed("Couldn’t reach the Hue Bridge.")
                    : .failed("The bridge button wasn’t pressed in time.")
                return
            }
            // Error 101: the link button has not been pressed yet.
            self.status = .pairing(secondsLeft: secondsLeft)
            self.clock.schedule(after: HueSyncLogic.pairingAttemptInterval) { [weak self] in
                self?.attemptPairing(generation: generation)
            }
        }
    }

    // MARK: Lights and rooms

    /// Reloads the light list and rooms (rediscovering the bridge first when its address is unknown).
    func refreshLights() {
        guard let username, !isLoadingLights else { return }
        guard host != nil else {
            isLoadingLights = true
            discover(quietly: true) { [weak self] in
                guard let self else { return }
                self.isLoadingLights = false
                if self.host != nil { self.refreshLights() } else { self.retryLightsLater() }
            }
            return
        }
        isLoadingLights = true
        request("GET", HueAPI.lightsPath(username: username)) { [weak self] json in
            guard let self else { return }
            self.isLoadingLights = false
            guard let lights = HueAPI.lights(in: json) else {
                self.retryLightsLater()
                return
            }
            self.lightsRetryDelay = HueSyncLogic.initialLightsRetryDelay
            self.hasLoadedLights = true
            // The catch-up poll refreshes every 30 s: an unchanged list is neither logged nor redrawn.
            if lights != self.lights {
                self.lights = lights
                Log.write("hue: bridge has \(lights.count) syncable lights")
                self.onChange?()
            }
            // Lights back on lose their rejection record and are resent; lights still off keep it and wait for
            // the next round. Deselected or deleted lights are no longer waited for.
            let waitingIDs = Set(lights.filter { !($0.isOn && $0.isReachable) }.map(\.id)).intersection(self.selectedLightIDs)
            self.failed = self.failed.filter { waitingIDs.contains($0.key) }
            if !self.failed.isEmpty { self.scheduleCatchUp() }
            self.scheduleSend()
        }
        // Lights are shown grouped by Hue app room.
        request("GET", HueAPI.groupsPath(username: username)) { [weak self] json in
            guard let self, let rooms = HueAPI.rooms(in: json) else { return }
            if rooms != self.rooms {
                self.rooms = rooms
                self.onChange?()
            }
        }
    }

    private func retryLightsLater() {
        guard isPaired, !isLightsRetryScheduled else { return }
        isLightsRetryScheduled = true
        let delay = lightsRetryDelay
        lightsRetryDelay = HueSyncLogic.nextLightsRetryDelay(after: lightsRetryDelay)
        Log.write("hue: light list failed to load, retrying in \(Int(delay)) s")
        clock.schedule(after: delay) { [weak self] in
            self?.isLightsRetryScheduled = false
            self?.refreshLights()
        }
    }

    // MARK: Sync

    /// Sends the lamp's current colour temperature and brightness to the selected lights (on enabling sync,
    /// selecting a light or changing an option).
    func syncLampState(kelvin: Int?, brightness: Int?) {
        if let kelvin { sync(kelvin: kelvin) }
        if let brightness { sync(brightness: brightness) }
    }

    /// Sends a colour temperature to the selected lights. Readings outside 2700–6500 K (e.g. 0) are ignored.
    func sync(kelvin: Int) {
        guard HueConversion.lampKelvinRange.contains(kelvin) else { return }
        desired.kelvin = kelvin
        targetChanged()
    }

    /// Sends the lamp's brightness (1–100 %) to the selected lights.
    func sync(brightness: Int) {
        guard HueConversion.lampBrightnessRange.contains(brightness) else { return }
        desired.brightness = brightness
        targetChanged()
    }

    private func targetChanged() {
        failed = [:]
        // Load the light list only if it never loaded and is not loading or waiting to retry.
        if isPaired, isEnabled, !hasLoadedLights, !isLoadingLights, !isLightsRetryScheduled { refreshLights() }
        scheduleSend()
    }

    private func pending(for light: HueLight) -> HueLightState {
        HueSyncLogic.pending(desired: desired, confirmed: confirmed[light.id], rejected: failed[light.id],
                             syncsColor: syncsColor, supportsColorTemperature: light.mired != nil,
                             syncsBrightness: syncsBrightness)
    }

    private var selectedLights: [HueLight] { lights.filter { selectedLightIDs.contains($0.id) } }

    private func scheduleSend() {
        guard isPaired, isEnabled, !isSendScheduled, !isSending,
              selectedLights.contains(where: { pending(for: $0) != HueLightState() }) else { return }
        isSendScheduled = true
        let delay = HueSyncLogic.sendDelay(lastSentAt: lastSentAt, now: clock.now())
        clock.schedule(after: delay) { [weak self] in self?.sendPending() }
    }

    private func sendPending() {
        isSendScheduled = false
        guard isPaired, isEnabled, !isSending, let username else { return }
        // Before the light list loads the target is kept; refreshLights sends it once loaded.
        let batch = selectedLights.map { ($0, pending(for: $0)) }.filter { $0.1 != HueLightState() }
        guard !batch.isEmpty else { return }
        lastSentAt = clock.now()
        isSending = true
        let epoch = confirmedEpoch
        var remaining = batch.count
        for (light, state) in batch {
            let body = HueAPI.stateBody(for: state, miredRange: light.mired, brightnessScale: brightnessScale)
            request("PUT", HueAPI.statePath(username: username, lightID: light.id), body: body) { [weak self] json in
                guard let self else { return }
                // Per light and per item: the bridge answers success or error for each field (an off light refuses).
                if epoch == self.confirmedEpoch {
                    let result = HueSyncLogic.record(sent: state, accepted: HueAPI.acceptedFields(in: json),
                                                     confirmed: self.confirmed[light.id], rejected: self.failed[light.id])
                    self.confirmed[light.id] = result.confirmed
                    self.failed[light.id] = result.rejected
                }
                remaining -= 1
                guard remaining == 0 else { return }
                self.isSending = false
                if !self.failed.isEmpty { self.scheduleCatchUp() }
                // New targets that arrived while sending go out after the throttle interval.
                self.scheduleSend()
            }
        }
    }

    /// Lights that refused (usually off) get the light list refreshed after 30 s, until all are in sync.
    private func scheduleCatchUp() {
        guard !isCatchUpScheduled else { return }
        isCatchUpScheduled = true
        clock.schedule(after: HueSyncLogic.catchUpInterval) { [weak self] in
            guard let self else { return }
            self.isCatchUpScheduled = false
            if self.isPaired, self.isEnabled, !self.failed.isEmpty { self.refreshLights() }
        }
    }

    // MARK: Network

    /// On a connection error, rediscovers the bridge quietly (its DHCP address may have changed) and retries
    /// once. "Unauthorized user" means the key was revoked in the Hue app: back to unpaired.
    private func request(_ method: String, _ path: String, body: [String: Any]? = nil, retry: Bool = true,
                         completion: @escaping (Any?) -> Void) {
        guard let host, let urlRequest = HueAPI.makeRequest(host: host, method: method, path: path, body: body) else {
            completion(nil)
            return
        }
        transport.send(urlRequest) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .failure(error):
                Log.write("hue: request failed: \(error.localizedDescription)")
                guard retry else { return completion(nil) }
                self.discover(quietly: true) { [weak self] in
                    guard let self, self.host != nil else { return completion(nil) }
                    self.request(method, path, body: body, retry: false, completion: completion)
                }
            case let .success(data):
                let json = HueAPI.parseJSON(data)
                if self.isPaired, HueAPI.isUnauthorized(json) {
                    Log.write("hue: bridge refused the app key, pairing needed")
                    self.forgetPairing()
                    self.status = .failed("The Hue Bridge no longer accepts this Mac. Pair again.")
                    return completion(nil)
                }
                completion(json)
            }
        }
    }

    /// Finds the bridge over Bonjour and resolves it to a LAN IPv4 address. Waits 15 s if no bridge was ever
    /// found, else 5 s. `quietly` is for background retries and leaves the status alone. When paired, only a
    /// bridge with the same bridge ID is accepted. `completion` runs when this (or the running) search ends.
    func discover(quietly: Bool = false, completion: (() -> Void)? = nil) {
        if let completion { discoveryCallbacks.append(completion) }
        guard !isDiscovering else { return }
        isDiscovering = true
        discoveryGeneration += 1
        let generation = discoveryGeneration
        isLocalNetworkDenied = false
        if !quietly, !isPairingInProgress { status = .searching }
        discovery.start(shouldResolve: { [weak self] advertisedID in
            guard let self, generation == self.discoveryGeneration else { return false }
            if self.isPaired, let bridgeID = self.bridgeID, let advertisedID, advertisedID != bridgeID { return false }
            return true
        }, onResolved: { [weak self] address, advertisedID in
            guard let self, generation == self.discoveryGeneration else { return }
            self.bridgeResolved(address: address, advertisedID: advertisedID)
        }, onAccessChange: { [weak self] denied in
            self?.isLocalNetworkDenied = denied
        })
        let timeout = HueSyncLogic.discoveryTimeout(hasKnownHost: store.string(forKey: HueDefaultsKey.bridgeHost) != nil)
        clock.schedule(after: timeout) { [weak self] in
            guard let self, generation == self.discoveryGeneration else { return }
            self.finishDiscovery()
        }
    }

    private func bridgeResolved(address: String, advertisedID: String?) {
        guard HueAPI.isUsableAddress(address) else {
            Log.write("hue: bridge resolved to loopback address \(address), ignored")
            return
        }
        host = address
        store.set(address, forKey: HueDefaultsKey.bridgeHost)
        if let advertisedID, bridgeID != advertisedID {
            bridgeID = advertisedID
            store.set(advertisedID, forKey: HueDefaultsKey.bridgeID)
        }
        Log.write("hue: found bridge at \(address)")
        finishDiscovery()
    }

    private func finishDiscovery() {
        guard isDiscovering else { return }
        // End this search: stop browsing and resolving; later results are dropped by generation.
        discoveryGeneration += 1
        discovery.stop()
        isDiscovering = false
        if case .searching = status {
            if host != nil {
                status = .idle
            } else if isLocalNetworkDenied {
                status = .failed("Local network access is off. Turn on DeskHub in System Settings › Privacy & Security › Local Network.")
            } else {
                status = .notFound
            }
        }
        let callbacks = discoveryCallbacks
        discoveryCallbacks = []
        callbacks.forEach { $0() }
        onChange?()
    }
}

// MARK: - View model

/// The Hue settings facade for SwiftUI. Holds only UI-facing state, mirrored from `HueSyncEngine`, and
/// forwards every action to it. Create one at app launch (a paired bridge starts loading its lights).
@MainActor
@Observable
final class HueViewModel {
    /// Where the bridge setup stands.
    enum BridgeState: Equatable {
        /// Looking for a bridge on the local network.
        case searching
        /// No bridge known (none found yet, or the last search found none).
        case notFound
        /// A bridge was found at `address` but this Mac is not paired: offer Pair.
        case needsPairing(address: String)
        /// Pairing: waiting for the link button, `secondsLeft` of 30.
        case pairing(secondsLeft: Int)
        /// Paired. `address` is nil while the bridge's address is unknown (not reachable).
        case paired(address: String?)
    }

    /// One light row.
    struct Light: Identifiable, Equatable {
        /// The bridge's light ID (stable).
        let id: String
        let name: String
        /// False for dimmable white lights, which only follow brightness.
        let supportsColorTemperature: Bool
        let isOn: Bool
        let isReachable: Bool
        /// Current colour temperature in Kelvin, if the light has one.
        let currentKelvin: Int?
        /// Current brightness in percent.
        let currentBrightness: Int?
        /// Selected for sync.
        let isSelected: Bool

        /// "Unreachable", "Off", "4000K" or "60%", as in the reference's rows.
        var stateText: String {
            if !isReachable { return "Unreachable" }
            if !isOn { return "Off" }
            if let currentKelvin { return "\(currentKelvin)K" }
            return "\(currentBrightness ?? 100)%"
        }
    }

    /// Lights of one Hue room ("Lights" or "Other" for lights in no room), in display order.
    struct Section: Identifiable, Equatable {
        /// Position in `sections`.
        let id: Int
        let name: String
        let lights: [Light]
    }

    /// Allowed Hue level range for a slider.
    static let brightnessScaleRange = HueConversion.brightnessScaleRange
    /// Pairing countdown length in seconds.
    static let pairingDuration = Int(HueSyncLogic.pairingWindow)

    /// Paired with a bridge (an app key is stored).
    private(set) var isPaired = false
    /// Setup progress and the bridge's address.
    private(set) var bridgeState = BridgeState.notFound
    /// The bridge's LAN address, if known.
    private(set) var bridgeAddress: String?
    /// The bridge ID (certificate name), if known.
    private(set) var bridgeID: String?
    /// The last error (pairing failed, key revoked, local network access off), until the next action.
    private(set) var errorText: String?
    /// One-line status, as in the reference window header ("Connected · 192.168.1.2", "Searching…").
    private(set) var statusText = ""
    /// Show setup (search / pair) instead of options and lights: not paired, or a search or pairing is running
    /// while not paired.
    private(set) var needsSetup = true
    /// Syncable lights sorted by name.
    private(set) var lights: [Light] = []
    /// `lights` grouped by Hue room.
    private(set) var sections: [Section] = []
    /// Selected lights that still exist on the bridge.
    private(set) var syncingLightCount = 0
    /// "2 of 5 lights syncing".
    var syncingSummary: String { "\(syncingLightCount) of \(lights.count) lights syncing" }

    private var storedEnabled = true
    private var storedSyncsColor = true
    private var storedSyncsBrightness = false
    private var storedBrightnessScale = 1.0
    /// The lamp's last reported values, resent when sync or a light is switched on.
    private var lampKelvin: Int?
    private var lampBrightness: Int?
    @ObservationIgnored private let engine: HueSyncEngine

    init(engine: HueSyncEngine? = nil) {
        self.engine = engine ?? HueSyncEngine()
        self.engine.onChange = { [weak self] in self?.pull() }
        pull()
    }

    // MARK: Options

    /// Master switch, kept while unpaired. Turning it on sends the lamp's current state. The reference's menu
    /// toggle opens the Hue settings instead when `isPaired` is false.
    var isEnabled: Bool {
        get { storedEnabled }
        set {
            engine.setEnabled(newValue)
            if newValue { syncLampState() }
            pull()
        }
    }

    /// Sync is actually running: paired and enabled (the menu toggle's state).
    var isSyncing: Bool { isPaired && storedEnabled }

    /// Hue lights follow the lamp's colour temperature. Default on.
    var syncsColorTemperature: Bool {
        get { storedSyncsColor }
        set {
            engine.setSyncsColor(newValue)
            if newValue { syncLampState() }
            pull()
        }
    }

    /// Hue lights follow the lamp's brightness, scaled by `brightnessScale`. Default off.
    var syncsBrightness: Bool {
        get { storedSyncsBrightness }
        set {
            engine.setSyncsBrightness(newValue)
            if newValue { syncLampState() }
            pull()
        }
    }

    /// "Hue level": Hue brightness = lamp brightness × this, capped at 100 %. 0.25–3, set in 5 % steps.
    var brightnessScale: Double {
        get { storedBrightnessScale }
        set {
            engine.setBrightnessScale(HueConversion.steppedScale(newValue))
            pull()
        }
    }

    /// "Lamp 50% → Hue 75%" for the Hue level slider, using the lamp's last brightness (50 % if unknown).
    var brightnessScaleHint: String {
        let lamp = lampBrightness ?? 50
        return "Lamp \(lamp)% → Hue \(HueConversion.hueBrightnessPercent(forLamp: lamp, scale: storedBrightnessScale))%"
    }

    /// Selects or deselects a light for sync; a newly selected light gets the lamp's current state.
    func setLight(_ id: String, selected: Bool) {
        engine.setLight(id, selected: selected)
        if selected { syncLampState() }
        pull()
    }

    // MARK: Bridge actions

    /// Call when the Hue settings appear: searches for the bridge if none is known, else reloads the lights.
    func settingsDidAppear() {
        if engine.host == nil { engine.discover() } else if engine.isPaired { engine.refreshLights() }
        pull()
    }

    /// Call when the Hue settings close: cancels a pairing in progress.
    func settingsDidDisappear() {
        if engine.isPairingInProgress { engine.cancelPairing() }
        pull()
    }

    /// Searches the local network for a bridge (Bonjour, 5–15 s).
    func search() {
        engine.discover()
        pull()
    }

    /// Starts pairing (searching first if needed); the user then has 30 s to press the bridge's link button.
    /// Progress is in `bridgeState` / `pairingText`, failure in `errorText`.
    func pair() {
        engine.pair()
        pull()
    }

    /// Stops a pairing in progress.
    func cancelPairing() {
        engine.cancelPairing()
        pull()
    }

    /// Reloads the light list from the bridge.
    func refreshLights() {
        engine.refreshLights()
        pull()
    }

    /// Unpairs and forgets the bridge and the light selection.
    func forgetBridge() {
        engine.unpair()
        pull()
    }

    /// While pairing: "Press the link button on the Hue Bridge (25 s)"; otherwise nil.
    var pairingText: String? {
        guard case let .pairing(secondsLeft) = bridgeState else { return nil }
        return "Press the link button on the Hue Bridge (\(secondsLeft) s)"
    }

    // MARK: Lamp input

    /// The lamp's brightness changed (percent, 1–100). Main thread. Also call once at launch with the lamp's
    /// current brightness.
    func lampBrightnessChanged(_ percent: Int) {
        lampBrightness = percent
        engine.sync(brightness: percent)
    }

    /// The lamp's colour temperature changed (Kelvin, 2700–6500; other readings are ignored). Main thread.
    /// Also call once at launch with the lamp's current temperature.
    func lampTemperatureChanged(_ kelvin: Int) {
        lampKelvin = kelvin
        engine.sync(kelvin: kelvin)
    }

    private func syncLampState() {
        engine.syncLampState(kelvin: lampKelvin, brightness: lampBrightness)
    }

    // MARK: Mirroring

    private func pull() {
        let paired = engine.isPaired
        let host = engine.host
        let status = engine.status
        update(\.isPaired, paired)
        update(\.bridgeAddress, host)
        update(\.bridgeID, engine.bridgeID)
        update(\.storedEnabled, engine.isEnabled)
        update(\.storedSyncsColor, engine.syncsColor)
        update(\.storedSyncsBrightness, engine.syncsBrightness)
        update(\.storedBrightnessScale, engine.brightnessScale)
        update(\.syncingLightCount, engine.syncingLightCount)

        let state: BridgeState
        switch status {
        case .searching: state = .searching
        case let .pairing(secondsLeft): state = .pairing(secondsLeft: secondsLeft)
        case .notFound: state = paired ? .paired(address: nil) : .notFound
        case .idle, .failed:
            if paired { state = .paired(address: host) } else if let host { state = .needsPairing(address: host) } else { state = .notFound }
        }
        update(\.bridgeState, state)
        if case let .failed(message) = status { update(\.errorText, message) } else { update(\.errorText, nil) }
        update(\.statusText, Self.statusText(status: status, host: host, isPaired: paired, isEnabled: engine.isEnabled))
        let busy: Bool
        switch status {
        case .pairing, .searching: busy = !paired
        default: busy = false
        }
        update(\.needsSetup, !paired || busy)

        let selected = engine.selectedLightIDs
        let row = { (light: HueLight) in
            Light(id: light.id, name: light.name, supportsColorTemperature: light.mired != nil,
                  isOn: light.isOn, isReachable: light.isReachable,
                  currentKelvin: light.currentMired.map(HueConversion.kelvin(forMired:)),
                  currentBrightness: light.currentBrightness.map(HueConversion.percent(forBri:)),
                  isSelected: selected.contains(light.id))
        }
        update(\.lights, engine.lights.map(row))
        let sections = HueAPI.sections(lights: engine.lights, rooms: engine.rooms).enumerated().map { index, section in
            Section(id: index, name: section.name, lights: section.lights.map(row))
        }
        update(\.sections, sections)
    }

    /// Assigns only when the value changed, so observers are not invalidated needlessly.
    private func update<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<HueViewModel, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    /// The reference window's status line.
    static func statusText(status: HueStatus, host: String?, isPaired: Bool, isEnabled: Bool) -> String {
        switch status {
        case .searching: return "Searching for a Hue Bridge…"
        case .notFound: return "No Hue Bridge found"
        case .pairing: return "Waiting for the link button…"
        case let .failed(message): return message
        case .idle:
            guard let host else { return isPaired ? "Hue Bridge not reachable" : "Not paired" }
            guard isPaired else { return "Hue Bridge found at \(host)" }
            return isEnabled ? "Connected · \(host)" : "Sync paused · \(host)"
        }
    }
}
