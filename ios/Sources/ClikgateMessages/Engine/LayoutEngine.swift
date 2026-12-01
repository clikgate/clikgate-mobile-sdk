import Foundation

/// What the engine needs to know about the moment and the phone. Captured on the main thread, used off it.
struct MsgLayoutEnvironment: Sendable {
    /// The width the message gets, in points (the place's width, the sheet's, the dialog's, the screen's).
    var width: Double
    /// The phone's text size setting as a factor (1.0 = normal).
    var textScale = 1.0
    /// The most text grows on the design frame (the organisation's cap, 1.15 to 1.3). Match my app follows the
    /// phone's setting whole, as the app's own text does.
    var textScaleCap = 3.0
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
final class MsgBox: @unchecked Sendable {
    let id: String
    let kind: MsgBlockKind
    /// From the surface's top-left corner once the surface is finished (from the parent's corner before that).
    var x = 0.0, y = 0.0, w: Double, h: Double
    var parent: Int?
    var depth = 0
    var z = 0
    /// The block's own opacity multiplied by its ancestors'.
    var opacity = 1.0
    let style: MsgStyle
    /// The block as the layout describes it (its action, text ids, image fit).
    let block: MsgBlock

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

    fileprivate init(_ block: MsgBlock, _ style: MsgStyle, w: Double, h: Double) {
        id = block.id
        kind = block.kind
        self.w = w
        self.h = h
        self.style = style
        self.block = block
    }

    /// The corner radius as drawn: half the height for a pill, never more than half a side.
    var radius: Double { style.isPill ? h / 2 : min(style.cornerRadius, w / 2, h / 2) }
}

/// The surfaces of a message. (A list of objects that is never handed to Objective-C: its own kind of list, which
/// needs none of the checks a plain one makes at every read.)
typealias MsgSurfaces = ContiguousArray<MsgSurfaceLayout>

/// One finished surface: a message, or one carousel slide. A reference type, filled in once by the engine.
final class MsgSurfaceLayout: @unchecked Sendable {
    let slideId: String?
    let mode: MsgDesignMode
    /// The surface in layout units.
    let width: Double
    var height: Double
    /// Layout units to points: the available width ÷ 360 on the design frame, 1 for Match my app.
    let scale: Double
    /// In paint order (a parent before its children; layered children by `z`).
    let boxes: ContiguousArray<MsgBox>
    let rootId: String
    /// A carousel slide's own background colour.
    let background: MsgColor?

    init(slideId: String?, mode: MsgDesignMode, width: Double, height: Double, scale: Double, boxes: ContiguousArray<MsgBox>, rootId: String, background: MsgColor?) {
        self.slideId = slideId
        self.mode = mode
        self.width = width
        self.height = height
        self.scale = scale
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
/// The rules are the published design-frame rules every Clikgate renderer follows, so a Custom design or an Image
/// banner lands within one unit of the design on every phone:
/// - **Frame.** Custom design and Image banners are laid out 360 units wide and scaled evenly to the available
///   width. Match my app is laid out at the available width itself.
/// - **Containers.** Vertical: children top to bottom with `spacing` between and `padding` around; a child lines
///   up by its own `align`, else the container's (default start). Horizontal: buttons, badges, icons, spacers,
///   dividers and anything with a `width` keep their width, the rest share what's left equally; children line up
///   vertically by `align` (default center). Layered: children sit at their `position`; the container is as tall
///   as its lowest child.
/// - **Text.** Fills its width; lines break as ``MsgTextBreaker`` says; each line is exactly font size × line
///   height tall. Font sizes are multiplied by the text scale; padding, spacing and positions are not.
/// - **Fixed boxes.** Text in a box with a fixed height that doesn't fit shrinks in steps of 1 % down to 85 %
///   (when the layout says "shrink"), then the box grows. Text is never cut.
/// - **Right-to-left** languages mirror every box.
/// - **Carousels.** Every slide is as tall as the tallest; an Image banner slide is centred in that height.
///
/// Hard limits apply here as well as in the parser: a block budget, a nesting limit, a text budget, a time limit
/// checked at every block and every word, and a final check that every number is finite and in range. Anything
/// over a limit throws, and the guard turns that into a skipped message.
struct MsgLayoutEngine: Sendable {
    /// Text that doesn't fit a fixed box is tried at 99 %, 98 % and so on down to this, in whole per cent.
    static let smallestShrinkPercent = 85
    /// The reference renderer's own allowance for rounding.
    static let epsilon = MsgTextBreaker.epsilon
    /// 1,000 characters per language, plus room for the values that fill placeholders.
    static let maxResolvedCharacters = MsgLimits.maxTextCharacters + 400

    let measurer: MsgTextMeasuring
    let styles: MsgStyleResolving

    init(measurer: MsgTextMeasuring, styles: MsgStyleResolving) {
        self.measurer = measurer
        self.styles = styles
    }

    /// One surface for a message; one per slide for a carousel (all the same height in points).
    func layout(_ layout: MsgLayout, env: MsgLayoutEnvironment, deadline: MsgDeadline) throws -> MsgSurfaces {
        try MsgFault.hit(.layout)
        guard env.width.isFinite, env.width >= 1, env.width <= MsgLimits.maxCoordinate,
              env.textScale.isFinite, (0.5...3).contains(env.textScale) else { throw MsgSkipReason.layoutFailed }
        if layout.format == .inlineCarousel {
            return try carousel(layout, env: env, deadline: deadline)
        }
        guard let root = Self.root(layout.root, dark: layout.darkRoot, mode: layout.mode, isDark: env.isDark) else {
            throw MsgSkipReason.invalidLayout
        }
        let pass = Pass(engine: self, env: env, mode: layout.mode, shrinks: layout.shrinksText, deadline: deadline)
        let surface = try pass.surface(root, slideId: nil, width: env.width, background: nil)
        try Self.check(surface)
        return [surface]
    }

    private func carousel(_ layout: MsgLayout, env: MsgLayoutEnvironment, deadline: MsgDeadline) throws -> MsgSurfaces {
        guard !layout.slides.isEmpty, layout.slides.count <= MsgLimits.maxSlides else { throw MsgSkipReason.limitExceeded }
        var surfaces = MsgSurfaces()
        // Every slide is as tall as the tallest (compared in points: slides may be on different frames)
        var tallest = 0.0
        for slide in layout.slides {
            guard let root = Self.root(slide.root, dark: slide.darkRoot, mode: slide.mode, isDark: env.isDark) else {
                throw MsgSkipReason.invalidLayout
            }
            let pass = Pass(engine: self, env: env, mode: slide.mode, shrinks: layout.shrinksText, deadline: deadline)
            pass.prefix = slide.prefix
            let surface = try pass.surface(root, slideId: slide.id, width: env.width, background: slide.background)
            tallest = max(tallest, surface.pointHeight)
            surfaces.append(surface)
        }
        for surface in surfaces {
            let height = tallest / surface.scale
            if surface.mode == .imageBanner {
                let offset = (height - surface.height) / 2
                for box in surface.boxes { box.y += offset }
            }
            surface.height = height
            try Self.check(surface)
        }
        return surfaces
    }

    /// The dark design when the phone is in dark mode and the Custom design has one; else the design itself.
    private static func root(_ root: MsgBlock?, dark: MsgBlock?, mode: MsgDesignMode, isDark: Bool) -> MsgBlock? {
        if isDark, mode == .custom, let dark = dark { return dark }
        return root
    }

    /// The last line of defence before a view ever sees these numbers.
    private static func check(_ surface: MsgSurfaceLayout) throws {
        let most = MsgLimits.maxCoordinate
        guard surface.width.isFinite, surface.height.isFinite, surface.scale.isFinite, surface.scale > 0,
              surface.width > 0, surface.height >= 0, surface.height <= MsgLimits.maxSurfaceHeight,
              !surface.boxes.isEmpty else { throw MsgSkipReason.layoutFailed }
        for box in surface.boxes {
            // A sum is finite only when every part is
            guard (box.x + box.y + box.w + box.h + box.opacity).isFinite, box.w >= 0, box.h >= 0, abs(box.x) <= most, abs(box.y) <= most,
                  box.w <= most, box.h <= most else { throw MsgSkipReason.layoutFailed }
        }
    }
}

/// One surface being laid out: what it is laid out with, and how much of the limits it has used.
private final class Pass {
    let engine: MsgLayoutEngine
    let env: MsgLayoutEnvironment
    let mode: MsgDesignMode
    let shrinks: Bool
    let deadline: MsgDeadline
    /// The text size factor of this surface: capped on the design frame (per slide, as each slide has its frame).
    let textScale: Double
    var blocks = 0
    var characters = 0
    /// What stands before the surface's text ids in the words (a slide of a rotating place).
    var prefix = ""

    init(engine: MsgLayoutEngine, env: MsgLayoutEnvironment, mode: MsgDesignMode, shrinks: Bool, deadline: MsgDeadline) {
        self.engine = engine
        self.env = env
        self.mode = mode
        self.shrinks = shrinks
        self.deadline = deadline
        textScale = mode.usesDesignFrame ? min(env.textScale, env.textScaleCap) : env.textScale
    }

    private enum Parent { case vertical, horizontal, layered }

    func surface(_ root: MsgBlock, slideId: String?, width available: Double, background: MsgColor?) throws -> MsgSurfaceLayout {
        let width = mode.usesDesignFrame ? MsgLimits.designWidth : available
        let laid = try lay(root, maxWidth: width, parent: .vertical, fixedWidth: nil, fixedHeight: nil, isRoot: true, depth: 1)
        var boxes = ContiguousArray<MsgBox>()
        flatten(laid, x: 0, y: 0, parent: nil, depth: 0, opacity: 1, parentAlign: nil, into: &boxes)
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
        return MsgSurfaceLayout(slideId: slideId, mode: mode, width: width, height: laid.h, scale: available / width,
                                boxes: boxes, rootId: root.id, background: background)
    }

    // MARK: Blocks

    private func lay(_ block: MsgBlock, maxWidth: Double, parent: Parent, fixedWidth: Double?, fixedHeight: Double?,
                              isRoot: Bool = false, depth: Int) throws -> MsgBox {
        try deadline.check()
        blocks += 1
        guard blocks <= MsgLimits.maxBlocks, depth <= MsgLimits.maxDepth + 1 else { throw MsgSkipReason.limitExceeded }
        try MsgFault.hit(.style)
        let style = try engine.styles.style(for: block, mode: mode, isRoot: isRoot, isDark: env.isDark)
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
            var aspect = block.aspect ?? 0
            if aspect <= 0, let size = block.assetId.flatMap({ env.imageSizes[$0] }), size.width > 0, size.height > 0 {
                aspect = Double(size.width) / Double(size.height)
            }
            if aspect <= 0 { aspect = 16.0 / 9.0 }
            return MsgBox(block, style, w: width, h: fixedHeight ?? style.height ?? width / aspect)
        case .icon:
            let width = fixedWidth ?? min(style.width ?? style.iconSize, maxWidth)
            return MsgBox(block, style, w: width, h: fixedHeight ?? style.height ?? style.iconSize)
        case .divider:
            if parent == .horizontal { return MsgBox(block, style, w: style.width ?? 1, h: 0) }
            return MsgBox(block, style, w: fixedWidth ?? ownWidth, h: fixedHeight ?? style.height ?? 1)
        case .spacer:
            let size = MsgDesignFrameStyles.spacerSizes[block.spacerSize] ?? 16
            if parent == .horizontal { return MsgBox(block, style, w: size, h: 0) }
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
                // Positions belong to the design frame; Match my app has none
                let position = mode == .matchApp ? nil : child.style.position
                let childWidth = position?.w ?? width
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
            let content = try row(children, style, inner: inner, leastInnerHeight: max(0, least - pad.top - pad.bottom),
                                  depth: depth, into: laid)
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
        if block.style.width != nil { return false }
        switch block.kind {
        case .heading, .text, .container, .progress, .countdown, .image: return true
        default: return false
        }
    }

    /// A row. The children that keep their own width come first; the others share what is left equally.
    private func row(_ children: ContiguousArray<MsgBlock>, _ style: MsgStyle, inner: Double, leastInnerHeight: Double, depth: Int,
                              into laid: MsgBox) throws -> Double {
        let count = children.count
        let gaps = style.spacing * Double(max(0, count - 1))
        var fixedCount = 0
        for child in children where !isFlexible(child) { fixedCount += 1 }
        let before = blocks, charactersBefore = characters
        var fixed = ContiguousArray<MsgBox>()
        var used = 0.0
        var cap = inner
        for round in 0..<2 {
            fixed = ContiguousArray<MsgBox>()
            used = 0
            for child in children where !isFlexible(child) {
                let item = try lay(child, maxWidth: cap, parent: .horizontal, fixedWidth: nil, fixedHeight: nil, depth: depth + 1)
                fixed.append(item)
                used += item.w
            }
            // Too wide together: each gets an equal share (laid out again, not counted twice)
            guard round == 0, fixedCount > 0, used + gaps > inner + MsgLayoutEngine.epsilon else { break }
            blocks = before
            characters = charactersBefore
            cap = max(0, (inner - gaps) / Double(fixedCount))
        }
        let share = fixedCount == count ? 0 : max(0, inner - gaps - used) / Double(count - fixedCount)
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
        var x = style.padding.left
        for (index, item) in laid.children.enumerated() {
            item.x = x
            item.y = style.padding.top
            if item.kind == .divider || item.kind == .spacer {
                item.h = innerHeight
            } else {
                item.y += Self.offset(item.style.align ?? style.align ?? .center, innerHeight, item.h)
            }
            x += item.w + (index < count - 1 ? style.spacing : 0)
        }
        return innerHeight
    }

    // MARK: Text

    private func words(_ textId: String?) throws -> String {
        guard let id = textId, let words = env.texts[prefix + id] else { throw MsgSkipReason.textMissing }
        characters += words.count
        guard characters <= MsgLayoutEngine.maxResolvedCharacters else { throw MsgSkipReason.limitExceeded }
        return words
    }

    private func font(_ style: MsgStyle, size: Double) -> MsgFontSpec {
        MsgFontSpec(family: env.fontFamily, weight: style.fontWeight, size: size)
    }

    private func measure(_ text: String, _ style: MsgStyle, size: Double) throws -> Double {
        try MsgFault.hit(.textMeasure)
        var width = engine.measurer.width(text, font: font(style, size: size), letterSpacing: style.letterSpacing)
        if MsgFault.shouldCorrupt(.textMeasure) { width = .nan }
        guard width.isFinite, width >= 0 else { throw MsgSkipReason.layoutFailed }
        return width
    }

    private func lines(_ text: String, width: Double, _ style: MsgStyle, size: Double) throws -> MsgTextLines {
        var failure: Error?
        let spec = font(style, size: size)
        let measurer = engine.measurer
        let result = try MsgTextBreaker.lines(text, width: width, deadline: deadline) { line in
            let measured = measurer.width(line, font: spec, letterSpacing: style.letterSpacing)
            if !measured.isFinite || measured < 0 { failure = MsgSkipReason.layoutFailed }
            return measured.isFinite ? measured : 0
        }
        if let failure = failure { throw failure }
        try MsgFault.hit(.textMeasure)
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
        let fitted = try fit(try words(block.textId), width: inner, size: style.fontSize * textScale, style, room: room)
        return textBox(block, style, width, fitted, least: fixedHeight ?? 0)
    }

    /// Badges and buttons: as wide as their label plus padding, never wider than their space.
    private func label(_ block: MsgBlock, _ style: MsgStyle, maxWidth: Double, fixedWidth: Double?, fixedHeight: Double?) throws -> MsgBox {
        let text = try words(block.textId)
        let pad = style.padding
        var size = style.fontSize * textScale
        let given = fixedWidth ?? style.width.map { min($0, maxWidth) }
        let room = max(0, (given ?? maxWidth) - pad.left - pad.right)
        var factor = 1.0
        var natural = try measure(text, style, size: size)
        if natural > room + MsgLayoutEngine.epsilon, shrinks {
            var percent = 99
            while true {
                factor = Double(percent) / 100
                if try measure(text, style, size: size * factor) <= room + MsgLayoutEngine.epsilon || percent == MsgLayoutEngine.smallestShrinkPercent { break }
                percent -= 1
            }
            size *= factor
            natural = try measure(text, style, size: size)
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
        let text = try lines(try words(block.labelId), width: width, style, size: size)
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
    private func flatten(_ box: MsgBox, x: Double, y: Double, parent: Int?, depth: Int, opacity: Double,
                         parentAlign: MsgAlign?, into boxes: inout ContiguousArray<MsgBox>) {
        let style = box.style
        box.x = x
        box.y = y
        box.parent = parent
        box.depth = depth
        box.opacity = opacity * style.opacity
        box.textAlign = style.textAlign ?? style.align ?? parentAlign ?? .start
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
                    parentAlign: style.align, into: &boxes)
        }
    }
}

extension MsgLayoutEngine {
    /// `1d 02:03:04`: days, then hours, minutes and seconds left (all zero once it has ended).
    static func countdownText(to target: Date, from now: Date) -> String {
        let left = max(0, min(Int(target.timeIntervalSince(now)), 99_999 * 86_400))
        let days = left / 86_400, hours = left % 86_400 / 3_600, minutes = left % 3_600 / 60, seconds = left % 60
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return "\(days)d \(two(hours)):\(two(minutes)):\(two(seconds))"
    }
}
