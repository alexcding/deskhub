import Foundation

/// Picks the bitrate: a step lower while the Bluetooth link is busy, higher again once it has been
/// clear for a while.
struct BitrateLadder {
    /// Sound waiting that means the link can't keep up, in seconds.
    private static let busy = 0.03
    /// How long a step gets to help before the next one down.
    private static let settle = 0.2
    private static let shortestHold = 8.0
    private static let longestHold = 60.0

    /// In kbps, highest first; not empty.
    let steps: [Int]
    var kbps: Int { steps[index] }
    private var index = 0
    private let busyBlocks: Int
    private let settleBlocks: Int
    private let shortest: Int
    private let longest: Int
    /// Clear blocks needed before going up; doubled each time that turns out to be too soon.
    private var hold: Int
    private var clear = 0
    private var sinceRaise: Int
    private var sinceDrop: Int
    private var hasRaised = true

    init(steps: [Int], blocksPerSecond: Double) {
        self.steps = steps
        func blocks(_ seconds: Double) -> Int { max(1, Int((seconds * blocksPerSecond).rounded())) }
        busyBlocks = blocks(Self.busy)
        settleBlocks = blocks(Self.settle)
        shortest = blocks(Self.shortestHold)
        longest = blocks(Self.longestHold)
        hold = shortest
        sinceRaise = longest
        sinceDrop = settleBlocks
    }

    /// Call once per block with the number of blocks waiting to be sent.
    mutating func observe(waiting: Int) {
        sinceRaise += 1
        sinceDrop += 1
        clear = waiting == 0 ? clear + 1 : 0
        if waiting >= busyBlocks, index < steps.count - 1, sinceDrop >= settleBlocks || hasRaised {
            if hasRaised { hold = sinceRaise < longest ? min(hold * 2, longest) : shortest }
            hasRaised = false
            index += 1
            sinceDrop = 0
            clear = 0
        } else if index > 0, clear >= hold {
            index -= 1
            sinceRaise = 0
            clear = 0
            hasRaised = true
        }
    }
}

/// Packets waiting for the socket, so a busy moment delays the sound instead of cutting it.
struct SendQueue {
    /// More than this is dropped down to `kept`: one gap rather than many, and no growing delay.
    private let limit: Int
    private let kept: Int

    init(blocksPerSecond: Double) {
        limit = max(4, Int((0.16 * blocksPerSecond).rounded()))
        kept = max(2, Int((0.06 * blocksPerSecond).rounded()))
    }

    /// Each frame's packets. The first may have been sent in part.
    private var frames: [ArraySlice<[UInt8]>] = []
    /// Bytes of the first packet already sent: its rest must go before anything else.
    private var offset = 0
    private var firstHasBegun = false

    var count: Int { frames.count }

    /// Adds a frame; returns how many old ones were dropped for it.
    mutating func append(_ packets: [[UInt8]]) -> Int {
        guard !packets.isEmpty else { return 0 }
        frames.append(packets[...])
        return frames.count > limit ? drop(keeping: kept) : 0
    }

    /// Drops everything but a frame that has begun.
    mutating func clear() { _ = drop(keeping: 0) }

    private mutating func drop(keeping kept: Int) -> Int {
        let first = firstHasBegun ? 1 : 0
        let excess = max(frames.count - max(kept, first), 0)
        frames.removeSubrange(first..<(first + excess))
        return excess
    }

    /// Sends until the socket takes no more; `send` returns the bytes it took. Returns the number
    /// of frames completed.
    mutating func flush(_ send: (ArraySlice<UInt8>) -> Int) -> Int {
        var completed = 0
        while let packet = frames.first?.first {
            let taken = send(packet[offset...])
            guard taken > 0 else { break }
            firstHasBegun = true
            offset += taken
            guard offset >= packet.count else { break }
            offset = 0
            frames[0].removeFirst()
            if frames[0].isEmpty {
                frames.removeFirst()
                firstHasBegun = false
                completed += 1
            }
        }
        return completed
    }
}
