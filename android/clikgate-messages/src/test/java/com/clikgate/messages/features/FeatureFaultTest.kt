package com.clikgate.messages.features

import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.KeyEvent
import android.view.View
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FakeCore
import com.clikgate.messages.testkit.FaultHarness
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.block
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.image
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import java.util.concurrent.CopyOnWriteArrayList
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Fault injection through the whole module: every guarded step that a real message goes through, from the manifest
 * to the block components, the formats' controls, the events and the actions, is broken in turn (an exception, an
 * out-of-memory error, a stack overflow). Nothing may escape, nothing may stay half-shown, and the host may never
 * be left stuck.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class FeatureFaultTest : FeatureTest() {
    private val harness = FaultHarness()
    private var sheetShown = false
    private val escaped = CopyOnWriteArrayList<Throwable>()

    private val everyBlock = message(
        container(
            "root",
            block("badge", "bd", "text" to "button"), heading(), text(), image(),
            container("row", block("icon", "ic", "name" to "gift"), block("divider", "dv"), block("spacer", "sp"), direction = "horizontal"),
            block("countdown", "cd", "to" to "2099-01-01T00:00:00Z", "label" to "body"),
            block("progress", "pg", "goal_keys" to arr("a", "b"), "label" to "body"),
            button(action = obj("type" to "custom", "key" to "open_kyc")),
            style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF", "shadow" to obj("y" to 2, "blur" to 6)),
        ),
    )

    private fun begin() {
        closeScreen()
        resetModule()
        Messages.resetForTests()
        Messages.wireForTests = true
        org.robolectric.shadows.ShadowStatFs.registerStats(app.cacheDir, 100_000, 100_000, 100_000)
        ClikgateMessages.registerAction("open_kyc") { }
    }

    /** The app starts: whatever breaks on the way, the flow goes on (a broken step may keep the message away). */
    private fun launch() {
        core = FakeCore(feature = true, apiBaseUrl = backend.url)
        MessagesRuntime.core = core
        animations(false)
        screen()
        ClikgateMessages.setSigningKeys(com.clikgate.messages.testkit.TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        quiesce(20_000)
        settle(300)
        quiesce(20_000)
    }

    private fun draw() {
        val c = content()
        val bitmap = Bitmap.createBitmap(maxOf(1, c.width), maxOf(1, c.height), Bitmap.Config.ARGB_8888)
        c.draw(Canvas(bitmap))
        bitmap.recycle()
    }

    private fun overlay(): OverlayFrameView? = content().let { c -> (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<OverlayFrameView>().lastOrNull() }

    private fun inlineFlow() {
        backend.publish(entry(id(1), "inline_card", everyBlock, "home_top", "assets" to arr(backend.image(Layouts.ASSET, 300, 150))))
        launch()
        draw()
        (place.getChildAt(0) as? MessageSurfaceView)?.viewOf("btn")?.performClick()
        pass(1_200)
        quiesce(20_000)
        draw()
    }

    private fun overlayFlow() {
        backend.publish(entry(id(2), "bottom_sheet", Layouts.card("match_app"), null, "trigger" to obj("type" to "app_open")))
        launch()
        draw()
        sheetShown = overlay() != null
        overlay()?.let {
            it.findViewWithTag<View>("\$close")?.performClick()
            it.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_BACK))
        }
        quiesce(20_000)
        draw()
    }

    private fun carouselFlow() {
        backend.publish(entry(id(3), "inline_carousel", Layouts.carousel(3, "indicator" to "pill"), "home_top"))
        launch()
        draw()
        (place.getChildAt(0) as? CarouselView)?.let { c ->
            c.next()
            idle()
            (0 until c.childCount).map { c.getChildAt(it) }.lastOrNull()?.performAccessibilityAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_SCROLL_FORWARD, null)
        }
        quiesce(20_000)
        draw()
    }

    private fun assertWhole(what: String) {
        assertTrue("$what: an error escaped: ${escaped.firstOrNull()}", escaped.isEmpty())
        // A message that failed inside a pass over the screen is dead at once and leaves on the main thread's next turn
        idle()
        assertEquals("$what: the guard's nesting count", 0, Guard.depth)
        if (place.childCount == 0) {
            assertEquals("$what: an empty place is gone", View.GONE, place.visibility)
        } else {
            assertTrue("$what: a message on screen has a live session", Safety.liveSessions().isNotEmpty() || place.getChildAt(0) is CarouselView)
        }
        if (overlay() == null) {
            assertFalse("$what: the host isn't stuck", MessagesRuntime.attached && MessagesRuntime.active && MessagesRuntime.overlayShowing && Safety.liveSessions().none { it.ref.placeKey == null })
        }
    }

    private fun exhaust(name: String, flow: () -> Unit, shown: () -> Boolean) {
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { _, e -> escaped.add(e) }
        try {
            begin()
            harness.record(flow)
            assertTrue("$name: the flow shows its message when nothing is broken", shown())
            val faults = harness.faults(perSite = 2)
            assertTrue("$name: the flow goes through guarded steps", faults.size >= 8)
            for (fault in faults) {
                begin()
                harness.inject(fault, flow)
                assertWhole("$name, $fault")
                // The same flow works again in a new launch
            }
            begin()
            flow()
            assertTrue("$name: works again after every fault", shown())
        } finally {
            Thread.setDefaultUncaughtExceptionHandler(previous)
            MessageThreads.resetForTests()
        }
    }

    @Test
    fun anInlineMessageWithEveryBlockSurvivesAFaultInEveryStep() {
        exhaust("inline", ::inlineFlow) { events("inapp_tap").isNotEmpty() || place.childCount == 1 }
    }

    @Test
    fun aBottomSheetWithItsControlsSurvivesAFaultInEveryStep() {
        exhaust("sheet", ::overlayFlow) { sheetShown && overlay() == null }
    }

    @Test
    fun aCarouselWithItsIndicatorSurvivesAFaultInEveryStep() {
        exhaust("carousel", ::carouselFlow) { place.getChildAt(0) is CarouselView }
    }
}
