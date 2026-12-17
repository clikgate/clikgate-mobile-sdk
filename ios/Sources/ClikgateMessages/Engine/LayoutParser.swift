import Foundation

/// Reads a layout description into a checked ``MsgLayout``.
///
/// The API refuses unknown or invalid content when a message is saved and again when it's published. The phone
/// checks again, with the same rules and limits, because it is the phone's app that would be affected: an unknown
/// block, field, style, icon or action, a newer schema version, or a limit passed means the whole message is
/// skipped with a reason. Nothing is ever drawn from content that was only partly understood.
enum MsgLayoutParser {
    /// `part`: the layout is one part of a story (the story's rules are checked once all its parts are read).
    static func parse(_ content: Any?, format formatName: String, part: Bool = false) throws -> MsgLayout {
        try MsgFault.hit(.parse)
        // Before everything else, a block that isn't drawn here
        if MsgBlockHost.missing(content) != nil { throw MsgSkipReason.blockNotDrawn }
        let r = MsgReader()
        guard let json = content as? [String: Any], let version = r.int(json, "schema_version") else { throw MsgSkipReason.invalidLayout }
        // (Version 3 is written only for a layout with an optional block, which only an add-on reads)
        guard version >= 1, version <= (MsgBlockHost.installed == nil ? 2 : 3) else { throw MsgSkipReason.schemaVersionUnsupported }
        guard let format = MsgFormat(name: formatName) else { throw MsgSkipReason.invalidLayout }
        let isCarousel = format == .inlineCarousel
        r.only(json, isCarousel ? "schema_version design_mode root dark tap_action dismiss text_overflow carousel slides"
                                : "schema_version design_mode root dark tap_action tap_label dismiss text_overflow")
        let layout = MsgLayout(format: format)
        layout.schemaVersion = version
        let walker = Walker(r, layout)
        if isCarousel {
            let slides = r.list(json, "slides") ?? []
            if slides.count < MsgLimits.minSlides || slides.count > MsgLimits.maxSlides { r.fail(.limitExceeded) }
            for raw in slides {
                guard let slide = walker.slide(raw) else { break }
                if layout.slides.contains(where: { $0.id == slide.id }) { r.fail(.invalidLayout) }
                layout.slides.append(slide)
            }
            layout.carousel = carousel(json.at("carousel"))
        } else {
            layout.mode = mode(r, json)
            layout.root = walker.tree(json.at("root"), mode: layout.mode, maxImages: MsgLimits.maxImages)
            layout.darkRoot = walker.dark(json, mode: layout.mode, maxImages: MsgLimits.maxImages)
            if r.value(json, "tap_action") != nil {
                if format != .inlineBanner, format != .inlineCard { r.fail(.invalidLayout) }
                layout.tapAction = walker.action(json.at("tap_action"))
            }
            // What a screen reader calls a tap on the whole message: only with one
            if r.value(json, "tap_label") != nil {
                if layout.tapAction == nil { r.fail(.invalidLayout) }
                layout.tapLabelId = walker.textId(json, "tap_label", required: true)
            }
        }
        // What closes a pop-up message; a full-screen message always has a visible close button
        let dismiss = r.object(json, "dismiss")
        r.only(dismiss, "close_button tap_outside swipe")
        let close = r.bool(dismiss, "close_button") ?? true
        layout.dismiss = MsgDismissRules(closeButton: close || format == .fullScreen,
                                         tapOutside: r.bool(dismiss, "tap_outside") ?? (format != .fullScreen),
                                         swipe: r.bool(dismiss, "swipe") ?? (format == .bottomSheet))
        layout.shrinksText = r.word(json, "text_overflow", "wrap shrink", else: .invalidLayout) == 1
        try r.finish()
        if !part, MsgBlockHost.installed?.check([layout], format: format.rawValue, story: false) == false { throw MsgSkipReason.invalidLayout }
        return layout
    }

    fileprivate static func mode(_ r: MsgReader, _ json: [String: Any]) -> MsgDesignMode {
        r.pick(json, "design_mode", MsgDesignMode.words, else: .invalidLayout) ?? .matchApp
    }

    /// Carousel settings never refuse a carousel, so a setting saved for newer phones still shows here: a key this
    /// phone doesn't know is ignored, a word it doesn't know or a number out of its range takes the default, and a
    /// slide size it doesn't know is "peek".
    private static func carousel(_ any: Any?) -> MsgCarouselSettings {
        let json = any as? [String: Any] ?? [:]
        func word(_ key: String, _ words: String) -> Int? {
            (json[key] as? String).flatMap { words.components(separatedBy: " ").firstIndex(of: $0) }
        }
        func whole(_ key: String, _ low: Int, _ high: Int, _ fallback: Int) -> Int {
            guard let number = MsgJSON.number(json[key]), number == number.rounded(), number >= Double(low), number <= Double(high) else { return fallback }
            return Int(number)
        }
        var settings = MsgCarouselSettings()
        if json["slide_size"] != nil { settings.slideSize = word("slide_size", "full peek centered_peek").flatMap(MsgCarouselSettings.SlideSize.init) ?? .peek }
        settings.movement = word("movement", "auto swipe").flatMap(MsgCarouselSettings.Movement.init) ?? .auto
        let seconds = whole("interval_seconds", 3, 8, 5)
        settings.intervalSeconds = seconds == 7 ? 5 : seconds
        settings.indicator = word("indicator", "pill dots counter none").flatMap(MsgCarouselSettings.Indicator.init) ?? .pill
        settings.order = word("order", "fixed priority").flatMap(MsgCarouselSettings.Order.init) ?? .fixed
        // Swipe-only carousels don't loop unless the layout says so
        let loop = json["loop"] as? NSNumber
        settings.loop = loop.flatMap { MsgJSON.isBool($0) ? $0.boolValue : nil } ?? (settings.movement == .auto)
        settings.slideGap = whole("slide_gap", 0, 32, 8)
        settings.sideInset = whole("side_inset", 16, 64, settings.slideSize == .centeredPeek ? 24 : 32)
        settings.slideCornerRadius = whole("slide_corner_radius", 0, 24, 0)
        return settings
    }
}

/// Walks one layout. Everything is read through the reader, which keeps the first thing wrong; a walk that is
/// already wrong stops going deeper.
private final class Walker: MsgBlockReading {
    private let r: MsgReader
    private let layout: MsgLayout
    private var blockIds: [String] = []
    private var blocks = 0, images = 0
    private(set) var buttons = 0
    private(set) var trees = 0
    /// The design mode of the tree being read.
    private var mode = MsgDesignMode.matchApp

    /// What each kind of block may carry besides `id`, `type` and `style`, in the order of the kinds.
    private static let blockKeys = """
         direction children| text translation_key| text translation_key| asset_id alt fit aspect| text variant action\
        | text translation_key| name|| size| to label on_end| goal_keys label
        """
    /// The style keys, and which of them each kind of block reads (bit n: the nth key), in the order of the kinds: a
    /// container's three directions (vertical, horizontal, layered) and the other kinds, on the design frame, then in
    /// Match my app. A key a block doesn't read is refused.
    private static let styleWords = """
        background corner corner_radius border shadow opacity align width height position text_align color font_size font_weight line_height \
        letter_spacing padding spacing justify size emphasis
        """
    private static let styleMasks: [UInt32] = [
        0x303FF, 0x703FF, 0x3FF, 0x1FFFF, 0x1FFFF, 0x3FF, 0x1FFFF, 0x1FFFF, 0x80BFF, 0x3FF, 0x200, 0xFEFF, 0xAFF,
        0x80043, 0xC0043, 0x80043, 0x180842, 0x180842, 0x42, 0x80843, 0x80843, 0x80842, 0x42, 0, 0x842, 0x842,
    ]
    private static let unknown = MsgSkipReason.unknownStyle

    init(_ reader: MsgReader, _ layout: MsgLayout) {
        r = reader
        self.layout = layout
    }

    private static func add(_ id: String, to ids: inout [String]) {
        if !ids.has(id) { ids.append(id) }
    }

    // MARK: Trees

    func tree(_ any: Any?, mode: MsgDesignMode, maxImages: Int) -> MsgBlock? {
        guard !r.isBroken else { return nil }
        guard let object = any as? [String: Any], (object.at("type") as? String) == "container" else {
            r.fail(.invalidLayout)
            return nil
        }
        blocks = 0
        buttons = 0
        images = 0
        trees += 1
        self.mode = mode
        let root = block(object, depth: 1, mode: mode, layeredParent: false)
        if blocks > MsgLimits.maxBlocks || buttons > MsgLimits.maxButtons || images > maxImages { r.fail(.limitExceeded) }
        if mode == .imageBanner, images < 1 { r.fail(.invalidLayout) }
        return root
    }

    /// A separate dark design: Custom design only, `{"mode": "same" | "custom", "root": …}`.
    func dark(_ parent: [String: Any], mode: MsgDesignMode, maxImages: Int) -> MsgBlock? {
        guard let dark = r.object(parent, "dark") else { return nil }
        if mode != .custom { r.fail(.invalidLayout) }
        r.only(dark, "mode root")
        guard r.word(dark, "mode", "same custom", else: .invalidLayout) == 1 else { return nil }
        return tree(dark.at("root"), mode: mode, maxImages: maxImages)
    }

    func slide(_ any: Any) -> MsgSlide? {
        guard !r.isBroken else { return nil }
        guard let json = any as? [String: Any] else {
            r.fail(.invalidLayout)
            return nil
        }
        r.only(json, "id design_mode layout root dark tap_action starts_at ends_at hide_when_goal background")
        guard let id = r.string(json, "id"), MsgPattern.isBlockId(id) else {
            r.fail(.invalidLayout)
            return nil
        }
        let mode = MsgLayoutParser.mode(r, json)
        guard let root = tree(json.at("root"), mode: mode, maxImages: MsgLimits.maxImagesPerSlide) else { return nil }
        let slide = MsgSlide(id: id, mode: mode, root: root)
        slide.isCard = r.word(json, "layout", "card banner", else: .invalidLayout) != 1
        slide.darkRoot = dark(json, mode: mode, maxImages: MsgLimits.maxImagesPerSlide)
        if r.value(json, "tap_action") != nil { slide.tapAction = action(json.at("tap_action")) }
        slide.startsAt = stamp(json, "starts_at")
        slide.endsAt = stamp(json, "ends_at")
        if let goal = r.string(json, "hide_when_goal") {
            if !MsgPattern.isTextId(goal) { r.fail(.invalidLayout) }
            Self.add(goal, to: &layout.goalKeys)
            slide.hideWhenGoal = goal
        }
        if let hex = r.string(json, "background") { slide.background = exact(hex) }
        return slide
    }

    func action(_ any: Any?) -> MsgActionSpec? {
        guard !r.isBroken else { return nil }
        guard let spec = MsgActionSpec.read(any, r) else { return nil }
        layout.actions.append(spec)
        return spec
    }

    // MARK: Blocks

    private func block(_ json: [String: Any], depth: Int, mode: MsgDesignMode, layeredParent: Bool) -> MsgBlock? {
        guard !r.isBroken else { return nil }
        blocks += 1
        if blocks > MsgLimits.maxBlocks { r.fail(.limitExceeded) }
        guard let name = r.string(json, "type") else {
            r.fail(.invalidLayout)
            return nil
        }
        guard let index = MsgWords.index(of: name, in: MsgBlockKind.words), let kind = MsgBlockKind(rawValue: index) else {
            // A block of an add-on, read by it
            if let made = MsgBlockHost.installed?.read(json, self, depth: depth, mode: mode.rawValue, layered: layeredParent) { return made }
            r.fail(.unknownBlock)
            return nil
        }
        r.only(json, (kind == .button || kind == .spacer || kind == .divider ? "id type style" : "id type style tap")
                     + Self.blockKeys.components(separatedBy: "|")[index])
        guard let id = id(json) else { return nil }
        if mode == .imageBanner, kind != .container, kind != .image, kind != .button, kind != .spacer { r.fail(.invalidLayout) }
        let block = MsgBlock(id: id, kind: kind)
        if kind == .container { block.direction = r.pick(json, "direction", "vertical horizontal layered", else: .invalidLayout) ?? .vertical }
        // (A container's row by its direction: vertical, horizontal, layered; then the other kinds; Match my app after)
        if let raw = r.object(json, "style") {
            let row = kind == .container ? block.direction.rawValue : index + 2
            block.style = style(raw, Self.styleMasks[row + (mode != .matchApp ? 0 : 13)], custom: mode != .matchApp, layeredParent: layeredParent,
                                size: MsgDesignFrameStyles.defaults(block).fontSize)
        }
        if let raw = json.at("tap") { tap(raw, block) }
        switch kind {
        case .container:
            if depth > MsgLimits.maxDepth { r.fail(.limitExceeded) }
            if block.direction == .layered, mode == .matchApp { r.fail(.invalidLayout) }
            let children = r.list(json, "children") ?? []
            if children.isEmpty { r.fail(.invalidLayout) }
            for child in children {
                guard let object = child as? [String: Any] else {
                    r.fail(.invalidLayout)
                    break
                }
                guard let made = self.block(object, depth: depth + 1, mode: mode, layeredParent: block.direction == .layered) else { break }
                block.children.append(made)
            }
        case .heading, .text, .badge:
            block.textId = textId(json, "text", required: true)
            if let key = r.string(json, "translation_key") {
                if !MsgPattern.isTranslationKey(key) { r.fail(.invalidLayout) }
                block.translationKey = key
            }
        case .image:
            images += 1
            // Every image has a text description for screen readers
            guard let asset = r.string(json, "asset_id"), MsgPattern.isId(asset, prefix: "ias_"),
                  let alt = r.string(json, "alt"), MsgPattern.isTextId(alt) else {
                r.fail(.invalidLayout)
                return nil
            }
            Self.add(asset, to: &layout.assetIds)
            Self.add(alt, to: &layout.altTextIds)
            block.assetId = asset
            block.altId = alt
            block.fit = r.pick(json, "fit", "cover contain", else: .invalidLayout) ?? .cover
            block.aspect = r.number(json, "aspect", 0.1, 10, else: .invalidLayout)
        case .button:
            buttons += 1
            block.textId = textId(json, "text", required: true)
            if let variant = r.string(json, "variant") {
                if !MsgWords.has(variant, in: "primary secondary text") { r.fail(.invalidLayout) }
                block.variant = variant
            }
            if r.value(json, "action") == nil { r.fail(.invalidLayout) }
            block.action = action(json.at("action"))
        case .icon:
            guard let icon = r.string(json, "name"), MsgWords.has(icon, in: MsgLayout.iconWords) else {
                r.fail(.unknownIcon)
                return nil
            }
            block.iconName = icon
        case .divider:
            break
        case .spacer:
            if let size = r.string(json, "size") {
                if !MsgWords.has(size, in: "small medium large") { r.fail(.invalidLayout) }
                block.spacerSize = size
            }
        case .countdown:
            block.countdownTo = stamp(json, "to")
            if block.countdownTo == nil { r.fail(.invalidLayout) }
            block.labelId = textId(json, "label", required: false)
            block.hidesAtEnd = r.word(json, "on_end", "hide show_zero", else: .invalidLayout) != 1
        case .progress:
            let goals = r.list(json, "goal_keys") ?? []
            if goals.isEmpty || goals.count > 10 { r.fail(.invalidLayout) }
            for goal in goals {
                guard !r.isBroken, let key = goal as? String, MsgPattern.isTextId(key), !block.goalKeys.has(key) else {
                    r.fail(.invalidLayout)
                    break
                }
                Self.add(key, to: &layout.goalKeys)
                Self.add(key, to: &layout.progressKeys)
                block.goalKeys.append(key)
            }
            block.labelId = textId(json, "label", required: false)
        }
        return block
    }

    /// A date in its one stored form, `YYYY-MM-DDTHH:MM:SSZ`; any other form is refused (the date reader alone takes
    /// a time zone, fractions of a second, a lower-case `z`, a one-digit hour).
    private func stamp(_ json: [String: Any], _ key: String) -> Date? {
        if let text = r.string(json, key) {
            var place = 0
            for byte in text.utf8 {
                // `-` at 4 and 7, `T` at 10, `:` at 13 and 16, `Z` at 19, digits elsewhere
                let mark: UInt8 = place == 4 || place == 7 ? 45 : place == 10 ? 84 : place == 13 || place == 16 ? 58 : place == 19 ? 90 : 0
                if mark == 0 ? !MsgPattern.isDigit(byte) : byte != mark { r.fail(.invalidLayout) }
                place += 1
            }
            if place != 20 { r.fail(.invalidLayout) }
        }
        return r.date(json, key)
    }

    /// A block's tap: `{"action": {…}, "label": text id, "press_effect": "default" | "none"}`. It never refuses a
    /// message: a tap this version can't read whole (a field or an action it doesn't know, no label) leaves the
    /// block drawn without one, so a tap saved by a newer editor never hides a message.
    private func tap(_ any: Any, _ block: MsgBlock) {
        let own = MsgReader()
        guard !r.isBroken, let json = any as? [String: Any], let spec = MsgActionSpec.read(json.at("action"), own),
              let label = own.string(json, "label"), MsgPattern.isTextId(label) else { return }
        own.only(json, "action label press_effect")
        let effect = own.word(json, "press_effect", "default none", else: .invalidLayout)
        guard !own.isBroken else { return }
        block.tap = spec
        block.tapLabelId = label
        block.plainPress = effect == 1
        layout.taps.append(spec)
        Self.add(label, to: &layout.altTextIds)
    }

    // MARK: What an add-on reads with

    var reader: MsgReader { r }

    func id(_ json: [String: Any]) -> String? {
        guard let id = r.string(json, "id"), MsgPattern.isBlockId(id), !blockIds.has(id) else {
            r.fail(.invalidLayout)
            return nil
        }
        blockIds.append(id)
        return id
    }

    func text(_ json: [String: Any], _ key: String, _ required: Bool) -> String? { textId(json, key, required: required) }

    func style(_ json: [String: Any], _ key: String, _ reads: UInt32, _ custom: Bool, _ layered: Bool, _ size: Double) -> MsgRawStyle {
        guard let raw = r.object(json, key) else { return MsgRawStyle() }
        return style(raw, reads, custom: custom, layeredParent: layered, size: size)
    }

    func tree(_ json: [String: Any], _ depth: Int) -> MsgBlock? { block(json, depth: depth, mode: mode, layeredParent: false) }

    func picture(_ asset: String, _ alt: String) {
        if !MsgPattern.isId(asset, prefix: "ias_") || !MsgPattern.isTextId(alt) { r.fail(.invalidLayout) }
        Self.add(asset, to: &layout.assetIds)
        Self.add(alt, to: &layout.altTextIds)
    }

    func textId(_ json: [String: Any], _ key: String, required: Bool) -> String? {
        guard let id = r.string(json, key) else {
            if required { r.fail(.invalidLayout) }
            return nil
        }
        if !MsgPattern.isTextId(id) { r.fail(.invalidLayout) }
        Self.add(id, to: &layout.textIds)
        return id
    }

    // MARK: Styles

    /// A style. A key that isn't a style of this design mode (or isn't a field of a border, a shadow, a position, a
    /// gradient or a colour stop) is `unknown_style`; a known key with a value it can't have is `invalid_layout`.
    /// `reads`: the style keys the block reads (bit n: the nth of the style words); `size`: the font size letter spacing
    /// is held to when the style sets none.
    private func style(_ json: [String: Any], _ reads: UInt32, custom: Bool, layeredParent: Bool, size: Double) -> MsgRawStyle {
        let style = MsgRawStyle()
        let unknown = Self.unknown, wrong = MsgSkipReason.invalidLayout
        // The font is always the app's own; no font key exists, so any is refused with the other keys the block doesn't
        // read. `justify` is for rows only, and a layered container has no padding or spacing
        for key in json.keys where !(MsgWords.index(of: key, in: Self.styleWords).map { reads >> $0 & 1 == 1 } ?? false) { r.fail(unknown) }
        style.align = r.pick(json, "align", "start center end", else: wrong)
        style.justify = r.word(json, "justify", "start center end between", else: wrong) ?? 0
        style.textAlign = r.pick(json, "text_align", "start center end", else: wrong)
        style.size = oneOf(json, "size", "small medium large")
        style.emphasis = oneOf(json, "emphasis", "low normal high")
        style.corner = oneOf(json, "corner", "square rounded pill")
        if let name = r.string(json, "color") { style.color = color(name, custom) }
        if r.value(json, "background") != nil { style.background = background(json, custom) }
        style.fontSize = r.number(json, "font_size", 8, 96, else: wrong)
        if let weight = r.int(json, "font_weight") {
            if weight % 100 != 0 || weight < 100 || weight > 900 { r.fail(wrong) }
            style.fontWeight = weight
        }
        style.lineHeight = r.number(json, "line_height", 0.8, 3, else: wrong)
        style.letterSpacing = r.number(json, "letter_spacing", -5, 20, else: wrong)
        style.spacing = r.number(json, "spacing", 0, 200, else: wrong)
        style.cornerRadius = r.number(json, "corner_radius", 0, 200, else: wrong)
        style.opacity = r.number(json, "opacity", 0, 1, else: wrong)
        style.width = r.number(json, "width", 1, 2_000, else: wrong)
        style.height = r.number(json, "height", 1, 2_000, else: wrong)
        // Letters never overlap: at least −0.1 × the block's font size
        if custom, let spacing = style.letterSpacing, spacing < -0.1 * (style.fontSize ?? size) { r.fail(wrong) }
        if r.value(json, "padding") != nil { style.padding = padding(json.at("padding")) }
        if let border = r.object(json, "border") {
            r.only(border, "width color", else: unknown)
            style.borderWidth = r.number(border, "width", 0, 20, else: wrong) ?? 1
            style.borderColor = exact(r.string(border, "color"))
        }
        if let shadow = r.object(json, "shadow") {
            r.only(shadow, "x y blur spread color", else: unknown)
            style.shadow = MsgShadow(x: r.number(shadow, "x", -50, 50, else: wrong) ?? 0, y: r.number(shadow, "y", -50, 50, else: wrong) ?? 0,
                                     blur: r.number(shadow, "blur", 0, 100, else: wrong) ?? 0,
                                     spread: r.number(shadow, "spread", -50, 50, else: wrong) ?? 0,
                                     color: r.value(shadow, "color") == nil ? nil : exact(r.string(shadow, "color")))
        }
        if let position = r.object(json, "position") {
            if !layeredParent { r.fail(wrong) }
            r.only(position, "x y w h z", else: unknown)
            let z = r.int(position, "z") ?? 0
            if z < 0 || z > 30 { r.fail(wrong) }
            let at = MsgPosition(x: r.number(position, "x", 0, MsgLimits.designWidth, else: wrong) ?? 0,
                                 y: r.number(position, "y", 0, 4_000, else: wrong) ?? 0,
                                 w: r.number(position, "w", 1, MsgLimits.designWidth, else: wrong),
                                 h: r.number(position, "h", 1, 4_000, else: wrong), z: z)
            // Inside the frame: it ends by 360 across (without `w`, it starts before 360) and by 4,000 down
            if at.x + (at.w ?? 0) > MsgLimits.designWidth || (at.w == nil && at.x >= MsgLimits.designWidth) || at.y + (at.h ?? 0) > 4_000 { r.fail(wrong) }
            style.position = at
        }
        return style
    }

    private func oneOf(_ json: [String: Any], _ key: String, _ words: String) -> String? {
        guard let name = r.string(json, key) else { return nil }
        if !MsgWords.has(name, in: words) { r.fail(.invalidLayout) }
        return name
    }

    private func exact(_ hex: String?) -> MsgColor? {
        guard let hex = hex, let color = MsgColor(hex: hex) else {
            r.fail(.invalidLayout)
            return nil
        }
        return color
    }

    /// Match my app: one of the theme tokens. Custom design and image banners: `#RRGGBB` or `#RRGGBBAA`.
    private func color(_ name: String, _ custom: Bool) -> MsgColorValue? {
        if custom { return exact(name).map { .exact($0) } }
        if !MsgWords.has(name, in: MsgLayout.colorTokenWords) { r.fail(.invalidLayout) }
        return .token(name)
    }

    private func background(_ json: [String: Any], _ custom: Bool) -> MsgFillValue? {
        if let name = json.at("background") as? String { return color(name, custom).map { .color($0) } }
        let unknown = Self.unknown, wrong = MsgSkipReason.invalidLayout
        // Gradients and image fills are for Custom design
        guard let fill = r.object(json, "background"), custom else {
            r.fail(wrong)
            return nil
        }
        if let gradient = r.object(fill, "gradient") {
            r.only(fill, "gradient", else: unknown)
            r.only(gradient, "angle stops", else: unknown)
            let stops = r.list(gradient, "stops") ?? []
            if stops.count < 2 || stops.count > 5 { r.fail(wrong) }
            // As CSS draws it: top to bottom when no angle is given, stops without a place spread evenly, in order
            let angle = r.number(gradient, "angle", 0, 360, else: wrong) ?? 180
            var out = MsgGradient(angle: angle == 360 ? 0 : angle, stops: [])
            for (index, raw) in stops.enumerated() {
                guard !r.isBroken, let stop = raw as? [String: Any] else {
                    r.fail(wrong)
                    break
                }
                r.only(stop, "color at", else: unknown)
                guard let color = exact(r.string(stop, "color")) else { break }
                let at = r.number(stop, "at", 0, 1, else: wrong) ?? Double(index) / Double(stops.count - 1)
                var place = out.stops.count
                while place > 0, out.stops[place - 1].at > at { place -= 1 }
                out.stops.insert(.init(color: color, at: at), at: place)
            }
            return .gradient(out)
        }
        r.only(fill, "image", else: unknown)
        guard let asset = r.string(fill, "image"), MsgPattern.isId(asset, prefix: "ias_") else {
            r.fail(wrong)
            return nil
        }
        Self.add(asset, to: &layout.assetIds)
        return .image(assetId: asset)
    }

    /// One number (all sides), two (top and bottom, left and right) or four (top, right, bottom, left).
    private func padding(_ any: Any?) -> MsgEdges? {
        let raw: [Any] = (any as? [Any]) ?? [any as Any]
        var values: [Double] = []
        if raw.count <= 4 {
            for item in raw {
                guard let number = MsgJSON.number(item), number >= 0, number <= 200 else { break }
                values.append(number)
            }
        }
        guard values.count == raw.count, values.count != 3, let first = values.first else {
            r.fail(.invalidLayout)
            return nil
        }
        let second = values.count > 1 ? values[1] : first
        return MsgEdges(top: first, right: second, bottom: values.count == 4 ? values[2] : first, left: values.count == 4 ? values[3] : second)
    }
}
