package com.clikgate.richpush

import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.clikgate.ClikgateError
import com.clikgate.ClikgateRequestContext
import com.clikgate.ClikgateResult
import com.clikgate.richpush.internal.Drawer
import com.clikgate.richpush.internal.Engine
import com.clikgate.richpush.internal.Net
import com.clikgate.richpush.internal.Push
import com.clikgate.richpush.internal.Settings
import com.clikgate.richpush.testkit.Designs
import com.clikgate.richpush.testkit.FakeNet
import com.clikgate.richpush.testkit.TestKeys
import com.clikgate.richpush.testkit.roomyNetwork
import java.io.File
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf

/**
 * A push that starts an app whose own code (Flutter's `main()`) hasn't configured the Clikgate SDK yet: the add-on
 * calls with what the core gave it last, so the design is drawn and its events kept, unless the core said no.
 */
@RunWith(RobolectricTestRunner::class)
internal class ColdStartTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    private val saved = File(context.noBackupFilesDir, "clikgate_rpc/reach.json")
    private val fake = FakeNet()

    private fun failure(code: String): ClikgateResult<ClikgateRequestContext> = ClikgateResult.Failure(ClikgateError(code, "test"))

    /** The core as it answers in a process where nothing configured it. */
    private val cold = object : Net(context) {
        override fun context(waitMs: Long): ClikgateRequestContext? = resolve(failure(ClikgateError.NOT_CONFIGURED))

        override fun call(ctx: ClikgateRequestContext, method: String, path: String, body: ByteArray?, maxBytes: Int, timeMs: Long, etag: String?): Answer? =
            fake.call(ctx, method, path, body, maxBytes, timeMs, etag)
    }

    @Before
    fun setUp() {
        roomyNetwork(context)
        Settings.keys = TestKeys.PUBLIC
        saved.delete()
        fake.answer("/v1/sdk/rich-push/events", 200, "{}")
        fake.answer("/v1/sdk/rich-push/designs/${Designs.ID}?v=3", 200, Designs.envelope(Designs.document(Designs.bigImage())).toString())
        fake.answer("/v1/sdk/rich-push/assets/${Designs.PNG_SHA}", 200, Designs.PNG)
    }

    @After
    fun tearDown() {
        Settings.keys = emptyList()
        saved.delete()
    }

    private fun shown(): Notification? = shadowOf(manager).getNotification(Drawer.tag(Designs.GROUP), Drawer.ID)

    @Test
    fun whatTheCoreGaveIsKeptWithoutTheIdentity() {
        Net(context).resolve(ClikgateResult.Success(Designs.LIVE))
        val o = JSONObject(saved.readText())
        assertEquals(Designs.LIVE.sdkKey, o.getString("sdk_key"))
        assertEquals(Designs.LIVE.installationId, o.getString("installation_id"))
        assertEquals(Designs.LIVE.apiBaseUrl, o.getString("api"))
        assertFalse(saved.readText().contains("token-never-sent"))
        assertFalse(saved.readText().contains("user-never-sent"))
        val back = Net(context).resolve(failure(ClikgateError.NOT_CONFIGURED))!!
        assertEquals(Designs.LIVE.sdkKey, back.sdkKey)
        assertEquals(Designs.LIVE.installationId, back.installationId)
        assertNull(back.identityToken)
        assertNull(back.customerUserId)
    }

    @Test
    fun aPushThatStartsTheAppIsDrawnAndReported() {
        Net(context).resolve(ClikgateResult.Success(Designs.LIVE))
        val engine = Engine(context, cold) { Designs.NOW }
        engine.handle(Push.read(Designs.push(), Designs.NOW)!!)
        assertEquals("Your reward of your reward is ready", shown()?.extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString())
        assertTrue(fake.calls.any { it.second == "/v1/sdk/rich-push/events" && it.third!!.contains("rich_push_shown") })
    }

    @Test
    fun withNothingGivenBeforeThePlainVersionShowsAndItsEventWaits() {
        val engine = Engine(context, cold) { Designs.NOW }
        engine.handle(Push.read(Designs.push(), Designs.NOW)!!)
        assertEquals("Your reward is ready", shown()?.extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString())
        assertTrue(fake.calls.isEmpty())
        engine.flush(Designs.LIVE, Designs.NOW + 10_000L)
        assertTrue(fake.calls.any { it.third?.contains("rich_push_fallback") == true })
    }

    @Test
    fun anOptOutForgetsWhatTheCoreGave() {
        Net(context).resolve(ClikgateResult.Success(Designs.LIVE))
        for (code in listOf(ClikgateError.OPTED_OUT, ClikgateError.CONSENT_REQUIRED, ClikgateError.INVALID_SDK_KEY)) {
            Net(context).resolve(ClikgateResult.Success(Designs.LIVE))
            val net = Net(context)
            assertNull(net.resolve(failure(code)))
            assertTrue(net.refused)
            assertFalse(saved.exists())
            assertNull(Net(context).resolve(failure(ClikgateError.NOT_CONFIGURED)))
        }
    }

    @Test
    fun aCoreThatIsMerelySlowUsesNothingSaved() {
        Net(context).resolve(ClikgateResult.Success(Designs.LIVE))
        val net = Net(context)
        assertNull(net.resolve(failure(ClikgateError.INSTALL_PENDING)))
        assertNull(net.resolve(null))
        assertFalse(net.refused)
        assertTrue(saved.exists())
    }
}
