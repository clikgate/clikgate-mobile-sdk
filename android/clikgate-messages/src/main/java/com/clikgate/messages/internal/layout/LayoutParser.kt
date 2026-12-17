package com.clikgate.messages.internal.layout

import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.SkipReason
import org.json.JSONArray
import org.json.JSONObject

/**
 * Reads a layout description (schema version 1) into checked, typed blocks, with the same rules and limits as the
 * API that saved it. Anything it doesn't know stops the whole message: a newer schema version, an unknown block
 * type, an unknown field anywhere (so nothing, least of all an action, can hide in a field this SDK ignores), a
 * value of the wrong type or out of range, or more blocks, nesting, buttons, images or slides than allowed.
 *
 * It throws [Refused] with the reason to report and never anything else a caller must handle; it runs off the
 * main thread inside the guard. Recursion is bounded by the nesting limit.
 */
internal object LayoutParser {
    // The keys and words each part may have, as texts with a space around each entry ([has])
    private const val TOP = " schema_version design_mode root dark tap_action tap_label dismiss text_overflow "
    private const val TOP_CAROUSEL = " schema_version design_mode root dark tap_action dismiss text_overflow carousel slides "
    /** A block's `tap` (schema version 2). */
    private const val TAP = " action label press_effect "
    private const val SLIDE = " id design_mode layout root dark tap_action starts_at ends_at hide_when_goal background "
    private const val MATCH_STYLE = " align size emphasis corner color background justify "
    private const val CUSTOM_STYLE = MATCH_STYLE +
        "text_align font_size font_weight line_height letter_spacing padding spacing corner_radius border shadow position opacity width height "
    // L13: the style keys each block reads; any other key of its design mode is refused
    private const val LOOK = " background corner corner_radius border shadow opacity "
    private const val BOX = "align width height position "
    private const val TEXT_KEYS = "text_align color font_size font_weight line_height letter_spacing "
    private const val TOKENS = " primary secondary surface text accent on_primary muted "

    /** The fixed icon set every SDK draws with its own vectors. */
    const val ICON_NAMES = " arrow_right bell calendar check clock close gift heart info lock megaphone phone shield " +
        "shopping_bag star tag ticket trophy user users wallet warning "
    val ICONS: Set<String> get() = ICON_NAMES.trim().split(' ').toSet()

    private const val DEFAULT_GRADIENT_ANGLE = 180f
    private const val BORDER = " width color "
    private const val SHADOW = " x y blur spread color "
    private const val POSITION = " x y w h z "
    private const val STOP = " color at "

    /** [key] is one of the entries of [table]. */
    fun has(table: String, key: String): Boolean = key.indexOf(' ') < 0 && table.indexOf(" $key ") >= 0

    /** The fields a block of [kind] may have. */
    private fun keys(kind: BlockKind): String = (if (kind == BlockKind.BUTTON) " id type style " else " id type style tap tap_action tap_label ") + when (kind) {
        BlockKind.CONTAINER -> "direction children "
        BlockKind.HEADING, BlockKind.TEXT, BlockKind.BADGE -> "text translation_key "
        BlockKind.IMAGE -> "asset_id alt fit aspect "
        BlockKind.BUTTON -> "text variant action "
        BlockKind.ICON -> "name "
        BlockKind.DIVIDER -> ""
        BlockKind.SPACER -> "size "
        BlockKind.COUNTDOWN -> "to label on_end "
        BlockKind.PROGRESS_BAR -> "goal_keys label "
    }

    /** L13: the style keys a block of [kind] reads in Custom design and Image banners, or in Match my app. */
    private fun reads(kind: BlockKind, match: Boolean): String = if (match) {
        when (kind) {
            BlockKind.CONTAINER -> " align size corner background justify "
            BlockKind.HEADING, BlockKind.TEXT -> " align size emphasis corner color "
            BlockKind.BADGE, BlockKind.BUTTON -> " align size corner color background "
            BlockKind.ICON -> " align size corner color "
            BlockKind.SPACER -> " "
            BlockKind.COUNTDOWN, BlockKind.PROGRESS_BAR -> " align corner color "
            else -> " align corner "
        }
    } else {
        when (kind) {
            BlockKind.CONTAINER -> LOOK + BOX + "padding spacing justify "
            BlockKind.HEADING, BlockKind.TEXT, BlockKind.BADGE, BlockKind.BUTTON -> LOOK + BOX + TEXT_KEYS + "padding "
            BlockKind.ICON -> LOOK + BOX + "color size "
            BlockKind.SPACER -> " position "
            BlockKind.COUNTDOWN -> LOOK + "align width position " + TEXT_KEYS
            BlockKind.PROGRESS_BAR -> LOOK + "align width position color "
            else -> LOOK + BOX
        }
    }

    fun bad(): Nothing = throw Refused(SkipReason.INVALID_LAYOUT)
    /** A field this SDK doesn't know (a newer layout): nothing of the message is drawn. */
    private fun unknownField(): Nothing = throw Refused(SkipReason.UNKNOWN_FIELD)
    private fun tooMuch(): Nothing = throw Refused(SkipReason.LIMIT_EXCEEDED)

    class Counts {
        var blocks = 0
        var buttons = 0
        var images = 0
        /** Blocks with a tap of their own (buttons are counted apart). */
        var taps = 0
        val ids = HashSet<String>()
        /** What an add-on keeps while it reads a tree. */
        var extra: Any? = null
    }

    /** [part]: the layout is one part of a story. */
    fun parse(format: MessageFormat, content: JSONObject, part: Boolean = false): ParsedMessage {
        // L87: before everything else, a block that isn't drawn here
        if (BlockAddOn.missing(content) != null) throw Refused(SkipReason.BLOCK_NOT_DRAWN)
        val version = (content.opt("schema_version") as? Number)?.toDouble() ?: bad()
        // (version 3 is written only for a layout with an optional block, which only an add-on reads)
        if (version != 1.0 && version != 2.0 && (version != 3.0 || BlockAddOn.installed == null)) throw Refused(SkipReason.SCHEMA_VERSION_UNSUPPORTED)
        val carousel = format == MessageFormat.INLINE_CAROUSEL
        onlyKeys(content, if (carousel) TOP_CAROUSEL else TOP)

        val frames = ArrayList<ParsedFrame>()
        var settings: CarouselSettings? = null
        if (carousel) {
            val slides = content.opt("slides") as? JSONArray ?: bad()
            if (slides.length() !in Limits.MIN_SLIDES..Limits.MAX_SLIDES) tooMuch()
            val seen = HashSet<String>()
            for (i in 0 until slides.length()) {
                val frame = slide(slides.opt(i) as? JSONObject ?: bad())
                if (!seen.add(frame.slideId!!)) bad()
                frames.add(frame)
            }
            // A carousel's own root, dark design and tap action (fields of a single message) are never read
            settings = carouselSettings(content.opt("carousel"))
        } else {
            val mode = mode(content.opt("design_mode"))
            var tap: JSONObject? = null
            if (content.has("tap_action") && !content.isNull("tap_action")) {
                if (format != MessageFormat.INLINE_BANNER && format != MessageFormat.INLINE_CARD) bad()
                tap = content.opt("tap_action") as? JSONObject ?: bad()
            }
            val root = tree(content.opt("root"), mode, Limits.MAX_IMAGES, tap != null)
            val dark = dark(content, mode, Limits.MAX_IMAGES, tap != null)
            // What a screen reader calls a tap on the whole message: only with one
            val label = if (content.isNull("tap_label")) null else if (tap == null) bad() else textId(content.opt("tap_label"))
            frames.add(ParsedFrame(null, mode, root, dark, tap, false, 0, 0, null, 0).also { it.tapLabelId = label })
        }
        val overflow = if (content.has("text_overflow")) content.opt("text_overflow") else "wrap"
        if (overflow != "shrink" && overflow != "wrap") bad()
        return ParsedMessage(format, frames, dismiss(format, content.opt("dismiss")), overflow == "shrink", settings).also {
            it.version = version.toInt()
            BlockAddOn.installed?.check(format, it, part)
        }
    }

    // ------------------------------------------------------------------------------------------------ frames

    private fun mode(value: Any?): DesignMode = when (value) {
        null, "match_app" -> DesignMode.MATCH_APP
        "custom" -> DesignMode.CUSTOM
        "image_banner" -> DesignMode.IMAGE_BANNER
        else -> bad()
    }

    /** [whole]: a tap anywhere on the frame does something, so no block of it has a tap of its own. */
    private fun tree(value: Any?, mode: DesignMode, maxImages: Int, whole: Boolean): Block {
        val node = value as? JSONObject ?: bad()
        if (node.opt("type") != "container") bad()
        val counts = Counts()
        val root = block(node, 1, mode, counts, false, false)
        if (counts.blocks > Limits.MAX_BLOCKS || counts.buttons > Limits.MAX_BUTTONS || counts.images > maxImages) tooMuch()
        // Every tap has one clear meaning: a few of them, and none inside another
        if (counts.taps > 0 && whole) bad()
        if (counts.taps + counts.buttons + (if (whole) 1 else 0) > Limits.MAX_TAPS) tooMuch()
        if (mode == DesignMode.IMAGE_BANNER && counts.images < 1) bad()
        return root
    }

    private fun dark(holder: JSONObject, mode: DesignMode, maxImages: Int, whole: Boolean): Block? {
        if (!holder.has("dark") || holder.isNull("dark")) return null
        if (mode != DesignMode.CUSTOM) bad()
        val dark = holder.opt("dark") as? JSONObject ?: bad()
        onlyKeys(dark, " mode root ")
        return when (if (dark.has("mode")) dark.opt("mode") else "same") {
            "same" -> null
            "custom" -> tree(dark.opt("root"), mode, maxImages, whole)
            else -> bad()
        }
    }

    private fun slide(node: JSONObject): ParsedFrame {
        onlyKeys(node, SLIDE)
        val id = id(node.opt("id"))
        val mode = mode(node.opt("design_mode"))
        val layout = if (node.has("layout")) node.opt("layout") else "card"
        if (layout != "banner" && layout != "card") bad()
        val whole = node.has("tap_action") && !node.isNull("tap_action")
        val root = tree(node.opt("root"), mode, Limits.MAX_IMAGES_PER_SLIDE, whole)
        val dark = dark(node, mode, Limits.MAX_IMAGES_PER_SLIDE, whole)
        val tap = if (node.has("tap_action") && !node.isNull("tap_action")) node.opt("tap_action") as? JSONObject ?: bad() else null
        val starts = if (node.isNull("starts_at")) 0L else IsoTime.stored(node.opt("starts_at") as? String ?: bad()) ?: bad()
        val ends = if (node.isNull("ends_at")) 0L else IsoTime.stored(node.opt("ends_at") as? String ?: bad()) ?: bad()
        val goal = if (node.isNull("hide_when_goal")) null else goalKey(node.opt("hide_when_goal"))
        val background = if (node.isNull("background")) 0 else hex(node.opt("background")) ?: bad()
        return ParsedFrame(id, mode, root, dark, tap, layout == "banner", starts, ends, goal, background)
    }

    /**
     * L5, L9: a carousel's settings never refuse it: an unknown slide size is peek, a key this version doesn't know
     * is ignored, and any other value that isn't one of its values (a spacing or an interval out of range or not
     * whole, a loop that isn't true or false) takes its default. A carousel that isn't an object has the defaults.
     */
    fun carouselSettings(value: Any?): CarouselSettings {
        var size = 0
        var auto = true
        var interval = 5
        var loop: Boolean? = null
        var indicator = "pill"
        var byPriority = false
        var gap = 8
        var inset = -1
        var radius = 0
        val o = value as? JSONObject
        if (o != null) {
            val names = o.keys()
            while (names.hasNext()) {
                val key = names.next()
                val v = o.opt(key)
                when (key) {
                    "slide_size" -> size = when (v) {
                        "full" -> 0
                        "centered_peek" -> 2
                        else -> 1
                    }
                    "movement" -> auto = v != "swipe"
                    "interval_seconds" -> interval = spacing(v, 3, 8, 5).let { if (it == 7) 5 else it }
                    "loop" -> loop = v as? Boolean
                    "indicator" -> indicator = (v as? String)?.takeIf { it == "pill" || it == "dots" || it == "counter" || it == "none" } ?: "pill"
                    "order" -> byPriority = v == "priority"
                    "slide_gap" -> gap = spacing(v, 0, 32, 8)
                    "side_inset" -> inset = spacing(v, 16, 64, -1)
                    "slide_corner_radius" -> radius = spacing(v, 0, 24, 0)
                }
            }
        }
        return CarouselSettings(size, auto, interval, loop ?: auto, indicator, byPriority, gap, if (inset < 0) (if (size == 2) 24 else 32) else inset, radius)
    }

    /** L5: a whole number by value in [low]..[high], else [default]. */
    private fun spacing(v: Any?, low: Int, high: Int, default: Int): Int {
        val d = (v as? Number)?.toDouble() ?: return default
        return if (d >= low && d <= high && d == Math.floor(d)) d.toInt() else default
    }

    private fun dismiss(format: MessageFormat, value: Any?): Dismiss {
        var close = true
        var outside = format != MessageFormat.FULL_SCREEN
        var swipe = format == MessageFormat.BOTTOM_SHEET
        if (value != null && value != JSONObject.NULL) {
            val o = value as? JSONObject ?: bad()
            val names = o.keys()
            while (names.hasNext()) {
                val key = names.next()
                if (key != "close_button" && key != "tap_outside" && key != "swipe") unknownField()
                val v = o.opt(key) as? Boolean ?: bad()
                when (key) {
                    "close_button" -> close = v
                    "tap_outside" -> outside = v
                    else -> swipe = v
                }
            }
        }
        // A full-screen message always has a visible close button
        if (format == MessageFormat.FULL_SCREEN && !close) bad()
        return Dismiss(close, outside, swipe)
    }

    // ------------------------------------------------------------------------------------------------ blocks

    /** [inTap]: the block is inside a tappable one, where nothing else may take a tap. */
    fun block(node: JSONObject, depth: Int, mode: DesignMode, counts: Counts, layered: Boolean, inTap: Boolean): Block {
        if (++counts.blocks > Limits.MAX_BLOCKS) tooMuch()
        val kind = BlockKind.of(node.opt("type") as? String)
            ?: return BlockAddOn.installed?.parse(node, depth, mode, counts, layered, inTap) ?: throw Refused(SkipReason.UNKNOWN_BLOCK)
        onlyKeys(node, keys(kind))
        val id = id(node.opt("id"))
        if (!counts.ids.add(id)) bad()
        if (mode == DesignMode.IMAGE_BANNER && kind != BlockKind.CONTAINER && kind != BlockKind.IMAGE &&
            kind != BlockKind.BUTTON && kind != BlockKind.SPACER
        ) {
            bad()
        }
        val direction = if (kind != BlockKind.CONTAINER) Direction.VERTICAL else when (if (node.has("direction")) node.opt("direction") else "vertical") {
            "vertical" -> Direction.VERTICAL
            "horizontal" -> Direction.HORIZONTAL
            "layered" -> if (mode == DesignMode.MATCH_APP) bad() else Direction.LAYERED
            else -> bad()
        }
        val block = Block(id, kind, style(node.opt("style"), mode, layered, reads(kind, mode == DesignMode.MATCH_APP), direction, defaultSize(kind)))
        if (kind != BlockKind.BUTTON && node.has("tap")) {
            // L82: a `tap` never refuses a message. One this version can't read whole leaves the block untappable
            if (node.has("tap_action") || node.has("tap_label")) bad()
            readTap(block, node.opt("tap"))
        } else if (kind != BlockKind.BUTTON && node.has("tap_action") && !node.isNull("tap_action")) {
            // A tap without a name is not a tappable block: it is a field this kind of block doesn't have
            if (!node.has("tap_label") || node.isNull("tap_label")) unknownField()
            if (inTap) bad()
            counts.taps++
            block.tapAction = node.opt("tap_action") as? JSONObject ?: bad()
            // What a screen reader calls it: every tappable block has a name
            block.tapLabelId = textId(node.opt("tap_label"))
        } else if (node.has("tap_label") && !node.isNull("tap_label")) {
            bad()
        }
        // Only the strict form counts here: the taps of `tap` objects are sorted out on the laid-out frame (L82)
        val within = inTap || (block.tapAction != null && !block.tapResolved)
        when (kind) {
            BlockKind.CONTAINER -> {
                if (depth > Limits.MAX_DEPTH) tooMuch()
                block.direction = direction
                val children = node.opt("children") as? JSONArray ?: bad()
                if (children.length() == 0 || children.length() > Limits.MAX_BLOCKS) bad()
                val list = ArrayList<Block>(children.length())
                for (i in 0 until children.length()) {
                    val child = children.opt(i) as? JSONObject ?: bad()
                    list.add(block(child, depth + 1, mode, counts, block.direction == Direction.LAYERED, within))
                }
                block.children = list
            }
            BlockKind.HEADING, BlockKind.TEXT, BlockKind.BADGE -> {
                block.textId = textId(node.opt("text"))
                if (node.has("translation_key") && !node.isNull("translation_key")) {
                    block.translationKey = (node.opt("translation_key") as? String)?.takeIf { key ->
                        key.length in 1..120 && key.all { it.isLetterOrDigitAscii() || it == '_' || it == '.' || it == '-' }
                    } ?: bad()
                }
            }
            BlockKind.IMAGE -> {
                counts.images++
                block.assetId = assetId(node.opt("asset_id"))
                // Every image has a description for screen readers
                block.altId = textId(node.opt("alt"))
                block.cover = choice(if (node.has("fit")) node.opt("fit") else "cover", "cover", "contain") == 0
                if (node.has("aspect") && !node.isNull("aspect")) block.aspect = number(node.opt("aspect"), 0.1, 10.0)
            }
            BlockKind.BUTTON -> {
                if (inTap) bad()
                counts.buttons++
                block.textId = textId(node.opt("text"))
                block.variant = choice(if (node.has("variant")) node.opt("variant") else "primary", "primary", "secondary", "text")
                block.action = node.opt("action") as? JSONObject ?: bad()
            }
            BlockKind.ICON -> {
                val name = node.opt("name") as? String ?: bad()
                if (!has(ICON_NAMES, name)) throw Refused(SkipReason.UNKNOWN_ICON)
                block.icon = name
            }
            BlockKind.SPACER -> block.size = step(if (node.has("size")) node.opt("size") else "medium")
            BlockKind.COUNTDOWN -> {
                block.toMs = IsoTime.stored(node.opt("to") as? String ?: bad()) ?: bad()
                if (node.has("label") && !node.isNull("label")) block.labelId = textId(node.opt("label"))
                block.hideAtEnd = choice(if (node.has("on_end")) node.opt("on_end") else "hide", "hide", "show_zero") == 0
            }
            BlockKind.PROGRESS_BAR -> {
                val goals = node.opt("goal_keys") as? JSONArray ?: bad()
                if (goals.length() !in 1..10) bad()
                block.goalKeys = (0 until goals.length()).map { goalKey(goals.opt(it)) }
                // L41: each goal is counted once
                if (block.goalKeys.toSet().size != block.goalKeys.size) bad()
                if (node.has("label") && !node.isNull("label")) block.labelId = textId(node.opt("label"))
            }
            BlockKind.DIVIDER -> Unit
        }
        return block
    }

    /**
     * L82: a block's `tap` (schema version 2): `{"action": {...}, "label": text id, "press_effect": "default" | "none"}`.
     * A block is tappable only when all of it can be read: an object, an action that is an object, a label (what a
     * screen reader calls it) and nothing this version doesn't know. Anything else leaves the block drawn without a
     * tap, and the message is shown all the same (an older or newer editor's tap must never hide a message).
     */
    private fun readTap(block: Block, value: Any?) {
        val tap = value as? JSONObject
        val action = tap?.opt("action") as? JSONObject
        val label = (tap?.opt("label") as? String)?.takeIf { s -> s.length in 1..Limits.MAX_ID_LENGTH && s.all { it in 'a'..'z' || it in '0'..'9' || it == '_' } }
        var known = tap != null
        if (tap != null) {
            val names = tap.keys()
            while (names.hasNext()) if (!has(TAP, names.next())) known = false
        }
        val effect = tap?.opt("press_effect")
        if (!known || action == null || label == null || (effect != null && effect != JSONObject.NULL && effect != "default" && effect != "none")) {
            block.tapIgnored = true
            return
        }
        block.tapAction = action
        block.tapLabelId = label
        block.tapResolved = true
        block.pressEffect = effect != "none"
    }

    // ------------------------------------------------------------------------------------------------ styles

    /**
     * [reads]: the style keys the block reads (L13), each with a space before and after it; [size]: the font size of
     * a Custom block that sets none (L11).
     */
    fun style(value: Any?, mode: DesignMode, layered: Boolean, reads: String, direction: Direction, size: Double = 15.0): RawStyle {
        if (value == null || value == JSONObject.NULL) return RawStyle.EMPTY
        val o = value as? JSONObject ?: bad()
        val allowed = if (mode == DesignMode.MATCH_APP) MATCH_STYLE else CUSTOM_STYLE
        val exact = mode != DesignMode.MATCH_APP
        val s = RawStyle()
        val names = o.keys()
        while (names.hasNext()) {
            val key = names.next()
            // Unknown styles, and above all any font: messages always use the app's own font
            if (!has(allowed, key)) throw Refused(SkipReason.UNKNOWN_STYLE)
            // L13, L26: a style the block doesn't read is refused, never ignored: justify is read in a row only, and
            // a layered container reads no padding or spacing
            if (!has(reads, key) || key == "justify" && direction != Direction.HORIZONTAL ||
                direction == Direction.LAYERED && (key == "padding" || key == "spacing")
            ) bad()
            val v = o.opt(key)
            when (key) {
                "align" -> s.align = align(v)
                "text_align" -> s.textAlign = align(v)
                "size" -> s.size = step(v)
                "emphasis" -> s.emphasis = choice(v, "low", "normal", "high")
                "corner" -> s.corner = choice(v, "square", "rounded", "pill")
                "color" -> s.color = color(v, exact)
                "background" -> s.background = fill(v, exact)
                "font_size" -> s.fontSize = number(v, 8.0, 96.0)
                "font_weight" -> s.fontWeight = whole(v)?.takeIf { it in 100..900 && it % 100 == 0 } ?: bad()
                "line_height" -> s.lineHeight = number(v, 0.8, 3.0)
                "letter_spacing" -> s.letterSpacing = number(v, -5.0, 20.0)
                "spacing" -> s.spacing = number(v, 0.0, 200.0)
                "corner_radius" -> s.cornerRadius = number(v, 0.0, 200.0).toFloat()
                "opacity" -> s.opacity = number(v, 0.0, 1.0).toFloat()
                "width" -> s.width = number(v, 1.0, 2000.0)
                "height" -> s.height = number(v, 1.0, 2000.0)
                "justify" -> s.justify = choice(v, "start", "center", "end", "between")
                "padding" -> s.padding = padding(v)
                "border" -> {
                    val b = part(v, BORDER)
                    s.border = Border(if (b.has("width")) number(b.opt("width"), 0.0, 20.0).toFloat() else 1f, color(b.opt("color"), true))
                }
                "shadow" -> {
                    val h = part(v, SHADOW)
                    s.shadow = Shadow(
                        if (h.has("x")) number(h.opt("x"), -50.0, 50.0).toFloat() else 0f,
                        if (h.has("y")) number(h.opt("y"), -50.0, 50.0).toFloat() else 0f,
                        if (h.has("blur")) number(h.opt("blur"), 0.0, 100.0).toFloat() else 0f,
                        if (h.has("color") && !h.isNull("color")) color(h.opt("color"), true) else null,
                        if (h.has("spread")) number(h.opt("spread"), -50.0, 50.0).toFloat() else 0f,
                    )
                }
                "position" -> {
                    if (!layered) bad()
                    val p = part(v, POSITION)
                    val at = Position(
                        if (p.has("x")) number(p.opt("x"), 0.0, 360.0) else 0.0,
                        if (p.has("y")) number(p.opt("y"), 0.0, 4000.0) else 0.0,
                        if (p.has("w")) number(p.opt("w"), 1.0, 360.0) else Double.NaN,
                        if (p.has("h")) number(p.opt("h"), 1.0, 4000.0) else Double.NaN,
                        if (p.has("z")) whole(p.opt("z"))?.takeIf { it in 0..30 } ?: bad() else 0,
                    )
                    // L9: a layer ends inside the frame (one without a width starts inside it)
                    if (at.w.isNaN() && at.x >= Limits.FRAME_WIDTH || at.x + at.w > Limits.FRAME_WIDTH) bad()
                    if (at.y + at.h > Limits.MAX_FRAME_HEIGHT) bad()
                    s.position = at
                }
            }
        }
        // L9: letters never overlap: letter spacing is at least -0.1 x the block's font size (its default when not set)
        if (exact && s.letterSpacing < -0.1 * (if (s.fontSize.isNaN()) size else s.fontSize)) bad()
        return s
    }

    /** L11: the font size of a Custom block that sets none. */
    private fun defaultSize(kind: BlockKind): Double = when (kind) {
        BlockKind.HEADING -> 22.0
        BlockKind.BADGE -> 12.0
        BlockKind.COUNTDOWN -> 28.0
        else -> 15.0
    }

    /** L13: one, two or four numbers in CSS order (top, right, bottom, left). */
    private fun padding(v: Any?): DoubleArray {
        if (v is JSONArray) {
            val n = v.length()
            val a = DoubleArray(n) { number(v.opt(it), 0.0, 200.0) }
            return when (n) {
                1 -> doubleArrayOf(a[0], a[0], a[0], a[0])
                2 -> doubleArrayOf(a[0], a[1], a[0], a[1])
                4 -> a
                else -> bad()
            }
        }
        val p = number(v, 0.0, 200.0)
        return doubleArrayOf(p, p, p, p)
    }

    private fun color(v: Any?, exact: Boolean): ColorValue {
        if (!exact) return ColorValue((v as? String)?.takeIf { has(TOKENS, it) } ?: bad(), 0)
        return ColorValue(null, hex(v) ?: bad())
    }

    private fun fill(v: Any?, exact: Boolean): Fill {
        if (v !is JSONObject) return Fill(color(v, exact), 0f, null, null)
        if (!exact) bad()
        if (v.has("gradient")) {
            part(v, " gradient ")
            val g = part(v.opt("gradient"), " angle stops ")
            val stops = g.opt("stops") as? JSONArray ?: bad()
            val count = stops.length()
            if (count !in 2..5) bad()
            // A stop without a place is spread evenly between the first and the last, as CSS does
            val list = (0 until count).map { i ->
                val stop = part(stops.opt(i), STOP)
                GradientStop(hex(stop.opt("color")) ?: bad(), if (stop.has("at")) number(stop.opt("at"), 0.0, 1.0).toFloat() else i / (count - 1f))
            }.sortedBy { it.at }
            // The CSS angle: 0 upwards, 90 to the right; top to bottom when the design sets none
            val angle = if (g.has("angle")) number(g.opt("angle"), 0.0, 360.0).toFloat() % 360f else DEFAULT_GRADIENT_ANGLE
            return Fill(null, angle, list, null)
        }
        if (v.has("image")) {
            part(v, " image ")
            return Fill(null, 0f, null, assetId(v.opt("image")))
        }
        bad()
    }

    // ------------------------------------------------------------------------------------------------ values

    fun onlyKeys(o: JSONObject, allowed: String) {
        val names = o.keys()
        while (names.hasNext()) if (!has(allowed, names.next())) unknownField()
    }

    /**
     * An object inside a style (a border, a shadow, a position, a gradient, a colour stop): it has the fields in
     * [allowed] and no others, so nothing (least of all an action) can sit there unread.
     */
    private fun part(v: Any?, allowed: String): JSONObject {
        val o = v as? JSONObject ?: bad()
        val names = o.keys()
        while (names.hasNext()) if (!has(allowed, names.next())) throw Refused(SkipReason.UNKNOWN_STYLE)
        return o
    }

    private fun choice(v: Any?, vararg options: String): Int {
        val i = if (v is String) options.indexOf(v) else -1
        return if (i >= 0) i else bad()
    }

    private fun step(v: Any?): Int = choice(v, "small", "medium", "large")

    private fun align(v: Any?): Align = Align.values()[choice(v, "start", "center", "end")]

    /** L9, L13: a whole number by value (700 and 700.0 are the same weight), or null. */
    private fun whole(v: Any?): Int? {
        val d = (v as? Number)?.toDouble() ?: return null
        return if (d == Math.floor(d) && Math.abs(d) < 1e6) d.toInt() else null
    }

    /** A real number in [low]..[high]: not a string, not a boolean, not NaN. As written (L64: layout is in doubles). */
    private fun number(v: Any?, low: Double, high: Double): Double {
        val d = (v as? Number)?.toDouble() ?: bad()
        if (d.isNaN() || d < low || d > high) bad()
        return d
    }

    fun id(v: Any?): String = (v as? String)?.takeIf { s ->
        s.length in 1..Limits.MAX_ID_LENGTH && s.all { it.isLetterOrDigitAscii() || it == '_' || it == '-' }
    } ?: bad()

    fun textId(v: Any?): String = (v as? String)?.takeIf { s ->
        s.length in 1..Limits.MAX_ID_LENGTH && s.all { it in 'a'..'z' || it in '0'..'9' || it == '_' }
    } ?: bad()

    private fun goalKey(v: Any?): String = textId(v)

    fun assetId(v: Any?): String = (v as? String)?.takeIf { s ->
        s.length == 30 && s.startsWith("ias_") && s.substring(4).all { it.isLetterOrDigitAscii() }
    } ?: bad()

    /** `#RRGGBB` or `#RRGGBBAA` as ARGB. */
    fun hex(v: Any?): Int? {
        val s = v as? String ?: return null
        if ((s.length != 7 && s.length != 9) || s[0] != '#') return null
        var value = 0L
        for (i in 1 until s.length) {
            val d = Character.digit(s[i], 16)
            if (d < 0 || s[i].code > 127) return null
            value = value * 16 + d
        }
        return if (s.length == 7) (0xFF000000L or value).toInt() else (((value and 0xFF) shl 24) or (value ushr 8)).toInt()
    }

    private fun Char.isLetterOrDigitAscii(): Boolean = this in 'a'..'z' || this in 'A'..'Z' || this in '0'..'9'
}

/** ISO 8601 dates and times (`2026-12-25T09:00:00Z`, with an offset, with fractions, or a date alone; no zone means UTC). */
internal object IsoTime {
    /** L8: a date as a layout stores it, `YYYY-MM-DDTHH:MM:SSZ` (UTC) and nothing else; null otherwise. */
    fun stored(text: String): Long? {
        if (text.length != 20 || text[19] != 'Z' || text[10] != 'T' || text[13] != ':' || text[16] != ':') return null
        return parse(text)
    }

    /** Milliseconds since 1970 (UTC), or null when [text] isn't a date and time. */
    fun parse(text: String): Long? {
        if (text.length < 10 || text.length > 40) return null
        val year = digits(text, 0, 4) ?: return null
        val month = digits(text, 5, 2) ?: return null
        val day = digits(text, 8, 2) ?: return null
        if (text[4] != '-' || text[7] != '-' || month !in 1..12 || day !in 1..31) return null
        var at = 10
        var hour = 0
        var minute = 0
        var second = 0
        var millis = 0
        var offsetMinutes = 0
        if (at < text.length) {
            if (text[at] != 'T' && text[at] != ' ' && text[at] != 't') return null
            hour = digits(text, at + 1, 2) ?: return null
            if (at + 3 >= text.length || text[at + 3] != ':') return null
            minute = digits(text, at + 4, 2) ?: return null
            at += 6
            if (at < text.length && text[at] == ':') {
                second = digits(text, at + 1, 2) ?: return null
                at += 3
                if (at < text.length && (text[at] == '.' || text[at] == ',')) {
                    at++
                    var scale = 100
                    val start = at
                    while (at < text.length && text[at] in '0'..'9') {
                        if (scale > 0) millis += (text[at] - '0') * scale
                        scale /= 10
                        at++
                    }
                    if (at == start) return null
                }
            }
            if (hour > 23 || minute > 59 || second > 60) return null
            if (at < text.length) {
                val c = text[at]
                if (c == 'Z' || c == 'z') {
                    at++
                } else if (c == '+' || c == '-') {
                    val oh = digits(text, at + 1, 2) ?: return null
                    var next = at + 3
                    if (next < text.length && text[next] == ':') next++
                    val om = if (next < text.length) digits(text, next, 2) ?: return null else 0
                    if (next < text.length) next += 2
                    if (oh > 23 || om > 59) return null
                    offsetMinutes = (oh * 60 + om) * (if (c == '-') -1 else 1)
                    at = next
                } else {
                    return null
                }
            }
            if (at != text.length) return null
        }
        val days = daysFromCivil(year, month, day)
        return ((days * 24 + hour) * 60 + minute - offsetMinutes) * 60_000L + second * 1000L + millis
    }

    private fun digits(text: String, start: Int, count: Int): Int? {
        if (start + count > text.length) return null
        var value = 0
        for (i in start until start + count) {
            val c = text[i]
            if (c !in '0'..'9') return null
            value = value * 10 + (c - '0')
        }
        return value
    }

    /** Days since 1970-01-01 of a date in the Gregorian calendar. */
    private fun daysFromCivil(year: Int, month: Int, day: Int): Long {
        val y = if (month <= 2) year - 1L else year.toLong()
        val era = (if (y >= 0) y else y - 399) / 400
        val yoe = y - era * 400
        val doy = (153 * (month + (if (month > 2) -3 else 9)) + 2) / 5 + day - 1
        val doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }
}
