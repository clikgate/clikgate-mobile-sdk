package com.clikgate.messages.place

import android.app.Activity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.runtime.DisplayListener
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.testkit.FakeSource
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.block
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.TestHooks
import java.util.concurrent.CopyOnWriteArrayList
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

/** A screen 360 dp wide at two pixels per dp: a place across it is 720 pixels wide. */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class PlaceTest : MessageTest() {
    private val source = FakeSource()
    private lateinit var controller: ActivityController<Activity>
    private lateinit var column: LinearLayout
    private lateinit var place: ClikgatePlaceView
    private lateinit var footer: View
    private val padded = message(
        container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")),
    )

    /** A screen with a 100 px header, the place (with a margin above it, as apps like to add) and a footer. */
    private fun screen(key: String? = "home_top", topMargin: Int = 24): Activity {
        controller = Robolectric.buildActivity(Activity::class.java)
        val activity = controller.get()
        column = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        column.addView(View(activity), LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 100))
        place = ClikgatePlaceView(activity)
        place.placeKey = key
        column.addView(place, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { this.topMargin = topMargin })
        footer = View(activity)
        column.addView(footer, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 50))
        activity.setContentView(column)
        controller.setup()
        idle()
        return activity
    }

    private fun active(): FakeSource {
        startModule()
        MessagesRuntime.source = source
        return source
    }

    @Test
    fun withTheModuleOffAPlaceIsGoneAndCostsNothing() {
        startModule(feature = false)
        MessagesRuntime.source = source
        screen()
        settle()
        assertEquals(View.GONE, place.visibility)
        assertEquals(0, place.height)
        assertEquals("no gap: the footer sits right under the header", 100, footer.top)
        assertEquals(0, source.calls.get())
        // Nothing but the one look for a saved pairing, which no place has a part in
        assertTrue("threads: ${MessageThreads.threadsStarted}", MessageThreads.threadsStarted <= 1)
    }

    @Test
    fun anEmptyPlaceTakesNoSpaceNotEvenItsMargin() {
        active()
        screen()
        await(what = "the place to ask what it shows") { source.calls.get() > 0 }
        settle()
        assertEquals(View.GONE, place.visibility)
        assertEquals(100, footer.top)
        assertEquals(0, place.childCount)
    }

    @Test
    fun aPlaceFindsItsWidthWithoutEverBeingThere() {
        val widths = java.util.concurrent.CopyOnWriteArrayList<Int>()
        active().answer = { _, width ->
            widths.add(width)
            null
        }
        screen(key = null)
        // Every layout of the footer while the place wakes up, asks what it shows and gets a message
        val footerTops = ArrayList<Int>()
        footer.addOnLayoutChangeListener { _, _, top, _, _, _, _, _, _ -> footerTops.add(top) }
        val whenEmpty = ArrayList<Int>()
        place.addOnLayoutChangeListener { _, _, top, _, bottom, _, _, _, _ -> if (place.childCount == 0) whenEmpty.add(bottom - top) }
        place.placeKey = "home_top"
        await(what = "the place to ask what it shows") { source.calls.get() > 0 }
        settle()
        assertEquals(View.GONE, place.visibility)
        assertTrue("an empty place never took part in a layout, so its margin never showed: $whenEmpty", whenEmpty.isEmpty())
        assertTrue("what is below never moved: $footerTops", footerTops.all { it == 100 })
        assertEquals("it asked with the width it will have: the screen's 720 pixels", 720, widths.last())
        // With a message, it goes from gone straight to its height: never there with only its margin
        animations(false)
        source.show(padded)
        MessagesRuntime.invalidate()
        await(what = "the message") { place.childCount == 1 && place.height == 281 }
        idle()
        assertEquals(100 + 24 + 281, footer.top)
        assertTrue("never the margin alone: $footerTops", footerTops.none { it == 124 })
    }

    @Test
    fun aPlaceWhoseParentGivesItNoWidthIsGoneAgainAfterOnePass() {
        active().show(padded)
        controller = Robolectric.buildActivity(Activity::class.java)
        val activity = controller.get()
        // A row that scrolls sideways measures what is in it with no width at all
        val sideways = android.widget.HorizontalScrollView(activity)
        place = ClikgatePlaceView(activity)
        place.placeKey = "home_top"
        sideways.addView(place, ViewGroup.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        activity.setContentView(sideways)
        controller.setup()
        quiesce()
        assertEquals("not left there with no height for ever", View.GONE, place.visibility)
        assertEquals(0, place.childCount)
    }

    @Test
    fun aMessageOpensThePlaceToItsFinalHeightInOneGo() {
        active().show(padded)
        animations(false)
        screen()
        await(what = "the message") { place.childCount == 1 }
        idle()
        assertEquals(View.VISIBLE, place.visibility)
        assertEquals(720, place.width)
        assertEquals(281, place.height)
        assertEquals(100 + 24 + 281, footer.top)
        val surface = place.getChildAt(0) as MessageSurfaceView
        assertEquals(listOf(0, 0, 720, 281), listOf(surface.left, surface.top, surface.right, surface.bottom))
        // The main thread never measured a block: everything was worked out off it
        assertEquals(0, TestHooks.measuredOnMain.get())
        // Asking again for the same message changes nothing: no rebuild, no flicker
        val built = TestHooks.created.get()
        MessagesRuntime.invalidate()
        settle()
        assertEquals(built, TestHooks.created.get())
        assertTrue(place.getChildAt(0) === surface)
    }

    @Test
    fun withAnimationsOnThePlaceGrowsSmoothlyAndTheMessageNeverCoversWhatIsBelow() {
        active()
        screen()
        await(what = "the place to ask what it shows") { source.calls.get() > 0 }
        settle()
        // Every frame the place is laid out in while a message comes in
        val heights = ArrayList<Int>()
        val clipped = ArrayList<Boolean>()
        place.addOnLayoutChangeListener { _, _, top, _, bottom, _, _, _, _ ->
            heights.add(bottom - top)
            val clip = place.clipBounds
            // While it grows, the message is cut at the place's edge
            clipped.add(bottom - top >= 281 || (clip != null && clip.bottom <= bottom - top))
        }
        val footerTops = ArrayList<Int>()
        footer.addOnLayoutChangeListener { _, _, top, _, _, _, _, _, _ -> footerTops.add(top) }
        source.show(padded)
        MessagesRuntime.invalidate()
        await(what = "the message") { place.childCount == 1 && place.height == 281 }
        assertEquals("it only ever grows", heights.sorted(), heights)
        assertEquals(281, heights.last())
        assertTrue("it moved in steps, not in one jump: $heights", heights.toSet().size > 5)
        assertTrue("the message was never visible beyond the place: $heights", clipped.all { it })
        assertNull(place.clipBounds)
        assertEquals("what is below moves down with it, never jumps back", footerTops.sorted(), footerTops)
        assertEquals(100 + 24 + 281, footer.top)
        // And closing again goes the same way down
        heights.clear()
        source.answer = { _, _ -> null }
        MessagesRuntime.invalidate()
        await(what = "the place to close") { place.visibility == View.GONE }
        assertEquals(heights.sortedDescending(), heights)
        assertEquals(100, footer.top)
    }

    @Test
    fun whenTheMessageChangesOrEndsThePlaceFollows() {
        val events = CopyOnWriteArrayList<String>()
        active().show(padded)
        MessagesRuntime.display = object : DisplayListener {
            override fun onShown(ref: MessageRef, showId: Long, view: View) { events.add("shown:${ref.messageId}:${ref.placeKey}") }
            override fun onHidden(ref: MessageRef, showId: Long, reason: String) { events.add("hidden:${ref.messageId}:$reason") }
        }
        animations(false)
        screen()
        await { place.childCount == 1 }
        val first = place.getChildAt(0)
        // Another message takes the place
        source.show(message(container("root", text())), id = "iam_01ARZ3NDEKTSV4RRFFQ69G5FAZ")
        MessagesRuntime.invalidate()
        await(what = "the new message") { place.childCount == 1 && place.getChildAt(0) !== first }
        idle()
        assertEquals(42, place.height)
        // Nothing is eligible any more
        source.answer = { _, _ -> null }
        MessagesRuntime.invalidate()
        await(what = "the place to empty") { place.childCount == 0 }
        idle()
        assertEquals(View.GONE, place.visibility)
        assertEquals(100, footer.top)
        assertEquals(
            listOf("shown:${Layouts.MESSAGE_ID}:home_top", "hidden:${Layouts.MESSAGE_ID}:gone", "shown:iam_01ARZ3NDEKTSV4RRFFQ69G5FAZ:home_top", "hidden:iam_01ARZ3NDEKTSV4RRFFQ69G5FAZ:gone"),
            events.toList(),
        )
        assertTrue(Safety.liveSessions().isEmpty())
    }

    @Test
    fun theSameMessageWithANewLookIsDrawnAgainWhereItIsAsTheSameShowing() {
        val events = CopyOnWriteArrayList<String>()
        active().show(padded)
        MessagesRuntime.display = object : DisplayListener {
            override fun onShown(ref: MessageRef, showId: Long, view: View) { events.add("shown:$showId") }
            override fun onHidden(ref: MessageRef, showId: Long, reason: String) { events.add("hidden:$showId:$reason") }
            override fun onRedrawn(ref: MessageRef, showId: Long, view: View) { events.add("redrawn:$showId:" + (view === place.getChildAt(0))) }
        }
        animations(false)
        screen()
        await { place.childCount == 1 }
        idle()
        val height = place.height
        // Whatever happens next, the place never closes or loses its height between two drawings
        val heights = CopyOnWriteArrayList<Int>()
        place.addOnLayoutChangeListener { _, _, top, _, bottom, _, _, _, _ -> heights.add(bottom - top) }
        var gone = false
        place.viewTreeObserver.addOnPreDrawListener {
            if (place.visibility != View.VISIBLE || place.childCount != 1) gone = true
            true
        }
        fun redrawn(what: String) {
            val before = place.getChildAt(0)
            MessagesRuntime.invalidate()
            await(what = what) { place.childCount == 1 && place.getChildAt(0) !== before }
            idle()
            assertNull("the old drawing is gone", before.parent)
            assertEquals(1, Safety.liveSessions().size)
        }
        // The same message in another language
        val french = Layouts.TEXTS + ("heading" to "Rechargez votre portefeuille")
        source.show(padded, texts = french)
        redrawn("the French words")
        // ...in the dark
        source.show(padded, texts = french, dark = true)
        redrawn("the dark version")
        // ...and with something the request itself can't show (the app's theme), named by the source
        source.show(padded, texts = french, dark = true, look = "theme 2")
        redrawn("the new theme")
        val shows = events.first().substringAfter("shown:")
        assertEquals(listOf("shown:$shows", "redrawn:$shows:true", "redrawn:$shows:true", "redrawn:$shows:true"), events.toList())
        assertEquals("the same height all along", height, place.height)
        assertTrue("never a height in between: $heights", heights.all { it == height })
        assertFalse("never closed or empty in a frame", gone)
        // Asked again with nothing changed, nothing is drawn again
        val same = place.getChildAt(0)
        MessagesRuntime.invalidate()
        settle()
        assertTrue(place.getChildAt(0) === same)
        assertEquals(4, events.size)
        // Another message is another showing
        source.show(message(container("root", text())), id = "iam_01ARZ3NDEKTSV4RRFFQ69G5FAZ")
        MessagesRuntime.invalidate()
        await { place.childCount == 1 && place.getChildAt(0) !== same }
        idle()
        assertEquals("hidden:$shows:gone", events[4])
        assertTrue(events[5].startsWith("shown:") && events[5] != "shown:$shows")
    }

    @Test
    fun aNewWidthDrawsTheMessageAgainAsTheSameShowing() {
        val events = CopyOnWriteArrayList<String>()
        active().show(padded)
        MessagesRuntime.display = object : DisplayListener {
            override fun onShown(ref: MessageRef, showId: Long, view: View) { events.add("shown") }
            override fun onHidden(ref: MessageRef, showId: Long, reason: String) { events.add("hidden") }
            override fun onRedrawn(ref: MessageRef, showId: Long, view: View) { events.add("redrawn") }
        }
        animations(false)
        screen()
        await { place.childCount == 1 }
        val first = place.getChildAt(0)
        // Split screen: the place is half as wide
        column.layoutParams = column.layoutParams.apply { width = 360 }
        column.requestLayout()
        await(what = "the message at the new width") { place.childCount == 1 && place.getChildAt(0) !== first }
        idle()
        assertEquals(360, place.getChildAt(0).width)
        assertEquals("one showing, seen once", listOf("shown", "redrawn"), events.toList())
    }

    @Test
    fun aMessageThatCannotBeDrawnLeavesThePlaceEmptyAndIsReported() {
        val reports = CopyOnWriteArrayList<Pair<String, SkipReason>>()
        Safety.setReporter(SkipReporter { ref, reason -> reports.add(ref.messageId to reason) })
        active().show(message(container("root", block("hologram", "x"))))
        screen()
        await(what = "the report") { reports.isNotEmpty() }
        settle()
        assertEquals(listOf(Layouts.MESSAGE_ID to SkipReason.UNKNOWN_BLOCK), reports.toList())
        assertEquals(View.GONE, place.visibility)
        assertEquals(100, footer.top)
        // It isn't tried again and again
        val calls = source.calls.get()
        MessagesRuntime.invalidate()
        settle()
        assertEquals(1, reports.size)
        assertTrue(source.calls.get() > calls)
    }

    @Test
    fun aMessageThatFailsWhileOnScreenIsTakenDownAtOnce() {
        active().show(padded)
        animations(false)
        screen()
        await { place.childCount == 1 }
        Safety.liveSessions().single().fail(SkipReason.RENDER_FAILED)
        idle()
        assertEquals(0, place.childCount)
        assertEquals(View.GONE, place.visibility)
        assertEquals(100, footer.top)
    }

    @Test
    fun theOffSwitchEmptiesEveryPlaceAtOnce() {
        active().show(padded)
        animations(false)
        screen()
        await { place.childCount == 1 }
        ClikgateMessages.setEnabled(false)
        idle()
        assertEquals(0, place.childCount)
        assertEquals(View.GONE, place.visibility)
        assertFalse(ClikgateMessages.isEnabled)
        ClikgateMessages.setEnabled(true)
        await(what = "the message to come back") { place.childCount == 1 }
    }

    @Test
    fun whileTheOrganisationPausesItsMessagesPlacesAreEmptyAndFillAgainWhenThePauseEnds() {
        active().show(padded)
        screen()
        await { place.childCount == 1 }
        val asked = source.calls.get()
        MessageThreads.onState { MessagesRuntime.gate.manifestSays(false, "paused") }
        await { place.childCount == 0 && place.visibility == View.GONE }
        assertTrue("the module is still on, listening for the end of the pause", MessagesRuntime.active)
        assertFalse(MessagesRuntime.mayShow)
        assertTrue(Safety.liveSessions().isEmpty())
        // Nothing is prepared while paused, whoever asks
        MessagesRuntime.invalidate()
        settle()
        assertEquals(0, place.childCount)
        assertEquals("the message source isn't even asked", asked, source.calls.get())
        val session = MessageSession(MessageRef("iam_any", 1))
        var prepared = false
        MessagesRuntime.pipeline.prepare(session, Rig.input(padded)) { prepared = true }
        settle()
        assertFalse(prepared)
        assertFalse(session.alive)
        // The pause ends: the place fills again by itself
        MessageThreads.onState { MessagesRuntime.gate.manifestSays(true, null) }
        await { place.childCount == 1 && place.visibility == View.VISIBLE }
    }

    @Test
    fun anAnswerForAScreenThatIsGoneIsDropped() {
        active().show(padded)
        TestHooks.slowMeasureMs = 40
        screen()
        await(what = "the place to ask") { source.calls.get() > 0 }
        // The screen closes while the message is still being planned
        column.removeView(place)
        TestHooks.slowMeasureMs = 0
        settle(400)
        assertEquals(0, place.childCount)
        assertTrue("its work was ended, nothing is held", Safety.liveSessions().isEmpty())
        assertTrue(MessagesRuntime.places.isEmpty())
        assertEquals(0, TestHooks.created.get())
    }

    @Test
    fun theAppDecidesWhetherThePlaceMayShowAtAll() {
        active().show(padded)
        animations(false)
        screen()
        place.visibility = View.INVISIBLE
        await { place.childCount == 1 }
        idle()
        assertEquals(View.INVISIBLE, place.visibility)
        place.visibility = View.GONE
        assertEquals(View.GONE, place.visibility)
        place.visibility = View.VISIBLE
        assertEquals(View.VISIBLE, place.visibility)
        idle()
        assertEquals(281, place.height)
    }

    @Test
    fun aPlaceWithoutAUsableNameShowsNothing() {
        active().show(padded)
        screen(key = null)
        settle()
        assertEquals(View.GONE, place.visibility)
        for (bad in listOf("", "Home Top", "1st", "home-top", "a".repeat(61), "../x")) {
            place.placeKey = bad
            assertNull(bad, place.placeKey)
        }
        place.placeKey = "home_top"
        animations(false)
        await(what = "the message once the place has a name") { place.childCount == 1 }
    }

    @Test
    fun whenThePlaceGetsANewWidthTheMessageIsPlannedAgainForIt() {
        active().show(padded)
        animations(false)
        screen()
        await { place.childCount == 1 }
        val first = place.getChildAt(0)
        // Split screen: the place is now half as wide
        column.layoutParams = column.layoutParams.apply { width = 360 }
        column.requestLayout()
        await(what = "the message at the new width") { place.childCount == 1 && place.getChildAt(0) !== first }
        idle()
        assertEquals(360, place.width)
        // Half the scale: the same design at half the size (heights round to whole pixels)
        assertEquals(141, place.height)
        assertEquals(1, Safety.liveSessions().size)
    }

    @Test
    fun aCarouselMessageBecomesACarouselAndOneSlideLeftIsAPlainMessage() {
        active().show(Layouts.carousel(3), format = MessageFormat.INLINE_CAROUSEL)
        animations(false)
        screen()
        await { place.childCount == 1 }
        idle()
        val carousel = place.getChildAt(0) as CarouselView
        assertEquals(3, carousel.count)
        // Both slides' text: 27.5 + 21 units at two pixels a unit
        assertEquals(97, place.height)
        assertEquals(1, Safety.liveSessions().size)
        // Two of the three slides are hidden for this person: a single message, no carousel
        val one = Layouts.carousel(3)
        one.getJSONArray("slides").getJSONObject(0).put("hide_when_goal", "kyc_completed")
        one.getJSONArray("slides").getJSONObject(1).put("hide_when_goal", "kyc_completed")
        source.answer = { placeKey, width ->
            com.clikgate.messages.internal.runtime.PlaceContent(listOf(com.clikgate.messages.internal.runtime.RenderRequest(
                MessageRef("iam_01ARZ3NDEKTSV4RRFFQ69G5FAY", 1, placeKey = placeKey),
                com.clikgate.messages.testkit.Rig.input(one, MessageFormat.INLINE_CAROUSEL, env = com.clikgate.messages.testkit.Rig.env(widthPx = width, goals = setOf("kyc_completed"))),
            )))
        }
        MessagesRuntime.invalidate()
        await { place.childCount == 1 && place.getChildAt(0) is MessageSurfaceView }
    }

    @Test
    fun theSlideInFrontIsReportedFromTheFirstOneAndACarouselDrawnAgainStaysOnItsSlide() {
        val events = CopyOnWriteArrayList<String>()
        active().show(Layouts.carousel(3), format = MessageFormat.INLINE_CAROUSEL)
        MessagesRuntime.display = object : DisplayListener {
            override fun onShown(ref: MessageRef, showId: Long, view: View) { events.add("shown") }
            override fun onHidden(ref: MessageRef, showId: Long, reason: String) { events.add("hidden") }
            override fun onRedrawn(ref: MessageRef, showId: Long, view: View) { events.add("redrawn") }
            override fun onSlide(ref: MessageRef, showId: Long, slideId: String?, index: Int) { events.add("slide:$slideId:$index") }
        }
        animations(false)
        screen()
        await { place.childCount == 1 }
        idle()
        // The first slide is seen as soon as the carousel is up: it is a slide like the others
        assertEquals(listOf("shown", "slide:s0:0"), events.toList())
        val carousel = place.getChildAt(0) as CarouselView
        carousel.next()
        idle()
        assertEquals(1, carousel.current)
        assertEquals(listOf("shown", "slide:s0:0", "slide:s1:1"), events.toList())
        // The same carousel in another language: drawn again on the slide it was on, and nothing is seen twice
        source.show(Layouts.carousel(3), format = MessageFormat.INLINE_CAROUSEL, texts = Layouts.TEXTS + ("heading" to "Autre"))
        MessagesRuntime.invalidate()
        await(what = "the carousel again") { place.childCount == 1 && place.getChildAt(0) !== carousel }
        idle()
        val again = place.getChildAt(0) as CarouselView
        assertEquals(3, again.count)
        assertEquals("still on the second slide", 1, again.current)
        assertEquals(listOf("shown", "slide:s0:0", "slide:s1:1", "redrawn"), events.toList())
        again.next()
        idle()
        assertEquals("slide:s2:2", events.last())
    }
}
