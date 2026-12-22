import Foundation

/// Picks the bitrate: a step lower while the Bluetooth link is busy, higher again once it has been
/// clear for a while. Counts in samples, as packets of different codecs last differently long.
struct BitrateLadder {
    /// Sound waiting that means the link can't keep up, in seconds.
    private static let busyTime = 0.03
    /// How long a step gets to help before the next one down.
    private static let settleTime = 0.2
    private static let shortestHold = 8.0
    private static let longestHold = 60.0

    let quality: CodecQuality
    var kbps: Int { quality.steps[index] }
    private var index: Int
    private let busy: Int
    private let settle: Int
    private let shortest: Int
    private let longest: Int
    /// Clear time needed before going up; doubled each time that turns out to be too soon.
    private var hold: Int
    private var clear = 0
    private var sinceRaise: Int
    private var sinceDrop: Int
    private var hasRaised = true

    init(_ quality: CodecQuality, sampleRate: Double) {
        self.quality = quality
        index = quality.steps.firstIndex(of: quality.start) ?? 0
        func samples(_ seconds: Double) -> Int { Int((seconds * sampleRate).rounded()) }
        busy = samples(Self.busyTime)
        settle = samples(Self.settleTime)
        shortest = samples(Self.shortestHold)
        longest = samples(Self.longestHold)
        hold = shortest
        sinceRaise = longest
        sinceDrop = settle
    }

    /// Call for each piece of sound with its length and how much of the sound before it is still
    /// waiting to be sent, both in samples.
    mutating func observe(waiting: Int, after length: Int) {
        sinceRaise += length
        sinceDrop += length
        clear = waiting == 0 ? clear + length : 0
        if waiting >= busy, index < quality.steps.count - 1, sinceDrop >= settle || hasRaised {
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
    /// More sound than this is dropped down to `kept`: one gap rather than many, and no growing
    /// delay.
    private let limit: Int
    private let kept: Int

    init(sampleRate: Double) {
        limit = Int((0.3 * sampleRate).rounded())
        kept = Int((0.06 * sampleRate).rounded())
    }

    /// Packets that are of no use without each other, and how much sound they hold.
    private struct Piece {
        var packets: ArraySlice<[UInt8]>
        let samples: Int
    }

    /// The first packet may have been sent in part.
    private var pieces: [Piece] = []
    /// Bytes of the first packet already sent: its rest must go before anything else.
    private var offset = 0
    private var firstHasBegun = false
    /// The sound waiting.
    private(set) var samples = 0

    var isEmpty: Bool { pieces.isEmpty }

    /// Adds packets; returns how many old pieces were dropped for them.
    mutating func append(_ packets: [[UInt8]], samples: Int) -> Int {
        guard !packets.isEmpty else { return 0 }
        pieces.append(Piece(packets: packets[...], samples: samples))
        self.samples += samples
        return self.samples > limit ? drop(keeping: kept) : 0
    }

    /// Drops everything but what has begun.
    mutating func clear() { _ = drop(keeping: 0) }

    private mutating func drop(keeping kept: Int) -> Int {
        let first = firstHasBegun ? 1 : 0
        var dropped = 0
        while samples > kept, pieces.count > first {
            samples -= pieces.remove(at: first).samples
            dropped += 1
        }
        return dropped
    }

    /// Sends until the socket takes no more; `send` returns the bytes it took. Returns the number
    /// of pieces completed.
    mutating func flush(_ send: (ArraySlice<UInt8>) -> Int) -> Int {
        var completed = 0
        while let packet = pieces.first?.packets.first {
            let taken = send(packet[offset...])
            guard taken > 0 else { break }
            firstHasBegun = true
            offset += taken
            guard offset >= packet.count else { break }
            offset = 0
            pieces[0].packets.removeFirst()
            if pieces[0].packets.isEmpty {
                samples -= pieces.removeFirst().samples
                firstHasBegun = false
                completed += 1
            }
        }
        return completed
    }
}
