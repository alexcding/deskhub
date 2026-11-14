import Foundation

/// Getting work onto the main thread in a way that also works while the menu is open.
///
/// AppKit tracks an open menu in a nested run loop that does not drain the main dispatch queue,
/// so `DispatchQueue.main.async` blocks sit undelivered until the menu closes. Run-loop blocks
/// and timers scheduled in the common modes keep firing, so everything here uses those.
enum MainThread {
    /// Runs `body` on the main thread as soon as possible. Callable from any thread.
    static func run(_ body: @escaping @MainActor () -> Void) {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated(body)
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// Runs `body` on the main thread after a delay. Invalidate the returned timer to cancel.
    @MainActor
    @discardableResult
    static func run(after delay: TimeInterval, _ body: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated(body)
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
