import CoreGraphics
import Foundation
import ImageIO

/// How much memory decoded images may use, across every message on screen.
///
/// Each decoded image reserves its bytes (width × height × 4) here before it is decoded and gives them back when
/// the last view lets go of it. A reservation that doesn't fit is refused, so the message isn't shown
/// (`memory_low`) rather than pushing the app towards being ended by the system. After a low-memory warning the
/// limit drops to a quarter for a minute.
final class MsgImageBudget: @unchecked Sendable {
    static let lowMemorySeconds: Double = 60

    private let limit: Int
    private let clock: MsgClock
    private let lock = NSLock()
    private var used = 0
    private var lowUntil: UInt64 = 0

    init(limit: Int = MsgLimits.decodedImageBytes, clock: MsgClock = MsgSystemClock()) {
        self.limit = limit
        self.clock = clock
    }

    var usedBytes: Int {
        lock.lock(); defer { lock.unlock() }
        return used
    }

    var currentLimit: Int {
        lock.lock(); defer { lock.unlock() }
        return clock.nowNanos() < lowUntil ? limit / 4 : limit
    }

    func reserve(_ bytes: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let allowed = clock.nowNanos() < lowUntil ? limit / 4 : limit
        guard bytes >= 0, used + bytes <= allowed else { return false }
        used += bytes
        return true
    }

    func release(_ bytes: Int) {
        lock.lock()
        used = max(0, used - bytes)
        lock.unlock()
    }

    /// The system warned that memory is low.
    func noteLowMemory() {
        lock.lock()
        lowUntil = clock.nowNanos() + UInt64(Self.lowMemorySeconds * 1_000_000_000)
        lock.unlock()
    }
}

/// A decoded image, ready to draw. Gives its memory back to the budget when nothing uses it any more.
final class MsgDecodedImage: @unchecked Sendable {
    let image: CGImage
    let bytes: Int
    private let budget: MsgImageBudget

    fileprivate init(image: CGImage, bytes: Int, budget: MsgImageBudget) {
        self.image = image
        self.bytes = bytes
        self.budget = budget
    }

    deinit { budget.release(bytes) }

    var pixelWidth: Int { image.width }
    var pixelHeight: Int { image.height }
}

/// Decodes message images with the system's own image code (ImageIO): no third-party library.
///
/// - **Off the main thread, fully.** The pixels are decoded here, on the work queue, so the first draw on the
///   main thread only hands a finished bitmap to the screen.
/// - **At the size shown.** The file's header is read first; then ImageIO decodes straight to the size the image
///   takes on screen (never larger than that, never larger than the file).
/// - **With limits before any pixel is decoded.** Only PNG, WebP and JPEG stills; at most 4,096 pixels a side and
///   8 megapixels in the file; at most 3,000 pixels a side decoded. Anything else is refused with a reason.
/// - **Within a memory budget** shared by all messages (see ``MsgImageBudget``); images that are no longer on
///   screen are let go first.
final class MsgImageDecoder: @unchecked Sendable {
    enum Fit: Sendable { case cover, contain }

    private static let allowedTypes: Set<String> = ["public.png", "org.webmproject.webp", "public.jpeg"]

    let budget: MsgImageBudget
    private let lock = NSLock()
    /// Recently decoded images that nothing may be showing any more, newest last. Kept so a place that comes
    /// back on screen, or a carousel slide that returns, doesn't decode again.
    private var recent: [(key: String, image: MsgDecodedImage)] = []
    private let recentLimit: Int

    init(budget: MsgImageBudget = MsgImageBudget(), recentLimit: Int = 6) {
        self.budget = budget
        self.recentLimit = recentLimit
    }

    /// The pixel size of the image in `file`, from its header (nothing is decoded).
    static func pixelSize(_ file: URL) throws -> (width: Int, height: Int) {
        let source = try open(file)
        return try checkedSize(source)
    }

    /// Decodes `file` for a box of `boxWidth` × `boxHeight` pixels.
    func decode(_ file: URL, checksum: String, boxWidth: Int, boxHeight: Int, fit: Fit,
                deadline: MsgDeadline = .none) throws -> MsgDecodedImage {
        try MsgFault.hit(.imageDecode)
        guard boxWidth > 0, boxHeight > 0 else { throw MsgSkipReason.layoutFailed }
        let source = try Self.open(file)
        let size = try Self.checkedSize(source)
        let side = Self.decodeSide(width: size.width, height: size.height, boxWidth: boxWidth, boxHeight: boxHeight, fit: fit)
        let key = "\(checksum)|\(side)"
        if let hit = cached(key) { return hit }

        let scale = Double(side) / Double(max(size.width, size.height))
        let bytes = Int((Double(size.width) * scale).rounded(.up)) * Int((Double(size.height) * scale).rounded(.up)) * 4
        if !budget.reserve(bytes) {
            dropRecent()
            guard budget.reserve(bytes) else { throw MsgSkipReason.memoryLow }
        }
        try deadline.checkOr { budget.release(bytes) }   // out of time before decoding: the deadline's own reason
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard !MsgFault.shouldCorrupt(.imageDecode),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              image.width > 0, image.height > 0, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            budget.release(bytes)
            throw MsgSkipReason.imageDecodeFailed
        }
        let decoded = MsgDecodedImage(image: image, bytes: bytes, budget: budget)
        remember(key, decoded)
        return decoded
    }

    /// Lets go of every image that only the decoder still holds (low memory, or the app went to the background).
    func dropRecent() {
        lock.lock()
        let dropped = recent
        recent.removeAll()
        lock.unlock()
        _ = dropped   // released outside the lock
    }

    /// The system warned that memory is low: let go of what isn't on screen and decode less for a while.
    func handleLowMemory() {
        budget.noteLowMemory()
        dropRecent()
    }

    // MARK: Private

    /// The longest side to decode to, in pixels: enough to fill (cover) or fit (contain) the box, never more than
    /// the file has, never more than the decode limit.
    static func decodeSide(width: Int, height: Int, boxWidth: Int, boxHeight: Int, fit: Fit) -> Int {
        let sx = Double(boxWidth) / Double(width), sy = Double(boxHeight) / Double(height)
        let scale = min(1, fit == .cover ? max(sx, sy) : min(sx, sy))
        let longest = Double(max(width, height)) * scale
        return max(1, min(MsgLimits.maxDecodedSide, Int(longest.rounded(.up))))
    }

    private static func open(_ file: URL) throws -> CGImageSource {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(file as CFURL, options) else { throw MsgSkipReason.imageDecodeFailed }
        guard let type = CGImageSourceGetType(source) as String?, allowedTypes.contains(type),
              CGImageSourceGetCount(source) == 1 else { throw MsgSkipReason.imageFormatUnsupported }
        // ImageIO is happy to draw the top of a file that was cut short. A message never shows part of a picture.
        guard CGImageSourceGetStatus(source) == .statusComplete, isWhole(file, type: type) else {
            throw MsgSkipReason.imageDecodeFailed
        }
        return source
    }

    /// True when the file ends the way its format says it must: PNG with its end chunk, JPEG with its end marker,
    /// WebP with the length its header declares. (The image store already checked the checksum; this is the
    /// decoder's own check, from the first and last bytes only.)
    static func isWhole(_ file: URL, type: String) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        let size = handle.seekToEndOfFile()
        guard size >= 12 else { return false }
        handle.seek(toFileOffset: 0)
        let head = [UInt8](handle.readData(ofLength: 12))
        handle.seek(toFileOffset: size - 8)
        let tail = [UInt8](handle.readData(ofLength: 8))
        guard head.count == 12, tail.count == 8 else { return false }
        switch type {
        case "public.png":
            return tail == [0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]
        case "public.jpeg":
            return tail[6] == 0xFF && tail[7] == 0xD9
        case "org.webmproject.webp":
            let declared = UInt64(head[4]) | UInt64(head[5]) << 8 | UInt64(head[6]) << 16 | UInt64(head[7]) << 24
            return declared + 8 == size
        default:
            return false
        }
    }

    private static func checkedSize(_ source: CGImageSource) throws -> (width: Int, height: Int) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { throw MsgSkipReason.imageDecodeFailed }
        guard width <= MsgLimits.maxSourceSide, height <= MsgLimits.maxSourceSide,
              width * height <= MsgLimits.maxSourcePixels else { throw MsgSkipReason.imageTooLarge }
        return (width, height)
    }

    private func cached(_ key: String) -> MsgDecodedImage? {
        lock.lock(); defer { lock.unlock() }
        guard let index = recent.firstIndex(where: { $0.key == key }) else { return nil }
        let entry = recent.remove(at: index)
        recent.append(entry)
        return entry.image
    }

    private func remember(_ key: String, _ image: MsgDecodedImage) {
        lock.lock()
        recent.append((key, image))
        let overflow = recent.count > recentLimit ? Array(recent.prefix(recent.count - recentLimit)) : []
        if !overflow.isEmpty { recent.removeFirst(overflow.count) }
        lock.unlock()
        _ = overflow   // released outside the lock
    }
}

extension MsgDeadline {
    /// ``check()`` that runs `cleanup` before throwing.
    func checkOr(_ cleanup: () -> Void) throws {
        if isPast {
            cleanup()
            throw reason
        }
    }
}
