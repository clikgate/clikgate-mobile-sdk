package com.clikgate

import android.os.Bundle
import android.os.Parcel
import okhttp3.mockwebserver.MockResponse
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class PushTest {
    private lateinit var env: TestEnv

    @Before fun setUp() { env = TestEnv() }

    @After fun tearDown() = env.tearDown()

    private fun pushCalls() = env.api.calls("POST /v1/sdk/push-token")

    private fun installed() {
        env.configure()
        eventually { env.storage.installDone }
    }

    @Test
    fun tokenIsSentOnceAndOnlyWhenChanged() {
        installed()
        Clikgate.setPushToken("tok-1", PushProvider.FCM)
        eventually { pushCalls().size == 1 }
        val body = env.api.body(pushCalls()[0])
        assertEquals("fcm", body.getString("provider"))
        assertEquals("tok-1", body.getString("token"))
        assertTrue(body.isNull("apns_environment"))

        Clikgate.setPushToken("tok-1", PushProvider.FCM) // unchanged
        settle(300)
        assertEquals(1, pushCalls().size)

        Clikgate.setPushToken("tok-2", PushProvider.FCM) // refreshed
        eventually { pushCalls().size == 2 }
        assertEquals("tok-2", env.api.body(pushCalls()[1]).getString("token"))
    }

    @Test
    fun relaunchWithSameTokenSendsNothingChangedTokenIsSent() {
        installed()
        Clikgate.setPushToken("tok-1", PushProvider.FCM)
        eventually { pushCalls().size == 1 && env.storage.pushSentHash != null }

        env.relaunch()
        Clikgate.setPushToken("tok-1", PushProvider.FCM)
        env.core().onForeground()
        eventually { env.api.calls("POST /v1/sdk/open").size == 1 }
        settle(200)
        assertEquals(1, pushCalls().size)

        // token stored but its send failed: retried on the next launch without setPushToken
        env.api.on("POST /v1/sdk/push-token", MockResponse().setResponseCode(500))
        Clikgate.setPushToken("tok-3", PushProvider.FCM)
        eventually { pushCalls().size == 6 } // 1 + 5 attempts
        env.api.on("POST /v1/sdk/push-token", FakeApi.ok("""{"ok":true}"""))
        env.relaunch()
        eventually { pushCalls().size == 7 }
        assertEquals("tok-3", env.api.body(pushCalls().last()).getString("token"))
    }

    @Test
    fun providerChangeCountsAsChange() {
        installed()
        Clikgate.setPushToken("same", PushProvider.FCM)
        eventually { pushCalls().size == 1 }
        Clikgate.setPushToken("same", PushProvider.APNS)
        eventually { pushCalls().size == 2 }
        assertEquals("apns", env.api.body(pushCalls()[1]).getString("provider"))
    }

    @Test
    fun isClikgateMessageRecognisesUninstallChecks() {
        fun map(o: JSONObject): Map<String, Any?> = o.keys().asSequence().associateWith { k ->
            val v = o.get(k)
            if (v is JSONObject) map(v) else v
        }
        // FCM data message
        assertTrue(Clikgate.isClikgateMessage(map(Fixtures.json("push_fcm_uninstall_check"))))
        assertTrue(Clikgate.isClikgateMessage(mapOf("cg" to "uc")))
        // APNs-style userInfo (nested)
        assertTrue(Clikgate.isClikgateMessage(map(Fixtures.json("push_apns_uninstall_check"))))
        // nested object delivered as a JSON string in an FCM data map
        assertTrue(Clikgate.isClikgateMessage(mapOf("cg" to """{"t":"uc"}""")))
        // app's own messages
        assertFalse(Clikgate.isClikgateMessage(map(Fixtures.json("push_app_message"))))
        assertFalse(Clikgate.isClikgateMessage(mapOf("cg" to "other")))
        assertFalse(Clikgate.isClikgateMessage(emptyMap<String, String>()))
        assertFalse(Clikgate.isClikgateMessage(null as Map<String, *>?))
        // intent extras
        assertTrue(Clikgate.isClikgateMessage(Bundle().apply { putString("cg", "uc") }))
        assertFalse(Clikgate.isClikgateMessage(Bundle().apply { putString("type", "chat") }))
    }

    private fun config(edit: (JSONObject) -> Unit) {
        val o = Fixtures.json("config_response")
        edit(o.getJSONObject("features"))
        env.api.on("GET /v1/sdk/config", FakeApi.ok(o.toString()))
    }

    private fun map(o: JSONObject): Map<String, Any?> = o.keys().asSequence().associateWith { k ->
        val v = o.get(k)
        if (v is JSONObject) map(v) else v
    }

    private fun openedCalls() = env.api.calls("POST /v1/sdk/push/opened")

    @Test
    fun pushTokensOffSendsNoTokenAndSendsItOnceBackOn() {
        config { it.put("push_tokens", false).put("uninstall_tracking", true) }
        installed()
        Clikgate.setPushToken("tok-1", PushProvider.FCM)
        settle(300)
        assertTrue("push_tokens wins over uninstall_tracking", pushCalls().isEmpty())
        assertTrue(env.api.body(env.api.calls("POST /v1/sdk/install")[0]).isNull("push"))

        config { it.put("push_tokens", true).put("uninstall_tracking", false) }
        env.storage.configFetchedAt = 0
        env.relaunch()
        eventually { pushCalls().size == 1 }
        assertEquals("tok-1", env.api.body(pushCalls()[0]).getString("token"))
    }

    @Test
    fun olderServerWithoutPushTokensReadsUninstallTracking() {
        config { it.remove("push_tokens"); it.put("uninstall_tracking", false) }
        installed()
        Clikgate.setPushToken("tok-1", PushProvider.FCM)
        settle(300)
        assertTrue(pushCalls().isEmpty())
    }

    @Test
    fun permissionAndOptOutGoWithTheTokenAndResendOnlyWhenChanged() {
        var permission = "allowed"
        env.notifications = { permission }
        installed()
        env.core().onForeground()
        Clikgate.setPushToken("tok-1", PushProvider.FCM)
        eventually { pushCalls().size == 1 }
        var body = env.api.body(pushCalls()[0])
        assertEquals("allowed", body.getString("notifications"))
        assertFalse("left out until the app sets it", body.has("opt_out"))

        Clikgate.setPushOptOut(true)
        eventually { pushCalls().size == 2 }
        body = env.api.body(pushCalls()[1])
        assertTrue(body.getBoolean("opt_out"))
        assertEquals("tok-1", body.getString("token"))
        Clikgate.setPushOptOut(true)
        settle(300)
        assertEquals(2, pushCalls().size)

        // The person turns notifications off in the system settings and comes back
        permission = "denied"
        env.core().onBackground()
        env.core().onForeground()
        eventually { pushCalls().size == 3 }
        assertEquals("denied", env.api.body(pushCalls()[2]).getString("notifications"))
    }

    @Test
    fun tokenAloneHashesAsBefore() {
        installed()
        Clikgate.setPushToken("tok-1", PushProvider.FCM)
        eventually { env.storage.pushSentHash != null }
        assertEquals("an upgrade doesn't resend the token", com.clikgate.internal.Core.hash("fcm" + "tok-1"), env.storage.pushSentHash)
    }

    @Test
    fun openedFlowPushIsReported() {
        env.api.on("POST /v1/sdk/push/opened", FakeApi.ok("""{"ok":true}"""))
        installed()
        assertTrue(Clikgate.handlePushOpened(map(Fixtures.json("push_fcm_flow"))))
        eventually { openedCalls().size == 1 }
        assertEquals(Fixtures.json("push_opened_request").toString(), env.api.body(openedCalls()[0]).toString())
    }

    @Test
    fun openedBeforeConfigureIsReportedAfterInstall() {
        env.api.on("POST /v1/sdk/push/opened", FakeApi.ok("""{"ok":true}"""))
        assertTrue(Clikgate.handlePushOpened(Bundle().apply { putString("cg_t", "fp"); putString("cg_d", "pdl_01JABCDEFGHJKMNPQRSTVWXYZ0") }))
        installed()
        eventually { openedCalls().size == 1 }
    }

    @Test
    fun tapOnASystemShownPushIsReportedOnceThroughHandleIntent() {
        env.api.on("POST /v1/sdk/push/opened", FakeApi.ok("""{"ok":true}"""))
        installed()
        val intent = android.content.Intent(android.content.Intent.ACTION_MAIN).apply {
            putExtra("cg_t", "fp"); putExtra("cg_d", "pdl_01JABCDEFGHJKMNPQRSTVWXYZ0"); putExtra("cg_l", "myapp://basket")
        }
        assertFalse("not a link", Clikgate.handleIntent(null, intent))
        Clikgate.handleIntent(null, intent)
        eventually { openedCalls().size == 1 }
        settle(200)
        assertEquals(1, openedCalls().size)
    }

    @Test
    fun onlyFlowPushesCountAsOpened() {
        assertEquals("pdl_01JABCDEFGHJKMNPQRSTVWXYZ0", Clikgate.pushDeliveryId(map(Fixtures.json("push_apns_flow"))))
        assertEquals("pdl_01JABCDEFGHJKMNPQRSTVWXYZ0", Clikgate.pushDeliveryId(map(Fixtures.json("push_fcm_flow"))))
        assertFalse(Clikgate.handlePushOpened(map(Fixtures.json("push_fcm_uninstall_check"))))
        assertFalse(Clikgate.handlePushOpened(map(Fixtures.json("push_apns_uninstall_check"))))
        assertFalse(Clikgate.handlePushOpened(map(Fixtures.json("push_app_message"))))
        assertFalse(Clikgate.handlePushOpened(null as Map<String, *>?))
        assertFalse(Clikgate.handlePushOpened(Bundle().apply { putString("cg", "uc") }))
        assertFalse("a flow push is shown, not swallowed", Clikgate.isClikgateMessage(map(Fixtures.json("push_fcm_flow"))))
    }

    @Test
    fun isClikgateMessageWorksWithoutConfigure() {
        assertTrue(Clikgate.isClikgateMessage(mapOf("cg" to "uc")))
    }

    // ---------------------------------------------------------------- release 4 review fixes

    private fun opens() = env.api.calls("POST /v1/sdk/open")

    /** A delivery ID as Clikgate makes it, numbered. */
    private fun deliveryId(n: Int) = "pdl_" + n.toString().padStart(26, '0')

    private fun flowPush(id: String) = mapOf("cg_t" to "fp", "cg_d" to id)

    /** B1: a launch where nothing changed sends no token, with the permission known (the app in front). */
    @Test
    fun relaunchWithThePermissionKnownSendsNoTokenInTheForeground() {
        env.notifications = { "allowed" }
        installed()
        env.core().onForeground()
        Clikgate.setPushToken("tok-1", PushProvider.FCM)
        eventually { pushCalls().size == 1 && env.storage.pushSentHash != null }
        assertEquals("allowed", env.api.body(pushCalls()[0]).getString("notifications"))
        val sent = env.storage.pushSentHash

        env.relaunch()
        env.core().onForeground()
        eventually { opens().isNotEmpty() }
        settle(300)
        assertEquals("nothing changed: no token sent", 1, pushCalls().size)
        assertEquals(sent, env.storage.pushSentHash)
    }

    /** B1: a process started in the background (a data message, a job) sends no token, nor does the next real launch. */
    @Test
    fun aBackgroundStartWithThePermissionKnownSendsNoToken() {
        env.notifications = { "allowed" }
        installed()
        env.core().onForeground()
        Clikgate.setPushToken("tok-1", PushProvider.FCM)
        eventually { pushCalls().size == 1 && env.storage.pushSentHash != null }
        val sent = env.storage.pushSentHash

        env.relaunch() // no foreground
        settle(500)
        assertEquals("nothing changed: no token sent", 1, pushCalls().size)
        assertEquals("the stored hash still has the permission", sent, env.storage.pushSentHash)

        env.relaunch()
        env.core().onForeground()
        eventually { opens().isNotEmpty() }
        settle(300)
        assertEquals(1, pushCalls().size)
    }

    /** B1: the first token of a launch made before any foreground already carries the permission. */
    @Test
    fun aTokenSetBeforeTheFirstForegroundCarriesThePermission() {
        env.notifications = { "denied" }
        installed()
        Clikgate.setPushToken("tok-1", PushProvider.FCM)
        eventually { pushCalls().size == 1 }
        assertEquals("denied", env.api.body(pushCalls()[0]).getString("notifications"))
        env.core().onForeground()
        settle(300)
        assertEquals("the foreground reads the same: nothing sent", 1, pushCalls().size)
    }

    /** S5: a permission read that throws doesn't drop the foreground's work, and nothing reaches the app. */
    @Test
    fun aPermissionReadThatThrowsLosesNothing() {
        env.notifications = { throw SecurityException("the system server went away") }
        installed()
        env.relaunch()
        env.core().onForeground()
        eventually { opens().size == 1 }
        Clikgate.setPushToken("tok-1", PushProvider.FCM)
        eventually { pushCalls().size == 1 }
        assertFalse(env.api.body(pushCalls()[0]).has("notifications"))
    }

    /** S3: the same opt-out, set again and again while the server refuses the token, sends nothing more. */
    @Test
    fun theSameOptOutOrTokenSetAgainWhileTheServerRefusesSendsNothingMore() {
        installed()
        Clikgate.setPushOptOut(true)
        env.api.on("POST /v1/sdk/push-token", MockResponse().setResponseCode(500))
        Clikgate.setPushToken("tok-1", PushProvider.FCM)
        eventually { pushCalls().size == 5 }
        settle(200)
        repeat(3) { Clikgate.setPushOptOut(true) }
        settle(300)
        assertEquals(5, pushCalls().size)
        repeat(3) { Clikgate.setPushToken("tok-1", PushProvider.FCM) }
        settle(300)
        assertEquals(5, pushCalls().size)
        // A real change is still sent
        env.api.on("POST /v1/sdk/push-token", FakeApi.ok("""{"ok":true}"""))
        Clikgate.setPushOptOut(false)
        eventually { pushCalls().size == 6 }
        assertFalse(env.api.body(pushCalls()[5]).getBoolean("opt_out"))
    }

    /** S1: the same open passed twice, and again after a restart, is one call. */
    @Test
    fun theSameOpenIsReportedOnceAlsoAfterARestart() {
        env.api.on("POST /v1/sdk/push/opened", FakeApi.ok("""{"ok":true}"""))
        installed()
        assertTrue(Clikgate.handlePushOpened(flowPush(deliveryId(1))))
        assertTrue(Clikgate.handlePushOpened(flowPush(deliveryId(1))))
        eventually { openedCalls().size == 1 }
        settle(200)
        Clikgate.handlePushOpened(flowPush(deliveryId(1)))
        env.relaunch()
        Clikgate.handlePushOpened(flowPush(deliveryId(1)))
        settle(300)
        assertEquals(1, openedCalls().size)
        // Another push is its own open
        Clikgate.handlePushOpened(flowPush(deliveryId(2)))
        eventually { openedCalls().size == 2 }
        assertEquals(deliveryId(2), env.api.body(openedCalls()[1]).getString("delivery_id"))
    }

    /** S1: an app that calls handleIntent and then handlePushOpened(intent.extras) for one tap reports it once. */
    @Test
    fun handleIntentThenHandlePushOpenedWithTheExtrasIsOneCall() {
        env.api.on("POST /v1/sdk/push/opened", FakeApi.ok("""{"ok":true}"""))
        installed()
        val intent = android.content.Intent(android.content.Intent.ACTION_MAIN).apply {
            putExtra("cg_t", "fp"); putExtra("cg_d", deliveryId(7))
        }
        Clikgate.handleIntent(null, intent)
        Clikgate.handlePushOpened(intent.extras)
        eventually { openedCalls().size == 1 }
        settle(300)
        assertEquals(1, openedCalls().size)
    }

    /** S1: before configure too (both calls wait for the SDK, then count as one). */
    @Test
    fun handleIntentThenHandlePushOpenedBeforeConfigureIsOneCall() {
        env.api.on("POST /v1/sdk/push/opened", FakeApi.ok("""{"ok":true}"""))
        val intent = android.content.Intent(android.content.Intent.ACTION_MAIN).apply {
            putExtra("cg_t", "fp"); putExtra("cg_d", deliveryId(8))
        }
        Clikgate.handleIntent(null, intent)
        Clikgate.handlePushOpened(intent.extras)
        installed()
        eventually { openedCalls().size == 1 }
        settle(300)
        assertEquals(1, openedCalls().size)
    }

    /** S1: a delivery ID Clikgate didn't make is not reported. */
    @Test
    fun aMalformedDeliveryIdIsNotReported() {
        env.api.on("POST /v1/sdk/push/opened", FakeApi.ok("""{"ok":true}"""))
        installed()
        assertFalse(Clikgate.handlePushOpened(flowPush("pdl_short")))
        assertFalse(Clikgate.handlePushOpened(flowPush("pdl_01jabcdefghjkmnpqrstvwxyz0")))
        assertFalse(Clikgate.handlePushOpened(flowPush("xyz_01JABCDEFGHJKMNPQRSTVWXYZ0")))
        val intent = android.content.Intent(android.content.Intent.ACTION_MAIN).apply {
            putExtra("cg_t", "fp"); putExtra("cg_d", "anything an app can send")
        }
        Clikgate.handleIntent(null, intent)
        settle(400)
        assertTrue(openedCalls().isEmpty())
    }

    /** S1: an app that reports a new open in a loop is stopped at 30 an hour. */
    @Test
    fun opensAreCappedAt30AnHour() {
        env.api.on("POST /v1/sdk/push/opened", FakeApi.ok("""{"ok":true}"""))
        installed()
        for (i in 1..35) {
            Clikgate.handlePushOpened(flowPush(deliveryId(i)))
            if (i <= 30) eventually { openedCalls().size == i }
        }
        settle(400)
        assertEquals(30, openedCalls().size)
    }

    /** Retries of an open: a 5xx stops at 5 attempts, a 4xx is sent once. */
    @Test
    fun anOpenIsTriedFiveTimesOnA5xxAndOnceOnA4xx() {
        env.api.on("POST /v1/sdk/push/opened", MockResponse().setResponseCode(503))
        installed()
        Clikgate.handlePushOpened(flowPush(deliveryId(1)))
        eventually { openedCalls().size == 5 }
        settle(300)
        assertEquals(5, openedCalls().size)
        env.api.on("POST /v1/sdk/push/opened", FakeApi.errorCode(400, "invalid_parameter", "delivery_id"))
        Clikgate.handlePushOpened(flowPush(deliveryId(2)))
        eventually { openedCalls().size == 6 }
        settle(300)
        assertEquals(6, openedCalls().size)
    }

    /** N2: `Retry-After: 0` waits the normal backoff, not no time at all. */
    @Test
    fun aServerWaitOfZeroIsNotRetriedAtOnce() {
        env.backoff = com.clikgate.internal.Backoff(baseMs = 1_500, maxMs = 1_500, jitter = 0.0)
        env.api.on(
            "POST /v1/sdk/push/opened",
            FakeApi.error(503, """{"error":{"type":"api_error","code":"unavailable","message":"busy"}}""").setHeader("Retry-After", "0"),
            FakeApi.ok("""{"ok":true}"""),
        )
        installed()
        Clikgate.handlePushOpened(flowPush(deliveryId(1)))
        eventually { openedCalls().size == 1 }
        settle(500)
        assertEquals("not retried at once", 1, openedCalls().size)
        eventually(5_000) { openedCalls().size == 2 }
    }

    /** N3: a server that asks for a wait of an hour: the open gives up, and the next open is not stuck behind it. */
    @Test
    fun aLongServerWaitDoesNotHoldTheNextOpen() {
        env.api.on(
            "POST /v1/sdk/push/opened",
            FakeApi.error(429, """{"error":{"type":"rate_limited","code":"rate_limited","message":"later"}}""").setHeader("Retry-After", "3600"),
            FakeApi.ok("""{"ok":true}"""),
        )
        installed()
        Clikgate.handlePushOpened(flowPush(deliveryId(1)))
        eventually { openedCalls().size == 1 }
        Clikgate.handlePushOpened(flowPush(deliveryId(2)))
        eventually { openedCalls().size == 2 }
        assertEquals(deliveryId(2), env.api.body(openedCalls()[1]).getString("delivery_id"))
    }

    /**
     * Extras whose parcel holds a value no class loader can read: reading any key throws, as it does on a phone for
     * a Parcelable the app's class loader doesn't know.
     */
    private fun unreadableBundle(): Bundle {
        val inner = Parcel.obtain()
        inner.writeInt(1) // one entry
        inner.writeString("cg_t")
        inner.writeInt(-999) // a value type Android doesn't know
        val length = inner.dataSize()
        val p = Parcel.obtain()
        p.writeInt(length)
        p.writeInt(0x4C444E42) // a Java bundle
        p.appendFrom(inner, 0, length)
        p.setDataPosition(0)
        return p.readBundle(javaClass.classLoader)!!
    }

    /** S2: a bundle that can't be read gives false and throws nothing into the app. */
    @Test
    fun extrasThatCannotBeReadGiveFalseAndThrowNothing() {
        assertThrows(RuntimeException::class.java) { unreadableBundle().getString("cg_t") }
        installed()
        assertFalse(Clikgate.handlePushOpened(unreadableBundle()))
        assertFalse(Clikgate.isClikgateMessage(unreadableBundle()))
        settle(200)
        assertTrue(openedCalls().isEmpty())
    }
}
