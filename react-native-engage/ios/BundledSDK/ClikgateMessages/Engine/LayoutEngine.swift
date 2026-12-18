import Foundation

/// What the engine needs to know about the moment and the phone. Captured on the main thread, used off it.
struct MsgLayoutEnvironment: Sendable {
    /// The width the message gets, in points (the place's width, the sheet's, the dialog's, the screen's).
    var width: Double
    /// The phone's text size setting as a factor (1.0 = normal), as the system gives it. Each surface takes its text
    /// scale from it: on the design frame from 1.0 up to the organisation's cap, for Match my app from 1.0 to 2.0.
    var textScale = 1.0
    /// The organisation's cap for the design frame (held to 1.15 to 1.3).
    var textScaleCap = 1.3
    var isRTL = false
    var isDark = false
    /// The words by text id, in the language to show, with placeholders already filled.
    var texts: [String: String] = [:]
    /// The pixel size of each image by asset id (an image without its own `aspect` keeps its shape).
    var imageSizes: [String: MsgPixelSize] = [:]
    /// Countdowns count down to their date from here.
    var now = Date()
    /// The goals this person has reached (progress blocks).
    var goalsDone: [String] = []
    /// The app's font family; nil for the phone's system font.
    var fontFamily: String?
    /// The blocks whose tap failed its check: drawn, without a tap.
    var untappable: [String] = []
}

struct MsgPixelSize: Sendable {
    var width: Int
    var height: Int
}

/// The caption above a countdown or a progress bar.
struct MsgCaption: Sendable {
    var text: MsgTextLines
    var fontSize: Double
    var height: Double
}

/// One block's box: where it is, how big, and everything needed to draw and to report it. Positions are in
/// layout units from the surface's top-left corner.
///
/// A reference type: the engine fills one in for each block and nothing changes it afterwards.
@_spi(ClikgateBlocks) public final class MsgBox: @unchecked Sendable {
    let id: String
    let kind: MsgBlockKind
    /// From the surface's top-left corner once the surface is finished (from the parent's corner before that).
    var x = 0.0, y = 0.0, w: Double, h: Double
    var parent: Int?
    var depth = 0
    var z = 0
    /// The block's own opacity multiplied by its ancestors'.
    var opacity = 1.0
    @_spi(ClikgateBlocks) public let style: MsgStyle
    /// The block as the layout describes it (its action, text ids, image fit).
    @_spi(ClikgateBlocks) public let block: MsgBlock

    // Text (heading, text, badge, button)
    var text: MsgTextLines?
    var fontSize: Double?
    /// The height of one line, in layout units.
    var lineHeight: Double?
    var textAlign = MsgAlign.start
    /// 1.0, or the factor the text was shrunk by to fit a fixed box (never below 0.85).
    var shrink = 1.0

    // Countdown and progress
    var caption: MsgCaption?
    var digits: String?
    var progressDone = 0
    var progressTotal = 0

    /// The boxes inside this one while the engine works. A finished surface holds its boxes as one list, and
    /// this is empty.
    fileprivate var children = ContiguousArray<MsgBox>()

    @_spi(ClikgateBlocks) public init(_ block: MsgBlock, _ style: MsgStyle, w: Double, h: Double) {
        id = block.id
        kind = block.kind
        self.w = w
        self.h = h
        self.style = style
        self.block = block
    }

    /// The corner radius as drawn: half the height for a pill, never more than half a side.
    var radius: Double { style.isPill ? h / 2 : min(style.cornerRadius, w / 2, h / 2) }

    /// For an add-on, by number: 0 x, 1 y, 2 w and 3 h (set while the box is laid out), then 4 its depth on a
    /// finished surface (read only).
    @_spi(ClikgateBlocks) public subscript(_ k: Int) -> Double {
        get { k == 0 ? x : k == 1 ? y : k == 2 ? w : k == 3 ? h : Double(depth) }
        set {
            switch k {
            case 0: x = newValue
            case 1: y = newValue
            case 2: w = newValue
            case 3: h = newValue
            default: break
            }
        }
    }

    /// For an add-on: a progress bar's numbers (done, of how many).
    @_spi(ClikgateBlocks) public func gauge(_ done: Int, _ total: Int) {
        progressDone = done
        progressTotal = total
    }

    /// For an add-on: the boxes inside this one while it is laid out.
    @_spi(ClikgateBlocks) public var parts: ContiguousArray<MsgBox> {
        get { children }
        set { children = newValue }
    }
}

/// The surfaces of a message. (A list of objects that is never handed to Objective-C: its own kind of list, which
/// needs none of the checks a plain one makes at every read.)
typealias MsgSurfaces = ContiguousArray<MsgSurfaceLayout>

/// One finished surface: a message, or one carousel slide. A reference type, filled in once by the engine.
@_spi(ClikgateBlocks) public final class MsgSurfaceLayout: @unchecked Sendable {
    let slideId: String?
    let mode: MsgDesignMode
    /// The surface in layout units.
    let width: Double
    var height: Double
    /// Layout units to points: the available width (at most 540; 600 for an image banner) ÷ 360 on the design
    /// frame, 1 for Match my app.
    let scale: Double
    /// What the font sizes of this surface were multiplied by.
    let textScale: Double
    /// In paint order (a parent before its children; layered children by `z`).
    @_spi(ClikgateBlocks) public let boxes: ContiguousArray<MsgBox>
    let rootId: String
    /// A carousel slide's own background colour.
    let background: MsgColor?
    /// The boxes that take a tap, each with the area it answers to, in box order; and the ids of the ones that
    /// would have but lost theirs (they overlapped another, or were past the fourth).
    var hits = ContiguousArray<MsgHitArea>()
    var tapDropped: [String] = []

    init(slideId: String?, mode: MsgDesignMode, width: Double, height: Double, scale: Double, textScale: Double, boxes: ContiguousArray<MsgBox>,
         rootId: String, background: MsgColor?) {
        self.slideId = slideId
        self.mode = mode
        self.width = width
        self.height = height
        self.scale = scale
        self.textScale = textScale
        self.boxes = boxes
        self.rootId = rootId
        self.background = background
    }

    var pointWidth: Double { width * scale }
    var pointHeight: Double { height * scale }
}

/// Works out every block's box from a layout description: pure arithmetic, off the main thread, inside a time
/// limit.
///
/// The rules are the published layout rules every Clikgate renderer follows, so a Custom design or an Image
/// banner lands where the design put it on every phone:
/// - **Frame.** Custom design and Image banners are laid out 360 units wide and scaled evenly to the available
///   width (never past 540; an image banner 600). Match my app is laid out at the available width itself.
/// - **Containers.** Vertical: children top to bottom with `spacing` between and `padding` around; a child lines
///   up by its own `align`, else the container's (default start). Horizontal: buttons, badges, icons, spacers,
///   dividers and anything with a `width` keep their width (an equal share each when they don't fit together, and
///   what the narrower ones leave goes to the others, once); the rest share what's left equally; with nothing that
///   shares, `justify` places them; children line up vertically by `align` (default center). Layered: children
///   sit at their `position`; the container is as tall as its lowest child.
/// - **Text.** Cleaned, then broken into lines as ``MsgTextBreaker`` says; each line is exactly font size × line
///   height tall. Font sizes are multiplied by the text scale; padding, spacing and positions are not.
/// - **Fixed boxes.** Text in a box with a fixed height that doesn't fit shrinks in steps of 1 % down to 85 %
///   (when the layout says "shrink"), then the box grows. Text is never cut.
/// - **Right-to-left** languages mirror every box.
/// - **Carousels.** Every slide is as tall as the tallest: an Image banner slide is centred in that height, any
///   other slide's root takes it.
///
/// The shared limits refuse a message (it throws, and the guard turns that into a skipped message): a picture
/// without pixels or a text of more than 2,000 characters in any root, shown or not; after layout a block of more
/// than 200 lines, a frame taller than 4,000 units, a box edge outside −360 to 4,360 units. A time limit is
/// checked at every block and every word.
struct MsgLayoutEngine: Sendable {
    /// Text that doesn't fit a fixed box is tried at 99 %, 98 % and so on down to this, in whole per cent.
    static let smallestShrinkPercent = 85
    /// The reference renderer's own allowance for rounding.
    static let epsilon = MsgTextBreaker.epsilon

    let measurer: MsgTextMeasuring
    let styles: MsgStyleResolving

    init(measurer: MsgTextMeasuring, styles: MsgStyleResolving) {
        self.measurer = measurer
        self.styles = styles
    }

    /// One surface for a message; one per slide for a carousel (all the same height in points).
    func layout(_ layout: MsgLayout, env: MsgLayoutEnvironment, deadline: MsgDeadline) throws -> MsgSurfaces {
        try MsgFault.hit(.layout)
        guard env.width.isFinite, env.width >= 1, env.width <= MsgLimits.maxCoordinate else { throw MsgSkipReason.layoutFailed }
        // Every root of the message, shown or not (a rotating place's messages are each refused on their own)
        let whole = layout.original ?? layout
        var refused = Self.refusal(whole.root, env, "") ?? Self.refusal(whole.darkRoot, env, "")
        for slide in whole.slides where slide.prefix.isEmpty {
            refused = refused ?? Self.refusal(slide.root, env, "") ?? Self.refusal(slide.darkRoot, env, "")
        }
        if let reason = refused { throw reason }
        if layout.format == .inlineCarousel {
            return try carousel(layout, env: env, deadline: deadline)
        }
        guard let root = layout.root.map({ Self.root($0, dark: layout.darkRoot, mode: layout.mode, isDark: env.isDark) }) else {
            throw MsgSkipReason.invalidLayout
        }
        let pass = Pass(engine: self, env: env, mode: layout.mode, shrinks: layout.shrinksText, deadline: deadline)
        if layout.format.isInline { pass.most = MsgLimits.columnWidth }
        let one = { (state: String?) throws -> MsgSurfaceLayout in
            pass.state = state
            let surface = try pass.surface(root, slideId: nil, background: layout.background, fixedHeight: nil)
            try Self.check(surface)
            surface.resolveTaps(untappable: env.untappable, prefix: "")
            return surface
        }
        // A message with an add-on's block is laid out in every state of the block, and must fit in each
        return [try MsgBlockHost.installed?.plan(layout, one) ?? one(nil)]
    }

    private func carousel(_ layout: MsgLayout, env: MsgLayoutEnvironment, deadline: MsgDeadline) throws -> MsgSurfaces {
        var passes = ContiguousArray<Pass>()
        // Every slide is as tall as the tallest (compared in points: slides may be on different frames)
        var tallest = 0.0
        for slide in layout.slides {
            let pass = Pass(engine: self, env: env, mode: slide.mode, shrinks: slide.shrinks ?? layout.shrinksText, deadline: deadline)
            pass.prefix = slide.prefix
            pass.most = MsgLimits.columnWidth
            // A message of a rotating place is refused on its own, and the others still show
            let alone = !slide.prefix.isEmpty
            if alone, Self.refusal(slide.root, env, slide.prefix) ?? Self.refusal(slide.darkRoot, env, slide.prefix) != nil { continue }
            let surface = try pass.surface(Self.root(slide.root, dark: slide.darkRoot, mode: slide.mode, isDark: env.isDark), slideId: slide.id,
                                           background: slide.background, fixedHeight: nil)
            if alone, Self.problem(surface) != nil { continue }
            tallest = max(tallest, surface.pointHeight)
            passes.append(pass)
        }
        var surfaces = MsgSurfaces()
        for pass in passes {
            guard var surface = pass.made, let root = pass.root else { continue }
            var height = tallest / surface.scale
            if abs(height - surface.height) <= 1e-9 {
                // The same height, but for the noise of converting units
                height = surface.height
            } else if surface.mode == .imageBanner {
                let offset = (height - surface.height) / 2
                for box in surface.boxes { box.y += offset }
            } else {
                // The card fills the slide: its root takes the shared height, its content stays at the top
                surface = try pass.surface(root, slideId: surface.slideId, background: surface.background, fixedHeight: height)
            }
            surface.height = height
            try Self.check(surface)
            surface.resolveTaps(untappable: env.untappable, prefix: pass.prefix)
            surfaces.append(surface)
        }
        return surfaces
    }

    /// The dark design when the phone is in dark mode and the Custom design has one; else the design itself.
    private static func root(_ root: MsgBlock, dark: MsgBlock?, mode: MsgDesignMode, isDark: Bool) -> MsgBlock {
        if isDark, mode == .custom, let dark = dark { return dark }
        return root
    }

    /// The words of a text id as they are laid out: filled already, then cleaned. An unknown id (a caption's) is empty.
    static func words(_ id: String?, _ env: MsgLayoutEnvironment, _ prefix: String) -> String {
        MsgTextBreaker.clean(id.flatMap { env.texts[prefix + $0] } ?? "")
    }

    /// Why a tree is refused before layout: a heading, text, badge or button whose text id has no words (a caption
    /// without words is empty), a picture without pixels, a text or caption of more than 2,000 characters. Nil when it
    /// isn't.
    private static func refusal(_ block: MsgBlock?, _ env: MsgLayoutEnvironment, _ prefix: String) -> MsgSkipReason? {
        guard let block = block else { return nil }
        if let id = block.textId, env.texts[prefix + id] == nil { return .textMissing }
        if let size = block.assetId.flatMap({ env.imageSizes[$0] }), size.width <= 0 || size.height <= 0 { return .invalidLayout }
        if max(MsgTextBreaker.length(words(block.textId, env, prefix)), MsgTextBreaker.length(words(block.labelId, env, prefix))) > MsgLimits.maxBlockText {
            return .limitExceeded
        }
        for child in block.children {
            if let reason = refusal(child, env, prefix) { return reason }
        }
        return nil
    }

    /// The shared limits after layout, and the last line of defence before a view ever sees these numbers: the
    /// frame at most 4,000 units tall, at most 200 lines a block, every edge finite and within −360 to 4,360 units.
    private static func problem(_ surface: MsgSurfaceLayout) -> MsgSkipReason? {
        guard surface.height >= 0, surface.height <= MsgLimits.maxSurfaceHeight else { return .limitExceeded }
        for box in surface.boxes {
            guard (box.text?.count ?? 0) <= MsgLimits.maxLines, (box.caption?.text.count ?? 0) <= MsgLimits.maxLines,
                  (box.x + box.y + box.w + box.h).isFinite, min(box.x, box.y) >= -360, max(box.x + box.w, box.y + box.h) <= 4_360 else { return .limitExceeded }
        }
        return nil
    }

    private static func check(_ surface: MsgSurfaceLayout) throws {
        if let reason = problem(surface) { throw reason }
    }
}

/// One surface being laid out, and what it is laid out with.
private final class Pass: MsgBlockLaying {
    let engine: MsgLayoutEngine
    let env: MsgLayoutEnvironment
    let mode: MsgDesignMode
    let shrinks: Bool
    let deadline: MsgDeadline
    /// The text size factor of this surface: from 1.0 up to the cap on the design frame (per slide, as each slide
    /// has its frame), up to 2.0 for Match my app; a setting that isn't a number is 1.0.
    let textScale: Double
    /// What stands before the surface's text ids in the words (a slide of a rotating place).
    var prefix = ""
    /// The widest Match my app is laid out (an inline message's column in a wide place).
    var most = Double.infinity
    /// The state an add-on's block is laid out in (nil: its first).
    var state: String?
    /// The root last laid out, and its surface.
    private(set) var root: MsgBlock?
    private(set) var made: MsgSurfaceLayout?

    init(engine: MsgLayoutEngine, env: MsgLayoutEnvironment, mode: MsgDesignMode, shrinks: Bool, deadline: MsgDeadline) {
        self.engine = engine
        self.env = env
        self.mode = mode
        self.shrinks = shrinks
        self.deadline = deadline
        let cap = env.textScaleCap.isFinite ? min(max(env.textScaleCap, 1.15), 1.3) : 1.3
        textScale = min(max(env.textScale.isFinite ? env.textScale : 1, 1), mode.usesDesignFrame ? cap : 2)
    }

    private enum Parent { case vertical, horizontal, layered }

    func surface(_ root: MsgBlock, slideId: String?, background: MsgColor?, fixedHeight: Double?) throws -> MsgSurfaceLayout {
        let available = env.width
        let width = mode.usesDesignFrame ? MsgLimits.designWidth : min(available, most)
        let laid = try lay(root, maxWidth: width, parent: .vertical, fixedWidth: nil, fixedHeight: fixedHeight, isRoot: true, depth: 1)
        var boxes = ContiguousArray<MsgBox>()
        flatten(laid, x: 0, y: 0, parent: nil, depth: 0, opacity: 1, parentAlign: nil, inRow: false, into: &boxes)
        if env.isRTL {
            for box in boxes {
                box.x = width - box.x - box.w
                switch box.textAlign {
                case .start: box.textAlign = .end
                case .end: box.textAlign = .start
                case .center: break
                }
            }
        }
        self.root = root
        let made = MsgSurfaceLayout(slideId: slideId, mode: mode, width: width, height: laid.h,
                                    scale: mode.usesDesignFrame ? min(available, mode.maxWidth) / width : 1, textScale: textScale,
                                    boxes: boxes, rootId: root.id, background: background)
        self.made = made
        return made
    }

    // MARK: Blocks

    private func lay(_ block: MsgBlock, maxWidth: Double, parent: Parent, fixedWidth: Double?, fixedHeight: Double?,
                     isRoot: Bool = false, depth: Int) throws -> MsgBox {
        try deadline.check()
        try MsgFault.hit(.style)
        let style = try block.look ?? engine.styles.style(for: block, mode: mode, isRoot: isRoot, isDark: env.isDark)
        if block.extra != nil, let box = try MsgBlockHost.installed?.lay(block, self, style, maxWidth, fixedWidth, fixedHeight) { return box }
        var fixedHeight = fixedHeight
        if fixedHeight == nil, let height = style.height, block.kind.isText || block.kind.isLabel { fixedHeight = height }
        let ownWidth = style.width.map { min($0, maxWidth) } ?? maxWidth

        switch block.kind {
        case .container:
            return try container(block, style, fixedWidth ?? ownWidth, fixedHeight, depth: depth)
        case .heading, .text:
            return try text(block, style, fixedWidth ?? ownWidth, fixedHeight)
        case .badge, .button:
            return try label(block, style, maxWidth: maxWidth, fixedWidth: fixedWidth, fixedHeight: fixedHeight)
        case .image:
            let width = fixedWidth ?? ownWidth
            // Its own shape, else the picture's (held to 0.1 to 10), else 16:9
            var aspect = block.aspect ?? 16.0 / 9.0
            if block.aspect == nil, let size = block.assetId.flatMap({ env.imageSizes[$0] }), size.width > 0, size.height > 0 {
                aspect = min(max(Double(size.width) / Double(size.height), 0.1), 10)
            }
            return MsgBox(block, style, w: width, h: fixedHeight ?? style.height ?? width / aspect)
        case .icon:
            let width = fixedWidth ?? min(style.width ?? style.iconSize, maxWidth)
            return MsgBox(block, style, w: width, h: fixedHeight ?? style.height ?? style.iconSize)
        case .divider:
            if parent == .horizontal { return MsgBox(block, style, w: min(style.width ?? 1, maxWidth), h: 0) }
            return MsgBox(block, style, w: fixedWidth ?? ownWidth, h: fixedHeight ?? style.height ?? 1)
        case .spacer:
            let size = MsgDesignFrameStyles.spacerSizes[block.spacerSize] ?? 16
            if parent == .horizontal { return MsgBox(block, style, w: min(size, maxWidth), h: 0) }
            return MsgBox(block, style, w: fixedWidth ?? maxWidth, h: fixedHeight ?? size)
        case .countdown:
            return try countdown(block, style, fixedWidth ?? ownWidth, fixedHeight)
        case .progress:
            return try progress(block, style, fixedWidth ?? ownWidth, fixedHeight)
        }
    }

    /// A countdown that has ended and hides at its end takes no space.
    private func isVisible(_ block: MsgBlock) -> Bool {
        if block.kind == .countdown, block.hidesAtEnd, let target = block.countdownTo, target <= env.now { return false }
        return true
    }

    private func container(_ block: MsgBlock, _ style: MsgStyle, _ width: Double, _ fixedHeight: Double?, depth: Int) throws -> MsgBox {
        let pad = style.padding
        let inner = max(0, width - pad.left - pad.right)
        var children = ContiguousArray<MsgBlock>()
        for child in block.children where isVisible(child) { children.append(child) }
        let least = max(style.height ?? 0, fixedHeight ?? 0)
        let laid = MsgBox(block, style, w: width, h: 0)
        switch block.direction {
        case .layered:
            var lowest = 0.0
            for child in children {
                // Positions belong to the design frame; Match my app has none. Without `w`, a child reaches the right edge
                let position = mode == .matchApp ? nil : child.style.position
                let childWidth = position.map { $0.w ?? max(0, width - $0.x) } ?? width
                let item = try lay(child, maxWidth: childWidth, parent: .layered, fixedWidth: childWidth,
                                   fixedHeight: position?.h, depth: depth + 1)
                item.z = position?.z ?? 0
                item.x = position?.x ?? 0
                item.y = position?.y ?? 0
                laid.children.append(item)
                lowest = max(lowest, item.y + item.h)
            }
            laid.h = max(lowest, least)
        case .horizontal:
            let content = try row(children, style, justify: block.style.justify, inner: inner,
                                  leastInnerHeight: max(0, least - pad.top - pad.bottom), depth: depth, into: laid)
            laid.h = max(content + pad.top + pad.bottom, least)
        case .vertical:
            var y = pad.top
            for (index, child) in children.enumerated() {
                let item = try lay(child, maxWidth: inner, parent: .vertical, fixedWidth: nil, fixedHeight: nil, depth: depth + 1)
                item.x = pad.left + Self.offset(item.style.align ?? style.align ?? .start, inner, item.w)
                item.y = y
                laid.children.append(item)
                y += item.h + (index < children.count - 1 ? style.spacing : 0)
            }
            laid.h = max(y + pad.bottom, least)
        }
        return laid
    }

    /// A text block, an image, a container, a countdown or a progress bar without a width of its own stretches.
    private func isFlexible(_ block: MsgBlock) -> Bool {
        if block.style.width ?? block.look?.width != nil { return false }
        switch block.kind {
        case .heading, .text, .container, .progress, .countdown, .image: return true
        default: return false
        }
    }

    /// A row. The children that keep their own width come first; the others share what is left equally.
    private func row(_ children: ContiguousArray<MsgBlock>, _ style: MsgStyle, justify: Int, inner: Double, leastInnerHeight: Double,
                     depth: Int, into laid: MsgBox) throws -> Double {
        let count = children.count
        let gaps = style.spacing * Double(max(0, count - 1))
        let epsilon = MsgLayoutEngine.epsilon
        // The children that keep their width, in order, each in `cap`: first the whole width; too wide together, an
        // equal share each; then what the narrower ones leave goes to the others (those no narrower than `again`), once
        var fixed = ContiguousArray<MsgBox>()
        var used = 0.0, cap = inner, again = -Double.infinity
        for round in 0..<3 {
            used = 0
            var at = 0, narrow = 0.0, narrowCount = 0
            for child in children where !isFlexible(child) {
                if round == 0 || fixed[at].w >= again - epsilon {
                    let item = try lay(child, maxWidth: cap, parent: .horizontal, fixedWidth: nil, fixedHeight: nil, depth: depth + 1)
                    if round == 0 { fixed.append(item) } else { fixed[at] = item }
                }
                used += fixed[at].w
                if fixed[at].w < cap - epsilon {
                    narrow += fixed[at].w
                    narrowCount += 1
                }
                at += 1
            }
            if round == 0 {
                guard !fixed.isEmpty, used + gaps > inner + epsilon else { break }
                cap = max(0, (inner - gaps) / Double(fixed.count))
            } else if round == 1 {
                guard narrowCount > 0, narrowCount < fixed.count else { break }
                again = cap
                cap = max(0, (inner - gaps - narrow) / Double(fixed.count - narrowCount))
            }
        }
        let flexibleCount = count - fixed.count
        let share = flexibleCount == 0 ? 0 : max(0, inner - gaps - used) / Double(flexibleCount)
        var content = 0.0
        var next = 0
        for child in children {
            let item: MsgBox
            if isFlexible(child) {
                item = try lay(child, maxWidth: share, parent: .horizontal, fixedWidth: share, fixedHeight: nil, depth: depth + 1)
            } else {
                item = fixed[next]
                next += 1
            }
            laid.children.append(item)
            if item.kind != .divider, item.kind != .spacer { content = max(content, item.h) }
        }
        let innerHeight = max(content, leastInnerHeight)
        // Nothing shares the row and space is left: `justify` places the children (start, center, end, between)
        var x = style.padding.left, extra = 0.0
        let slack = inner - gaps - used
        if flexibleCount == 0, slack > epsilon {
            switch justify {
            case 1: x += slack / 2
            case 2: x += slack
            case 3 where count > 1: extra = slack / Double(count - 1)
            default: break
            }
        }
        for (index, item) in laid.children.enumerated() {
            item.x = x
            item.y = style.padding.top
            if item.kind == .divider || item.kind == .spacer {
                item.h = innerHeight
            } else {
                item.y += Self.offset(item.style.align ?? style.align ?? .center, innerHeight, item.h)
            }
            x += item.w + (index < count - 1 ? style.spacing + extra : 0)
        }
        return innerHeight
    }

    // MARK: What an add-on lays out with

    var modeNumber: Int { mode.rawValue }

    func lay(_ block: MsgBlock, _ width: Double, _ root: Bool) throws -> MsgBox {
        try lay(block, maxWidth: width, parent: .vertical, fixedWidth: width, fixedHeight: nil, isRoot: root, depth: 1)
    }

    func container(_ block: MsgBlock, _ style: MsgStyle, _ width: Double, _ height: Double?) throws -> MsgBox {
        try container(block, style, width, height, depth: 1)
    }

    func style(_ block: MsgBlock) throws -> MsgStyle {
        try engine.styles.style(for: block, mode: mode, isRoot: false, isDark: env.isDark)
    }

    func width(_ textId: String?, _ size: Double, _ weight: Int) throws -> Double {
        let style = MsgStyle()
        style.fontWeight = weight
        return try natural(words(textId), style, size: size)
    }

    // MARK: Text

    private func words(_ textId: String?) -> String { MsgLayoutEngine.words(textId, env, prefix) }

    private func font(_ style: MsgStyle, size: Double) -> MsgFontSpec {
        MsgFontSpec(family: env.fontFamily, weight: style.fontWeight, size: size)
    }

    /// A label's one-line width: its widest paragraph, without break spaces at either end.
    private func natural(_ text: String, _ style: MsgStyle, size: Double) throws -> Double {
        try lines(text, width: .infinity, style, size: size).widest
    }

    private func lines(_ text: String, width: Double, _ style: MsgStyle, size: Double) throws -> MsgTextLines {
        var failure: Error?
        let spec = font(style, size: size)
        let measurer = engine.measurer
        let result = try MsgTextBreaker.lines(text, width: width, deadline: deadline) { line in
            let measured = measurer.width(line, font: spec, letterSpacing: style.letterSpacing)
            if !measured.isFinite { failure = MsgSkipReason.layoutFailed }
            return measured.isFinite ? max(0, measured) : 0
        }
        try MsgFault.hit(.textMeasure)
        if let failure = failure ?? (MsgFault.shouldCorrupt(.textMeasure) ? MsgSkipReason.layoutFailed : nil) { throw failure }
        return result
    }

    /// The text's lines at its size, or shrunk to fit `room` (the text's height in a fixed box).
    private func fit(_ text: String, width: Double, size: Double, _ style: MsgStyle, room: Double?) throws -> (MsgTextLines, Double, Double) {
        let laid = try lines(text, width: width, style, size: size)
        guard let room = room, shrinks, Double(laid.count) * size * style.lineHeight > room + MsgLayoutEngine.epsilon else {
            return (laid, size, 1)
        }
        var smallest = laid
        var percent = 99
        while true {
            let factor = Double(percent) / 100
            smallest = try lines(text, width: width, style, size: size * factor)
            if percent == MsgLayoutEngine.smallestShrinkPercent || Double(smallest.count) * size * factor * style.lineHeight <= room + MsgLayoutEngine.epsilon {
                return (smallest, size * factor, factor)
            }
            percent -= 1
        }
    }

    /// A box of text: its lines, each exactly font size × line height tall, inside the padding.
    private func textBox(_ block: MsgBlock, _ style: MsgStyle, _ width: Double, _ fitted: (MsgTextLines, Double, Double), least: Double) -> MsgBox {
        let pad = style.padding
        let lineHeight = fitted.1 * style.lineHeight
        let laid = MsgBox(block, style, w: width, h: max(Double(fitted.0.count) * lineHeight + pad.top + pad.bottom, least))
        laid.text = fitted.0
        laid.fontSize = fitted.1
        laid.lineHeight = lineHeight
        laid.shrink = fitted.2
        return laid
    }

    private func text(_ block: MsgBlock, _ style: MsgStyle, _ width: Double, _ fixedHeight: Double?) throws -> MsgBox {
        let pad = style.padding
        let inner = max(0, width - pad.left - pad.right)
        let room = fixedHeight.map { $0 - pad.top - pad.bottom }
        let fitted = try fit(words(block.textId), width: inner, size: style.fontSize * textScale, style, room: room)
        return textBox(block, style, width, fitted, least: fixedHeight ?? 0)
    }

    /// Badges and buttons: as wide as their widest line plus padding, never wider than their space.
    private func label(_ block: MsgBlock, _ style: MsgStyle, maxWidth: Double, fixedWidth: Double?, fixedHeight: Double?) throws -> MsgBox {
        let text = words(block.textId)
        let pad = style.padding
        var size = style.fontSize * textScale
        let given = fixedWidth ?? style.width.map { min($0, maxWidth) }
        let room = max(0, (given ?? maxWidth) - pad.left - pad.right)
        var factor = 1.0
        var natural = try natural(text, style, size: size)
        if natural > room + MsgLayoutEngine.epsilon, shrinks {
            var percent = 99
            while true {
                factor = Double(percent) / 100
                if try self.natural(text, style, size: size * factor) <= room + MsgLayoutEngine.epsilon || percent == MsgLayoutEngine.smallestShrinkPercent { break }
                percent -= 1
            }
            size *= factor
            natural = try self.natural(text, style, size: size)
        }
        let laidText = try lines(text, width: room, style, size: size)
        let width = given ?? (laidText.count <= 1 ? min(maxWidth, natural + pad.left + pad.right) : maxWidth)
        return textBox(block, style, width, (laidText, size, factor), least: max(style.minHeight, fixedHeight ?? 0))
    }

    private func caption(_ block: MsgBlock, width: Double) throws -> MsgCaption? {
        guard block.labelId != nil else { return nil }
        let size = MsgDesignFrameStyles.captionSize * textScale
        let style = MsgStyle()
        style.fontSize = MsgDesignFrameStyles.captionSize
        style.lineHeight = MsgDesignFrameStyles.captionLineHeight
        style.fontWeight = 400
        let text = try lines(words(block.labelId), width: width, style, size: size)
        return MsgCaption(text: text, fontSize: size, height: Double(text.count) * size * MsgDesignFrameStyles.captionLineHeight)
    }

    private func countdown(_ block: MsgBlock, _ style: MsgStyle, _ width: Double, _ fixedHeight: Double?) throws -> MsgBox {
        let caption = try caption(block, width: width)
        let size = style.fontSize * textScale
        let height = (caption?.height ?? 0) + (caption == nil ? 0 : MsgDesignFrameStyles.countdownGap) + size * style.lineHeight
        let laid = MsgBox(block, style, w: width, h: max(height, fixedHeight ?? 0))
        laid.caption = caption
        laid.fontSize = size
        laid.digits = MsgLayoutEngine.countdownText(to: block.countdownTo ?? env.now, from: env.now)
        return laid
    }

    private func progress(_ block: MsgBlock, _ style: MsgStyle, _ width: Double, _ fixedHeight: Double?) throws -> MsgBox {
        let caption = try caption(block, width: width)
        let height = (caption?.height ?? 0) + (caption == nil ? 0 : MsgDesignFrameStyles.progressGap) + MsgDesignFrameStyles.progressBar
        let laid = MsgBox(block, style, w: width, h: max(height, fixedHeight ?? 0))
        laid.caption = caption
        laid.progressTotal = block.goalKeys.count
        for key in block.goalKeys where env.goalsDone.has(key) { laid.progressDone += 1 }
        return laid
    }

    // MARK: Placing

    private static func offset(_ align: MsgAlign, _ space: Double, _ size: Double) -> Double {
        switch align {
        case .center: return (space - size) / 2
        case .end: return space - size
        case .start: return 0
        }
    }

    /// Puts `box` and everything inside it on the surface's list, in paint order, at its place on the surface.
    /// Its text alignment: its own `text_align`; else centred for a badge or a button; else its own `align`, else
    /// its parent's, unless its parent is a row (there `align` is vertical); else start.
    private func flatten(_ box: MsgBox, x: Double, y: Double, parent: Int?, depth: Int, opacity: Double,
                         parentAlign: MsgAlign?, inRow: Bool, into boxes: inout ContiguousArray<MsgBox>) {
        let style = box.style
        box.x = x
        box.y = y
        box.parent = parent
        box.depth = depth
        box.opacity = opacity * style.opacity
        box.textAlign = style.textAlign ?? (box.kind.isLabel ? .center : nil) ?? (inRow ? nil : style.align ?? parentAlign) ?? .start
        let index = boxes.count
        boxes.append(box)
        var children = box.children
        box.children = ContiguousArray<MsgBox>()
        if box.block.direction == .layered {
            // Painted by z, in the layout's own order where z is equal
            var place = 1
            while place < children.count {
                var at = place
                while at > 0, children[at - 1].z > children[at].z {
                    children.swapAt(at - 1, at)
                    at -= 1
                }
                place += 1
            }
        }
        for child in children {
            flatten(child, x: x + child.x, y: y + child.y, parent: index, depth: depth + 1, opacity: box.opacity,
                    parentAlign: style.align, inRow: box.block.direction == .horizontal, into: &boxes)
        }
    }
}

extension MsgLayoutEngine {
    /// `1d 02:03:04`: days, then hours, minutes and whole seconds left, rounded down (all zero once it has ended).
    static func countdownText(to target: Date, from now: Date) -> String {
        let left = Int(max(0, min(target.timeIntervalSince(now), 1e15)))
        return String(format: "%ldd %02ld:%02ld:%02ld", left / 86_400, left % 86_400 / 3_600, left % 3_600 / 60, left % 60)
    }
}
