package com.clikgate.messages.features

import android.app.Activity
import android.content.Context
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import androidx.core.view.ViewCompat
import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.blocks.Chrome
import com.clikgate.messages.internal.carousel.CarouselSlide
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.runtime.ActionPerformer
import com.clikgate.messages.internal.runtime.ActionSource
import com.clikgate.messages.internal.runtime.PreviewRenderer
import com.clikgate.messages.internal.runtime.PreviewResult
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.theme.AppTheme
import com.clikgate.messages.internal.theme.Styles
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.internal.view.Mounter
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.image
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.TestComponents
import com.clikgate.messages.testkit.TestStyles
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

/**
 * What a screen reader gets from a message: a message that opens with a tap is one control, named by its words,
 * that can be opened, and its buttons stay controls of their own; a carousel says which slide is in front and
 * offers the next and the previous one whatever its indicator is, also with none.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class ScreenReaderTest : MessageTest() {
    private val theme = AppTheme()
    private var result: PreviewResult? = null
    private val taps = ArrayList<String>()
    private var controller: ActivityController<Activity>? = null
    private val said = ArrayList<String>()

    private val manager: AccessibilityManager get() = app.getSystemService(Context.ACCESSIBILITY_SERVICE) as AccessibilityManager

    @After
    fun close() {
        result?.session?.close()
        shadowOf(manager).setTouchExplorationEnabled(false)
        shadowOf(manager).setEnabled(false)
        try {
            controller?.pause()?.stop()?.destroy()
        } catch (_: Throwable) {
        }
    }

    /** [content] drawn with the real block components and styles; a tap says which block it came from. */
    private fun render(content: JSONObject, images: Boolean = false): MessageSurfaceView {
        val components = BlockComponents()
        Blocks.registerInto(components)
        val performer = object : ActionPerformer {
            override fun perform(action: SafeAction, source: ActionSource): Boolean {
                taps.add(source.block?.block?.id ?: "the whole message")
                return false
            }
        }
        val pictures = if (images) mapOf(Layouts.ASSET to Rig.image(app, 400, 200)) else emptyMap()
        val r = PreviewRenderer.render(
            app, Rig.input(content, images = pictures), LayoutEngine(components, Styles { theme }), Mounter(components),
            ImageMemory(64L * 1024 * 1024, false), performer,
        )
        result = r
        val surface = r.frames[0].second
        // On a screen, as a screen reader finds it
        val c = Robolectric.buildActivity(Activity::class.java)
        controller = c
        val holder = FrameLayout(c.get())
        c.get().setContentView(holder)
        c.setup()
        holder.addView(surface, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        idle()
        return surface
    }

    private fun actions(v: View): List<Int> = v.createAccessibilityNodeInfo().actionList.map { it.id }

    @Test
    fun aMessageThatOpensWithATapIsOneButtonNamedByItsWordsAndItsButtonsStayTheirOwn() {
        val content = message(container("root", heading(), image(), text(), button()), "custom").put("tap_action", obj("type" to "close"))
        val s = render(content, images = true)
        val whole = s.viewOf("root")!!
        assertEquals("its words, in reading order", "Fund your wallet, A wallet, Add money in a minute.", whole.contentDescription)
        assertEquals("read as a button", "android.widget.Button", whole.accessibilityClassName)
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, whole.importantForAccessibility)
        val info = whole.createAccessibilityNodeInfo()
        assertTrue("clickable (the message's own failure, if any: ${result?.session?.failure})", info.isClickable)
        assertTrue("it can be opened", AccessibilityNodeInfo.ACTION_CLICK in actions(whole))
        // Its words are read once, as the message's
        for (id in listOf("h", "img", "b")) assertEquals(id, View.IMPORTANT_FOR_ACCESSIBILITY_NO, s.viewOf(id)!!.importantForAccessibility)
        // The button is a control of its own, beside the message (never inside it)
        val button = s.viewOf("btn")!!
        assertTrue(button.parent === whole.parent)
        assertEquals("Fund now", button.contentDescription)
        assertEquals("android.widget.Button", button.accessibilityClassName)
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, button.importantForAccessibility)
        assertTrue(AccessibilityNodeInfo.ACTION_CLICK in actions(button))
        // Opening it from a screen reader does what a tap does
        assertTrue(whole.performAccessibilityAction(AccessibilityNodeInfo.ACTION_CLICK, null))
        assertTrue(button.performAccessibilityAction(AccessibilityNodeInfo.ACTION_CLICK, null))
        assertEquals(listOf("the whole message", "btn"), taps)
    }

    @Test
    fun aMessageWithoutATapIsReadPartByPart() {
        val s = render(message(container("root", heading(), text(), button(), style = obj("background" to "#FFFFFF"))))
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO, s.viewOf("root")!!.importantForAccessibility)
        assertFalse(s.viewOf("root")!!.hasOnClickListeners())
        assertNull(s.viewOf("root")!!.contentDescription)
        assertTrue(ViewCompat.isAccessibilityHeading(s.viewOf("h")!!))
        assertEquals("Add money in a minute.", s.viewOf("b")!!.contentDescription)
        assertTrue(s.viewOf("b")!!.importantForAccessibility != View.IMPORTANT_FOR_ACCESSIBILITY_NO)
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, s.viewOf("btn")!!.importantForAccessibility)
    }

    @Test
    fun aMessageThatOpensWithATapAndHasOnlyAPictureIsStillAControlThatCanBeOpened() {
        val content = message(container("root", image()), "image_banner").put("tap_action", obj("type" to "close"))
        val s = render(content, images = true)
        val whole = s.viewOf("root")!!
        assertEquals("A wallet", whole.contentDescription)
        assertTrue(AccessibilityNodeInfo.ACTION_CLICK in actions(whole))
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO, s.viewOf("img")!!.importantForAccessibility)
    }

    // ------------------------------------------------------------------------------------------ carousels

    /** A carousel of [count] slides on a screen in front, with the module's own indicator or with none. */
    private fun carousel(count: Int, vararg settings: Pair<String, Any?>, indicator: Boolean): CarouselView {
        val c = Robolectric.buildActivity(Activity::class.java)
        controller = c
        val activity = c.get()
        val holder = FrameLayout(activity)
        activity.setContentView(holder)
        c.setup().windowFocusChanged(true)
        idle()
        val components = TestComponents.all()
        val plan = LayoutEngine(components, TestStyles).plan(Rig.input(Layouts.carousel(count, *settings), MessageFormat.INLINE_CAROUSEL), Deadline(10_000))
        val session = MessageSession(MessageRef("iam_c", 1))
        val view = CarouselView(activity, Mounter(components))
        view.session = session
        val slides = plan.frames.map { CarouselSlide(it, MountContext(session, it, plan.env, Layouts.TEXTS, emptyMap()) { _, _ -> }) }
        val bar = if (indicator) Chrome.indicator(activity, slides.size, plan.carousel!!, view::show) else null
        view.setSlides(slides, plan.carousel!!, plan.frames[0].widthPx, plan.heightPx, bar)
        // What the carousel asks a screen reader to say out loud
        view.accessibilityDelegate = object : View.AccessibilityDelegate() {
            override fun onRequestSendAccessibilityEvent(host: ViewGroup, child: View, event: AccessibilityEvent): Boolean {
                if (event.eventType == AccessibilityEvent.TYPE_ANNOUNCEMENT) said.add(event.text.joinToString(""))
                return super.onRequestSendAccessibilityEvent(host, child, event)
            }
        }
        holder.addView(view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        idle()
        return view
    }

    private fun row(view: CarouselView): ViewGroup = view.getChildAt(0) as ViewGroup

    @Test
    fun aCarouselWithNoIndicatorSaysWhichSlideIsInFrontAndOffersTheNextAndThePrevious() {
        animations(false)
        shadowOf(manager).setEnabled(true)
        val view = carousel(4, "movement" to "swipe", "indicator" to "none", indicator = false)
        assertNull("nothing is drawn under the slides", view.findViewWithTag<View>("\$indicator"))
        val r = row(view)
        val info = r.createAccessibilityNodeInfo()
        assertEquals("androidx.viewpager.widget.ViewPager", info.className.toString())
        assertEquals(4, info.collectionInfo.columnCount)
        assertTrue("next is offered", AccessibilityNodeInfo.ACTION_SCROLL_FORWARD in actions(r))
        assertTrue(r.performAccessibilityAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD, null))
        idle()
        assertEquals(1, view.currentIndex)
        assertEquals(listOf("Slide 2 of 4"), said)
        assertTrue("and now previous too", AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD in actions(r))
        assertTrue(r.performAccessibilityAction(AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD, null))
        idle()
        assertEquals(0, view.currentIndex)
        assertEquals(listOf("Slide 2 of 4", "Slide 1 of 4"), said)
    }

    @Test
    fun aCarouselWithAnIndicatorHasItSayTheSlideOnceAndBothOfferTheNextAndThePrevious() {
        animations(false)
        shadowOf(manager).setEnabled(true)
        val view = carousel(4, "movement" to "swipe", "indicator" to "dots", indicator = true)
        val bar = view.findViewWithTag<View>("\$indicator")!!
        assertEquals("Slide 1 of 4", bar.contentDescription)
        assertEquals(View.ACCESSIBILITY_LIVE_REGION_POLITE, bar.accessibilityLiveRegion)
        assertTrue(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD in actions(bar))
        assertTrue(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD in actions(row(view)))
        assertTrue(row(view).performAccessibilityAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD, null))
        idle()
        assertEquals("Slide 2 of 4", bar.contentDescription)
        assertTrue("said by the indicator alone, not twice", said.isEmpty())
        assertTrue(bar.performAccessibilityAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD, null))
        idle()
        assertEquals(2, view.currentIndex)
        assertEquals("Slide 3 of 4", bar.contentDescription)
    }

    @Test
    fun aCarouselWithNoIndicatorStaysStillUnderTalkBackAndIsMovedByItsActions() {
        animations(false)
        val still = carousel(3, "interval_seconds" to 3, "indicator" to "none", indicator = false)
        assertFalse("animations off: it doesn't move by itself", still.autoSwiping)
        animations(true)
        val view = carousel(3, "interval_seconds" to 3, "indicator" to "none", indicator = false)
        assertTrue(view.autoSwiping)
        shadowOf(manager).setEnabled(true)
        shadowOf(manager).setTouchExplorationEnabled(true)
        idle()
        assertFalse("TalkBack on: it doesn't move by itself", view.autoSwiping)
        advance(20_000)
        assertEquals(0, view.currentIndex)
        animations(false)
        assertTrue(row(view).performAccessibilityAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD, null))
        idle()
        assertEquals(1, view.currentIndex)
        assertEquals("Slide 2 of 3", said.lastOrNull())
    }
}
