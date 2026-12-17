package com.clikgate.messages.internal.layout

import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.manifest.Entry
import com.clikgate.messages.internal.manifest.Ledger
import org.json.JSONObject

/**
 * What a block of an add-on brings with it: how it is measured and drawn, and for a block that places blocks of
 * its own, how those are laid out. Engage's own blocks have none.
 */
internal abstract class BlockExtra : BlockComponent {
    /** The box type the layout rules give the block (`question`, `option`, `mark`…). */
    abstract val type: String

    /**
     * The layout of a block that places blocks of its own, or null for one that is only measured ([measure]) or is
     * laid out as the container it is.
     */
    open fun lay(work: LayoutEngine.FrameWork, block: Block, style: ResolvedStyle, maxW: Double, fixedW: Double, fixedH: Double): LayoutEngine.Laid? = null
}

/** L94: what takes a tap on a frame with an add-on's block. */
internal class BlockTaps(
    /** The boxes that could take a tap and are counted (L82), in box order. */
    @JvmField val candidates: List<TapAreas.Area>,
    /** Those of them that keep it. */
    @JvmField val kept: List<TapAreas.Area>,
    /** Every box that answers to taps, in box order: the kept ones and the block's own parts. */
    @JvmField val taking: List<TapAreas.Area>,
    /** The boxes that can't be used yet. */
    @JvmField val dimmed: List<String>,
)

/**
 * The optional blocks an add-on draws (layout schema version 3). Engage draws none itself: while no add-on is
 * installed, a message that holds one is refused whole, and nothing of this is used.
 */
internal abstract class BlockAddOn {
    /** The block types it draws, as the manifest request names them: lower case, comma-separated. */
    abstract val names: String

    /** A block of a type Engage doesn't draw, read as strictly as Engage's own; null for a type it doesn't know. */
    abstract fun parse(node: JSONObject, depth: Int, mode: DesignMode, counts: LayoutParser.Counts, layered: Boolean, inTap: Boolean): Block?

    /** The rules of a whole message: checked once it is read. Throws when one is broken. */
    abstract fun check(format: MessageFormat, parsed: ParsedMessage, story: Boolean)

    /**
     * L88: the plan of a message with an optional block, in the state it is in now (its first, unless [opens] said
     * otherwise), holding the plan of every state; [one] plans the message in a state. Null for a message without
     * such a block.
     */
    abstract fun plan(input: RenderInput, parsed: ParsedMessage, one: (String) -> MessagePlan): MessagePlan?

    /** What takes a tap on a frame, or null for a frame without a block of the add-on. */
    abstract fun taps(blocks: List<PlacedBlock>, actions: Map<String, SafeAction>): BlockTaps?

    /** [e] is about to be drawn from [content]: the state it opens in comes from what the phone remembers. State thread. */
    abstract fun opens(e: Entry, content: JSONObject, ledger: Ledger)

    /** True for a message whose question this person has answered: it isn't shown again. State thread. */
    abstract fun answered(e: Entry, ledger: Ledger): Boolean

    companion object {
        /** The add-on, once the app has installed it. */
        @Volatile
        @JvmField
        var installed: BlockAddOn? = null

        /** This Clikgate Engage's version, as it is at run time: an add-on made for another one doesn't install. */
        @JvmField
        val version: String = com.clikgate.messages.internal.gate.Compatibility.ENGAGE

        /**
         * L87: the optional block in [content] that isn't drawn here, `question` before `reveal`; null when there
         * is none. Any object anywhere with one of the two types counts, wherever it sits.
         */
        fun missing(content: JSONObject): String? {
            // As text an object's type reads `"type":"question"`, and nothing inside a string can: quotes are escaped
            val text = content.toString()
            val drawn = installed?.names
            for (name in arrayOf("question", "reveal")) {
                if (text.contains("\"type\":\"$name\"") && drawn?.contains(name) != true) return name
            }
            return null
        }
    }
}
