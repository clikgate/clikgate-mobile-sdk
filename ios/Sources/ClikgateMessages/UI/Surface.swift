import CoreText
import UIKit

/// What a component gets besides the box: the prepared message, where taps go, and the fonts.
@MainActor
final class MsgSurfaceContext {
    let prepared: MsgPrepared
    let surfaceIndex: Int
    let fonts: MsgFontBook
    /// A button was tapped. The runtime checks its action again and runs it.
    let onTap: (MsgBox) -> Void

    init(prepared: MsgPrepared, surfaceIndex: Int, fonts: MsgFontBook, onTap: @escaping (MsgBox) -> Void) {
        self.prepared = prepared
        self.surfaceIndex = surfaceIndex
        self.fonts = fonts
        self.onTap = onTap
    }

    var surface: MsgSurfaceLayout { prepared.surfaces[surfaceIndex] }

    /// What stands before the surface's text ids in the message's words (a slide of a rotating place).
    var prefix: String {
        let slides = prepared.layout.slides
        return surfaceIndex < slides.count ? slides[surfaceIndex].prefix : ""
    }

    func image(for box: MsgBox) -> MsgDecodedImage? {
        prepared.image(surface: surfaceIndex, blockId: box.id)
    }

    /// The font the engine measured this box's text with.
    func font(for box: MsgBox, size: Double? = nil, weight: Int? = nil) -> CTFont {
        fonts.font(MsgFontSpec(family: prepared.env.fontFamily, weight: weight ?? box.style.fontWeight,
                               size: size ?? box.fontSize ?? box.style.fontSize))
    }
}

/// Draws one kind of block.
///
/// **Extension point.** The block code registers one component per block kind with ``MsgComponents``. A
/// component only draws: it returns a view for the box, in the surface's layout units, and never positions or
/// sizes it (the surface does, from the engine's numbers). It runs on the main thread inside the guard, so it may
/// throw a ``MsgSkipReason``; then the whole message is hidden and reported.
@MainActor
protocol MsgBlockComponent {
    func makeView(_ box: MsgBox, _ context: MsgSurfaceContext) throws -> UIView
}

/// The components by block kind. Starts with the core's plain ones for every kind, so a message can be drawn end
/// to end; the block code replaces them (`register`) with the full components: icons, a ticking countdown, button
/// states, theme, accessibility.
@MainActor
final class MsgComponents {
    /// By the kind's number. A kind nothing was registered for has the plain component.
    private var table: [MsgBlockComponent] = []

    func register(_ component: MsgBlockComponent, for kind: MsgBlockKind) {
        while table.count <= kind.rawValue { table.append(MsgPlainComponent()) }
        table[kind.rawValue] = component
    }

    func component(for kind: MsgBlockKind) -> MsgBlockComponent {
        kind.rawValue < table.count ? table[kind.rawValue] : MsgPlainComponent()
    }
}

/// The core's plain drawing of every block kind: the box (background, corners, border, shadow, opacity), its
/// image, its text lines where the engine put them, a progress bar, and a tappable button. Icons are left empty.
@MainActor
struct MsgPlainComponent: MsgBlockComponent {
    func makeView(_ box: MsgBox, _ context: MsgSurfaceContext) throws -> UIView {
        let needsImage: Bool
        if box.kind == .image { needsImage = true } else if case .image? = box.style.background { needsImage = true } else { needsImage = false }
        let image = context.image(for: box)
        // The asset gate already held; an image that still isn't here means the message can't be shown whole
        if needsImage, image == nil { throw MsgSkipReason.assetMissing }
        let view = MsgBoxView(box: box, image: image)
        let ink = (box.style.color ?? MsgDesignFrameStyles.ink).cgColor
        let pad = box.style.padding
        var runs: [MsgTextRun] = []
        var top = CGFloat(0)

        if let caption = box.caption {
            runs.append(MsgTextRun(lines: caption.text.lines, font: context.font(for: box, size: caption.fontSize, weight: 400),
                                   color: ink, lineHeight: CGFloat(caption.fontSize * MsgDesignFrameStyles.captionLineHeight),
                                   left: 0, width: CGFloat(box.w), top: 0, align: box.textAlign, marks: caption.text.marks))
            top = CGFloat(caption.height)
        }
        if let text = box.text, let lineHeight = box.lineHeight {
            // Text lines from the top padding; a label's lines centred in the height inside its padding
            let lines = CGFloat(Double(text.count) * lineHeight)
            let inner = CGFloat(box.h - pad.top - pad.bottom)
            runs.append(MsgTextRun(lines: text.lines, font: context.font(for: box), color: ink, lineHeight: CGFloat(lineHeight),
                                   left: CGFloat(pad.left), width: CGFloat(max(0, box.w - pad.left - pad.right)),
                                   top: CGFloat(pad.top) + (box.kind.isLabel ? (inner - lines) / 2 : 0), align: box.textAlign,
                                   letterSpacing: CGFloat(box.style.letterSpacing), marks: text.marks))
        } else if box.kind == .countdown, let digits = box.digits, let size = box.fontSize {
            if box.caption != nil { top += CGFloat(MsgDesignFrameStyles.countdownGap) }
            runs.append(MsgTextRun(lines: [digits], font: MsgBoxView.figures(context.font(for: box, size: size)), color: ink,
                                   lineHeight: CGFloat(size * box.style.lineHeight), left: 0, width: CGFloat(box.w), top: top,
                                   align: box.textAlign, fits: true))
        } else if box.kind == .progress {
            if box.caption != nil { top += CGFloat(MsgDesignFrameStyles.progressGap) }
            let share = box.progressTotal > 0 ? CGFloat(box.progressDone) / CGFloat(box.progressTotal) : 0
            view.setBar(top: top, height: CGFloat(MsgDesignFrameStyles.progressBar),
                        track: (box.style.track ?? MsgDesignFrameStyles.faint).cgColor, fill: ink, share: share, fromRight: context.prepared.env.isRTL)
        }
        if !runs.isEmpty { view.setRuns(runs) }
        if box.kind == .button || box.block.tap != nil { view.onTap = context.onTap }
        return view
    }
}

/// One message (or one carousel slide) as views.
///
/// The engine's boxes become a flat list of views in paint order inside one content view that is as large as the
/// layout (360 units wide on the design frame). Text is drawn at its size in layout units, and the content view is
/// scaled evenly as one picture to the width the surface gets (never past 540 points, an image banner 600: a wider surface centres it),
/// so positions, proportions and line breaks are the same on every screen. There is no Auto Layout and nothing
/// measures itself: every frame is a number the engine worked out off the main thread.
@MainActor
final class MsgSurfaceView: UIView, MsgSurfaceDrawing {
    /// What is drawn: the surface of the message, or of the state its add-on's block is in now.
    private(set) var surface: MsgSurfaceLayout
    let message: MsgRef
    /// Holds the views of the boxes, at the size of the layout.
    let content = UIView()
    /// The view of each box, in the order of the surface's boxes.
    private(set) var blockViews = ContiguousArray<UIView>()
    private let context: MsgSurfaceContext
    private let components: MsgComponents
    /// In a story, holds the part's time (true) from the first touch of a question, and starts it again (false) once
    /// the thank-you is up.
    var onHold: ((Bool) -> Void)?
    private let screenScale: CGFloat
    private(set) var scale: CGFloat
    /// What stands before the surface's text ids in the message's words.
    private let prefix: String
    /// A tap on the whole message (inline banner, card or slide), when the layout allows one. Screen readers and
    /// Switch Control are told: what the message says becomes a button too, and activating it taps the message there
    /// (never on one of its own buttons, which keep their own action).
    var onSurfaceTap: (() -> Void)? {
        didSet {
            tapRecognizer.isEnabled = onSurfaceTap != nil
            if onSurfaceTap != nil {
                for view in blockViews { view.accessibilityTraits.insert(.button) }
            }
        }
    }
    /// What a screen reader calls a tap on the whole message (its `tap_label`): the message is read first as one
    /// button of that name, then its own blocks as before.
    var tapLabel: String? {
        didSet {
            guard let label = tapLabel, !label.isEmpty else { return accessibilityElements = nil }
            let whole = MsgWholeTap(accessibilityContainer: self)
            whole.accessibilityLabel = label
            whole.accessibilityTraits = .button
            var all: [Any] = [whole]
            for view in blockViews { all.append(view) }
            accessibilityElements = all
        }
    }
    private lazy var tapRecognizer: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(surfaceTapped))
        tap.isEnabled = false
        addGestureRecognizer(tap)
        return tap
    }()

    /// Builds the views of one surface. Call inside the guard: any box that can't be drawn throws, and then
    /// nothing of the message is shown.
    init(prepared: MsgPrepared, index: Int, components: MsgComponents, fonts: MsgFontBook,
         onTap: @escaping (MsgBox) -> Void) throws {
        try MsgFault.hit(.surfaceBuild)
        guard prepared.surfaces.indices.contains(index) else { throw MsgSkipReason.renderFailed }
        surface = prepared.surfaces[index]
        message = prepared.message
        screenScale = CGFloat(prepared.screenScale)
        scale = CGFloat(surface.scale)
        prefix = index < prepared.layout.slides.count ? prepared.layout.slides[index].prefix : ""
        context = MsgSurfaceContext(prepared: prepared, surfaceIndex: index, fonts: fonts, onTap: onTap)
        self.components = components
        // As wide as its space (a design frame narrower than that is centred in it)
        super.init(frame: CGRect(origin: .zero, size: MsgGeometry.clean(CGSize(width: prepared.env.width, height: surface.pointHeight))))
        clipsToBounds = true
        content.bounds = try MsgGeometry.frame(x: 0, y: 0, w: surface.width, h: surface.height)
        addSubview(content)
        try build()
        applyScale()
    }

    /// The views of the surface's boxes.
    private func build() throws {
        let prepared = context.prepared, components = components, context = context
        let stage = MsgBlockHost.installed as? MsgBlockStage
        for box in surface.boxes {
            try MsgFault.hit(.componentMake)
            var frame = try MsgGeometry.frame(x: box.x, y: box.y, w: box.w, h: box.h)
            if MsgFault.shouldCorrupt(.componentMake) { frame.origin.x = .nan }
            guard frame.origin.x.isFinite, frame.origin.y.isFinite else { throw MsgSkipReason.layoutFailed }
            let make = { try components.component(for: box.kind).makeView(box, context) }
            // A box of an add-on's block: its view is the add-on's
            let view = try (box.block.extra == nil ? nil : stage?.view(box, self, make)) ?? make()
            view.frame = frame
            content.addSubview(view)
            blockViews.append(view)
            // A tappable block: a button for screen readers, called what its tap's label says
            if box.kind != .button, surface.hits.contains(where: { $0.box === box }) {
                (view as? MsgBoxView)?.makeTappable(label: box.block.tapLabelId.flatMap { prepared.env.texts[context.prefix + $0] })
            }
        }
        stage?.built(self)
    }

    /// Shows `other`, the same message with its add-on's block in another state, in place of what is shown: the same
    /// frame, new views for its boxes.
    func show(_ other: MsgSurfaceLayout) throws {
        for view in blockViews { view.removeFromSuperview() }
        blockViews.removeAll()
        surface = other
        try build()
        applyScale()
    }

    /// The words of a text id, as they are shown.
    func words(_ id: String?) -> String? { id.flatMap { context.prepared.env.texts[prefix + $0] } }

    /// An event of the add-on's block, with `fields`; `remember` 1 keeps that the message was revealed, 2 that its
    /// question was answered (by the grant it came with, else by the message). A preview leaves nothing behind.
    func record(_ type: String, _ fields: [String: Any], remember: Int) {
        guard let presenter = MsgPresenter.live else { return }
        presenter.events.add(type, message: message, fields: fields)
        if remember > 0, !message.isPreview {
            presenter.ledger.saw(remember == 1 ? "r:" + message.id : "q:" + message.counted)
            presenter.saveLedger()
        }
    }

    /// True when the message was revealed before on this phone (`kind` 1) or its question answered (2).
    func remembers(_ kind: Int) -> Bool {
        MsgPresenter.live?.ledger.hasSeen(kind == 1 ? "r:" + message.id : "q:" + message.counted) == true
    }

    /// True for a preview: what it does counts for nothing, and it is tried again from the start.
    var isPreview: Bool { message.isPreview }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize { bounds.size }

    /// The size of the surface at `width` points. Design-frame surfaces scale (to at most 540 points wide, an image banner 600, centred
    /// in a wider space); others keep the size they were laid out for (a new width needs a new layout).
    func size(forWidth width: CGFloat) -> CGSize {
        guard surface.mode.usesDesignFrame, width.isFinite, width > 0 else { return bounds.size }
        return CGSize(width: width, height: CGFloat(surface.height) * min(width, CGFloat(surface.mode.maxWidth)) / CGFloat(surface.width))
    }

    /// True when the surface can take `width` without a new layout.
    func fits(width: CGFloat) -> Bool {
        surface.mode.usesDesignFrame || abs(width - bounds.width) < 0.5
    }

    /// Scales a design-frame surface to a new width (rotation, split view): no layout, no decoding.
    func rescale(toWidth width: CGFloat) {
        guard surface.mode.usesDesignFrame, width.isFinite, width > 0 else { return }
        scale = min(width, CGFloat(surface.mode.maxWidth)) / CGFloat(surface.width)
        bounds.size = size(forWidth: width)
        applyScale()
        invalidateIntrinsicContentSize()
    }

    private func applyScale() {
        let factor = MsgGeometry.clean(scale, limit: 100, fallback: 1)
        // A slide's own colour behind it; and around a frame that is narrower than its space, the frame's own colour
        let around = surface.background ?? (bounds.width > content.bounds.width * factor + 0.5 ? surface.fill(else: nil) : nil)
        backgroundColor = around.map { UIColor(cgColor: $0.cgColor) }
        content.transform = CGAffineTransform(scaleX: factor, y: factor)
        content.center = CGPoint(x: bounds.midX, y: bounds.midY)
        // Where each tappable box answers to touches at this scale (44 points are more units on a smaller picture)
        var areas = surface.hits
        if abs(Double(factor) - surface.scale) > 1e-9 {
            var kept = ContiguousArray<MsgBox>()
            for area in areas { kept.append(area.box) }
            areas = MsgTapAreas.areas(kept, width: surface.width, height: surface.height, scale: Double(factor))
        }
        for (index, view) in blockViews.enumerated() where index < surface.boxes.count {
            guard let view = view as? MsgBoxView else { continue }
            view.setRenderScale(screenScale * factor, pointsPerUnit: factor)
            let box = surface.boxes[index]
            var reach: CGRect?
            for area in areas where area.box === box { reach = CGRect(x: area.x - box.x, y: area.y - box.y, width: area.w, height: area.h) }
            view.setReach(reach, around: CGRect(x: -box.x, y: -box.y, width: surface.width, height: surface.height))
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    @objc private func surfaceTapped() { onSurfaceTap?() }

    /// The button or tappable block whose area holds `point` (in this view), whether or not the surface itself
    /// takes touches (a story takes them for it).
    func tappable(at point: CGPoint) -> MsgBoxView? {
        for view in blockViews.reversed() {
            if let view = view as? MsgBoxView, view.isUserInteractionEnabled, view.point(inside: convert(point, to: view), with: nil) { return view }
        }
        return nil
    }

    /// Where the texts named in `ids` are drawn, in `view`: what a picture for the dashboard covers. A block's
    /// label (a countdown's, a progress bar's) is drawn in the block's own view, and covered with it.
    func rects(ofTexts ids: [String], in view: UIView) -> [CGRect] {
        var out: [CGRect] = []
        for (index, drawn) in blockViews.enumerated() where index < surface.boxes.count {
            let block = surface.boxes[index].block
            if let id = block.textId ?? block.labelId, ids.has(prefix + id) { out.append(drawn.convert(drawn.bounds, to: view)) }
        }
        return out
    }

    /// What is touched is at least 44 points across, without any box moving: a button's touch area reaches past the
    /// edge of the message, and a message that is tapped as a whole and is smaller than that takes touches from
    /// around it. (Inside the message a button's own area is its view's.)
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let hit = super.hitTest(point, with: event) { return hit }
        // (Only the view of a button or of a tappable block takes touches)
        for view in blockViews.reversed() where view.isUserInteractionEnabled && view.point(inside: convert(point, to: view), with: event) { return view }
        let reach = bounds.insetBy(dx: min(0, (bounds.width - 44) / 2), dy: min(0, (bounds.height - 44) / 2))
        return onSurfaceTap != nil && reach.contains(point) ? self : nil
    }

    // MARK: Reporting what was drawn

    /// Every block as it is on screen now: its box in the coordinates of `view` (nil: the window), in points,
    /// with its resolved colours and text facts. It is read from the views themselves, so it says what was drawn,
    /// not what was meant (the tests compare the two).
    func reportedBoxes(in view: UIView? = nil) -> [MsgReportedBox] {
        var reports: [MsgReportedBox] = []
        for (index, drawn) in blockViews.enumerated() where index < surface.boxes.count {
            var report = MsgReportedBox(surface.boxes[index], scale: Double(scale))
            let frame = drawn.convert(drawn.bounds, to: view)
            report.x = Double(frame.minX)
            report.y = Double(frame.minY)
            report.w = Double(frame.width)
            report.h = Double(frame.height)
            reports.append(report)
        }
        return reports
    }
}

/// The whole message as one button for screen readers: activating it taps the message.
@MainActor
final class MsgWholeTap: UIAccessibilityElement {
    override var accessibilityFrameInContainerSpace: CGRect {
        get { (accessibilityContainer as? UIView)?.bounds ?? .zero }
        set {}
    }

    override func accessibilityActivate() -> Bool {
        guard let tap = (accessibilityContainer as? MsgSurfaceView)?.onSurfaceTap else { return false }
        tap()
        return true
    }
}
