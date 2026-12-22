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

    /// Lets other work go on for a while.
    @MainActor
    static func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// Waits for `condition`, for `seconds` at most, looking again after each `interval`; returns
    /// whether it came true.
    @MainActor
    @discardableResult
    static func wait(_ seconds: Double, every interval: Double = 0.02, until condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            // Cancelled, `pause` returns at once: this would spin.
            if Date() >= deadline || Task.isCancelled { return false }
            await pause(interval)
        }
        return true
    }
}
