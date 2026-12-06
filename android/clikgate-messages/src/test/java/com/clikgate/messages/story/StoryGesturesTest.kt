package com.clikgate.messages.story

import com.clikgate.messages.internal.story.StoryGestures
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** What a touch on a story means, on a frame 720 by 1600 pixels with a slop of 16. */
internal class StoryGesturesTest {
    private val said = ArrayList<String>()
    private val timers = ArrayList<Runnable>()
    private val gestures = StoryGestures(
        16f, 2f,
        { task, _ -> timers.add(task) },
        { task -> timers.remove(task) },
        object : StoryGestures.Out {
            override fun hold(down: Boolean) { said.add("hold:$down") }
            override fun tap(forward: Boolean) { said.add("tap:$forward") }
            override fun pull(dy: Float) { said.add("pull:${dy.toInt()}") }
            override fun pulledAway() { said.add("away") }
            override fun side(forward: Boolean) { said.add("side:$forward") }
        },
    ).also {
        it.width = 720
        it.height = 1600
    }

    /** The hold timer comes due. */
    private fun holdDue() = ArrayList(timers).also { timers.clear() }.forEach { it.run() }

    @Test
    fun aTapOnTheRightGoesForwardAndOnTheFirstThirdGoesBack() {
        gestures.down(600f, 800f, 0, false)
        gestures.up(602f, 801f, 80)
        gestures.down(100f, 800f, 200, false)
        gestures.up(100f, 800f, 260)
        gestures.down(239f, 800f, 400, false)
        gestures.up(239f, 800f, 460)
        gestures.down(241f, 800f, 600, false)
        gestures.up(241f, 800f, 660)
        assertEquals(listOf("tap:true", "tap:false", "tap:false", "tap:true"), said)
        assertTrue("no hold timer is left", timers.isEmpty())
    }

    @Test
    fun rightToLeftMirrorsTheSides() {
        gestures.rtl = true
        gestures.down(600f, 800f, 0, false)
        gestures.up(600f, 800f, 50)
        gestures.down(100f, 800f, 100, false)
        gestures.up(100f, 800f, 150)
        // A swipe towards the right goes on to the next story
        gestures.down(100f, 800f, 200, false)
        assertTrue(gestures.move(300f, 805f, true))
        gestures.up(400f, 805f, 900)
        assertEquals(listOf("tap:false", "tap:true", "side:true"), said)
    }

    @Test
    fun holdingIsNotATap() {
        gestures.down(600f, 800f, 0, false)
        holdDue()
        assertEquals(listOf("hold:true"), said)
        // A finger that wanders while holding is still holding
        assertTrue(gestures.move(650f, 900f, true))
        gestures.up(650f, 900f, 2_000)
        assertEquals(listOf("hold:true", "hold:false"), said)
    }

    @Test
    fun aTouchOnAButtonIsTheButtonsNeitherATapNorAHold() {
        gestures.down(360f, 1400f, 0, true)
        assertTrue("no hold is waited for", timers.isEmpty())
        assertFalse(gestures.move(362f, 1401f, true))
        gestures.up(362f, 1401f, 90)
        assertTrue(said.isEmpty())
        // But it can still become a pull
        gestures.down(360f, 1400f, 200, true)
        assertTrue(gestures.move(362f, 1460f, true))
        gestures.up(362f, 1500f, 2_000)
        assertEquals(listOf("pull:60", "pull:0"), said)
    }

    @Test
    fun aPullFarEnoughOrFastEnoughClosesAndAShortOneGoesBack() {
        gestures.down(360f, 400f, 0, false)
        assertFalse("within the slop nothing is decided", gestures.move(362f, 410f, true))
        assertTrue(gestures.move(365f, 500f, true))
        assertTrue(gestures.move(365f, 700f, true))
        gestures.up(365f, 700f, 3_000)
        assertEquals(listOf("pull:100", "pull:300", "pull:0"), said)
        said.clear()
        // A quarter of the height
        gestures.down(360f, 400f, 4_000, false)
        gestures.move(360f, 600f, true)
        gestures.up(360f, 801f, 9_000)
        assertEquals("away", said.last())
        said.clear()
        // Short but fast
        gestures.down(360f, 400f, 10_000, false)
        gestures.move(360f, 480f, true)
        gestures.up(360f, 520f, 10_050)
        assertEquals("away", said.last())
        assertTrue(timers.isEmpty())
    }

    @Test
    fun aPartThatIsScrolledDownScrollsInsteadOfPullingTheStory() {
        gestures.down(360f, 400f, 0, false)
        assertFalse(gestures.move(360f, 500f, false))
        gestures.up(360f, 900f, 300)
        // And an upward drag is the content's too
        gestures.down(360f, 900f, 400, false)
        assertFalse(gestures.move(360f, 700f, true))
        gestures.up(360f, 500f, 700)
        assertTrue("neither a pull nor a tap: $said", said.isEmpty())
    }

    @Test
    fun aSwipeSidewaysGoesToTheNextOrThePreviousStory() {
        gestures.down(600f, 800f, 0, false)
        assertTrue(gestures.move(500f, 810f, true))
        gestures.up(400f, 810f, 2_000)
        gestures.down(100f, 800f, 3_000, false)
        assertTrue(gestures.move(200f, 790f, true))
        gestures.up(300f, 790f, 5_000)
        // Too short and too slow: nothing
        gestures.down(300f, 800f, 6_000, false)
        gestures.move(340f, 800f, true)
        gestures.up(350f, 800f, 9_000)
        assertEquals(listOf("side:true", "side:false"), said)
    }

    @Test
    fun aTouchTakenAwayIsNothingAndLeavesNothingBehind() {
        gestures.down(600f, 800f, 0, false)
        gestures.cancel()
        assertTrue(timers.isEmpty())
        gestures.down(600f, 800f, 100, false)
        holdDue()
        gestures.cancel()
        gestures.down(360f, 400f, 200, false)
        gestures.move(360f, 600f, true)
        gestures.cancel()
        assertEquals(listOf("hold:true", "hold:false", "pull:200", "pull:0"), said)
        // A new touch starts from nothing
        gestures.down(600f, 800f, 300, false)
        gestures.up(600f, 800f, 350)
        assertEquals("tap:true", said.last())
    }
}
