package com.clikgate.messages.blocks

import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.layout.Block
import com.clikgate.messages.internal.layout.BlockAddOn
import com.clikgate.messages.internal.layout.BlockTaps
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.LayoutParser
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MessagePlan
import com.clikgate.messages.internal.layout.ParsedMessage
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.manifest.Entry
import com.clikgate.messages.internal.manifest.Ledger
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.layout.LayoutConformanceTest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test

/** The add-on as a renderer that draws only some of the optional blocks ([names]) would be. */
internal class Partly(override val names: String) : BlockAddOn() {
    override fun parse(node: JSONObject, depth: Int, mode: DesignMode, counts: LayoutParser.Counts, layered: Boolean, inTap: Boolean): Block? =
        AddOn.parse(node, depth, mode, counts, layered, inTap)

    override fun check(format: MessageFormat, parsed: ParsedMessage, story: Boolean) = AddOn.check(format, parsed, story)

    override fun plan(input: RenderInput, parsed: ParsedMessage, one: (String) -> MessagePlan): MessagePlan? = AddOn.plan(input, parsed, one)

    override fun taps(blocks: List<PlacedBlock>, actions: Map<String, SafeAction>): BlockTaps? = AddOn.taps(blocks, actions)

    override fun opens(e: Entry, content: JSONObject, ledger: Ledger) = AddOn.opens(e, content, ledger)

    override fun answered(e: Entry, ledger: Ledger): Boolean = AddOn.answered(e, ledger)
}

/** Installs the add-on for a test, and takes it out again. */
internal object BlocksForTests {
    fun on() {
        BlockAddOn.installed = AddOn
        LayoutConformanceTest.inState = { input, state -> AddOn.live(input.content).state = state }
    }

    fun off() {
        BlockAddOn.installed = null
        LayoutConformanceTest.inState = null
    }
}

/**
 * The shared layout conformance suite with the Question and Reveal blocks drawn: every case of it, the cases of
 * every state of a block among them, and the tables of section 10.
 */
internal class BlocksConformanceTest : LayoutConformanceTest() {
    override val blocks: Boolean get() = true

    @Before
    fun install() = BlocksForTests.on()

    @After
    fun remove() = BlocksForTests.off()

    override fun drawing(names: List<String>?, work: () -> String?): String? {
        if (names == null) return work()
        BlockAddOn.installed = if (names.isEmpty()) null else Partly(names.joinToString(","))
        try {
            return work()
        } finally {
            BlockAddOn.installed = AddOn
        }
    }

    /** A `tap` is read here with the label a screen reader says; the suite's rows of taps give none. */
    private fun labelled(node: Any?) {
        when (node) {
            is JSONObject -> {
                (node.opt("tap") as? JSONObject)?.let { if (!it.has("label")) it.put("label", "title") }
                for (key in node.keys().asSequence().toList()) labelled(node.opt(key))
            }
            is JSONArray -> for (i in 0 until node.length()) labelled(node.opt(i))
        }
    }

    @Test
    fun theTapsAroundABlockAreTheOnesTheReferenceKeeps() {
        // L94: in each state of the block, what answers to taps, what was left out and what waits
        val rows = suite().getJSONObject("tables").getJSONArray("block_taps")
        assertTrue(rows.length() >= 4)
        for (i in 0 until rows.length()) {
            val row = rows.getJSONObject(i)
            val layout = JSONObject(row.getJSONObject("layout").toString())
            labelled(layout)
            val frames = row.getJSONArray("frames")
            val case = JSONObject().put("layout", layout).put("texts", row.getJSONObject("texts")).put("images", JSONObject())
                .put("frame_width", frames.getJSONObject(0).getDouble("width")).put("clock", "2026-01-01T00:00:00Z").put("goals_done", JSONArray())
            val input = input(case, MessageFormat.of(row.getString("format"))!!, 1.0, 1.3, false, false)
            AddOn.live(input.content).state = row.getString("state")
            val name = row.getString("name")
            try {
                val plan = engine().plan(input, Deadline(60_000))
                compareFrames(name, plan.frames, plan, frames, null)
            } catch (e: Refused) {
                differences.add("$name: refused (${e.reason.code})")
            }
        }
        assertTrue("$compared boxes and hit areas", compared >= 30)
        if (differences.isNotEmpty()) fail(differences.joinToString("\n"))
    }

    @Test
    fun theNumbersOfTheBlocksAreTheSuites() {
        val t = suite().getJSONObject("tables").getJSONObject("blocks")
        assertEquals(AddOn.names.split(","), (0 until t.getJSONArray("optional_blocks").length()).map { t.getJSONArray("optional_blocks").getString(it) })
        val ms = t.getJSONObject("animations_ms")
        assertEquals(ms.getLong("flip"), Show.LENGTHS[Show.FLIP])
        assertEquals(ms.getLong("open"), Show.LENGTHS[Show.OPEN])
        assertEquals(ms.getLong("shine"), Show.LENGTHS[Show.SHINE])
        assertEquals(ms.getLong("burst"), Show.LENGTHS[Show.BURST])
        assertEquals(t.getLong("reduced_motion_fade_ms"), Show.LENGTHS[Show.FADE])
        assertEquals(t.getLong("step_fade_ms"), Show.LENGTHS[Show.STEP])
        assertEquals(t.getLong("buttons_fade_in_ms"), Stage.FADE_MS)
        assertEquals(t.getLong("confetti_max_ms"), Show.CONFETTI_MS)
        assertEquals(t.getLong("copied_shown_ms"), Stage.COPIED_MS)
        assertEquals(t.getDouble("dimmed_opacity"), Stage.DIMMED.toDouble(), 1e-6)
        val reveal = Piece(Piece.REVEAL)
        assertEquals((0 until 2).map { t.getJSONArray("reveal_states").getString(it) }, reveal.states())
        val question = Piece(Piece.QUESTION).also { p -> p.asks = (1..3).map { Ask("q$it", 2, "t", true) } }
        assertEquals((0 until 4).map { t.getJSONArray("question_states").getString(it) }, question.states())
    }
}
