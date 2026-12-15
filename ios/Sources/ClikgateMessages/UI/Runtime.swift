import UIKit

/// Does what a checked action says: opens the page, the link, the share sheet, the follow-on message, or closes.
///
/// **Extension point.** The action code implements this. It only ever receives a ``MsgSafeAction``, which only
/// the safety check can make, so nothing unchecked can be opened.
@MainActor
protocol MsgActionPerforming: AnyObject {
    func perform(_ action: MsgSafeAction, message: MsgRef, blockId: String?)
}

/// The drawing half of the message module, on the main thread: it turns prepared messages into views, shows them
/// in places and overlays, and takes everything down again when the gate closes.
///
/// This is the one path every message takes to the screen:
///
///     gate → prepare (background, time limit, guard) → build views (main, guard, timed) → place or overlay
///
/// The parts built on top (places, formats, triggers, events) call the methods here and never build views or
/// touch a window themselves; that is what keeps every message behind the gate and inside the guard.
@MainActor
final class MsgRuntime {
    static let shared = MsgRuntime(services: .shared)

    let services: MsgServices
    let ambient: MsgAmbient
    let components = MsgComponents()
    /// Runs checked actions. Set by the action code.
    weak var performer: MsgActionPerforming?
    /// What actions may open, from the app's Info.plist and the last manifest's settings. Set by the manifest code.
    var actionPolicy = MsgActionPolicy(appSchemes: MsgRuntime.appSchemes())

    private var hosts = ContiguousArray<MsgOverlayHost>()
    var storyHost: MsgStoryHost?
    /// Plays stories. Made when the first one is asked for.
    var stories: MsgStoryHost {
        if let host = storyHost { return host }
        let host = MsgStoryHost(runtime: self)
        storyHost = host
        return host
    }
    /// A paired test phone's person chose to show the app's own values in pictures for the dashboard. Without it
    /// every text that holds one is covered.
    var showsLocalValues = false
    private let places = NSHashTable<MsgPlaceView>.weakObjects()
    private var settleScheduled = false

    init(services: MsgServices, ambient: MsgAmbient? = nil) {
        self.services = services
        self.ambient = ambient ?? MsgAmbient()
        let decoder = services.decoder, sentinel = services.sentinel, store = services.store, queue = services.queue
        self.ambient.onMemoryWarning = { [weak self] in
            decoder.handleLowMemory()
            self?.storyHost?.memoryWarning()
        }
        self.ambient.onBackground = {
            queue.async {
                sentinel.standDown()
                store.flush()
                decoder.dropRecent()
            }
        }
        self.ambient.onForeground = { [weak self] in self?.services.gate.refresh() }
        // On a later turn of the main thread, never inside the call that closed the gate: that call may be a view's
        // own layout pass (a third failure there opens the breaker), and views aren't taken out of a pass that
        // is still walking them. Nothing new is drawn meanwhile: every way to the screen asks the gate first
        services.gate.onDrawingChange { [weak self] mayDraw in
            if !mayDraw { MsgMain.async { [weak self] in self?.hideAll() } }
        }
    }

    /// The app's own URL schemes (from its Info.plist), lowercased.
    static func appSchemes(_ bundle: Bundle = .main) -> [String] {
        var out: [String] = []
        for type in bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? [] {
            for scheme in type.at("CFBundleURLSchemes") as? [String] ?? [] where !out.has(scheme.lowercased()) {
                out.append(scheme.lowercased())
            }
        }
        return out
    }

    // MARK: Environment

    /// The phone's text size setting as a factor of the standard size (1.0), as the system gives it. The layout
    /// takes each surface's text scale from it (1.0 up to the organisation's cap on the design frame, up to 2.0 for
    /// Match my app).
    static func textScale(_ traits: UITraitCollection) -> Double {
        let scaled = Double(UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traits)) / 100
        return scaled.isFinite ? scaled : 1
    }

    /// The text size or light and dark is another in `now` than in `previous`: a message drawn with them is drawn
    /// again. (Not when `previous` is a view's traits before it was in a window: it was drawn with these.)
    @inline(never)
    static func restyles(_ now: UITraitCollection, from previous: UITraitCollection?) -> Bool {
        guard let previous = previous, previous.userInterfaceStyle != .unspecified else { return false }
        return now.userInterfaceStyle != previous.userInterfaceStyle
            || now.preferredContentSizeCategory.rawValue != previous.preferredContentSizeCategory.rawValue
    }

    /// What the engine needs to know about now, read from the view the message will sit in.
    func environment(for view: UIView, width: CGFloat, textScaleCap: Double = 1.3) -> MsgLayoutEnvironment {
        var env = MsgLayoutEnvironment(width: Double(width))
        env.textScale = Self.textScale(view.traitCollection)
        env.textScaleCap = textScaleCap
        env.isRTL = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        env.isDark = view.traitCollection.userInterfaceStyle == .dark
        return env
    }

    // MARK: Preparing and building

    /// Prepares a message off the main thread and answers on it. Nil when the gate is closed, an image isn't
    /// stored, the layout can't be used or time ran out; the reason has then been reported.
    func prepare(_ request: MsgPrepareRequest, completion: @escaping @MainActor @Sendable (MsgPrepared?) -> Void) {
        services.startIfActive()
        guard services.gate.mayDraw else { return completion(nil) }
        let preparer = services.preparer
        services.queue.run(.layout, request.message, limitMilliseconds: MsgLimits.prepareMilliseconds,
                           { deadline in try preparer.prepare(request, deadline: deadline) }, completion: completion)
    }

    /// The views of one surface of a prepared message, or nil when they can't be built (reported).
    /// `tap`: who hears of a tap on a button or a tappable block instead of the runtime (a story).
    func makeSurface(_ prepared: MsgPrepared, index: Int = 0, tap: ((MsgBox) -> Void)? = nil) -> MsgSurfaceView? {
        guard services.gate.mayDraw else { return nil }
        let surface = services.guardian.runTimed(.surfaceBuild, prepared.message) {
            try MsgSurfaceView(prepared: prepared, index: index, components: components, fonts: services.fonts, onTap: tap ?? { [weak self] box in
                guard let action = box.block.action ?? box.block.tap else { return }
                self?.run(action, in: prepared, surface: index, blockId: box.id)
            })
        }
        if surface != nil { drawn() }
        return surface
    }

    /// The width to prepare a message for when its place is `placeWidth` wide (peeking carousel slides are narrower
    /// than the place).
    func layoutWidth(for layout: MsgLayout, placeWidth: CGFloat) -> CGFloat {
        // (One slide alone is drawn as a single message, in the middle of its place)
        guard layout.format == .inlineCarousel, let settings = layout.carousel, layout.slides.count > 1 else { return placeWidth }
        return MsgCarouselView.slideWidth(for: placeWidth, settings: settings, pageCount: layout.slides.count)
    }

    /// A carousel of a prepared carousel message (one surface per slide).
    func makeCarousel(_ prepared: MsgPrepared) -> MsgCarouselView? {
        guard services.gate.mayDraw, let settings = prepared.layout.carousel, let first = prepared.surfaces.first else { return nil }
        let slides = prepared.layout.slides
        let carousel = MsgCarouselView(pageCount: prepared.surfaces.count, settings: settings, slideHeight: CGFloat(first.pointHeight),
                                       isRTL: prepared.env.isRTL, ambient: ambient, guardian: services.guardian,
                                       message: prepared.message) { [weak self] index in
            guard let self = self else { throw MsgSkipReason.renderFailed }
            let surface = try MsgSurfaceView(prepared: prepared, index: index, components: self.components, fonts: self.services.fonts) { [weak self] box in
                guard let action = box.block.action ?? box.block.tap else { return }
                self?.run(action, in: prepared, surface: index, blockId: box.id)
            }
            if slides.indices.contains(index), let tap = slides[index].tapAction {
                surface.onSurfaceTap = { [weak self] in self?.run(tap, in: prepared, surface: index, blockId: nil) }
            }
            return surface
        }
        guard carousel.buildFirstPage() else { return nil }
        drawn()
        return carousel
    }

    // MARK: Showing

    /// Shows a prepared inline message in its place. False when it couldn't be shown (the place stays as it was).
    /// `carousel` is called with a carousel before it is shown (its dots, its page events).
    @discardableResult
    func show(_ prepared: MsgPrepared, in place: MsgPlaceView, animated: Bool = true, carousel configure: ((MsgCarouselView) -> Void)? = nil) -> Bool {
        places.add(place)
        let view: UIView?
        var height = prepared.surfaces.first.map { CGFloat($0.pointHeight) } ?? 0
        if prepared.layout.format == .inlineCarousel, prepared.surfaces.count > 1 {
            let carousel = makeCarousel(prepared)
            carousel?.onFailure = { [weak place] _ in place?.clear(animated: false) }
            if let carousel = carousel {
                configure?(carousel)
                height = carousel.totalHeight
            }
            view = carousel
        } else {
            // One message; or the one slide a carousel has left, shown as a single message
            let surface = makeSurface(prepared)
            let slide = prepared.layout.format == .inlineCarousel ? prepared.layout.slides.first : nil
            if let tap = slide?.tapAction ?? prepared.layout.tapAction {
                surface?.onSurfaceTap = { [weak self] in self?.run(tap, in: prepared, blockId: nil) }
                surface?.tapLabel = slide == nil ? prepared.layout.tapLabelId.flatMap { prepared.env.texts[$0] } : nil
            }
            view = surface
        }
        guard let content = view, height > 0 else { return false }
        let done: Bool? = services.guardian.runTimed(.placeAttach, prepared.message) {
            place.show(content, height: height, animated: animated)
            return true
        }
        return done == true
    }

    /// Registers a place so it is cleared when messages are switched off.
    func track(_ place: MsgPlaceView) { places.add(place) }

    /// The overlay host of the scene `anchor` is in (nil: the scene in front).
    func overlayHost(near anchor: UIView? = nil) -> MsgOverlayHost? {
        // (The scene in front is the one of the app's window in front)
        let found = anchor?.window?.windowScene ?? MsgPresenter.window(key: true, front: true)?.windowScene
        // Hosts of scenes that no longer exist are let go
        var kept = ContiguousArray<MsgOverlayHost>()
        var existing: MsgOverlayHost?
        for host in hosts {
            guard let scene = host.scene else {
                host.dismiss(.hostGone, animated: false)   // whoever showed a pop-up there hears that it is gone
                host.tearDown()
                continue
            }
            kept.append(host)
            if scene === found { existing = host }
        }
        hosts = kept
        guard let scene = found else { return nil }
        if let host = existing { return host }
        let host = MsgOverlayHost(scene: scene, ambient: ambient, guardian: services.guardian)
        hosts.append(host)
        return host
    }

    /// Shows a prepared bottom sheet, dialog or full-screen message. False when it can't be shown now (no scene in
    /// front, the keyboard is up, another overlay is open, the gate is closed): nothing was shown and `onDismiss`
    /// won't be called. `relayout` gives a prepared message for another width (rotation, split view).
    @discardableResult
    func present(_ prepared: MsgPrepared, near anchor: UIView? = nil, backdrop: UIColor? = nil,
                 relayout: ((CGFloat, @escaping @MainActor @Sendable (MsgPrepared?) -> Void) -> Void)? = nil,
                 onDismiss: @escaping (MsgDismissCause) -> Void) -> Bool {
        // (A story and a pop-up are never up together)
        guard services.gate.mayDraw, storyHost?.isBusy != true, let style = MsgOverlayStyle(prepared.layout.format) else { return false }
        guard let host = overlayHost(near: anchor) else {
            services.guardian.failed(.hostUnavailable, message: prepared.message, site: .overlayPresent)
            return false
        }
        guard host.canPresent else { return false }
        guard let surface = makeSurface(prepared) else { return false }
        let request = MsgOverlayRequest(style: style, message: prepared.message, rules: prepared.layout.dismiss, surface: surface,
                                        backdrop: backdrop, onDismiss: onDismiss)
        if let relayout = relayout {
            request.relayout = { [weak self] width, done in
                relayout(width) { again in
                    done(again.flatMap { self?.makeSurface($0) })
                }
            }
        }
        guard host.present(request) else { return false }
        // An app that sets light or dark for itself, whatever the phone's: its pop-up, which is in a window of its
        // own, keeps the app's when it is drawn again
        if let window = host.window, let style = anchor?.traitCollection.userInterfaceStyle, style != window.traitCollection.userInterfaceStyle {
            window.overrideUserInterfaceStyle = style
        }
        return true
    }

    // MARK: Actions

    /// Runs an action of the message `prepared`: a button's (`blockId`: the button) or a tap's on the whole message
    /// or slide (`blockId` nil), on its surface number `surface`. Checked again here, at the moment of the tap,
    /// with the values the message was shown with, then handed over.
    ///
    /// On a slide, the slide's own values count where it has them, a tap is reported under the slide's id, and a
    /// button under its id behind the slide's prefix (a rotating place's slides are whole messages).
    func run(_ spec: MsgActionSpec, in prepared: MsgPrepared, surface: Int = 0, blockId: String?) {
        guard services.gate.mayDraw else { return }
        let slides = prepared.layout.slides
        let slide = surface < slides.count ? slides[surface] : nil
        var id = slide?.id
        if let block = blockId { id = (slide?.prefix ?? "") + block }
        services.guardian.run(.actionRun, prepared.message) {
            let action = try MsgActionSafety.check(spec, policy: actionPolicy, values: slide?.values ?? prepared.values)
            performer?.perform(action, message: prepared.message, blockId: id)
        }
    }

    // MARK: A picture for the dashboard

    /// A picture of only the message `prepared` as `view` shows it (a place's content, a pop-up's card), with the
    /// phone's own checks of it: for "Preview on my phone". Only ever on a test phone the dashboard is paired with:
    /// anywhere else the answer is nil and nothing is drawn. The picture is of `view` and what is inside it,
    /// never of the screen around it. It has the screen's own sharpness, up to 4 megapixels and 4,096 pixels a
    /// side.
    ///
    /// Main thread. `completion` is called on the work queue with the picture as PNG (nil when none was made) and
    /// three answers: the message fits (it is as large as it was laid out, whole inside what holds it, on a screen
    /// at least as wide); no text is cut off; every image it shows was drawn.
    func picture(of view: UIView, _ prepared: MsgPrepared, completion: @escaping @Sendable (_ png: Data?, _ fits: Bool, _ textWhole: Bool, _ imagesLoaded: Bool) -> Void) {
        let size = view.bounds.size, checks = prepared.checks
        var image: UIImage?
        if services.signing.isPaired, services.gate.mayDraw, size.width >= 1, size.height >= 1 {
            let screen = view.traitCollection.displayScale
            let most = min((4_000_000 / (size.width * size.height)).squareRoot(), 4_096 / max(size.width, size.height))
            UIGraphicsBeginImageContextWithOptions(size, false, min(screen > 0 ? screen : 1, most))
            if let context = UIGraphicsGetCurrentContext() {
                view.layer.render(in: context)
                // A text that holds one of the app's own values is covered, unless this phone's person chose to show them
                if !showsLocalValues, !prepared.localTextIds.isEmpty {
                    context.setFillColor(UIColor.gray.cgColor)
                    for rect in Self.localRects(view, prepared.localTextIds, in: view) { context.fill(rect) }
                }
            }
            image = UIGraphicsGetImageFromCurrentImageContext()
            UIGraphicsEndImageContext()
        }
        let width = prepared.env.width, height = prepared.surfaces.first?.pointHeight ?? 0
        let fits = Double(size.width) + 0.5 >= width && Double(size.height) + 0.5 >= height && Double(view.window?.bounds.width ?? 0) + 0.5 >= width
            && view.superview?.bounds.insetBy(dx: -0.5, dy: -0.5).contains(view.frame) == true
        let drawn = image
        services.queue.async { completion(drawn?.pngData(), fits, checks.text, checks.images) }
    }

    /// Where the texts `ids` are drawn in `view` and under it, in `root`.
    private static func localRects(_ view: UIView, _ ids: [String], in root: UIView) -> [CGRect] {
        if let surface = view as? MsgSurfaceView { return surface.rects(ofTexts: ids, in: root) }
        var out: [CGRect] = []
        for inner in view.subviews { out += localRects(inner, ids, in: root) }
        return out
    }

    // MARK: Taking everything down

    /// Hides every message now: places collapse, overlays close without animation. Called when the gate closes
    /// (switched off in the app, paused or stopped remotely, the breaker opened), on the turn of the main thread
    /// after the one that closed it.
    func hideAll() {
        for place in places.objectEnumerator() { (place as? MsgPlaceView)?.clear(animated: false) }
        hideOverlays()
    }

    /// Takes down whatever shows over the app.
    func hideOverlays() {
        for host in hosts { host.dismiss(.hostGone, animated: false) }
        storyHost?.dismiss(MsgStoryEnd.gone, animated: false)
    }

    /// A message was drawn (or made ready for later, as a story's next part is) and the app is still running: a
    /// few seconds later, clear the crash note.
    func drawn() {
        guard !settleScheduled else { return }
        settleScheduled = true
        let sentinel = services.sentinel, queue = services.queue
        MsgMain.after(3) { [weak self] in
            self?.settleScheduled = false
            queue.async { sentinel.didSettle() }
        }
    }
}
