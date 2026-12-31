package com.clikgate.messages.guidance

import android.app.Activity
import android.os.Looper
import com.clikgate.messages.guidance.internal.Guide
import com.clikgate.messages.guidance.internal.Item
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.manifest.Entry
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.safety.MessageRef
import java.time.Duration
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf

/** Which screens are looked at, and when a guide may show again. */
@RunWith(RobolectricTestRunner::class)
internal class SessionTest {
    private val looked = ArrayList<Activity>()
    private val item = item("iam_01JE0000000000000000000007")

    private fun item(id: String): Item {
        val message = JSONObject().put("schema_version", 1).put("format", "tooltip").put("content", JSONObject())
        val entry = Entry(message, JSONObject(), MessageRef(id, 1), MessageFormat.DIALOG)
        return Item(entry, "tooltip", null, message, false)
    }

    private fun screen(): Activity = Robolectric.buildActivity(Activity::class.java).setup().get()

    private fun later(ms: Long) = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(ms))

    @Before
    fun setUp() {
        Guide.items = listOf(item)
        Guide.look = { looked.add(it) }
        Guide.newSession()
    }

    @After
    fun tearDown() {
        // The look that is still pending runs, and with nothing listed the looking stops
        Guide.items = emptyList()
        later(1_100)
    }

    @Test
    fun aScreenThatComesToTheFrontWithinTheSecondIsLookedAt() {
        val first = screen()
        val second = screen()
        val third = screen()
        Guide.Lifecycle.onActivityResumed(first)
        later(400)
        // Quick moves from screen to screen while a look is pending
        Guide.Lifecycle.onActivityPaused(first)
        Guide.Lifecycle.onActivityResumed(second)
        later(300)
        Guide.Lifecycle.onActivityPaused(second)
        Guide.Lifecycle.onActivityResumed(third)
        later(400)
        assertEquals(listOf(third), looked)
        // And it goes on looking at the screen in front, once a second
        later(1_000)
        assertEquals(listOf(third, third), looked)
        Guide.Lifecycle.onActivityPaused(third)
        Guide.Lifecycle.onActivityResumed(first)
        later(1_000)
        assertEquals(first, looked.last())
    }

    @Test
    fun nothingIsLookedAtWithNoScreenInFront() {
        val only = screen()
        Guide.Lifecycle.onActivityResumed(only)
        Guide.Lifecycle.onActivityPaused(only)
        later(3_000)
        assertTrue(looked.isEmpty())
    }

    @Test
    fun aGuideThatWasUpDoesNotComeBackThisSession() {
        val other = item("iam_01JE0000000000000000000008")
        assertTrue(Guide.mayShow(item))
        Guide.closed(item)
        assertFalse(Guide.mayShow(item))
        assertTrue(Guide.mayShow(other))
        // Still the same session of Clikgate Engage: it stays away
        Guide.freshSession()
        assertFalse(Guide.freshSession())
        Guide.newSession()
        assertTrue(Guide.mayShow(item))
    }

    @Test
    fun aNewSessionOfEngageIsANewSessionForGuidance() {
        Guide.freshSession()
        assertFalse(Guide.freshSession())
        // Clikgate Engage starts a session after half an hour away, with a fresh count of what it showed
        Messages.ledger.newSession()
        assertTrue(Guide.freshSession())
        assertFalse(Guide.freshSession())
        // The mark is in no limit: it isn't a message
        assertEquals(0, Messages.ledger.overlays)
    }
}
