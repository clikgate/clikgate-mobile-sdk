package com.clikgate

import android.os.Bundle
import okhttp3.mockwebserver.MockResponse
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
}
