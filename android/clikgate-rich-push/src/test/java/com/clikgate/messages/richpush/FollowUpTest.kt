package com.clikgate.messages.richpush

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.richpush.internal.Design
import com.clikgate.messages.richpush.internal.Drawer
import com.clikgate.messages.richpush.internal.Engine
import com.clikgate.messages.richpush.internal.Push
import com.clikgate.messages.richpush.internal.Taps
import com.clikgate.messages.richpush.testkit.Designs
import com.clikgate.messages.richpush.testkit.FakeNet
import com.clikgate.messages.richpush.testkit.roomyNetwork
import com.clikgate.messages.richpush.testkit.TestKeys
import java.util.Calendar
import org.json.JSONArray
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
 * What happens after a push is up: a reminder the person asked for, clean-ups, the phone's own notification
 * switches, and events written down while the core isn't ready.
 */
@RunWith(RobolectricTestRunner::class)
internal class FollowUpTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    private val alarms = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
    private val net = FakeNet()

    /** Noon on the day of [Designs.NOW], on the phone's clock: inside every document's signed time, and not night. */
    private var now = Calendar.getInstance().also {
        it.timeInMillis = Designs.NOW
        it.set(Calendar.HOUR_OF_DAY, 12)
        it.set(Calendar.MINUTE, 0)
    }.timeInMillis
    private val engine by lazy { Engine(context, net) { now } }
    private val designPath = "/v1/sdk/rich-push/designs/${Designs.ID}?v=3"
    private val assetPath get() = "/v1/sdk/rich-push/assets/${Designs.PNG_SHA}"
    private val eventsPath = "/v1/sdk/rich-push/events"

    @Before
    fun setUp() {
        roomyNetwork(context)
        MessagesRuntime.signingKeys = TestKeys.PUBLIC
        net.answer(eventsPath, 200, "{}")
        net.answer(designPath, 200, Designs.envelope(Designs.document(Designs.bigImage())).toString())
        net.answer(assetPath, 200, Designs.PNG)
        Taps.use(engine)
    }

    @After
    fun tearDown() {
        MessagesRuntime.signingKeys = emptyList()
        Taps.use(null)
    }

    private fun shown(): Notification? = shadowOf(manager).getNotification(Drawer.tag(Designs.GROUP), Drawer.ID)

    private fun title(n: Notification?): String? = n?.extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString()

    private fun draw(vararg extra: Pair<String, String>): Push.Draw = Push.read(Designs.push(*extra), now) as Push.Draw

    private fun cleanUp(how: String) = engine.handle(Push.read(mapOf("cg_t" to "rpc", "cg_g" to Designs.GROUP, "cg_m" to Designs.ID, "cg_v" to "3", "cg_c" to how), now)!!)

    private fun sentEvents(): List<JSONObject> = net.calls.filter { it.second == eventsPath }.flatMap { c ->
        val a = JSONObject(c.third!!).getJSONArray("events")
        (0 until a.length()).map { a.getJSONObject(it) }
    }

    private fun remindAndTakeOff(push: Push.Draw) {
        engine.handle(push)
        assertNotNull(shown())
        Taps.remind(context, push, 6)
        manager.cancel(Drawer.tag(Designs.GROUP), Drawer.ID)
        assertNotNull(shadowOf(alarms).nextScheduledAlarm)
    }

    // ------------------------------------------------------------------------------------------------ reminders

    @Test
    fun aDueReminderShowsThePushAgain() {
        val push = draw()
        remindAndTakeOff(push)
        now += 6 * 3_600_000L
        Taps.due(context, push)
        assertEquals("Your reward of your reward is ready", title(shown()))
    }

    @Test
    fun aReminderIsNotShownAfterTheFlowCleanedThePushUp() {
        val push = draw()
        remindAndTakeOff(push)
        cleanUp("dismiss")
        // The alarm is called off, and should it fire all the same, nothing is shown
        assertNull(shadowOf(alarms).nextScheduledAlarm)
        now += 6 * 3_600_000L
        Taps.due(context, push)
        assertNull(shown())
    }

    @Test
    fun aReminderIsNotShownAfterADoneForAPushThatWasOffThePhone() {
        val push = draw()
        remindAndTakeOff(push)
        cleanUp("done")
        assertNull(shadowOf(alarms).nextScheduledAlarm)
        now += 6 * 3_600_000L
        Taps.due(context, push)
        assertNull(shown())
    }

    @Test
    fun aReminderIsNotShownAfterThePushsOwnEnd() {
        val push = draw("cg_e" to ((now + 3_600_000L) / 1000).toString())
        remindAndTakeOff(push)
        // The end travels with the reminder
        val again = Push.read(Drawer.extras(push).getBundle(Drawer.X_PUSH)!!.let { b -> b.keySet().associateWith { b.getString(it) } }, now) as Push.Draw
        assertEquals(push.expiresMs, again.expiresMs)
        now += 6 * 3_600_000L
        Taps.due(context, again)
        assertNull(shown())
    }

    @Test
    fun aReminderOfACountdownThatEndedShowsNothing() {
        val m = Designs.bigImage()
        m.getJSONObject("content").put("template", "countdown").put("ends_at", JSONObject().put("value", "ends_at"))
        net.answer(designPath, 200, Designs.envelope(Designs.document(m)).toString())
        val ends = (now + 2 * 3_600_000L) / 1000
        val push = draw("cg_x" to """{"ends_at":$ends}""")
        remindAndTakeOff(push)
        now += 6 * 3_600_000L
        Taps.due(context, push)
        assertNull(shown())
    }

    @Test
    fun aReminderThatFallsAtNightWaitsForTheMorning() {
        val night = Calendar.getInstance().also {
            it.timeInMillis = now
            it.set(Calendar.HOUR_OF_DAY, 23)
        }.timeInMillis
        val morning = Taps.outsideNight(night)
        val c = Calendar.getInstance().also { it.timeInMillis = morning }
        assertEquals(7, c.get(Calendar.HOUR_OF_DAY))
        assertTrue(morning > night)
        assertEquals(now, Taps.outsideNight(now))
    }

    @Test
    fun aReminderIsWrittenDownAndSetAgainAtTheNextStart() {
        val push = draw()
        remindAndTakeOff(push)
        // The phone restarted: its alarms are gone, the note isn't
        shadowOf(alarms).scheduledAlarms.toList().forEach { a -> a.operation?.let { alarms.cancel(it) } }
        assertNull(shadowOf(alarms).nextScheduledAlarm)
        net.answer("/v1/sdk/addons", 200, "{}")
        engine.started("1.3.0")
        assertNotNull(shadowOf(alarms).nextScheduledAlarm)
    }

    // ------------------------------------------------------------------------------------------------ events

    @Test
    fun aPushWithoutAGroupSendsNone() {
        engine.handle(Push.read(Designs.push() - "cg_g", now)!!)
        assertFalse(sentEvents().single().has("group"))
    }

    @Test
    fun whileTheCoreIsntReadyEventsAreKeptAndSentLater() {
        net.ctx = null
        engine.handle(draw())
        assertTrue(net.calls.isEmpty())
        net.ctx = Designs.LIVE
        engine.flush(Designs.LIVE, now + 10_000L)
        assertEquals(listOf("rich_push_fallback"), sentEvents().map { it.getString("type") })
    }

    @Test
    fun anOptedOutInstallationKeepsNothingToSend() {
        net.ctx = null
        engine.handle(draw())
        net.refused = true
        engine.event("rich_push_dismissed", draw(), null)
        net.refused = false
        net.ctx = Designs.LIVE
        engine.flush(Designs.LIVE, now + 10_000L)
        assertTrue(sentEvents().isEmpty())
    }

    // ------------------------------------------------------------------------------------------------ the phone

    @Test
    fun withNotificationsOffNothingIsDrawnFetchedOrReported() {
        shadowOf(manager).setNotificationsEnabled(false)
        engine.handle(draw())
        assertNull(shown())
        assertTrue(net.calls.isEmpty())
    }

    @Test
    fun aDesignPushThatCantBeReadShowsItsPlainVersion() {
        assertTrue(ClikgateRichPush.handle(context, Designs.push("cg_v" to "three")))
        assertEquals("Your reward is ready", title(shown()))
    }

    @Test
    fun deliveryIdsTakeOnlyTheShapesClikgateMakes() {
        assertEquals("srq_01JE0000000000000000000001", Push.read(Designs.push("cg_d" to "srq_01JE0000000000000000000001"), now)!!.delivery)
        assertNull(Push.read(Designs.push("cg_d" to "my-own-id-123"), now)!!.delivery)
    }

    // ------------------------------------------------------------------------------------------------ settings

    @Test
    fun theOrganisationsAllowedWebDomainsCountForDesignButtons() {
        val m = Designs.bigImage()
        m.getJSONObject("content").getJSONArray("buttons").getJSONObject(0).put("action", JSONObject().put("type", "web").put("url", "https://elsewhere.com/offer"))
        val push = draw()
        assertNotNull(Design.read(m, push, "en", null) { false })
        val settings = JSONObject().put("action_policy", JSONObject().put("allowed_web_domains", JSONArray().put("payease.com")))
        assertNull(Design.read(m, push, "en", settings) { false })
        m.getJSONObject("content").getJSONArray("buttons").getJSONObject(0).put("action", JSONObject().put("type", "web").put("url", "https://pay.payease.com/offer"))
        assertNotNull(Design.read(m, push, "en", settings) { false })
    }
}
