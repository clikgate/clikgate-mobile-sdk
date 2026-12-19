package com.clikgate.messages.internal.layout

import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.safety.SkipReason

/**
 * One block, placed: its box on the design frame (already mirrored for right-to-left), in design units as doubles
 * (L60, L64), and in whole pixels for its view (each edge rounded from its own position, never from a neighbour's).
 */
internal class PlacedBlock(
    @JvmField val block: Block,
    @JvmField val style: ResolvedStyle,
    @JvmField val x: Double,
    @JvmField val y: Double,
    @JvmField val w: Double,
    @JvmField val h: Double,
    @JvmField val z: Int,
    @JvmField val depth: Int,
    /** The block's own opacity times its containers'. */
    @JvmField val opacity: Float,
    @JvmField val payload: Any?,
    @JvmField val text: TextInfo?,
    @JvmField val left: Int,
    @JvmField val top: Int,
    @JvmField val right: Int,
    @JvmField val bottom: Int,
) {
    val widthPx: Int get() = right - left
    val heightPx: Int get() = bottom - top
}

/**
 * One frame, planned: the message, or one carousel slide. Everything the main thread needs to build the views
 * without measuring anything again. [blocks] are in painting order.
 */
internal class FramePlan(
    @JvmField val index: Int,
    @JvmField val slideId: String?,
    @JvmField val mode: DesignMode,
    @JvmField val rootId: String,
    @JvmField val widthUnits: Double,
    @JvmField val heightUnits: Double,
    @JvmField val pxPerUnit: Double,
    @JvmField val widthPx: Int,
    @JvmField val heightPx: Int,
    @JvmField val blocks: List<PlacedBlock>,
    /** The checked action of each button and of each tappable block, by block id. */
    @JvmField val actions: Map<String, SafeAction>,
    /** The checked action of a tap on the whole frame, if any. */
    @JvmField val tapAction: SafeAction?,
    @JvmField val background: Int,
    @JvmField val banner: Boolean,
) {
    /** A slide of the same carousel was left out because its picture isn't on the phone yet. */
    @JvmField
    var slidesWaiting: Boolean = false

    /**
     * The tappable blocks whose action didn't pass the safety check, by block id, with the reason: each is drawn
     * like any other block and takes no tap.
     */
    @JvmField
    var untappable: Map<String, SkipReason> = emptyMap()

    /** L83 to L85: where each tappable box (a button or a tappable block) answers to taps, in frame units. */
    @JvmField
    var hitAreas: List<TapAreas.Area> = emptyList()

    /** L82: the tappable boxes left without their tap (overlapping a later one, or past the first four), by id. */
    @JvmField
    var tapDropped: List<String> = emptyList()

    /** What a screen reader calls a tap on the whole frame, when the layout names it. */
    @JvmField
    var tapLabel: String? = null

    /** L88: the frame in every state of its optional block, by the state's name (this one among them); else null. */
    @JvmField
    var states: Map<String, FramePlan>? = null

    /** The state this frame is in, when it has states. */
    @JvmField
    var state: String? = null

    /** L94: the boxes that can't be used yet, by id: drawn at 0.4 of their opacity, taking no tap. */
    @JvmField
    var dimmed: List<String> = emptyList()

    /** The decoded pictures of a state that isn't the one first shown (the first one's are the message's own). */
    @JvmField
    var pictures: Map<String, android.graphics.Bitmap>? = null
}

/** A whole message, planned. */
internal class MessagePlan(
    @JvmField val format: MessageFormat,
    @JvmField val frames: List<FramePlan>,
    @JvmField val dismiss: Dismiss,
    @JvmField val carousel: CarouselSettings?,
    @JvmField val env: RenderEnvironment,
) {
    /** The height every frame takes: the tallest (a carousel never changes height between slides). */
    val heightPx: Int get() = frames.maxOfOrNull { it.heightPx } ?: 0
    val widthPx: Int get() = frames.firstOrNull()?.widthPx ?: 0
}
