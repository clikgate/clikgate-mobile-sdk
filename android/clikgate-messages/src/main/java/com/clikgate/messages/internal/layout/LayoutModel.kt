package com.clikgate.messages.internal.layout

import org.json.JSONObject

/** The six formats. */
internal enum class MessageFormat(@JvmField val wire: String, @JvmField val overlay: Boolean) {
    INLINE_BANNER("inline_banner", false),
    INLINE_CARD("inline_card", false),
    INLINE_CAROUSEL("inline_carousel", false),
    BOTTOM_SHEET("bottom_sheet", true),
    DIALOG("dialog", true),
    FULL_SCREEN("full_screen", true);

    companion object {
        fun of(wire: String?): MessageFormat? = values().firstOrNull { it.wire == wire }
    }
}

internal enum class DesignMode(@JvmField val wire: String) {
    MATCH_APP("match_app"),
    CUSTOM("custom"),
    IMAGE_BANNER("image_banner");

    /** Custom design and Image banners are laid out on the fixed 360-unit frame and scaled evenly. */
    val fixedFrame: Boolean get() = this != MATCH_APP
}

/**
 * The block types of layout schema version 1. [flexible] blocks share the space left in a horizontal container
 * (unless they have a width of their own); the others keep their own width.
 */
internal enum class BlockKind(@JvmField val wire: String, @JvmField val flexible: Boolean) {
    CONTAINER("container", true),
    HEADING("heading", true),
    TEXT("text", true),
    IMAGE("image", true),
    BUTTON("button", false),
    BADGE("badge", false),
    ICON("icon", false),
    DIVIDER("divider", false),
    SPACER("spacer", false),
    COUNTDOWN("countdown", true),
    PROGRESS_BAR("progress", true);

    companion object {
        fun of(wire: String?): BlockKind? = values().firstOrNull { it.wire == wire }
    }
}

internal enum class Direction { VERTICAL, HORIZONTAL, LAYERED }

internal enum class Align { START, CENTER, END }

/** small, medium or large (0, 1, 2). */
internal typealias SizeStep = Int

/** A colour as written: a theme token ("Match my app") or an exact colour (ARGB). */
internal class ColorValue(@JvmField val token: String?, @JvmField val argb: Int)

internal class GradientStop(@JvmField val argb: Int, @JvmField val at: Float)

/** A background as written: a colour, a gradient, or an image fill (by asset id). */
internal class Fill(
    @JvmField val color: ColorValue?,
    @JvmField val gradientAngle: Float,
    @JvmField val gradientStops: List<GradientStop>?,
    @JvmField val imageAssetId: String?,
)

internal class Border(@JvmField val width: Float, @JvmField val color: ColorValue?)

/**
 * A shadow as written. [spread] grows (or, below zero, shrinks) the shadow's shape on every side before the blur,
 * as a CSS box shadow does.
 */
internal class Shadow(
    @JvmField val x: Float,
    @JvmField val y: Float,
    @JvmField val blur: Float,
    @JvmField val color: ColorValue?,
    @JvmField val spread: Float = 0f,
)

/** A block's place inside a layered container, in design units from the container's top-left (L26). */
internal class Position(
    @JvmField val x: Double,
    @JvmField val y: Double,
    /** NaN: the container's width. */
    @JvmField val w: Double,
    /** NaN: as tall as the block needs. */
    @JvmField val h: Double,
    @JvmField val z: Int,
)

/**
 * A block's style exactly as the layout wrote it, every value already checked against its allowed range.
 * A missing value is null (NaN for numbers). What lays a block out is a double (L64); what is only drawn (corners,
 * borders, shadows, opacity) is a float.
 */
internal class RawStyle {
    @JvmField var align: Align? = null
    @JvmField var textAlign: Align? = null
    @JvmField var size: SizeStep = -1
    /** low, normal, high (0, 1, 2); -1 when not set. */
    @JvmField var emphasis: Int = -1
    /** square, rounded, pill (0, 1, 2); -1 when not set. */
    @JvmField var corner: Int = -1
    @JvmField var color: ColorValue? = null
    @JvmField var background: Fill? = null
    @JvmField var fontSize: Double = Double.NaN
    @JvmField var fontWeight: Int = 0
    @JvmField var lineHeight: Double = Double.NaN
    @JvmField var letterSpacing: Double = Double.NaN
    /** top, right, bottom, left. */
    @JvmField var padding: DoubleArray? = null
    @JvmField var spacing: Double = Double.NaN
    @JvmField var cornerRadius: Float = Float.NaN
    @JvmField var border: Border? = null
    @JvmField var shadow: Shadow? = null
    @JvmField var position: Position? = null
    @JvmField var opacity: Float = Float.NaN
    @JvmField var width: Double = Double.NaN
    @JvmField var height: Double = Double.NaN
    /** L24: where a row puts the space it has left: start, center, end, between (0, 1, 2, 3). */
    @JvmField var justify: Int = 0

    companion object {
        @JvmField
        val EMPTY = RawStyle()
    }
}

/** One block of a layout, checked. Fields a block type doesn't have are null. */
internal class Block(
    @JvmField val id: String,
    @JvmField val kind: BlockKind,
    @JvmField val style: RawStyle,
) {
    // container
    @JvmField var direction: Direction = Direction.VERTICAL
    @JvmField var children: List<Block> = emptyList()

    // heading, text, badge, button: the text id (its words are in the message's translations)
    @JvmField var textId: String? = null
    /** The app's own translation key to use instead, when it resolves. */
    @JvmField var translationKey: String? = null

    // image
    @JvmField var assetId: String? = null
    /** The text id of the image's description for screen readers. */
    @JvmField var altId: String? = null
    @JvmField var cover: Boolean = true
    @JvmField var aspect: Double = Double.NaN

    // button
    /** primary, secondary, text (0, 1, 2). */
    @JvmField var variant: Int = 0
    /** The button's action as written. It is only ever performed in its checked form (the plan's `actions`). */
    @JvmField var action: JSONObject? = null

    // icon
    @JvmField var icon: String? = null

    // spacer: small, medium, large (an icon takes its size from its style)
    @JvmField var size: SizeStep = 1

    // countdown
    /** The moment counted down to (milliseconds since 1970, UTC). */
    @JvmField var toMs: Long = 0
    @JvmField var hideAtEnd: Boolean = true

    // countdown, progress: the text id of the caption
    @JvmField var labelId: String? = null

    // progress
    @JvmField var goalKeys: List<String> = emptyList()

    // any block but a button
    /** A tap on the block, as written. Like a button's, it is only ever performed in its checked form. */
    @JvmField var tapAction: JSONObject? = null
    /** The text id of what a screen reader calls the tappable block. */
    @JvmField var tapLabelId: String? = null
    /**
     * The tap came as a `tap` object (schema version 2): overlaps, nesting and more than four are sorted out on the
     * laid-out frame (L82), never refused.
     */
    @JvmField var tapResolved: Boolean = false
    /** The block dims while a finger is on it (L86); `press_effect: none` turns that off. */
    @JvmField var pressEffect: Boolean = true
    /** A `tap` was there and couldn't be read whole: the block is drawn without it. */
    @JvmField var tapIgnored: Boolean = false

    // a block of an add-on
    /** How the block is measured, laid out and drawn; null for Engage's own blocks. */
    @JvmField var extra: BlockExtra? = null
    /** The block's style, already decided (a part an add-on makes itself); null: the design mode decides it. */
    @JvmField var look: ResolvedStyle? = null
}

/** How an overlay message can be closed. */
internal class Dismiss(@JvmField val closeButton: Boolean, @JvmField val tapOutside: Boolean, @JvmField val swipe: Boolean)

/** Carousel settings, with the defaults filled in. The spacing is carousel-wide, in dp (L5). */
internal class CarouselSettings(
    /** 0 full, 1 peek (the next slide shows at the end), 2 centered_peek (a neighbour on each side): the sides that show one. */
    @JvmField val slideSize: Int,
    @JvmField val autoSwipe: Boolean,
    @JvmField val intervalSeconds: Int,
    @JvmField val loop: Boolean,
    /** pill, dots, counter, none. */
    @JvmField val indicator: String,
    @JvmField val byPriority: Boolean,
    /** The space between two slides, how much of a neighbour shows, and the slide cells' corner radius. */
    @JvmField val gapDp: Int,
    @JvmField val insetDp: Int,
    @JvmField val radiusDp: Int,
) {
    /** Full or peek with the default spacing. */
    constructor(peek: Boolean, autoSwipe: Boolean, intervalSeconds: Int, loop: Boolean, indicator: String, byPriority: Boolean) :
        this(if (peek) 1 else 0, autoSwipe, intervalSeconds, loop, indicator, byPriority, 8, 32, 0)

    /** A neighbouring slide shows. */
    val peek: Boolean get() = slideSize > 0
}

/** One frame of a message: the message itself, or one slide of a carousel. */
internal class ParsedFrame(
    @JvmField val slideId: String?,
    @JvmField val mode: DesignMode,
    @JvmField val root: Block,
    /** The separate dark design ("Custom design" with a dark version), else null. */
    @JvmField val darkRoot: Block?,
    /** A tap on the whole message or slide, as written. */
    @JvmField val tapAction: JSONObject?,
    /** A slide laid out as a banner (else a card). */
    @JvmField val banner: Boolean,
    @JvmField val startsAtMs: Long,
    @JvmField val endsAtMs: Long,
    @JvmField val hideWhenGoal: String?,
    /** A slide's background colour (ARGB), 0 when none. */
    @JvmField val background: Int,
) {
    /** The text id of what a screen reader calls a tap on the whole message, when the layout names one. */
    @JvmField var tapLabelId: String? = null
}

/** A whole layout description, checked against schema version 1 and its limits. */
internal class ParsedMessage(
    @JvmField val format: MessageFormat,
    @JvmField val frames: List<ParsedFrame>,
    @JvmField val dismiss: Dismiss,
    /** Long text in a fixed box shrinks (down to 85%) instead of making the box grow. */
    @JvmField val shrinkText: Boolean,
    @JvmField val carousel: CarouselSettings?,
) {
    /** The layout's schema version (1 to 3). */
    @JvmField var version: Int = 1

    /** The message's optional block (a question or a reveal), when it has one and an add-on read it. */
    @JvmField var block: Block? = null
}

/** The limits of a layout, the same as the dashboard and the API enforce. */
internal object Limits {
    /** The newest layout schema version read (every version before it is read too). */
    const val SCHEMA_VERSION = 3
    const val MAX_BLOCKS = 30
    const val MAX_DEPTH = 3
    const val MAX_BUTTONS = 2
    /** Everything of one frame that takes a tap: its buttons, its tappable blocks and a tap on the whole of it. */
    const val MAX_TAPS = 4
    const val MAX_IMAGES = 3
    const val MAX_IMAGES_PER_SLIDE = 1
    const val MIN_SLIDES = 2
    const val MAX_SLIDES = 8
    /** L1: the design frame's width. */
    const val FRAME_WIDTH = 360.0
    /** A message taller than this many design units isn't drawn. */
    const val MAX_FRAME_HEIGHT = 4000.0
    const val MAX_ID_LENGTH = 40
}
