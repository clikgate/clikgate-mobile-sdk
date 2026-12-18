package com.clikgate.messages.blocks

import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.KeyEvent
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.TextView
import com.clikgate.messages.internal.blocks.BlockView
import com.clikgate.messages.internal.layout.BlockAddOn
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.manifest.Updates
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.layout.LayoutConformanceTest
import com.clikgate.messages.testkit.Backend
import com.clikgate.messages.testkit.FeatureTest
import java.util.concurrent.atomic.AtomicReference
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowLog

/**
 * The Question and Reveal blocks in an app, from the manifest to the events: what a tap and a key do in every
 * state, what is sent and when, what the phone remembers, what a screen reader is told, and that an app without
 * the add-on is as it was.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class BlocksFlowTest : FeatureTest() {
    private val id = Backend.id(1)

    @After
    fun remove() = BlocksForTests.off()

    private fun case(name: String): JSONObject {
        val cases = LayoutConformanceTest.cases()
        for (i in 0 until cases.length()) if (cases.getJSONObject(i).getString("name") == name) return cases.getJSONObject(i)
        throw AssertionError("no case $name in the suite")
    }

    /** The suite's card with a Reveal: a cover, and under it a reward with a code; a button beside it that waits. */
    private fun reveal(animation: String = "flip"): JSONObject {
        val case = case("reveal_card_closed")
        val layout = JSONObject(case.getJSONObject("layout").toString())
        layout.getJSONObject("root").getJSONArray("children").getJSONObject(1).put("animation", animation)
        return entry(layout, case.getJSONObject("texts"))
    }

    /** The suite's three questions (up to two of four options; a rating and a short answer that may be skipped), in a card. */
    private fun question(): JSONObject {
        val case = case("question_steps_question_1")
        val layout = JSONObject(case.getJSONObject("layout").toString())
        return entry(layout, case.getJSONObject("texts"))
    }

    private fun entry(layout: JSONObject, texts: JSONObject): JSONObject =
        Backend.entry(id, "inline_card", layout, "home_top", "schema_version" to 3, "translations" to JSONObject().put("en", texts))

    private fun show(message: JSONObject, install: Boolean = true): View {
        if (install) assertTrue(ClikgateEngageBlocks.install())
        backend.publish(message)
        start()
        return awaitMessage()
    }

    private fun view(id: String): View = surface().viewOf(id) ?: throw AssertionError("no view of $id; there are: " + ids())

    private fun ids(): List<String> = (0 until surface().childCount).mapNotNull { surface().getChildAt(it).tag as? String }

    private fun tap(id: String) {
        view(id).performClick()
        idle()
    }

    private fun answers(): List<JSONObject> = eventsMade("inapp_question_answered")

    private fun remembered(key: String): Boolean {
        val out = AtomicReference<Boolean>()
        MessageThreads.onState { out.set(Messages.ledger.seen(key)) }
        await(what = "the ledger") { out.get() != null }
        return out.get()
    }

    private fun node(v: View): AccessibilityNodeInfo = v.createAccessibilityNodeInfo()

    // The manifest request

    @Test
    fun theBlocksAreDeclaredOnlyWhenTheAddOnIsInstalled() {
        // (an organisation with a message published: until then the module sleeps)
        backend.publish(Backend.entry(id, "inline_card", com.clikgate.messages.testkit.Layouts.card(), "home_top"))
        start()
        awaitMessage()
        val first = backend.calls.first { it.first.startsWith("/v1/sdk/inapp/manifest") }.second
        assertNull(first.entries.firstOrNull { it.key.equals("Clikgate-Layout-Blocks", true) })
        assertEquals("3", first.entries.first { it.key.equals("Clikgate-Layout-Schema", true) }.value)
        // Installed while the app runs: the messages are asked for again, now with the blocks
        val before = backend.manifestCalls.get()
        assertTrue(ClikgateEngageBlocks.install())
        await(what = "the manifest, asked for again") { backend.manifestCalls.get() > before }
        val again = backend.calls.last { it.first.startsWith("/v1/sdk/inapp/manifest") }.second
        assertEquals("question,reveal", again.entries.first { it.key.equals("Clikgate-Layout-Blocks", true) }.value)
        // A second call changes nothing
        assertTrue(ClikgateEngageBlocks.install())
    }

    /** The add-on installed when the app already made its 30 manifest calls of the hour: it asks for no 31st. */
    @Test
    fun installingTheAddOnAtTheHourlyManifestCapAsksForNoMore() {
        Updates.ticksForTests = { 50_000_000L }
        backend.publish(Backend.entry(id, "inline_card", com.clikgate.messages.testkit.Layouts.card(), "home_top"))
        start()
        awaitMessage()
        quiesce()
        while (backend.manifestCalls.get() < 30) {
            MessageThreads.onState { Messages.fetch() }
            quiesce()
        }
        assertEquals(30, backend.manifestCalls.get())
        assertTrue(ClikgateEngageBlocks.install())
        quiesce()
        Thread.sleep(300)
        quiesce()
        assertEquals("held back by the cap like any other", 30, backend.manifestCalls.get())
    }

    /** The add-on installed while the manifest waits after a failure: the wait goes on, no call is made. */
    @Test
    fun installingTheAddOnWhileTheManifestWaitsAfterAFailureAsksForNothing() {
        Updates.ticksForTests = { 50_000_000L }
        backend.publish(Backend.entry(id, "inline_card", com.clikgate.messages.testkit.Layouts.card(), "home_top"))
        start()
        awaitMessage()
        quiesce()
        // The next manifest can't be read: it failed, and its retry waits a minute
        backend.manifest.put("schema_version", 2)
        val before = backend.manifestCalls.get()
        MessageThreads.onState { Messages.fetch() }
        await(what = "the failing manifest") { backend.manifestCalls.get() > before }
        quiesce()
        val calls = backend.manifestCalls.get()
        assertTrue(ClikgateEngageBlocks.install())
        quiesce()
        Thread.sleep(300)
        quiesce()
        assertEquals("the manifest's wait after a failure holds", calls, backend.manifestCalls.get())
    }

    @Test
    fun withoutTheAddOnAMessageWithABlockIsNotShownAndTheBlockIsNamed() {
        backend.publish(reveal())
        start()
        await(what = "the report") { eventsMade("inapp_render_skipped").isNotEmpty() }
        val report = eventsMade("inapp_render_skipped").single()
        assertEquals("block_not_drawn", report.getString("reason"))
        assertEquals("reveal", report.optString("detail"))
        assertEquals(0, place.childCount)
        assertNull(BlockAddOn.installed)
    }

    // A Question

    @Test
    fun aQuestionIsAnsweredStepByStepAndNothingIsSentBeforeTheFinalSubmit() {
        backend.tamper = { it.put("grant", JSONObject().put("id", "fgr_0000000000000000000000001").put("ends_at", "2027-06-01T00:00:00Z")) }
        show(question())
        // Step 1: up to two of four. Next waits for an answer
        assertFalse(view("poll\$submit").isEnabled)
        assertEquals(0.4f, view("poll\$submit").alpha, 0.001f)
        tap("poll\$o\$cards")
        assertTrue(view("poll\$submit").isEnabled)
        tap("poll\$o\$savings")
        // With two chosen the others wait, and a tap on one changes nothing
        assertFalse(view("poll\$o\$bills").isEnabled)
        tap("poll\$o\$bills")
        // One is taken back and another chosen
        tap("poll\$o\$cards")
        tap("poll\$o\$loans")
        tap("poll\$submit")
        pass(300)
        assertEquals(0, answers().size)
        // Step 2: a rating, which may be skipped
        assertNull(surface().viewOf("poll\$o\$cards"))
        assertNotNull(surface().viewOf("poll\$skip"))
        tap("poll\$r\$4")
        tap("poll\$submit")
        pass(300)
        assertEquals(0, answers().size)
        // Step 3: a short answer; a line break becomes a space, and no more than the limit gets in
        val field = view("poll\$field") as TextView
        field.setText("More\ncards " + "x".repeat(200))
        assertEquals(140, field.text.length)
        assertFalse(field.text.contains('\n'))
        field.setText("  Faster transfers, please  ")
        tap("poll\$submit")
        await(what = "the three answers") { answers().size == 3 }
        val sent = answers()
        assertEquals(listOf("add", "rate", "why"), sent.map { it.getString("question_id") })
        assertEquals(JSONArray(listOf("savings", "loans")).toString(), sent[0].getJSONArray("option_ids").toString())
        assertEquals(4, sent[1].getInt("rating"))
        assertEquals("Faster transfers, please", sent[2].getString("text"))
        for (e in sent) {
            assertEquals("fgr_0000000000000000000000001", e.getString("grant_id"))
            assertEquals(id, e.getString("message_id"))
        }
        // The thank-you, with its button
        pass(300)
        assertNotNull(surface().viewOf("thanks_title"))
        assertNotNull(surface().viewOf("more"))
        assertNull(surface().viewOf("poll\$submit"))
        // Asked once: the phone remembers the grant's question as answered, and nothing of the answers
        assertTrue(remembered(AddOn.ANSWERED_KEY + id + "fgr_0000000000000000000000001"))
    }

    @Test
    fun aSkippedQuestionIsSentAsSkippedAndARequiredOneCannotBeSkipped() {
        show(question())
        // The first question is required: no Skip
        assertNull(surface().viewOf("poll\$skip"))
        tap("poll\$submit")
        assertNotNull("Next without an answer does nothing", surface().viewOf("poll\$o\$cards"))
        tap("poll\$o\$bills")
        tap("poll\$submit")
        pass(300)
        tap("poll\$r\$2")
        tap("poll\$skip")
        pass(300)
        tap("poll\$skip")
        await(what = "the three answers") { answers().size == 3 }
        val sent = answers()
        assertEquals("[\"bills\"]", sent[0].getJSONArray("option_ids").toString())
        assertTrue(sent[1].getBoolean("skipped"))
        assertFalse(sent[1].has("rating"))
        assertTrue(sent[2].getBoolean("skipped"))
        assertFalse(sent[0].has("grant_id"))
        assertTrue(remembered(AddOn.ANSWERED_KEY + id))
    }

    @Test
    fun whatIsTypedIsNeverLoggedOrKeptAndAQuestionAnsweredIsNotAskedAgain() {
        ShadowLog.clear()
        show(question())
        tap("poll\$o\$cards")
        tap("poll\$submit")
        pass(300)
        tap("poll\$skip")
        pass(300)
        (view("poll\$field") as TextView).setText("zebra crossing 0803")
        tap("poll\$submit")
        await(what = "the answers") { events("inapp_question_answered").size == 3 }
        assertTrue(ShadowLog.getLogs().none { it.msg?.contains("zebra") == true || it.msg?.contains("0803") == true })
        // On the phone the answer is nowhere once it is sent: not in the module's files, not in its settings
        quiesce()
        val kept = StringBuilder()
        app.filesDir.parentFile!!.walkTopDown().filter { it.isFile }.forEach { kept.append(String(it.readBytes(), Charsets.ISO_8859_1)) }
        assertFalse(kept.contains("zebra"))
        // The app is opened again: the question was answered, so the message isn't shown
        closeApp()
        assertTrue(ClikgateEngageBlocks.install())
        start()
        await(what = "the manifest") { backend.manifestCalls.get() > 1 }
        pass(500)
        quiesce()
        assertEquals(0, place.childCount)
    }

    @Test
    fun theKeyboardAnswersAQuestion() {
        show(question())
        // Space on an option chooses it; Enter is Next
        val option = view("poll\$o\$savings")
        assertTrue(option.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_SPACE)))
        idle()
        assertTrue(option.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER)))
        idle()
        pass(300)
        // A rating is one stop: the arrows move it, a digit sets it, Home and End go to its ends
        val cell = view("poll\$r\$1")
        assertTrue(cell.isFocusable)
        assertFalse(view("poll\$r\$3").isFocusable)
        assertTrue(cell.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DPAD_RIGHT)))
        assertTrue(cell.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DPAD_RIGHT)))
        assertTrue(view("poll\$r\$2").isFocusable)
        assertTrue(cell.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_MOVE_END)))
        assertTrue(cell.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DPAD_LEFT)))
        assertTrue(cell.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER)))
        idle()
        pass(300)
        // In the field Enter submits (the keyboard's own key does the same) and never adds a line
        val field = view("poll\$field") as TextView
        field.setText("Fine")
        field.onEditorAction(android.view.inputmethod.EditorInfo.IME_ACTION_DONE)
        await(what = "the answers") { answers().size == 3 }
        val sent = answers()
        assertEquals("[\"savings\"]", sent[0].getJSONArray("option_ids").toString())
        assertEquals(4, sent[1].getInt("rating"))
        assertEquals("Fine", sent[2].getString("text"))
    }

    @Test
    fun aScreenReaderIsToldWhatAQuestionIs() {
        show(question())
        // The question by its words, with its step and what it asks for
        val words = view("poll\$text").contentDescription.toString()
        assertTrue(words, words.startsWith("Question 1 of 3, What should we add next?"))
        assertTrue(words, words.contains("Required") && words.contains("Choose up to 2"))
        // An option is one thing to read: a check box here, with its place among the others, and whether it is chosen
        val option = view("poll\$o\$cards")
        assertEquals("Virtual cards, 1 of 4", option.contentDescription.toString())
        assertEquals("android.widget.CheckBox", node(option).className.toString())
        assertFalse(node(option).isChecked)
        tap("poll\$o\$cards")
        assertTrue(node(option).isChecked)
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO, view("poll\$o\$cards\$label").importantForAccessibility)
        tap("poll\$submit")
        pass(300)
        // A rating is a slider from 1 to 5 that says its value
        val rating = view("poll\$rating")
        val info = node(rating)
        assertEquals("android.widget.SeekBar", info.className.toString())
        assertEquals("How was your experience?", info.contentDescription.toString())
        assertTrue(rating.performAccessibilityAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD, null))
        assertTrue(rating.performAccessibilityAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD, null))
        assertEquals("How was your experience?, 2 of 5", node(rating).contentDescription.toString())
        assertEquals(2f, node(rating).rangeInfo.current, 0f)
        tap("poll\$submit")
        pass(300)
        // The field is a text field named by its question, its placeholder and its limit
        val field = view("poll\$field")
        assertEquals("android.widget.EditText", field.accessibilityClassName.toString())
        assertEquals("Anything we should change?, Tell us in a few words, 140 characters at most", node(field).hintText.toString())
    }

    // A Reveal

    @Test
    fun aRevealOpensOnceTellsOnceAndIsRememberedAndItsCodeIsCopied() {
        show(reveal())
        // Closed: the cover is one thing to tap, named by its label; the button beside it waits
        val cover = view("gift")
        assertEquals("Reveal your reward", cover.contentDescription.toString())
        assertFalse(view("shop").isEnabled)
        assertEquals(0.4f, view("shop").alpha, 0.001f)
        assertEquals(0, eventsMade("inapp_reveal").size)
        tap("gift")
        // Animations are off on this phone: one fade of 200 ms, and then the button can be used
        assertFalse(view("shop").isEnabled)
        pass(250)
        assertNull(surface().viewOf("cover_text"))
        assertEquals(View.VISIBLE, view("reward_title").visibility)
        assertTrue(view("shop").isEnabled)
        pass(250)
        assertEquals(1f, view("shop").alpha, 0.001f)
        await(what = "the reveal") { eventsMade("inapp_reveal").size == 1 }
        assertTrue(remembered(AddOn.REVEALED_KEY + id))
        // The code: its words go to the clipboard, its control says "Copied" for two seconds, the event is sent once
        tap("code")
        val clip = (app.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).primaryClip!!
        assertEquals("THANKS10", clip.getItemAt(0).text.toString())
        assertEquals("Copied", word(view("code\$copy")))
        tap("code")
        pass(2100)
        assertEquals("Copy", word(view("code\$copy")))
        await(what = "the copy") { eventsMade("inapp_code_copied").isNotEmpty() }
        pass(100)
        val copied = eventsMade("inapp_code_copied").single()
        assertEquals("code", copied.getString("block_id"))
        await(what = "the events to be sent") { events("inapp_reveal").size == 1 && events("inapp_code_copied").size == 1 }
        // Opened again, the message is revealed from the start, and no second reveal is told
        closeApp()
        assertTrue(ClikgateEngageBlocks.install())
        start()
        awaitMessage()
        assertNotNull(surface().viewOf("reward_title"))
        assertNull(surface().viewOf("cover_text"))
        assertTrue(view("shop").isEnabled)
        pass(500)
        quiesce()
        assertEquals(1, eventsMade("inapp_reveal").size)
        assertEquals(1, eventsMade("inapp_code_copied").size)
    }

    private fun word(v: View): String = ((v as BlockView).placed.payload as com.clikgate.messages.internal.blocks.Words).lines.joinToString(" ")

    @Test
    fun theFlipEndsOnTimeAndNoFrameOfItIsSlow() = animation("flip", 600)

    @Test
    fun theOpeningEndsOnTimeAndNoFrameOfItIsSlow() = animation("open", 800)

    @Test
    fun theShineEndsOnTimeAndNoFrameOfItIsSlow() = animation("shine", 1000)

    @Test
    fun theBurstEndsOnTimeAndNoFrameOfItIsSlow() = animation("burst", 1000)

    /** L96: an animation from the tap to its end, every frame of it drawn as a low-end phone's screen would have it. */
    private fun animation(animation: String, length: Long) {
        show(reveal(animation))
        animations(true)
        val surface = surface()
        // 720 pixels wide, drawn without the graphics chip
        val zoom = 720f / maxOf(surface.width, 1)
        val bitmap = Bitmap.createBitmap(720, maxOf((surface.height * zoom).toInt(), 1), Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.scale(zoom, zoom)
        // (the closed message has been on screen, and drawn, before it is tapped)
        surface.draw(canvas)
        var worstAt = "the tap"
        var t = System.nanoTime()
        view("gift").performClick()
        var worst = System.nanoTime() - t
        val over = surface.getChildAt(surface.childCount - 1)
        assertNull("the animation's own view", over.tag)
        assertEquals(View.INVISIBLE, view("reward_title").visibility)
        // (drawing a frame asks for the next one, which moves this machine's clock on by itself)
        val from = android.os.SystemClock.uptimeMillis() - 0L
        var at = 0L
        var frames = 0
        while (at + 40 < length) {
            advance(16)
            assertFalse("$animation at $at ms: the buttons still wait", view("shop").isEnabled)
            // Each frame twice, the quicker one counted: the work of the frame, not this machine's other work
            t = System.nanoTime()
            surface.draw(canvas)
            var took = System.nanoTime() - t
            t = System.nanoTime()
            surface.draw(canvas)
            took = minOf(took, System.nanoTime() - t)
            frames++
            if (took > worst) {
                worst = took
                worstAt = "at $at ms"
            }
            at = android.os.SystemClock.uptimeMillis() - from
        }
        assertTrue("$animation: $frames frames drawn", frames >= 10)
        advance(maxOf(1, length - at + 1))
        assertEquals("$animation: the reward", View.VISIBLE, view("reward_title").visibility)
        assertTrue("$animation: the button", view("shop").isEnabled)
        // Confetti is over 1,500 ms after the tap at the latest, and nothing of the animation is left
        advance(1500 - length + 50)
        idle()
        assertTrue("$animation: its view is gone", (0 until surface.childCount).all { surface.getChildAt(it).tag != null })
        animations(false)
        val ms = worst / 1_000_000.0
        println("BLOCK FRAMES: $animation, slowest frame ${String.format(java.util.Locale.ROOT, "%.2f", ms)} ms here ($worstAt); at $LOW_END times slower ${String.format(java.util.Locale.ROOT, "%.1f", ms * LOW_END)} ms")
        assertTrue("$animation: slowest frame $ms ms ($worstAt): over 100 ms on a low-end phone", ms * LOW_END < 100.0)
    }

    @Test
    fun aQuestionsStepChangeIsNotSlow() {
        show(question())
        val surface = surface()
        val bitmap = Bitmap.createBitmap(maxOf(surface.width, 720), maxOf(surface.height, 1), Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        tap("poll\$o\$cards")
        // The SDK's own work on this thread (its CPU time, not the wall clock): a CI runner that runs other threads,
        // or stops them all for a collection, in the middle of a frame doesn't count as the frame
        var t = workNanos()
        view("poll\$submit").performClick()
        var worst = workNanos() - t
        var worstAt = "the tap"
        var at = 0L
        while (at < 200) {
            advance(16)
            at += 16
            // Each frame twice, the quicker one counted: the work of the frame, not this machine's other work
            t = workNanos()
            surface.draw(canvas)
            var took = workNanos() - t
            t = workNanos()
            surface.draw(canvas)
            took = minOf(took, workNanos() - t)
            if (took > worst) {
                worst = took
                worstAt = "at $at ms"
            }
        }
        val ms = worst / 1_000_000.0
        println("BLOCK FRAMES: slowest frame of a step ${String.format(java.util.Locale.ROOT, "%.2f", ms)} ms here ($worstAt); at $LOW_END times slower ${String.format(java.util.Locale.ROOT, "%.1f", ms * LOW_END)} ms")
        assertTrue("slowest frame $ms ms: over 100 ms on a low-end phone", ms * LOW_END < 100.0)
    }

    /** This thread's CPU time, in nanoseconds (the wall clock where the JVM can't tell). */
    private fun workNanos(): Long = CPU_TIME?.invoke(THREADS) as Long? ?: System.nanoTime()

    private companion object {
        /** How much slower than this machine a low-end phone's main thread is taken to be. */
        const val LOW_END = 8

        // By name: Android's own class library, which the tests compile against, has no java.lang.management
        private val THREADS_TYPE = Class.forName("java.lang.management.ThreadMXBean")
        val THREADS: Any = Class.forName("java.lang.management.ManagementFactory").getMethod("getThreadMXBean").invoke(null)!!
        val CPU_TIME: java.lang.reflect.Method? = THREADS_TYPE.getMethod("getCurrentThreadCpuTime")
            .takeIf { THREADS_TYPE.getMethod("isCurrentThreadCpuTimeSupported").invoke(THREADS) == true }
    }
}
