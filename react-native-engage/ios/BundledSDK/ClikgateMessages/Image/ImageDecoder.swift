import CoreGraphics
import Foundation
import ImageIO

/// How much memory decoded images may use, across every message on screen.
///
/// Each decoded image reserves its bytes (width × height × 4 at the size it is decoded to, × 8 for a file with
/// more than eight bits a channel) here before it is decoded and gives them back when the last view lets go of it. A reservation that doesn't fit is refused, so the message isn't shown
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
    /// The file and the size it was decoded to: what the decoder finds it again by.
    fileprivate let key: String
    private let budget: MsgImageBudget

    fileprivate init(image: CGImage, bytes: Int, key: String, budget: MsgImageBudget) {
        self.image = image
        self.bytes = bytes
        self.key = key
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

    private static let allowedTypes = "public.png org.webmproject.webp public.jpeg"

    let budget: MsgImageBudget
    private let lock = NSLock()
    /// Recently decoded images that nothing may be showing any more, newest last. Kept so a place that comes
    /// back on screen, or a carousel slide that returns, doesn't decode again.
    private var recent = ContiguousArray<MsgDecodedImage>()
    private let recentLimit: Int

    init(budget: MsgImageBudget = MsgImageBudget(), recentLimit: Int = 6) {
        self.budget = budget
        self.recentLimit = recentLimit
    }

    /// The pixel size of the image in `file`, from its header (nothing is decoded).
    static func pixelSize(_ file: URL) throws -> (width: Int, height: Int, deep: Bool) {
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

        // What it takes in memory at the size it is decoded to, reserved before a pixel is decoded: four bytes
        // a pixel, eight for a file with more than eight bits a channel
        let scale = Double(side) / Double(max(size.width, size.height))
        let bytes = Int((Double(size.width) * scale).rounded(.up)) * Int((Double(size.height) * scale).rounded(.up)) * (size.deep ? 8 : 4)
        if !budget.reserve(bytes) {
            dropRecent()
            guard budget.reserve(bytes) else { throw MsgSkipReason.memoryLow }
        }
        try deadline.checkOr { budget.release(bytes) }   // out of time before decoding: the deadline's own reason
        let options = NSMutableDictionary()
        options.setObject(true, forKey: kCGImageSourceCreateThumbnailFromImageAlways as NSString)
        options.setObject(true, forKey: kCGImageSourceCreateThumbnailWithTransform as NSString)
        options.setObject(true, forKey: kCGImageSourceShouldCacheImmediately as NSString)
        options.setObject(side, forKey: kCGImageSourceThumbnailMaxPixelSize as NSString)
        guard !MsgFault.shouldCorrupt(.imageDecode),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              image.width > 0, image.height > 0, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            budget.release(bytes)
            throw MsgSkipReason.imageDecodeFailed
        }
        // Counted as large as it then is in memory (its rows may be longer than its pixels), and never past
        // the budget
        let more = max(0, image.bytesPerRow * image.height - bytes)
        guard budget.reserve(more) else {
            budget.release(bytes)
            throw MsgSkipReason.memoryLow
        }
        let decoded = MsgDecodedImage(image: image, bytes: bytes + more, key: key, budget: budget)
        remember(decoded)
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

    /// Nothing is decoded, or kept, just for looking at a file.
    private static var lookOnly: NSDictionary { NSDictionary(object: false, forKey: kCGImageSourceShouldCache as NSString) }

    private static func open(_ file: URL) throws -> CGImageSource {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, lookOnly) else { throw MsgSkipReason.imageDecodeFailed }
        guard let type = CGImageSourceGetType(source) as String?, MsgWords.has(type, in: allowedTypes),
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
        // Read into memory (never mapped, and never through calls that stop the app when a read fails)
        guard let data = try? Data(contentsOf: file), data.count >= 12 else { return false }
        let bytes = [UInt8](data)
        let size = bytes.count
        switch type {
        case "public.png":
            let end: [UInt8] = [0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]
            for index in 0..<8 where bytes[size - 8 + index] != end[index] { return false }
            return true
        case "public.jpeg":
            return bytes[size - 2] == 0xFF && bytes[size - 1] == 0xD9
        case "org.webmproject.webp":
            return Int(bytes[4]) | Int(bytes[5]) << 8 | Int(bytes[6]) << 16 | Int(bytes[7]) << 24 == size - 8
        default:
            return false
        }
    }

    /// The file's size in pixels, from its header, and whether it has more than eight bits a channel (`deep`).
    private static func checkedSize(_ source: CGImageSource) throws -> (width: Int, height: Int, deep: Bool) {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, lookOnly) as NSDictionary?,
              let width = (properties.object(forKey: kCGImagePropertyPixelWidth) as? NSNumber)?.intValue,
              let height = (properties.object(forKey: kCGImagePropertyPixelHeight) as? NSNumber)?.intValue,
              width > 0, height > 0 else { throw MsgSkipReason.imageDecodeFailed }
        guard width <= MsgLimits.maxSourceSide, height <= MsgLimits.maxSourceSide,
              width * height <= MsgLimits.maxSourcePixels else { throw MsgSkipReason.imageTooLarge }
        return (width, height, ((properties.object(forKey: kCGImagePropertyDepth) as? NSNumber)?.intValue ?? 8) > 8)
    }

    private func cached(_ key: String) -> MsgDecodedImage? {
        lock.lock(); defer { lock.unlock() }
        for (index, image) in recent.enumerated() where image.key == key {
            recent.remove(at: index)
            recent.append(image)
            return image
        }
        return nil
    }

    private func remember(_ image: MsgDecodedImage) {
        lock.lock()
        recent.append(image)
        var overflow = ContiguousArray<MsgDecodedImage>()
        while recent.count > recentLimit { overflow.append(recent.remove(at: 0)) }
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
