import Foundation
@testable import DeskHub

/// A login item that remembers the last request; `failure` makes `setEnabled` throw.
@MainActor
final class FakeLoginItemService: LoginItemService {
    struct Failure: Error {}

    var isEnabled = false
    var failure: Failure?
    private(set) var setEnabledCalls: [Bool] = []

    func setEnabled(_ enabled: Bool) throws {
        setEnabledCalls.append(enabled)
        if let failure { throw failure }
        isEnabled = enabled
    }
}
