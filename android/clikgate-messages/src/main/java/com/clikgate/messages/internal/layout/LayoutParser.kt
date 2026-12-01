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
    private val TOP = setOf("schema_version", "design_mode", "root", "dark", "tap_action", "dismiss", "text_overflow")
    private val TOP_CAROUSEL = TOP + setOf("carousel", "slides")
    private val COMMON = setOf("id", "type", "style")
    private val KEYS: Map<BlockKind, Set<String>> = mapOf(
        BlockKind.CONTAINER to COMMON + setOf("direction", "children"),
        BlockKind.HEADING to COMMON + setOf("text", "translation_key"),
        BlockKind.TEXT to COMMON + setOf("text", "translation_key"),
        BlockKind.BADGE to COMMON + setOf("text", "translation_key"),
        BlockKind.IMAGE to COMMON + setOf("asset_id", "alt", "fit", "aspect"),
        BlockKind.BUTTON to COMMON + setOf("text", "variant", "action"),
        BlockKind.ICON to COMMON + setOf("name"),
        BlockKind.DIVIDER to COMMON,
        BlockKind.SPACER to COMMON + setOf("size"),
        BlockKind.COUNTDOWN to COMMON + setOf("to", "label", "on_end"),
        BlockKind.PROGRESS_BAR to COMMON + setOf("goal_keys", "label"),
    )
    private val SLIDE = setOf(
        "id", "design_mode", "layout", "root", "dark", "tap_action", "starts_at", "ends_at", "hide_when_goal", "background",
    )
    private val MATCH_STYLE = setOf("align", "size", "emphasis", "corner", "color", "background")
    private val CUSTOM_STYLE = MATCH_STYLE + setOf(
        "text_align", "font_size", "font_weight", "line_height", "letter_spacing", "padding", "spacing",
        "corner_radius", "border", "shadow", "position", "opacity", "width", "height",
    )
    private val TOKENS = setOf("primary", "secondary", "surface", "text", "accent", "on_primary", "muted")
    private val SIZES = listOf("small", "medium", "large")
    private val ALIGNS = listOf("start", "center", "end")

    /** The fixed icon set every SDK draws with its own vectors. */
    val ICONS: Set<String> = setOf(
        "arrow_right", "bell", "calendar", "check", "clock", "close", "gift", "heart", "info", "lock", "megaphone",
        "phone", "shield", "shopping_bag", "star", "tag", "ticket", "trophy", "user", "users", "wallet", "warning",
    )

    private const val DEFAULT_GRADIENT_ANGLE = 180f
    private val BORDER = setOf("width", "color")
    private val SHADOW = setOf("x", "y", "blur", "spread", "color")
    private val POSITION = setOf("x", "y", "w", "h", "z")
    private val GRADIENT_FILL = setOf("gradient")
    private val IMAGE_FILL = setOf("image")
    private val GRADIENT = setOf("angle", "stops")
    private val STOP = setOf("color", "at")

    private fun bad(): Nothing = throw Refused(SkipReason.INVALID_LAYOUT)
    /** A field this SDK doesn't know (a newer layout): nothing of the message is drawn. */
    private fun unknownField(): Nothing = throw Refused(SkipReason.UNKNOWN_FIELD)
    private fun tooMuch(): Nothing = throw Refused(SkipReason.LIMIT_EXCEEDED)

    private class Counts {
        var blocks = 0
        var buttons = 0
        var images = 0
        val ids = HashSet<String>()
    }

    fun parse(format: MessageFormat, content: JSONObject): ParsedMessage {
        val version = (content.opt("schema_version") as? Number)?.toDouble() ?: bad()
        if (version != Limits.SCHEMA_VERSION.toDouble()) throw Refused(SkipReason.SCHEMA_VERSION_UNSUPPORTED)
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
            val root = tree(content.opt("root"), mode, Limits.MAX_IMAGES)
            val dark = dark(content, mode, Limits.MAX_IMAGES)
            var tap: JSONObject? = null
            if (content.has("tap_action") && !content.isNull("tap_action")) {
                if (format != MessageFormat.INLINE_BANNER && format != MessageFormat.INLINE_CARD) bad()
                tap = content.opt("tap_action") as? JSONObject ?: bad()
            }
            frames.add(ParsedFrame(null, mode, root, dark, tap, false, 0, 0, null, 0))
        }
        val overflow = if (content.has("text_overflow")) content.opt("text_overflow") else "wrap"
        if (overflow != "shrink" && overflow != "wrap") bad()
        return ParsedMessage(format, frames, dismiss(format, content.opt("dismiss")), overflow == "shrink", settings)
    }

    // ------------------------------------------------------------------------------------------------ frames

    private fun mode(value: Any?): DesignMode = when (value) {
        null, "match_app" -> DesignMode.MATCH_APP
        "custom" -> DesignMode.CUSTOM
        "image_banner" -> DesignMode.IMAGE_BANNER
        else -> bad()
    }

    private fun tree(value: Any?, mode: DesignMode, maxImages: Int): Block {
        val node = value as? JSONObject ?: bad()
        if (node.opt("type") != "container") bad()
        val counts = Counts()
        val root = block(node, 1, mode, counts, false)
        if (counts.blocks > Limits.MAX_BLOCKS || counts.buttons > Limits.MAX_BUTTONS || counts.images > maxImages) tooMuch()
        if (mode == DesignMode.IMAGE_BANNER && counts.images < 1) bad()
        return root
    }

    private fun dark(holder: JSONObject, mode: DesignMode, maxImages: Int): Block? {
        if (!holder.has("dark") || holder.isNull("dark")) return null
        if (mode != DesignMode.CUSTOM) bad()
        val dark = holder.opt("dark") as? JSONObject ?: bad()
        onlyKeys(dark, setOf("mode", "root"))
        return when (if (dark.has("mode")) dark.opt("mode") else "same") {
            "same" -> null
            "custom" -> tree(dark.opt("root"), mode, maxImages)
            else -> bad()
        }
    }

    private fun slide(node: JSONObject): ParsedFrame {
        onlyKeys(node, SLIDE)
        val id = id(node.opt("id"))
        val mode = mode(node.opt("design_mode"))
        val layout = if (node.has("layout")) node.opt("layout") else "card"
        if (layout != "banner" && layout != "card") bad()
        val root = tree(node.opt("root"), mode, Limits.MAX_IMAGES_PER_SLIDE)
        val dark = dark(node, mode, Limits.MAX_IMAGES_PER_SLIDE)
        val tap = if (node.has("tap_action") && !node.isNull("tap_action")) node.opt("tap_action") as? JSONObject ?: bad() else null
        val starts = if (node.isNull("starts_at")) 0L else IsoTime.parse(node.opt("starts_at") as? String ?: bad()) ?: bad()
        val ends = if (node.isNull("ends_at")) 0L else IsoTime.parse(node.opt("ends_at") as? String ?: bad()) ?: bad()
        val goal = if (node.isNull("hide_when_goal")) null else goalKey(node.opt("hide_when_goal"))
        val background = if (node.isNull("background")) 0 else hex(node.opt("background")) ?: bad()
        return ParsedFrame(id, mode, root, dark, tap, layout == "banner", starts, ends, goal, background)
    }

    private fun carouselSettings(value: Any?): CarouselSettings {
        var peek = false
        var auto = true
        var interval = 5
        var loop: Boolean? = null
        var indicator = "pill"
        var byPriority = false
        if (value != null && value != JSONObject.NULL) {
            val o = value as? JSONObject ?: bad()
            val names = o.keys()
            while (names.hasNext()) {
                val key = names.next()
                val v = o.opt(key)
                when (key) {
                    "slide_size" -> peek = choice(v, "full", "peek") == 1
                    "movement" -> auto = choice(v, "auto", "swipe") == 0
                    "interval_seconds" -> interval = (v as? Int)?.takeIf { it == 3 || it == 4 || it == 5 || it == 6 || it == 8 } ?: bad()
                    "loop" -> loop = v as? Boolean ?: bad()
                    "indicator" -> indicator = (v as? String)?.takeIf { it == "pill" || it == "dots" || it == "counter" || it == "none" } ?: bad()
                    "order" -> byPriority = choice(v, "fixed", "priority") == 1
                    else -> unknownField()
                }
            }
        }
        return CarouselSettings(peek, auto, interval, loop ?: auto, indicator, byPriority)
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

    private fun block(node: JSONObject, depth: Int, mode: DesignMode, counts: Counts, layered: Boolean): Block {
        if (++counts.blocks > Limits.MAX_BLOCKS) tooMuch()
        val kind = BlockKind.of(node.opt("type") as? String) ?: throw Refused(SkipReason.UNKNOWN_BLOCK)
        onlyKeys(node, KEYS.getValue(kind))
        val id = id(node.opt("id"))
        if (!counts.ids.add(id)) bad()
        if (mode == DesignMode.IMAGE_BANNER && kind != BlockKind.CONTAINER && kind != BlockKind.IMAGE &&
            kind != BlockKind.BUTTON && kind != BlockKind.SPACER
        ) {
            bad()
        }
        val block = Block(id, kind, style(node.opt("style"), mode, layered))
        when (kind) {
            BlockKind.CONTAINER -> {
                if (depth > Limits.MAX_DEPTH) tooMuch()
                block.direction = when (if (node.has("direction")) node.opt("direction") else "vertical") {
                    "vertical" -> Direction.VERTICAL
                    "horizontal" -> Direction.HORIZONTAL
                    "layered" -> if (mode == DesignMode.MATCH_APP) bad() else Direction.LAYERED
                    else -> bad()
                }
                val children = node.opt("children") as? JSONArray ?: bad()
                if (children.length() == 0 || children.length() > Limits.MAX_BLOCKS) bad()
                val list = ArrayList<Block>(children.length())
                for (i in 0 until children.length()) {
                    val child = children.opt(i) as? JSONObject ?: bad()
                    list.add(block(child, depth + 1, mode, counts, block.direction == Direction.LAYERED))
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
                counts.buttons++
                block.textId = textId(node.opt("text"))
                block.variant = choice(if (node.has("variant")) node.opt("variant") else "primary", "primary", "secondary", "text")
                block.action = node.opt("action") as? JSONObject ?: bad()
            }
            BlockKind.ICON -> {
                val name = node.opt("name") as? String ?: bad()
                if (name !in ICONS) throw Refused(SkipReason.UNKNOWN_ICON)
                block.icon = name
            }
            BlockKind.SPACER -> block.size = step(if (node.has("size")) node.opt("size") else "medium")
            BlockKind.COUNTDOWN -> {
                block.toMs = IsoTime.parse(node.opt("to") as? String ?: bad()) ?: bad()
                if (node.has("label") && !node.isNull("label")) block.labelId = textId(node.opt("label"))
                block.hideAtEnd = choice(if (node.has("on_end")) node.opt("on_end") else "hide", "hide", "show_zero") == 0
            }
            BlockKind.PROGRESS_BAR -> {
                val goals = node.opt("goal_keys") as? JSONArray ?: bad()
                if (goals.length() !in 1..10) bad()
                block.goalKeys = (0 until goals.length()).map { goalKey(goals.opt(it)) }
                if (node.has("label") && !node.isNull("label")) block.labelId = textId(node.opt("label"))
            }
            BlockKind.DIVIDER -> Unit
        }
        return block
    }

    // ------------------------------------------------------------------------------------------------ styles

    private fun style(value: Any?, mode: DesignMode, layered: Boolean): RawStyle {
        if (value == null || value == JSONObject.NULL) return RawStyle.EMPTY
        val o = value as? JSONObject ?: bad()
        val allowed = if (mode == DesignMode.MATCH_APP) MATCH_STYLE else CUSTOM_STYLE
        val exact = mode != DesignMode.MATCH_APP
        val s = RawStyle()
        val names = o.keys()
        while (names.hasNext()) {
            val key = names.next()
            // Unknown styles, and above all any font: messages always use the app's own font
            if (key !in allowed) throw Refused(SkipReason.UNKNOWN_STYLE)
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
                "font_weight" -> s.fontWeight = (v as? Int)?.takeIf { it in 100..900 && it % 100 == 0 } ?: bad()
                "line_height" -> s.lineHeight = number(v, 0.8, 3.0)
                "letter_spacing" -> s.letterSpacing = number(v, -5.0, 20.0)
                "spacing" -> s.spacing = number(v, 0.0, 200.0)
                "corner_radius" -> s.cornerRadius = number(v, 0.0, 200.0).toFloat()
                "opacity" -> s.opacity = number(v, 0.0, 1.0).toFloat()
                "width" -> s.width = number(v, 0.0, 2000.0)
                "height" -> s.height = number(v, 0.0, 2000.0)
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
                    s.position = Position(
                        if (p.has("x")) number(p.opt("x"), 0.0, 360.0) else 0.0,
                        if (p.has("y")) number(p.opt("y"), 0.0, 4000.0) else 0.0,
                        if (p.has("w")) number(p.opt("w"), 1.0, 360.0) else Double.NaN,
                        if (p.has("h")) number(p.opt("h"), 1.0, 4000.0) else Double.NaN,
                        if (p.has("z")) (p.opt("z") as? Int)?.takeIf { it in 0..30 } ?: bad() else 0,
                    )
                }
            }
        }
        return s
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
        if (!exact) return ColorValue((v as? String)?.takeIf { it in TOKENS } ?: bad(), 0)
        return ColorValue(null, hex(v) ?: bad())
    }

    private fun fill(v: Any?, exact: Boolean): Fill {
        if (v !is JSONObject) return Fill(color(v, exact), 0f, null, null)
        if (!exact) bad()
        if (v.has("gradient")) {
            part(v, GRADIENT_FILL)
            val g = part(v.opt("gradient"), GRADIENT)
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
            part(v, IMAGE_FILL)
            return Fill(null, 0f, null, assetId(v.opt("image")))
        }
        bad()
    }

    // ------------------------------------------------------------------------------------------------ values

    private fun onlyKeys(o: JSONObject, allowed: Set<String>) {
        val names = o.keys()
        while (names.hasNext()) if (names.next() !in allowed) unknownField()
    }

    /**
     * An object inside a style (a border, a shadow, a position, a gradient, a colour stop): it has the fields in
     * [allowed] and no others, so nothing (least of all an action) can sit there unread.
     */
    private fun part(v: Any?, allowed: Set<String>): JSONObject {
        val o = v as? JSONObject ?: bad()
        val names = o.keys()
        while (names.hasNext()) if (names.next() !in allowed) throw Refused(SkipReason.UNKNOWN_STYLE)
        return o
    }

    private fun choice(v: Any?, vararg options: String): Int {
        val i = if (v is String) options.indexOf(v) else -1
        return if (i >= 0) i else bad()
    }

    private fun step(v: Any?): Int {
        val i = if (v is String) SIZES.indexOf(v) else -1
        return if (i >= 0) i else bad()
    }

    private fun align(v: Any?): Align {
        val i = if (v is String) ALIGNS.indexOf(v) else -1
        return if (i >= 0) Align.values()[i] else bad()
    }

    /** A real number in [low]..[high]: not a string, not a boolean, not NaN. As written (L64: layout is in doubles). */
    private fun number(v: Any?, low: Double, high: Double): Double {
        val d = (v as? Number)?.toDouble() ?: bad()
        if (d.isNaN() || d < low || d > high) bad()
        return d
    }

    private fun id(v: Any?): String = (v as? String)?.takeIf { s ->
        s.length in 1..Limits.MAX_ID_LENGTH && s.all { it.isLetterOrDigitAscii() || it == '_' || it == '-' }
    } ?: bad()

    private fun textId(v: Any?): String = (v as? String)?.takeIf { s ->
        s.length in 1..Limits.MAX_ID_LENGTH && s.all { it in 'a'..'z' || it in '0'..'9' || it == '_' }
    } ?: bad()

    private fun goalKey(v: Any?): String = textId(v)

    private fun assetId(v: Any?): String = (v as? String)?.takeIf { s ->
        s.length == 30 && s.startsWith("ias_") && s.substring(4).all { it.isLetterOrDigitAscii() }
    } ?: bad()

    /** `#RRGGBB` or `#RRGGBBAA` as ARGB. */
    private fun hex(v: Any?): Int? {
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
