package com.clikgate.messages.guidance

import com.clikgate.messages.guidance.internal.Item
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.manifest.Entry
import com.clikgate.messages.internal.safety.MessageRef
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** The steps of a guidance message: what each points at, and only the layout Clikgate Engage draws. */
@RunWith(RobolectricTestRunner::class)
internal class StepTest {
    private val root = JSONObject().put("id", "root").put("type", "container")

    private fun item(format: String, content: JSONObject): Item {
        val message = JSONObject().put("schema_version", 1).put("format", format).put("content", content)
        val entry = Entry(message, JSONObject(), MessageRef("iam_01JE0000000000000000000005", 1), MessageFormat.DIALOG)
        return Item(entry, format, null, message, false)
    }

    @Test
    fun aTooltipHasOneStep() {
        val c = JSONObject().put("schema_version", 1).put("design_mode", "match_app").put("root", root)
            .put("anchor", JSONObject().put("name", "deposit_button").put("placement", "below"))
            .put("auto_dismiss_seconds", 8).put("dismiss", JSONObject().put("tap_outside", true))
        val steps = item("tooltip", c).steps
        assertEquals(1, steps.size)
        assertEquals("deposit_button", steps[0].anchor)
        assertEquals("below", steps[0].placement)
        val layout = steps[0].content
        assertTrue(layout.has("root"))
        assertTrue(layout.has("dismiss"))
        // The guidance's own keys aren't handed to the layout check
        assertFalse(layout.has("anchor"))
        assertFalse(layout.has("auto_dismiss_seconds"))
    }

    @Test
    fun aTourHasTwoToFiveStepsEachWithItsOwnLayout() {
        fun step(i: Int) = JSONObject().put("id", "s$i").put("anchor", JSONObject().put("name", "el_$i")).put("root", JSONObject().put("id", "r$i").put("type", "container"))
        val c = JSONObject().put("schema_version", 1).put("design_mode", "match_app").put("steps", JSONArray().put(step(1)).put(step(2)).put(step(3)))
        val steps = item("coach_marks", c).steps
        assertEquals(listOf("s1", "s2", "s3"), steps.map { it.id })
        assertEquals(listOf("el_1", "el_2", "el_3"), steps.map { it.anchor })
        assertEquals("r2", steps[1].content.getJSONObject("root").getString("id"))
        assertEquals("auto", steps[0].placement)
        assertFalse(steps[0].content.has("steps"))
    }

    @Test
    fun aTourOutsideItsLimitsHasNoSteps() {
        fun step(i: Int) = JSONObject().put("id", "s$i").put("anchor", JSONObject().put("name", "el_$i"))
        assertTrue(item("coach_marks", JSONObject().put("steps", JSONArray().put(step(1)))).steps.isEmpty())
        assertTrue(item("coach_marks", JSONObject().put("steps", JSONArray().also { a -> (1..6).forEach { a.put(step(it)) } })).steps.isEmpty())
        // A step without its id or its element: the whole tour is left out
        assertTrue(item("coach_marks", JSONObject().put("steps", JSONArray().put(step(1)).put(JSONObject().put("id", "s2")))).steps.isEmpty())
        assertTrue(item("tooltip", JSONObject()).steps.isEmpty())
    }
}
