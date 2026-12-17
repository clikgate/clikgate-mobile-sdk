import Foundation

/// What to prepare: one message, for one width, as the phone is right now.
///
/// A reference type: whoever asks fills one in and hands it over.
final class MsgPrepareRequest: @unchecked Sendable {
    var message: MsgRef
    let layout: MsgLayout
    /// The width, text size, direction, appearance, words and clock to lay out for (read on the main thread).
    var env: MsgLayoutEnvironment
    /// The image file of each asset id, for this phone's screen density and the language in use.
    let assets: [String: MsgAssetRef]
    /// Screen pixels per point (2 or 3).
    var screenScale: Double
    /// What fills the placeholders in the message's addresses at a tap (the same values its words were filled with).
    var values: [String: String] = [:]
    /// The texts that hold one of the app's own values (a picture of the message for the dashboard covers them).
    var localTextIds: [String] = []
    /// False: everything but decoding the pictures (the images checked, every box worked out): the check of a
    /// story's parts before the story opens. What comes back is never drawn.
    var decodes = true

    init(message: MsgRef, layout: MsgLayout, env: MsgLayoutEnvironment, assets: [String: MsgAssetRef] = [:], screenScale: Double = 2) {
        self.message = message
        self.layout = layout
        self.env = env
        self.assets = assets
        self.screenScale = screenScale
    }
}

/// A message with nothing left to work out: every box placed, every image decoded at the size it is drawn.
/// Building views from it on the main thread is quick and can't fail for lack of data.
///
/// A reference type: the preparer fills one in and nothing changes it afterwards.
final class MsgPrepared: @unchecked Sendable {
    let message: MsgRef
    let layout: MsgLayout
    /// One surface, or one per carousel slide.
    let surfaces: MsgSurfaces
    /// Decoded images by surface index and block id (an image block's picture, or a block's image background).
    var images: [String: MsgDecodedImage]
    let env: MsgLayoutEnvironment
    let screenScale: Double
    /// What fills the placeholders in its addresses at a tap.
    var values: [String: String] = [:]
    /// The texts that hold one of the app's own values.
    var localTextIds: [String] = []

    init(message: MsgRef, layout: MsgLayout, surfaces: MsgSurfaces, images: [String: MsgDecodedImage] = [:], env: MsgLayoutEnvironment,
         screenScale: Double) {
        self.message = message
        self.layout = layout
        self.surfaces = surfaces
        self.images = images
        self.env = env
        self.screenScale = screenScale
    }

    static func imageKey(surface: Int, blockId: String) -> String { String(surface) + "|" + blockId }

    func image(surface: Int, blockId: String) -> MsgDecodedImage? {
        images[Self.imageKey(surface: surface, blockId: blockId)]
    }

    /// The memory the decoded images take.
    var decodedBytes: Int {
        var total = 0
        for image in images.values { total += image.bytes }
        return total
    }

    /// What a phone preview checks besides the picture. `text` is false when a text is cut off: it had to grow past
    /// the height its design gives it (so it runs over what is under it), or its box reaches outside the message.
    /// `images` is false when an image the layout shows has no picture, or a slide of the carousel is left out
    /// because its picture isn't on the phone yet.
    var checks: (text: Bool, images: Bool) {
        var text = true, images = !layout.imagesWaiting, index = 0
        for surface in surfaces {
            for box in surface.boxes {
                if box.text != nil {
                    if let designed = box.style.position?.h ?? box.style.height, box.h > designed + 0.5 { text = false }
                    if box.x < -0.5 || box.y < -0.5 || box.x + box.w > surface.width + 0.5 || box.y + box.h > surface.height + 0.5 { text = false }
                }
                var shows = box.kind == .image
                if case .image? = box.style.background { shows = true }
                if shows, image(surface: index, blockId: box.id) == nil { images = false }
            }
            index += 1
        }
        return (text, images)
    }
}

/// The off-main half of showing a message: the asset gate, the layout engine and image decoding, in that order,
/// inside one time limit. Runs on the message work queue. Whatever goes wrong is thrown as a reason; the caller
/// (always through the guard) hides the message.
struct MsgPreparer: Sendable {
    let engine: MsgLayoutEngine
    let store: MsgAssetStore
    let decoder: MsgImageDecoder
    let sentinel: MsgCrashSentinel?

    init(engine: MsgLayoutEngine, store: MsgAssetStore, decoder: MsgImageDecoder, sentinel: MsgCrashSentinel? = nil) {
        self.engine = engine
        self.store = store
        self.decoder = decoder
        self.sentinel = sentinel
    }

    func prepare(_ request: MsgPrepareRequest, deadline: MsgDeadline) throws -> MsgPrepared {
        let screen = request.screenScale
        guard screen.isFinite, screen >= 1, screen <= 4 else { throw MsgSkipReason.layoutFailed }
        if sentinel?.isBlocked == true { throw MsgSkipReason.previousCrash }

        // 1. The asset gate: every image the layout names must be stored and still match its checksum
        let ids = request.layout.assetIds
        var files: [URL] = []
        var env = request.env
        for id in ids {
            guard let ref = request.assets[id] else { throw MsgSkipReason.assetMissing }
            let file = try store.verifiedFile(ref)
            let size = try MsgImageDecoder.pixelSize(file)
            env.imageSizes[id] = MsgPixelSize(width: size.width, height: size.height)
            files.append(file)
        }
        try deadline.check()

        // 2. Every block's box
        let layoutLimit = MsgLimits.layoutMilliseconds * max(1, request.layout.slides.count)
        let surfaces = try engine.layout(request.layout, env: env, deadline: deadline.within(milliseconds: layoutLimit, reason: .layoutTimeout))

        // 3. Every image, decoded at the size its box has on this screen
        let prepared = MsgPrepared(message: request.message, layout: request.layout, surfaces: surfaces, env: env, screenScale: screen)
        prepared.values = request.values
        prepared.localTextIds = request.localTextIds
        guard request.decodes else { return prepared }
        var bytes = 0
        var index = 0
        for surface in surfaces {
            let pixels = surface.scale * screen
            // The other states of an add-on's block are ready before it is shown, with their pictures
            var boxes = surface.boxes
            for other in MsgBlockHost.installed?.states(surface) ?? [] where other !== surface { boxes += other.boxes }
            for box in boxes where prepared.image(surface: index, blockId: box.id) == nil {
                var assetId = box.kind == .image ? box.block.assetId : nil
                var cover = box.block.fit == .cover
                if case .image(let background)? = box.style.background {
                    assetId = background
                    cover = true
                }
                guard let id = assetId else { continue }
                guard let place = ids.firstIndex(of: id), place < files.count, let ref = request.assets[id] else { throw MsgSkipReason.assetMissing }
                let image = try decoder.decode(files[place], checksum: ref.sha256, boxWidth: max(1, Int((box.w * pixels).rounded(.up))),
                                               boxHeight: max(1, Int((box.h * pixels).rounded(.up))), fit: cover ? .cover : .contain,
                                               deadline: deadline)
                bytes += image.bytes
                if bytes > MsgLimits.decodedImageBytesPerMessage { throw MsgSkipReason.memoryLow }
                prepared.images[MsgPrepared.imageKey(surface: index, blockId: box.id)] = image
            }
            index += 1
        }
        try deadline.check()

        // 4. From here the main thread draws: note it, so a crash while drawing can't repeat on every launch
        sentinel?.willDraw()
        return prepared
    }
}

/// Everything that decides whether a carousel may move by itself right now.
struct MsgAutoSwipeConditions: Sendable {
    /// The layout says "auto" (not "swipe only").
    var movesByItself = true
    var slideCount = 0
    /// At least half of the carousel is visible in a window.
    var isOnScreen = false
    /// The app is in the foreground and active.
    var appIsActive = false
    /// A bottom sheet, dialog or full-screen message is open.
    var overlayIsOpen = false
    var reduceMotion = false
    /// VoiceOver or Switch Control is on, or an assistive technology has its focus on something in the app.
    var screenReader = false
    var isTouching = false
}

/// When a carousel moves by itself. Pure rules; the carousel view owns the one timer and asks here every time
/// something changes. When the answer is nil, no timer exists at all.
///
/// - Moves every `interval` seconds while it is on screen, the app is active and no pop-up message is open.
/// - Stops while the person touches it, and starts again 5 seconds after they let go.
/// - Never moves by itself with Reduce Motion, VoiceOver or Switch Control on (the person swipes, or uses next and
///   previous). This can't be overridden.
enum MsgAutoSwipe {
    static let restartAfterTouchSeconds = 5.0

    /// Seconds until the next move, or nil when the carousel must not move by itself now.
    /// `sinceTouchEnded`: seconds since the person let go, when they touched it after the last automatic move.
    static func nextMove(_ conditions: MsgAutoSwipeConditions, interval: Int, sinceTouchEnded: Double?) -> Double? {
        guard conditions.movesByItself, conditions.slideCount > 1, conditions.isOnScreen, conditions.appIsActive,
              !conditions.overlayIsOpen, !conditions.reduceMotion, !conditions.screenReader, !conditions.isTouching else {
            return nil
        }
        if let since = sinceTouchEnded { return max(0.05, restartAfterTouchSeconds - max(0, since)) }
        return Double(max(1, interval))
    }

    /// The page after `page`, or nil at the last page of a carousel that doesn't loop.
    static func next(after page: Int, count: Int, loop: Bool) -> Int? {
        guard count > 1 else { return nil }
        if page + 1 < count { return max(0, page + 1) }
        return loop ? 0 : nil
    }

    /// The page nearest to a scroll offset.
    static func page(offset: Double, pageWidth: Double, count: Int) -> Int {
        guard pageWidth > 0, offset.isFinite, count > 0 else { return 0 }
        return min(count - 1, max(0, Int((offset / pageWidth).rounded())))
    }
}
