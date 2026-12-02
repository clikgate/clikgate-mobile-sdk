package com.clikgate.messages.features

import android.content.res.Configuration
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import com.clikgate.messages.internal.blocks.BlockView
import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.runtime.PreviewRenderer
import com.clikgate.messages.internal.theme.AppTheme
import com.clikgate.messages.internal.theme.Styles
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.internal.view.Mounter
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.block
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Rig
import java.time.Instant
import java.util.Locale
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * What a screen reader hears of a countdown and a progress bar: the countdown's label and the time left, worked out
 * when the node is read (never announced by itself), and the bar's value. Also: a countdown that shows zero at its
 * end stops counting there, and buttons can be reached by a keyboard on every Android version.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class TimeSpokenTest : FeatureTest() {
    private val texts = Layouts.TEXTS + mapOf("ends" to "Offer ends in", "steps" to "Your steps")

    private fun withTexts(o: JSONObject) = o.put("translations", JSONObject().put("en", JSONObject(texts)))

    private fun at(ms: Long) = Instant.ofEpochMilli(ms).toString()

    private fun spoken(v: View): String? = v.createAccessibilityNodeInfo().contentDescription?.toString()

    /** [content] drawn as the dashboard's picture of it would be: not on a screen, its clock still (whole seconds). */
    private fun still(content: JSONObject, format: MessageFormat = MessageFormat.INLINE_CARD, goals: Set<String> = emptySet()): MessageSurfaceView {
        val components = BlockComponents().also { Blocks.registerInto(it) }
        val r = PreviewRenderer.render(
            app, Rig.input(content, format, texts, env = Rig.env(clock = now, goals = goals)), LayoutEngine(components, Styles { AppTheme() }),
            Mounter(components), ImageMemory(64L * 1024 * 1024, false),
        )
        assertTrue("drawn: ${r.skipped}", r.frames.isNotEmpty())
        return r.frames[0].second
    }

    private fun context(language: String) = app.createConfigurationContext(Configuration(app.resources.configuration).also { it.setLocale(Locale.forLanguageTag(language)) })

    @Test
    fun aCountdownIsReadWithItsLabelAndTheTimeLeftWhenItIsRead() {
        val left = (2 * 3_600 + 13 * 60 + 44) * 1_000L
        val card = message(container("root", heading(), block("countdown", "cd", "to" to at(now + left), "label" to "ends"), style = obj("background" to "#FFFFFF")))
        backend.publish(withTexts(entry(id(1), "inline_card", card, "home_top")))
        start()
        awaitMessage()
        val view = surface().viewOf("cd")!!
        val first = spoken(view)
        assertTrue(first, first!!.startsWith("Offer ends in, 2 hours, 13 minutes, ") && first.endsWith(" seconds left"))
        // Nothing is announced by itself, and the view's own label holds no time that would go stale
        assertEquals(View.ACCESSIBILITY_LIVE_REGION_NONE, view.accessibilityLiveRegion)
        assertEquals("Offer ends in", view.contentDescription)
        // Read again a minute later: the time as it is then
        pass(60_000)
        idle()
        val later = spoken(view)
        assertTrue(later, later!!.startsWith("Offer ends in, 2 hours, 12 minutes, "))
    }

    @Test
    fun aCountdownWithoutALabelIsReadAsItsTimeLeft() {
        val card = message(container("root", heading(), block("countdown", "cd", "to" to at(now + 90 * 60_000L)), style = obj("background" to "#FFFFFF")))
        assertEquals("1 hour, 30 minutes left", spoken(still(card).viewOf("cd")!!))
    }

    @Test
    fun aProgressBarGivesItsValue() {
        val card = message(container("root", heading(), block("progress", "pg", "goal_keys" to arr("signed_up", "kyc_completed"), "label" to "steps")))
        val bar = still(card, goals = setOf("signed_up")).viewOf("pg")!!
        val info = bar.createAccessibilityNodeInfo()
        assertEquals("Your steps, 1 of 2", info.contentDescription)
        assertNotNull("a value a screen reader reads as progress", info.rangeInfo)
        assertEquals(AccessibilityNodeInfo.RangeInfo.RANGE_TYPE_INT, info.rangeInfo.type)
        assertEquals(1f, info.rangeInfo.current, 0f)
        assertEquals(2f, info.rangeInfo.max, 0f)
    }

    @Test
    fun aMessageThatOpensWithATapSaysTheTimeLeftWithItsWords() {
        val card = message(container("root", heading(), block("countdown", "cd", "to" to at(now + 3 * 86_400_000L + 1_000)), style = obj("background" to "#FFFFFF")))
            .put("tap_action", obj("type" to "close"))
        val root = still(card).viewOf("root")!!
        assertEquals("Fund your wallet, 3 days, 1 second left", spoken(root))
        // The label the view itself keeps holds no time that would go stale
        assertEquals("Fund your wallet", root.contentDescription)
    }

    @Test
    fun theTimeLeftIsSaidInTheAddOnsLanguageOrAsNumbers() {
        val all = (86_400L + 3_600 + 60 + 1) * 1_000
        assertEquals("1 day, 1 hour, 1 minute, 1 second left", Blocks.timeLeft(context("en"), all))
        assertEquals("2 days, 3 minutes left", Blocks.timeLeft(context("en"), (2 * 86_400L + 180) * 1_000))
        assertEquals("il reste 1 jour, 1 heure, 1 minute, 1 seconde", Blocks.timeLeft(context("fr"), all))
        assertEquals("il reste 2 heures, 13 minutes, 44 secondes", Blocks.timeLeft(context("fr"), (2 * 3_600L + 13 * 60 + 44) * 1_000))
        // Where the add-on has no unit words, the time is said as hours, minutes and seconds
        for (language in listOf("yo", "ha", "ig", "pcm")) assertEquals(language, "25:01:01", Blocks.timeLeft(context(language), all))
        // Nothing left
        assertEquals("0:00:00 left", Blocks.timeLeft(context("en"), -5_000))
    }

    @Test
    fun aCountdownThatShowsZeroAtItsEndStopsCountingThere() {
        val card = message(container("root", heading(), block("countdown", "cd", "to" to at(now + 3_000), "on_end" to "show_zero"), style = obj("background" to "#FFFFFF")))
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        val view = surface().viewOf("cd") as BlockView
        val ticking = BlockView::class.java.getDeclaredField("ticking").also { it.isAccessible = true }
        assertTrue("counting down", ticking.getBoolean(view))
        repeat(24) { pass(250); idle() }
        assertFalse("at zero it stops", ticking.getBoolean(view))
        assertTrue("still shown", view.isAttachedToWindow)
    }

    @Test
    fun aButtonCanBeReachedByAKeyboardOnEveryAndroidVersion() {
        val s = still(message(container("root", heading(), button(), style = obj("background" to "#FFFFFF"))))
        // Set itself, not left to Android 8 and later making clickable views focusable
        assertEquals(View.FOCUSABLE, s.viewOf("btn")!!.focusable)
    }
}
