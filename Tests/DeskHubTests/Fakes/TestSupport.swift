import Foundation
@testable import DeskHub

/// A `Settings` over a uniquely named throwaway `UserDefaults` suite, removed when this object goes away.
/// Test suites keep one as a stored property so it lives exactly as long as the test.
final class TestDefaults {
    let suiteName: String
    let defaults: UserDefaults
    let settings: Settings

    init() {
        suiteName = "DeskHubTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        settings = Settings(defaults: defaults)
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
    }
}

/// A clock the test moves by hand.
final class TestClock {
    var current: Date

    init(_ start: Date = Date(timeIntervalSinceReferenceDate: 1_000_000)) {
        current = start
    }

    func advance(_ seconds: TimeInterval) {
        current += seconds
    }

    var now: () -> Date {
        { [unowned self] in self.current }
    }
}

/// A `RunAfter` that collects delayed closures; the test fires them by hand.
@MainActor
final class DelayedWork {
    struct Item {
        let delay: TimeInterval
        let body: @MainActor () -> Void
    }

    private(set) var items: [Item] = []

    var runAfter: RunAfter {
        { [unowned self] delay, body in self.items.append(Item(delay: delay, body: body)) }
    }

    var delays: [TimeInterval] { items.map(\.delay) }

    /// Runs (and removes) every collected closure with this delay, in order.
    func fire(delay: TimeInterval) {
        let due = items.filter { $0.delay == delay }
        items.removeAll { $0.delay == delay }
        due.forEach { $0.body() }
    }

    /// Runs (and removes) every collected closure, including ones they schedule only on a later call.
    func fireAll() {
        let due = items
        items = []
        due.forEach { $0.body() }
    }
}
