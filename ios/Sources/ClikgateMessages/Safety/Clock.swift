import Foundation

/// Time for limits and timers: it only moves forward and ignores changes to the phone's date. (Dispatch's uptime;
/// the SDK never reads the boot time.)
protocol MsgClock: Sendable {
    /// Nanoseconds on a clock that only moves forward.
    func nowNanos() -> UInt64
}

struct MsgSystemClock: MsgClock {
    func nowNanos() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
}

extension MsgClock {
    func millisecondsSince(_ start: UInt64) -> Double {
        let now = nowNanos()
        return now > start ? Double(now - start) / 1_000_000 : 0
    }
}

/// A time limit on one piece of background work. The work checks it between steps and stops with the given reason
/// once the limit has passed, so a layout or a decode can never run on and on.
struct MsgDeadline: Sendable {
    private let clock: MsgClock
    private let end: UInt64
    /// What to report when the limit passes.
    let reason: MsgSkipReason

    init(milliseconds: Int, reason: MsgSkipReason = .layoutTimeout, clock: MsgClock = MsgSystemClock()) {
        self.clock = clock
        self.reason = reason
        let span = UInt64(max(0, milliseconds)) * 1_000_000
        let start = clock.nowNanos()
        end = start > UInt64.max - span ? UInt64.max : start + span
    }

    private init(clock: MsgClock, end: UInt64, reason: MsgSkipReason) {
        self.clock = clock
        self.end = end
        self.reason = reason
    }

    /// No limit (tests, and work that has its own).
    static let none = MsgDeadline(clock: MsgSystemClock(), end: UInt64.max, reason: .layoutTimeout)

    var isPast: Bool { end != UInt64.max && clock.nowNanos() >= end }

    /// Throws the deadline's reason once the limit has passed.
    func check() throws {
        if isPast { throw reason }
    }

    /// A tighter limit inside this one (the layout inside getting a message ready), reported with its own reason
    /// when it is the one that passes first.
    func within(milliseconds: Int, reason: MsgSkipReason) -> MsgDeadline {
        let own = MsgDeadline(milliseconds: milliseconds, reason: reason, clock: clock)
        return own.end <= end ? own : self
    }

    /// The same limit, reported with another reason (a decode inside a layout budget, for example).
    func reporting(_ reason: MsgSkipReason) -> MsgDeadline {
        MsgDeadline(clock: clock, end: end, reason: reason)
    }
}

/// The limits of the message module, in one place.
enum MsgLimits {
    // Layout description (the same numbers the API enforces; checked again on the phone)
    static let maxBlocks = 30
    static let maxDepth = 3
    static let maxButtons = 2
    static let maxImages = 3
    static let maxImagesPerSlide = 1
    /// Characters of one block's text or caption, once filled and cleaned.
    static let maxBlockText = 2_000
    /// Lines of one block.
    static let maxLines = 200
    static let minSlides = 2
    static let maxSlides = 8
    /// The newest layout description this SDK asks for. Version 3 is written only for a layout with an optional block
    /// (a question or a reveal), which only an add-on reads: without one, 1 and 2 are read.
    static let supportedSchemaVersion = 3
    /// The form of the list of messages itself.
    static let manifestSchemaVersion = 1
    static let designWidth = 360.0
    /// A design frame is never drawn wider than this (one and a half times its design); a wider space centres it.
    static let designMaxWidth = 540.0
    /// The column a message is drawn in on a wide window: the widest an image banner, a carousel slide, a
    /// full-screen message or a story part gets.
    static let columnWidth = 600.0
    /// The smallest side of anything that takes a tap, in points.
    static let minTap = 44.0
    /// Things of one frame that take a tap (buttons counted).
    static let maxTaps = 4
    static let maxStoryParts = 10

    // Time
    /// Working out one message's (or one slide's) boxes. The worst case a message may hold takes about a tenth of
    /// this on a current phone; the rest is room for old phones under load (the work runs at a low priority).
    static let layoutMilliseconds = 250
    /// Decoding one image.
    static let decodeMilliseconds = 400
    /// Preparing a whole message off the main thread (styles, layout, images).
    static let prepareMilliseconds = 1_500
    /// A piece of background work that still hasn't come back after this long is given up on.
    static let stuckWorkSeconds = 15.0
    /// One piece of message work on the main thread. Longer than this counts against the renderer.
    static let mainThreadMilliseconds = 100.0
    /// The share of the app's start the module may take on the main thread.
    static let startupMilliseconds = 20.0

    // Geometry (anything outside is refused before it reaches a view)
    static let maxCoordinate = 20_000.0
    /// A frame's height, in layout units.
    static let maxSurfaceHeight = 4_000.0

    // Images
    static let assetStoreBytes = 10 * 1024 * 1024
    static let maxAssetBytes = 300 * 1024
    /// Leaves room for the response's own framing; a body longer than this is dropped while it downloads.
    static let maxDownloadBytes = 320 * 1024
    static let lowStorageBytes: Int64 = 50 * 1024 * 1024
    static let largeAssetBytes = 100 * 1024
    static let maxSourcePixels = 8_000_000
    static let maxSourceSide = 4_096
    static let maxDecodedSide = 3_000
    /// Decoded images kept in memory at once, across every message on screen.
    static let decodedImageBytes = 32 * 1024 * 1024
    /// Decoded images of one message.
    static let decodedImageBytesPerMessage = 16 * 1024 * 1024
}
