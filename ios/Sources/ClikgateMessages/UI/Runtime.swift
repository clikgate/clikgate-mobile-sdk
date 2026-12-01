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
    /// What actions may open, from the app's Info.plist and the last verified manifest. Set by the manifest code.
    var actionPolicy = MsgActionPolicy(appSchemes: MsgRuntime.appSchemes())
    /// The values that fill placeholders in addresses at the moment of a tap.
    var actionValues: [String: String] = [:]

    private var hosts = ContiguousArray<MsgOverlayHost>()
    private let places = NSHashTable<MsgPlaceView>.weakObjects()
    private var settleScheduled = false

    init(services: MsgServices, ambient: MsgAmbient? = nil) {
        self.services = services
        self.ambient = ambient ?? MsgAmbient()
        let decoder = services.decoder, sentinel = services.sentinel, store = services.store, queue = services.queue
        self.ambient.onMemoryWarning = { decoder.handleLowMemory() }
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

    /// The phone's text size setting as a factor of the standard size (1.0), capped. Custom designs pass the
    /// organisation's cap (1.15 to 1.3); Match my app follows the setting up to 3.
    static func textScale(_ traits: UITraitCollection, cap: Double = 3) -> Double {
        let scaled = Double(UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traits)) / 100
        return scaled.isFinite ? min(max(scaled, 0.5), min(cap, 3)) : 1
    }

    /// What the engine needs to know about now, read from the view the message will sit in.
    func environment(for view: UIView, width: CGFloat, textScaleCap: Double = 3) -> MsgLayoutEnvironment {
        var env = MsgLayoutEnvironment(width: Double(width))
        env.textScale = Self.textScale(view.traitCollection, cap: textScaleCap)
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
    func makeSurface(_ prepared: MsgPrepared, index: Int = 0) -> MsgSurfaceView? {
        guard services.gate.mayDraw else { return nil }
        let surface = services.guardian.runTimed(.surfaceBuild, prepared.message) {
            try MsgSurfaceView(prepared: prepared, index: index, components: components, fonts: services.fonts) { [weak self] box in
                guard let action = box.block.action else { return }
                self?.run(action, message: prepared.message, blockId: box.id)
            }
        }
        if surface != nil { drawn() }
        return surface
    }

    /// The width to prepare a message for when its place is `placeWidth` wide (a "peek" carousel's slides are
    /// narrower than the place).
    func layoutWidth(for layout: MsgLayout, placeWidth: CGFloat) -> CGFloat {
        guard layout.format == .inlineCarousel, let settings = layout.carousel else { return placeWidth }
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
                guard let action = box.block.action else { return }
                self?.run(action, message: prepared.message, blockId: box.id)
            }
            if slides.indices.contains(index), let tap = slides[index].tapAction {
                surface.onSurfaceTap = { [weak self] in self?.run(tap, message: prepared.message, blockId: slides[index].id) }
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
                surface?.onSurfaceTap = { [weak self] in self?.run(tap, message: prepared.message, blockId: slide?.id) }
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
        var found = anchor?.window?.windowScene
        if found == nil {
            for scene in UIApplication.shared.connectedScenes where scene.activationState == .foregroundActive {
                if let front = scene as? UIWindowScene {
                    found = front
                    break
                }
            }
        }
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
        guard services.gate.mayDraw, let style = MsgOverlayStyle(prepared.layout.format) else { return false }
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
        return host.present(request)
    }

    // MARK: Actions

    /// Runs a button's or a tap's action: checked again here, at the moment of the tap, then handed over.
    func run(_ spec: MsgActionSpec, message: MsgRef, blockId: String?) {
        guard services.gate.mayDraw else { return }
        services.guardian.run(.actionRun, message) {
            let action = try MsgActionSafety.check(spec, policy: actionPolicy, values: actionValues)
            performer?.perform(action, message: message, blockId: blockId)
        }
    }

    // MARK: Taking everything down

    /// Hides every message now: places collapse, overlays close without animation. Called when the gate closes
    /// (switched off in the app, paused or stopped remotely, the breaker opened), on the turn of the main thread
    /// after the one that closed it.
    func hideAll() {
        for place in places.allObjects { place.clear(animated: false) }
        for host in hosts { host.dismiss(.hostGone, animated: false) }
    }

    /// A message was drawn and the app is still running: a few seconds later, clear the crash note.
    private func drawn() {
        guard !settleScheduled else { return }
        settleScheduled = true
        let sentinel = services.sentinel, queue = services.queue
        MsgMain.after(3) { [weak self] in
            self?.settleScheduled = false
            queue.async { sentinel.didSettle() }
        }
    }
}
