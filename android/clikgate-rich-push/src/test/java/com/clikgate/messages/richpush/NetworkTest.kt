package com.clikgate.messages.richpush

import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkInfo
import android.telephony.TelephonyManager
import androidx.test.core.app.ApplicationProvider
import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.richpush.internal.Drawer
import com.clikgate.messages.richpush.internal.Engine
import com.clikgate.messages.richpush.internal.Net
import com.clikgate.messages.richpush.internal.Push
import com.clikgate.messages.richpush.testkit.Designs
import com.clikgate.messages.richpush.testkit.FakeNet
import com.clikgate.messages.richpush.testkit.roomyNetwork
import com.clikgate.messages.richpush.testkit.TestKeys
import org.json.JSONArray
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
import org.robolectric.shadows.ShadowNetworkInfo

/** The add-on's calls: a failure makes it wait (and the wait grows), one send at a time, and data saver holds pictures back. */
@RunWith(RobolectricTestRunner::class)
internal class NetworkTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    private var now = Designs.NOW
    private val net = FakeNet()
    private val engine by lazy { Engine(context, net) { now } }
    private val eventsPath = "/v1/sdk/rich-push/events"
    private val listPath = "/v1/sdk/rich-push/designs"

    @Before
    fun setUp() {
        roomyNetwork(context)
        MessagesRuntime.signingKeys = TestKeys.PUBLIC
        net.answer("/v1/sdk/addons", 200, "{}")
        net.answer("/v1/sdk/rich-push/cleanups", 200, """{"cleanups":[]}""")
        net.answer(eventsPath, 200, "{}")
        net.answer(listPath, 200, """{"designs":[]}""")
    }

    @After
    fun tearDown() {
        MessagesRuntime.signingKeys = emptyList()
    }

    private fun calls(path: String) = net.calls.count { it.second.substringBefore('?') == path }

    private fun listOf3() {
        val designs = JSONArray()
        for (i in 1..3) designs.put(JSONObject().put("id", "iam_01JE00000000000000000000A$i").put("version", 1).put("variants", JSONArray()))
        net.answer(listPath, 200, JSONObject().put("designs", designs).toString())
        for (i in 1..3) net.answer("$listPath/iam_01JE00000000000000000000A$i", 503, "{}")
    }

    @Test
    fun fetchingAheadStopsAtTheFirstFailedCallAndWaits() {
        listOf3()
        engine.started("1.0.0")
        assertEquals(1, net.calls.count { it.second.startsWith("$listPath/") })
        assertTrue(engine.waiting())
        // The next start inside the wait asks nothing at all
        net.calls.clear()
        engine.started("1.0.0")
        assertTrue(net.calls.isEmpty())
    }

    @Test
    fun theWaitDoublesFromAMinuteToAnHour() {
        net.answers.remove("/v1/sdk/rich-push/cleanups")
        var expected = 60_000L
        repeat(8) {
            val start = now
            engine.started("1.0.0")
            assertTrue(engine.waiting())
            now = start + expected - 1
            assertTrue("still waiting after ${expected - 1} ms", engine.waiting())
            now = start + expected
            assertFalse(engine.waiting())
            expected = minOf(expected * 2, 3_600_000L)
        }
        // An answer ends it
        net.answer("/v1/sdk/rich-push/cleanups", 200, """{"cleanups":[]}""")
        engine.started("1.0.0")
        assertFalse(engine.waiting())
    }

    @Test
    fun retryAfterIsFollowedUpToAQuarterOfAnHour() {
        net.answers["/v1/sdk/rich-push/cleanups"] = Net.Answer(429, ByteArray(0), null, 600)
        val start = now
        engine.started("1.0.0")
        now = start + 599_000
        assertTrue(engine.waiting())
        now = start + 600_000
        assertFalse(engine.waiting())
        net.answers["/v1/sdk/rich-push/cleanups"] = Net.Answer(503, ByteArray(0), null, 86_400)
        val again = now
        engine.started("1.0.0")
        now = again + 899_999
        assertTrue(engine.waiting())
        now = again + 900_000
        assertFalse(engine.waiting())
    }

    @Test
    fun aRefusedKeyKeepsTheEventsAndWaitsAnHour() {
        net.answer(eventsPath, 401, "{}")
        val push = Push.read(Designs.push(), now) as Push.Draw
        engine.event("rich_push_dismissed", push, null)
        engine.flush(Designs.LIVE, now + 8_000)
        assertEquals(1, calls(eventsPath))
        now += 3_599_000
        engine.flush(Designs.LIVE, now + 8_000)
        assertEquals(1, calls(eventsPath))
        now += 1_000
        net.answer(eventsPath, 200, "{}")
        engine.flush(Designs.LIVE, now + 8_000)
        // The event waited for it, and goes now
        val sent = JSONObject(net.calls.last { it.second == eventsPath }.third!!).getJSONArray("events")
        assertEquals("rich_push_dismissed", sent.getJSONObject(0).getString("type"))
    }

    @Test
    fun eventsAreSentOneBatchAtATime() {
        val inner = object : FakeNet() {
            var depth = 0
            override fun call(ctx: ClikgateRequestContext, method: String, path: String, body: ByteArray?, maxBytes: Int, timeMs: Long, etag: String?): Answer? {
                // A second send that starts while the first is out (another thread, a push) sends nothing
                if (path == eventsPath && depth++ == 0) engineRef!!.flush(ctx, now + 8_000)
                return super.call(ctx, method, path, body, maxBytes, timeMs, etag)
            }
        }
        inner.answer(eventsPath, 200, "{}")
        val e = Engine(context, inner) { now }
        engineRef = e
        e.event("rich_push_dismissed", Push.read(Designs.push(), now)!!, null)
        e.flush(Designs.LIVE, now + 8_000)
        assertEquals(1, inner.calls.count { it.second == eventsPath })
    }

    @Test
    fun withDataSaverOnAMeteredNetworkNoPictureIsDownloaded() {
        shadowOf(context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager).setActiveNetworkInfo(
            ShadowNetworkInfo.newInstance(NetworkInfo.DetailedState.CONNECTED, ConnectivityManager.TYPE_MOBILE, TelephonyManager.NETWORK_TYPE_GPRS, true, NetworkInfo.State.CONNECTED),
        )
        net.answer("/v1/sdk/rich-push/designs/${Designs.ID}?v=3", 200, Designs.envelope(Designs.document(Designs.bigImage())).toString())
        net.answer("/v1/sdk/rich-push/assets/${Designs.PNG_SHA}", 200, Designs.PNG)
        engine.handle(Push.read(Designs.push(), now)!!)
        assertEquals(0, calls("/v1/sdk/rich-push/assets/${Designs.PNG_SHA}"))
        val n = shadowOf(manager).getNotification(Drawer.tag(Designs.GROUP), Drawer.ID)
        assertEquals("Your reward is ready", n?.extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString())
        val e = JSONObject(net.calls.last { it.second == eventsPath }.third!!).getJSONArray("events").getJSONObject(0)
        assertEquals("asset_failed", e.getString("reason"))
        // Nor is anything fetched ahead
        listOf3()
        net.calls.clear()
        engine.started("1.0.0")
        assertEquals(0, net.calls.count { it.second.startsWith(listPath) })
    }

    private companion object {
        var engineRef: Engine? = null
    }
}
