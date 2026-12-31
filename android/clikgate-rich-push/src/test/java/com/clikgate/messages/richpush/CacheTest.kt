package com.clikgate.messages.richpush

import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.richpush.internal.Drawer
import com.clikgate.messages.richpush.internal.Engine
import com.clikgate.messages.richpush.internal.Net
import com.clikgate.messages.richpush.internal.Push
import com.clikgate.messages.richpush.internal.Taps
import com.clikgate.messages.richpush.testkit.Designs
import com.clikgate.messages.richpush.testkit.FakeNet
import com.clikgate.messages.richpush.testkit.roomyNetwork
import com.clikgate.messages.richpush.testkit.TestKeys
import java.io.File
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf

/** A design kept on the phone is asked for again after five minutes with its tag; every event names its delivery. */
@RunWith(RobolectricTestRunner::class)
internal class CacheTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    private val net = FakeNet()
    private val now = Designs.NOW
    private val engine by lazy { Engine(context, net) { now } }
    private val designPath = "/v1/sdk/rich-push/designs/${Designs.ID}?v=3"
    private val assetPath get() = "/v1/sdk/rich-push/assets/${Designs.PNG_SHA}"
    private val eventsPath = "/v1/sdk/rich-push/events"
    private val body = Designs.envelope(Designs.document(Designs.bigImage())).toString().toByteArray(Charsets.UTF_8)

    @Before
    fun setUp() {
        roomyNetwork(context)
        MessagesRuntime.signingKeys = TestKeys.PUBLIC
        net.answer(eventsPath, 200, "{}")
        net.answers[designPath] = Net.Answer(200, body, "\"d1\"")
        net.answer(assetPath, 200, Designs.PNG)
        Taps.use(engine)
    }

    @After
    fun tearDown() {
        MessagesRuntime.signingKeys = emptyList()
        Taps.use(null)
    }

    private fun title(): String? = shadowOf(manager).getNotification(Drawer.tag(Designs.GROUP), Drawer.ID)
        ?.extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString()

    private fun handle() = engine.handle(Push.read(Designs.push(), now)!!)

    private fun kept(): File? = context.noBackupFilesDir.walkTopDown().firstOrNull { it.isFile && it.parentFile?.name == "designs" && it.name.startsWith(Designs.ID) }

    /** The kept design was fetched six minutes ago. */
    private fun older() {
        val f = kept()!!
        f.setLastModified(System.currentTimeMillis() - 6 * 60_000L)
    }

    private fun again() {
        manager.cancelAll()
        net.calls.clear()
        net.tags.clear()
    }

    private fun designCalls() = net.calls.withIndex().filter { it.value.second == designPath }

    private fun sentEvents(): List<JSONObject> = net.calls.filter { it.second == eventsPath }.flatMap { c ->
        val a = JSONObject(c.third!!).getJSONArray("events")
        (0 until a.length()).map { a.getJSONObject(it) }
    }

    @Test
    fun withinFiveMinutesTheKeptDesignIsUsedWithoutAsking() {
        handle()
        again()
        handle()
        assertEquals("Your reward of your reward is ready", title())
        assertTrue(designCalls().isEmpty())
    }

    @Test
    fun afterFiveMinutesItIsAskedForWithItsTagAndAn304KeepsIt() {
        handle()
        older()
        again()
        net.answers[designPath] = Net.Answer(304, ByteArray(0))
        handle()
        val call = designCalls().single()
        assertEquals("\"d1\"", net.tags[call.index])
        assertEquals("Your reward of your reward is ready", title())
        // Unchanged: fresh again for five minutes
        again()
        handle()
        assertTrue(designCalls().isEmpty())
    }

    @Test
    fun aDesignClikgateEndedIsNoLongerDrawnFromThePhone() {
        handle()
        older()
        again()
        net.answer(designPath, 410, "{}")
        handle()
        assertEquals("Your reward is ready", title())
        assertEquals("design_unavailable", sentEvents().single().getString("reason"))
        assertFalse(kept()?.exists() == true)
    }

    @Test
    fun withoutAnAnswerTheKeptDesignIsUsed() {
        handle()
        older()
        again()
        net.answers.remove(designPath)
        handle()
        assertEquals("Your reward of your reward is ready", title())
        assertEquals(1, designCalls().size)
    }

    @Test
    fun everyEventNamesTheDeliveryOfThePush() {
        handle()
        val push = Push.read(Designs.push(), now) as Push.Draw
        Taps.remind(context, push, 6)
        engine.event("rich_push_dismissed", push, null)
        net.answer(designPath, 404, "{}")
        older()
        handle()
        // A clean-up push names its own delivery
        engine.handle(Push.read(mapOf("cg_t" to "rpc", "cg_d" to Designs.DELIVERY, "cg_g" to Designs.GROUP, "cg_m" to Designs.ID, "cg_v" to "3", "cg_c" to "dismiss"), now)!!)
        val events = sentEvents()
        assertTrue(events.map { it.getString("type") }.containsAll(listOf("rich_push_shown", "rich_push_fallback", "rich_push_dismissed", "rich_push_cleaned")))
        for (e in events) assertEquals(e.getString("type"), Designs.DELIVERY, e.optString("delivery_id"))
    }
}
