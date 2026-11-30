import Foundation

/// Reads a layout description into a checked ``MsgLayout``.
///
/// The API refuses unknown or invalid content when a message is saved and again when it's published. The phone
/// checks again, with the same rules and limits, because it is the phone's app that would be affected: an unknown
/// block, field, style, icon or action, a newer schema version, or a limit passed means the whole message is
/// skipped with a reason. Nothing is ever drawn from content that was only partly understood.
enum MsgLayoutParser {
    static func parse(_ content: Any?, format formatName: String) throws -> MsgLayout {
        try MsgFault.hit(.parse)
        let json = try MsgJSON(any: content)
        guard let version = try json.int("schema_version") else { throw MsgSkipReason.invalidLayout }
        guard version == MsgLimits.supportedSchemaVersion else { throw MsgSkipReason.schemaVersionUnsupported }
        guard let format = MsgFormat(rawValue: formatName) else { throw MsgSkipReason.invalidLayout }

        var allowed: Set<String> = ["schema_version", "design_mode", "root", "dark", "tap_action", "dismiss", "text_overflow"]
        if format == .inlineCarousel { allowed.formUnion(["carousel", "slides"]) }
        try json.allow(only: allowed)

        var walker = Walker()
        var layout = MsgLayout(format: format)
        if format == .inlineCarousel {
            guard let slides = try json.array("slides"), (MsgLimits.minSlides...MsgLimits.maxSlides).contains(slides.count) else {
                throw MsgSkipReason.limitExceeded
            }
            var ids = Set<String>()
            for raw in slides {
                let slide = try walker.slide(raw)
                guard ids.insert(slide.id).inserted else { throw MsgSkipReason.invalidLayout }
                layout.slides.append(slide)
            }
            layout.carousel = try carousel(json.dictionary("carousel"))
        } else {
            layout.mode = try mode(json.string("design_mode"))
            layout.root = try walker.tree(json.object["root"], mode: layout.mode, maxImages: MsgLimits.maxImages)
            layout.darkRoot = try walker.dark(json, mode: layout.mode, maxImages: MsgLimits.maxImages)
            if json.has("tap_action") {
                guard format == .inlineBanner || format == .inlineCard else { throw MsgSkipReason.invalidLayout }
                layout.tapAction = try walker.action(json.object["tap_action"])
            }
        }
        layout.dismiss = try dismiss(json.dictionary("dismiss"), format: format)
        switch try json.string("text_overflow") {
        case nil, "wrap": layout.shrinksText = false
        case "shrink": layout.shrinksText = true
        default: throw MsgSkipReason.invalidLayout
        }
        layout.textIds = walker.textIds
        layout.altTextIds = walker.altTextIds
        layout.assetIds = walker.assetIds
        layout.goalKeys = walker.goalKeys
        layout.actions = walker.actions
        return layout
    }

    static func mode(_ name: String?) throws -> MsgDesignMode {
        guard let name = name else { return .matchApp }
        guard let mode = MsgDesignMode(rawValue: name) else { throw MsgSkipReason.invalidLayout }
        return mode
    }

    private static func dismiss(_ json: MsgJSON?, format: MsgFormat) throws -> MsgDismissRules {
        var rules = MsgDismissRules(closeButton: true, tapOutside: format != .fullScreen, swipe: format == .bottomSheet)
        guard let json = json else { return rules }
        try json.allow(only: ["close_button", "tap_outside", "swipe"])
        if let value = try json.bool("close_button") { rules.closeButton = value }
        if let value = try json.bool("tap_outside") { rules.tapOutside = value }
        if let value = try json.bool("swipe") { rules.swipe = value }
        // A full-screen message always has a visible close button
        if format == .fullScreen { rules.closeButton = true }
        return rules
    }

    private static func carousel(_ json: MsgJSON?) throws -> MsgCarouselSettings {
        var settings = MsgCarouselSettings()
        guard let json = json else { return settings }
        try json.allow(only: ["slide_size", "movement", "interval_seconds", "loop", "indicator", "order"])
        if let name = try json.string("slide_size") {
            guard let value = MsgCarouselSettings.SlideSize(rawValue: name) else { throw MsgSkipReason.invalidLayout }
            settings.slideSize = value
        }
        if let name = try json.string("movement") {
            guard let value = MsgCarouselSettings.Movement(rawValue: name) else { throw MsgSkipReason.invalidLayout }
            settings.movement = value
        }
        if let seconds = try json.int("interval_seconds") {
            guard [3, 4, 5, 6, 8].contains(seconds) else { throw MsgSkipReason.invalidLayout }
            settings.intervalSeconds = seconds
        }
        if let name = try json.string("indicator") {
            guard let value = MsgCarouselSettings.Indicator(rawValue: name) else { throw MsgSkipReason.invalidLayout }
            settings.indicator = value
        }
        if let name = try json.string("order") {
            guard let value = MsgCarouselSettings.Order(rawValue: name) else { throw MsgSkipReason.invalidLayout }
            settings.order = value
        }
        // Swipe-only carousels don't loop unless the layout says so
        settings.loop = try json.bool("loop") ?? (settings.movement == .auto)
        return settings
    }
}

private struct Walker {
    var blockIds = Set<String>()
    var textIds = Set<String>()
    var altTextIds = Set<String>()
    var assetIds = Set<String>()
    var goalKeys = Set<String>()
    var actions: [MsgActionSpec] = []

    private struct Counts {
        var blocks = 0, buttons = 0, images = 0
    }

    private static let common: Set<String> = ["id", "type", "style"]
    private static let blockKeys: [MsgBlockKind: Set<String>] = [
        .container: common.union(["direction", "children"]),
        .heading: common.union(["text", "translation_key"]),
        .text: common.union(["text", "translation_key"]),
        .badge: common.union(["text", "translation_key"]),
        .image: common.union(["asset_id", "alt", "fit", "aspect"]),
        .button: common.union(["text", "variant", "action"]),
        .icon: common.union(["name"]),
        .divider: common,
        .spacer: common.union(["size"]),
        .countdown: common.union(["to", "label", "on_end"]),
        .progress: common.union(["goal_keys", "label"]),
    ]
    private static let matchStyleKeys: Set<String> = ["align", "size", "emphasis", "corner", "color", "background"]
    private static let customStyleKeys: Set<String> = matchStyleKeys.union([
        "text_align", "font_size", "font_weight", "line_height", "letter_spacing", "padding", "spacing",
        "corner_radius", "border", "shadow", "position", "opacity", "width", "height",
    ])

    // MARK: Trees

    mutating func tree(_ any: Any?, mode: MsgDesignMode, maxImages: Int) throws -> MsgBlock {
        guard let object = any as? [String: Any], (object["type"] as? String) == MsgBlockKind.container.rawValue else {
            throw MsgSkipReason.invalidLayout
        }
        var counts = Counts()
        let root = try block(object, depth: 1, mode: mode, counts: &counts, layeredParent: false)
        guard counts.blocks <= MsgLimits.maxBlocks, counts.buttons <= MsgLimits.maxButtons, counts.images <= maxImages else {
            throw MsgSkipReason.limitExceeded
        }
        if mode == .imageBanner, counts.images < 1 { throw MsgSkipReason.invalidLayout }
        return root
    }

    /// A separate dark design: Custom design only, `{"mode": "same" | "custom", "root": …}`.
    mutating func dark(_ parent: MsgJSON, mode: MsgDesignMode, maxImages: Int) throws -> MsgBlock? {
        guard let dark = try parent.dictionary("dark") else { return nil }
        guard mode == .custom else { throw MsgSkipReason.invalidLayout }
        try dark.allow(only: ["mode", "root"])
        switch try dark.string("mode") {
        case nil, "same": return nil
        case "custom": return try tree(dark.object["root"], mode: mode, maxImages: maxImages)
        default: throw MsgSkipReason.invalidLayout
        }
    }

    mutating func slide(_ any: Any) throws -> MsgSlide {
        let json = try MsgJSON(any: any)
        try json.allow(only: ["id", "design_mode", "layout", "root", "dark", "tap_action", "starts_at", "ends_at",
                              "hide_when_goal", "background"])
        guard let id = try json.string("id"), MsgPattern.isBlockId(id) else { throw MsgSkipReason.invalidLayout }
        let mode = try MsgLayoutParser.mode(json.string("design_mode"))
        let root = try tree(json.object["root"], mode: mode, maxImages: MsgLimits.maxImagesPerSlide)
        var slide = MsgSlide(id: id, mode: mode, root: root)
        switch try json.string("layout") {
        case nil, "card": slide.isCard = true
        case "banner": slide.isCard = false
        default: throw MsgSkipReason.invalidLayout
        }
        slide.darkRoot = try dark(json, mode: mode, maxImages: MsgLimits.maxImagesPerSlide)
        if json.has("tap_action") { slide.tapAction = try action(json.object["tap_action"]) }
        slide.startsAt = try date(json.string("starts_at"))
        slide.endsAt = try date(json.string("ends_at"))
        if let goal = try json.string("hide_when_goal") {
            guard MsgPattern.isTextId(goal) else { throw MsgSkipReason.invalidLayout }
            goalKeys.insert(goal)
            slide.hideWhenGoal = goal
        }
        if let hex = try json.string("background") {
            guard let color = MsgColor(hex: hex) else { throw MsgSkipReason.unknownStyle }
            slide.background = color
        }
        return slide
    }

    mutating func action(_ any: Any?) throws -> MsgActionSpec {
        let spec = try MsgActionSpec.parse(any)
        actions.append(spec)
        return spec
    }

    private func date(_ text: String?) throws -> Date? {
        guard let text = text else { return nil }
        guard let date = MsgJSON.date(text) else { throw MsgSkipReason.invalidLayout }
        return date
    }

    // MARK: Blocks

    private mutating func block(_ object: [String: Any], depth: Int, mode: MsgDesignMode, counts: inout Counts,
                                layeredParent: Bool) throws -> MsgBlock {
        let json = MsgJSON(object)
        counts.blocks += 1
        guard counts.blocks <= MsgLimits.maxBlocks else { throw MsgSkipReason.limitExceeded }
        guard let name = try json.string("type") else { throw MsgSkipReason.invalidLayout }
        guard let kind = MsgBlockKind(rawValue: name), let keys = Self.blockKeys[kind] else { throw MsgSkipReason.unknownBlock }
        try json.allow(only: keys)
        guard let id = try json.string("id"), MsgPattern.isBlockId(id), blockIds.insert(id).inserted else {
            throw MsgSkipReason.invalidLayout
        }
        if mode == .imageBanner, ![.container, .image, .button, .spacer].contains(kind) { throw MsgSkipReason.invalidLayout }
        let block = MsgBlock(id: id, kind: kind)
        block.style = try style(json.dictionary("style"), mode: mode, layeredParent: layeredParent)

        switch kind {
        case .container:
            guard depth <= MsgLimits.maxDepth else { throw MsgSkipReason.limitExceeded }
            if let name = try json.string("direction") {
                guard let direction = MsgDirection(rawValue: name) else { throw MsgSkipReason.invalidLayout }
                block.direction = direction
            }
            if block.direction == .layered, mode == .matchApp { throw MsgSkipReason.invalidLayout }
            guard let children = try json.array("children"), !children.isEmpty else { throw MsgSkipReason.invalidLayout }
            for child in children {
                guard let object = child as? [String: Any] else { throw MsgSkipReason.invalidLayout }
                block.children.append(try self.block(object, depth: depth + 1, mode: mode, counts: &counts,
                                                     layeredParent: block.direction == .layered))
            }
        case .heading, .text, .badge:
            block.textId = try textId(json.string("text"))
            if let key = try json.string("translation_key") {
                guard MsgPattern.isTranslationKey(key) else { throw MsgSkipReason.invalidLayout }
                block.translationKey = key
            }
        case .image:
            counts.images += 1
            guard let asset = try json.string("asset_id"), MsgPattern.isId(asset, prefix: "ias_") else {
                throw MsgSkipReason.invalidLayout
            }
            assetIds.insert(asset)
            block.assetId = asset
            // Every image has a text description for screen readers
            guard let alt = try json.string("alt"), MsgPattern.isTextId(alt) else { throw MsgSkipReason.invalidLayout }
            altTextIds.insert(alt)
            block.altId = alt
            if let name = try json.string("fit") {
                guard let fit = MsgImageFit(rawValue: name) else { throw MsgSkipReason.invalidLayout }
                block.fit = fit
            }
            if let aspect = try json.number("aspect") {
                guard (0.1...10).contains(aspect) else { throw MsgSkipReason.invalidLayout }
                block.aspect = aspect
            }
        case .button:
            counts.buttons += 1
            block.textId = try textId(json.string("text"))
            if let variant = try json.string("variant") {
                guard ["primary", "secondary", "text"].contains(variant) else { throw MsgSkipReason.invalidLayout }
                block.variant = variant
            }
            guard json.has("action") else { throw MsgSkipReason.invalidLayout }
            block.action = try action(json.object["action"])
        case .icon:
            guard let icon = try json.string("name"), MsgLayout.icons.contains(icon) else { throw MsgSkipReason.unknownIcon }
            block.iconName = icon
        case .divider:
            break
        case .spacer:
            if let size = try json.string("size") {
                guard ["small", "medium", "large"].contains(size) else { throw MsgSkipReason.invalidLayout }
                block.spacerSize = size
            }
        case .countdown:
            guard let to = try json.string("to"), let date = MsgJSON.date(to) else { throw MsgSkipReason.invalidLayout }
            block.countdownTo = date
            block.labelId = try optionalTextId(json.string("label"))
            switch try json.string("on_end") {
            case nil, "hide": block.hidesAtEnd = true
            case "show_zero": block.hidesAtEnd = false
            default: throw MsgSkipReason.invalidLayout
            }
        case .progress:
            guard let goals = try json.array("goal_keys"), (1...10).contains(goals.count) else { throw MsgSkipReason.invalidLayout }
            for goal in goals {
                guard let key = goal as? String, MsgPattern.isTextId(key) else { throw MsgSkipReason.invalidLayout }
                goalKeys.insert(key)
                block.goalKeys.append(key)
            }
            block.labelId = try optionalTextId(json.string("label"))
        }
        return block
    }

    private mutating func textId(_ value: String?) throws -> String {
        guard let id = value, MsgPattern.isTextId(id) else { throw MsgSkipReason.invalidLayout }
        textIds.insert(id)
        return id
    }

    private mutating func optionalTextId(_ value: String?) throws -> String? {
        guard value != nil else { return nil }
        return try textId(value)
    }

    // MARK: Styles

    private mutating func style(_ json: MsgJSON?, mode: MsgDesignMode, layeredParent: Bool) throws -> MsgRawStyle {
        var style = MsgRawStyle()
        guard let json = json else { return style }
        // The font is always the app's own; no font key exists, so any is refused with the other unknown keys
        try json.allow(only: mode == .matchApp ? Self.matchStyleKeys : Self.customStyleKeys, else: .unknownStyle)
        style.align = try align(json.string("align"))
        style.textAlign = try align(json.string("text_align"))
        style.size = try oneOf(json.string("size"), ["small", "medium", "large"])
        style.emphasis = try oneOf(json.string("emphasis"), ["low", "normal", "high"])
        style.corner = try oneOf(json.string("corner"), ["square", "rounded", "pill"])
        if let name = try json.string("color") { style.color = try color(name, mode: mode) }
        if json.has("background") { style.background = try background(json, mode: mode) }
        style.fontSize = try ranged(json.number("font_size"), 8, 96)
        if let weight = try json.int("font_weight") {
            guard weight % 100 == 0, (100...900).contains(weight) else { throw MsgSkipReason.unknownStyle }
            style.fontWeight = weight
        }
        style.lineHeight = try ranged(json.number("line_height"), 0.8, 3)
        style.letterSpacing = try ranged(json.number("letter_spacing"), -5, 20)
        style.spacing = try ranged(json.number("spacing"), 0, 200)
        style.cornerRadius = try ranged(json.number("corner_radius"), 0, 200)
        style.opacity = try ranged(json.number("opacity"), 0, 1)
        style.width = try ranged(json.number("width"), 0, 2_000)
        style.height = try ranged(json.number("height"), 0, 2_000)
        if json.has("padding") { style.padding = try padding(json.object["padding"]) }
        if let border = try json.dictionary("border") {
            try border.allow(only: ["width", "color"], else: .unknownStyle)
            style.borderWidth = try ranged(border.number("width"), 0, 20) ?? 1
            style.borderColor = try exact(border.string("color"))
        }
        if let shadow = try json.dictionary("shadow") {
            try shadow.allow(only: ["x", "y", "blur", "color"], else: .unknownStyle)
            style.shadow = MsgShadow(x: try ranged(shadow.number("x"), -50, 50) ?? 0,
                                     y: try ranged(shadow.number("y"), -50, 50) ?? 0,
                                     blur: try ranged(shadow.number("blur"), 0, 100) ?? 0,
                                     color: try shadow.has("color") ? exact(shadow.string("color")) : nil)
        }
        if let position = try json.dictionary("position") {
            guard layeredParent else { throw MsgSkipReason.unknownStyle }
            try position.allow(only: ["x", "y", "w", "h", "z"], else: .unknownStyle)
            style.position = MsgPosition(x: try ranged(position.number("x"), 0, MsgLimits.designWidth) ?? 0,
                                         y: try ranged(position.number("y"), 0, 4_000) ?? 0,
                                         w: try ranged(position.number("w"), 1, MsgLimits.designWidth),
                                         h: try ranged(position.number("h"), 1, 4_000),
                                         z: Int(try ranged(position.number("z"), 0, 30) ?? 0))
        }
        return style
    }

    private func align(_ name: String?) throws -> MsgAlign? {
        guard let name = name else { return nil }
        guard let value = MsgAlign(rawValue: name) else { throw MsgSkipReason.unknownStyle }
        return value
    }

    private func oneOf(_ name: String?, _ allowed: [String]) throws -> String? {
        guard let name = name else { return nil }
        guard allowed.contains(name) else { throw MsgSkipReason.unknownStyle }
        return name
    }

    private func ranged(_ value: Double?, _ low: Double, _ high: Double) throws -> Double? {
        guard let value = value else { return nil }
        guard (low...high).contains(value) else { throw MsgSkipReason.unknownStyle }
        return value
    }

    private func exact(_ hex: String?) throws -> MsgColor {
        guard let hex = hex, let color = MsgColor(hex: hex) else { throw MsgSkipReason.unknownStyle }
        return color
    }

    /// Match my app: one of the theme tokens. Custom design and image banners: `#RRGGBB` or `#RRGGBBAA`.
    private func color(_ name: String, mode: MsgDesignMode) throws -> MsgColorValue {
        if mode == .matchApp {
            guard MsgLayout.colorTokens.contains(name) else { throw MsgSkipReason.unknownStyle }
            return .token(name)
        }
        return .exact(try exact(name))
    }

    private mutating func background(_ json: MsgJSON, mode: MsgDesignMode) throws -> MsgFillValue {
        if let name = json.object["background"] as? String { return .color(try color(name, mode: mode)) }
        guard let fill = try json.dictionary("background"), mode != .matchApp else { throw MsgSkipReason.unknownStyle }
        try fill.allow(only: ["gradient", "image"], else: .unknownStyle)
        if let gradient = try fill.dictionary("gradient") {
            try gradient.allow(only: ["angle", "stops"], else: .unknownStyle)
            guard let stops = try gradient.array("stops"), (2...5).contains(stops.count) else { throw MsgSkipReason.unknownStyle }
            var out = MsgGradient(angle: try ranged(gradient.number("angle"), 0, 360) ?? 0, stops: [])
            for raw in stops {
                let stop = try MsgJSON(any: raw)
                try stop.allow(only: ["color", "at"], else: .unknownStyle)
                out.stops.append(.init(color: try exact(stop.string("color")), at: try ranged(stop.number("at"), 0, 1) ?? 0))
            }
            return .gradient(out)
        }
        guard let asset = try fill.string("image"), MsgPattern.isId(asset, prefix: "ias_") else { throw MsgSkipReason.unknownStyle }
        assetIds.insert(asset)
        return .image(assetId: asset)
    }

    /// One number (all sides), two (top and bottom, left and right) or four (top, right, bottom, left).
    private func padding(_ any: Any?) throws -> MsgEdges {
        let raw: [Any] = (any as? [Any]) ?? [any as Any]
        var values: [Double] = []
        for item in raw {
            guard let number = MsgJSON.number(item), (0...200).contains(number) else { throw MsgSkipReason.unknownStyle }
            values.append(number)
        }
        switch values.count {
        case 1: return MsgEdges(all: values[0])
        case 2: return MsgEdges(top: values[0], right: values[1], bottom: values[0], left: values[1])
        case 4: return MsgEdges(top: values[0], right: values[1], bottom: values[2], left: values[3])
        default: throw MsgSkipReason.unknownStyle
        }
    }
}
