package com.clikgate.richpush

import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.clikgate.richpush.internal.Settings
import com.clikgate.richpush.internal.Drawer
import com.clikgate.richpush.internal.Engine
import com.clikgate.richpush.internal.Push
import com.clikgate.richpush.testkit.Designs
import com.clikgate.richpush.testkit.FakeNet
import com.clikgate.richpush.testkit.Signer
import com.clikgate.richpush.testkit.TestKeys
import com.clikgate.richpush.testkit.roomyNetwork
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf

/**
 * A push from arrival to the notification: the design when everything holds, the plain version whenever anything
 * doesn't, clean-ups, and what is reported (ids only).
 */
@RunWith(RobolectricTestRunner::class)
internal class EngineTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    private val net = FakeNet()
    private var now = Designs.NOW
    private val engine by lazy { Engine(context, net) { now } }
    private val designPath = "/v1/sdk/rich-push/designs/${Designs.ID}?v=3"
    private val assetPath get() = "/v1/sdk/rich-push/assets/${Designs.PNG_SHA}"
    private val eventsPath = "/v1/sdk/rich-push/events"

    @Before
    fun setUp() {
        roomyNetwork(context)
        Settings.keys = TestKeys.PUBLIC
        net.answer(eventsPath, 200, "{}")
        // The app-start lists answer (an unanswered one starts a wait in which nothing more is asked)
        net.answer("/v1/sdk/rich-push/cleanups", 200, """{"cleanups":[]}""")
        net.answer("/v1/sdk/rich-push/designs", 200, """{"designs":[]}""")
    }

    @After
    fun tearDown() {
        Settings.keys = emptyList()
    }

    private fun serve(signer: Signer = TestKeys.LIVE) {
        net.answer(designPath, 200, Designs.envelope(Designs.document(Designs.bigImage()), signer).toString())
        net.answer(assetPath, 200, Designs.PNG)
    }

    private fun shown(): Notification? = shadowOf(manager).getNotification(Drawer.tag(Designs.GROUP), Drawer.ID)

    private fun title(n: Notification?): String? = n?.extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString()

    private fun sentEvents(): List<JSONObject> = net.calls.filter { it.second == eventsPath }.flatMap { c ->
        val a = JSONObject(c.third!!).getJSONArray("events")
        (0 until a.length()).map { a.getJSONObject(it) }
    }

    private fun handle(vararg extra: Pair<String, String>) = engine.handle(Push.read(Designs.push(*extra), now)!!)

    @Test
    fun theDesignIsDrawnWhenItsSignatureHolds() {
        serve()
        handle("cg_x" to """{"reward_amount":"₦5,000"}""")
        val n = shown()
        assertEquals("Your reward of \u2068₦5,000\u2069 is ready", title(n))
        assertEquals(Notification.BigPictureStyle::class.java.name, n!!.extras.getString(Notification.EXTRA_TEMPLATE))
        assertEquals(1, n.actions.size)
        assertEquals("Claim", n.actions[0].title.toString())
        assertEquals("rich_push_shown", sentEvents().single().getString("type"))
    }

    @Test
    fun aDesignThePhoneHoldsIsDrawnWithoutANetworkCall() {
        serve()
        handle()
        net.calls.clear()
        manager.cancelAll()
        net.answers.remove(designPath)
        net.answers.remove(assetPath)
        handle()
        assertEquals("Your reward of your reward is ready", title(shown()))
        assertTrue(net.calls.none { it.second == designPath || it.second == assetPath })
    }

    @Test
    fun aSignatureThatDoesntHoldShowsThePlainVersion() {
        serve(Signer.ed25519("live"))
        handle()
        assertEquals("Your reward is ready", title(shown()))
        val e = sentEvents().single()
        assertEquals("rich_push_fallback", e.getString("type"))
        assertEquals("signature_invalid", e.getString("reason"))
    }

    @Test
    fun anUnknownOrWithdrawnDesignShowsThePlainVersion() {
        for (status in listOf(404, 410)) {
            net.answer(designPath, status, "{}")
            net.calls.clear()
            handle()
            assertEquals("Your reward is ready", title(shown()))
            assertEquals("design_unavailable", sentEvents().single().getString("reason"))
        }
    }

    @Test
    fun aPictureWhoseBytesDontMatchShowsThePlainVersion() {
        serve()
        net.answer(assetPath, 200, Designs.PNG.copyOf().also { it[it.size - 1] = (it[it.size - 1] + 1).toByte() })
        handle()
        assertEquals("Your reward is ready", title(shown()))
        assertEquals("asset_failed", sentEvents().single().getString("reason"))
    }

    @Test
    fun withoutTheNetworkThePlainVersionShowsAndNothingIsKept() {
        net.ctx = null
        handle()
        assertEquals("Your reward is ready", title(shown()))
        assertTrue(net.calls.isEmpty())
    }

    @Test
    fun anExpiredPushIsNotShown() {
        serve()
        handle("cg_e" to (now / 1000 - 1).toString())
        assertNull(shown())
    }

    @Test
    fun eventsCarryIdsOnly() {
        serve()
        handle("cg_x" to """{"reward_amount":"₦5,000","first_name_of_referrer":"Ada"}""")
        val body = net.calls.first { it.second == eventsPath }.third!!
        for (secret in listOf("₦5,000", "Ada", "Your reward", "Claim", "token-never-sent", "user-never-sent", "11111111-2222")) {
            assertFalse(secret, body.contains(secret))
        }
        val e = sentEvents().single()
        assertEquals(setOf("event_id", "type", "at", "delivery_id", "design_id", "version", "variant", "group"), e.keys().asSequence().toSet())
        assertEquals(Designs.GROUP, e.getString("group"))
        assertEquals(Designs.DELIVERY, e.getString("delivery_id"))
    }

    @Test
    fun eventsWaitWhileClikgateIsBusy() {
        serve()
        net.answer(eventsPath, 503, "{}")
        handle()
        net.answer(eventsPath, 200, "{}")
        net.calls.clear()
        // Not inside the minute's wait that the failed send started
        engine.flush(Designs.LIVE, now + 10_000L)
        assertTrue(sentEvents().isEmpty())
        now += 60_000L
        engine.flush(Designs.LIVE, now + 10_000L)
        assertEquals(listOf("rich_push_shown"), sentEvents().map { it.getString("type") })
    }

    @Test
    fun aDismissCleanUpTakesThePushOffAndKeepsALateOriginalAway() {
        serve()
        handle()
        assertNotNull(shown())
        engine.handle(Push.read(mapOf("cg_t" to "rpc", "cg_g" to Designs.GROUP, "cg_m" to Designs.ID, "cg_v" to "3", "cg_c" to "dismiss"), now)!!)
        assertNull(shown())
        // The same push arriving late (sent before the person paid) isn't shown for 7 days
        handle()
        assertNull(shown())
        now += 8L * 24 * 60 * 60 * 1000
        handle()
        assertNotNull(shown())
    }

    @Test
    fun aDoneCleanUpReplacesThePushWithTheSignedDoneState() {
        serve()
        handle()
        engine.handle(Push.read(mapOf("cg_t" to "rpc", "cg_g" to Designs.GROUP, "cg_m" to Designs.ID, "cg_v" to "3", "cg_c" to "done"), now)!!)
        val n = shown()
        assertEquals("All done", title(n))
        assertTrue(n!!.actions == null || n.actions.isEmpty())
        assertTrue(sentEvents().any { it.getString("type") == "rich_push_cleaned" && it.getString("reason") == "done" })
    }

    @Test
    fun aDoneCleanUpForAPushThatIsntShownDoesNothing() {
        serve()
        engine.handle(Push.read(mapOf("cg_t" to "rpc", "cg_g" to Designs.GROUP, "cg_m" to Designs.ID, "cg_v" to "3", "cg_c" to "done"), now)!!)
        assertNull(shown())
    }

    @Test
    fun keysKeptOnThePhoneDrawADesignBeforeTheAppInstalls() {
        // A push that wakes the app in a process where Application.onCreate hasn't installed the add-on yet
        synchronized(engine.store.lock) { engine.store.keepKeys(TestKeys.PUBLIC) }
        Settings.keys = emptyList()
        serve()
        handle()
        assertEquals("Your reward of your reward is ready", title(shown()))
    }

    @Test
    fun withoutKeysNoDesignIsDrawn() {
        Settings.keys = emptyList()
        serve()
        handle()
        assertEquals("Your reward is ready", title(shown()))
        assertEquals("signature_invalid", sentEvents().single().getString("reason"))
    }

    @Test
    fun installNeedsASigningKey() {
        assertFalse(ClikgateRichPush.install(context, listOf("not-a-key", "")))
        assertTrue(ClikgateRichPush.install(context, TestKeys.PUBLIC))
    }

    @Test
    fun theAddOnReportsItselfOncePerAppVersion() {
        net.answer("/v1/sdk/addons", 200, """{"report_again_after_seconds":2592000}""")
        engine.started("1.3.0")
        engine.started("1.3.0")
        val reports = net.calls.filter { it.second == "/v1/sdk/addons" }
        assertEquals(1, reports.size)
        val body = JSONObject(reports[0].third!!)
        assertEquals("rich_push", body.getString("addon"))
        assertEquals("1.3.0", body.getString("version"))
        assertTrue(body.getJSONArray("capabilities").toString().contains("big_image"))
        // A new add-on version reports again
        engine.started("1.3.1")
        assertEquals(2, net.calls.count { it.second == "/v1/sdk/addons" })
    }

    @Test
    fun aReportClikgateDidntTakeIsSentAgainNextStart() {
        net.answer("/v1/sdk/addons", 404, "{}")
        engine.started("1.3.0")
        net.answer("/v1/sdk/addons", 200, "{}")
        engine.started("1.3.0")
        assertEquals(2, net.calls.count { it.second == "/v1/sdk/addons" })
    }
}
