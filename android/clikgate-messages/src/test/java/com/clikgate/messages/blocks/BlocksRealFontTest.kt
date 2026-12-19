package com.clikgate.messages.blocks

import com.clikgate.messages.internal.blocks.Words
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.layout.RealFontLayoutTest
import com.clikgate.messages.layout.RealFontReportTest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Before

/**
 * The real-font report of a renderer that draws the optional blocks: every case of the suite, with the texts of the
 * states a block isn't showing (`other_states`) and the width of a code's "Copied" (`copied_width`).
 */
internal class BlocksRealFontReportTest : RealFontReportTest() {
    override val blocks: Boolean get() = true

    @Before
    fun install() = BlocksForTests.on()

    @After
    fun remove() = BlocksForTests.off()

    override fun more(placed: PlacedBlock, box: JSONObject) {
        val piece = placed.block.extra as? Piece ?: return
        if (piece.type == "copy") box.put("copied_width", piece.wide)
    }

    override fun otherStates(frame: FramePlan, scale: Double): JSONObject? {
        val states = frame.states ?: return null
        val shown = frame.blocks.mapTo(HashSet()) { it.block.id }
        // The frame's block: its parts are named after it
        val block = frame.blocks.firstOrNull { b -> (b.block.extra as? Piece)?.let { it.of == null && it.type != Piece.CODE } == true } ?: return null
        val parts = block.block.id + "$"
        val out = JSONObject()
        for ((name, other) in states) {
            if (other === frame) continue
            val list = JSONArray()
            for (placed in other.blocks) {
                if (placed.payload !is Words) continue
                val id = placed.block.id
                if (id in shown && !id.startsWith(parts)) continue
                val box = facts(placed, scale)
                if (box.has("lines")) list.put(box)
            }
            out.put(name, list)
        }
        return out
    }
}

/** The designs with a block, drawn with the runtime's own font: within one unit of their layout, no text cut off. */
internal class BlocksRealFontLayoutTest : RealFontLayoutTest() {
    @Before
    fun install() = BlocksForTests.on()

    @After
    fun remove() = BlocksForTests.off()
}
