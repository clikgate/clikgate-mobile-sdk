package com.clikgate.messages

import android.app.Activity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import com.clikgate.Clikgate
import com.clikgate.ClikgateDeepLink
import com.clikgate.ClikgateOptions
import com.clikgate.messages.internal.gate.ActivationGate
import com.clikgate.messages.internal.gate.CoreBridge
import com.clikgate.messages.internal.gate.OffReason
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.testkit.MessageTest
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import java.util.concurrent.CopyOnWriteArrayList

/**
 * The message module with the real core SDK underneath, talking to a local server: the module wakes only from
 * the core's own config answer, and until then makes no call of its own.
 */
@RunWith(RobolectricTestRunner::class)
internal class CoreIntegrationTest : MessageTest() {
    private val server = MockWebServer()
    private val paths = CopyOnWriteArrayList<String>()

    @Volatile
    private var messagesOn = false

    @Before
    fun startServer() {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.path!!.substringBefore('?')
                paths.add(path)
                return when (path) {
                    "/v1/sdk/config" -> MockResponse().setBody(
                        """{"app_id":"app_1","environment":"sandbox","link_domains":[],"features":{"deep_linking":true""" +
                            (if (messagesOn) ""","inapp_messages":true""" else "") + "}}",
                    )
                    else -> MockResponse().setBody("{}")
                }
            }
        }
        server.start()
        resetCore()
    }

    @After
    fun stopServer() {
        resetCore()
        server.shutdown()
    }

    /** The core is one object per process: tests start it afresh. */
    private fun resetCore() {
        Clikgate::class.java.declaredMethods.first { it.name.startsWith("resetForTesting") }.apply { isAccessible = true }.invoke(Clikgate)
    }

    private fun configureCore(key: String = "cg_sdk_test_integration") {
        Clikgate.configure(app, key, ClikgateOptions(apiBaseUrl = server.url("/").toString().trimEnd('/')))
    }

    private fun screenWithPlace(): ClikgatePlaceView {
        val controller = Robolectric.buildActivity(Activity::class.java)
        val activity = controller.get()
        val root = FrameLayout(activity)
        val place = ClikgatePlaceView(activity)
        place.placeKey = "home_top"
        root.addView(place, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        activity.setContentView(root)
        controller.setup()
        idle()
        return place
    }

    private fun messageCalls() = paths.filter { it.startsWith("/v1/sdk/inapp") }

    @Test
    fun withNoPublishedMessageTheModuleMakesNoCallAndStartsNoThread() {
        configureCore()
        ClikgateMessages.setSigningKeys(com.clikgate.messages.testkit.TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        val place = screenWithPlace()
        await(what = "the core to fetch its config") { paths.contains("/v1/sdk/config") }
        // The module looks at the switch again a few seconds after the start: still off
        advance(12_000)
        settle(300)
        assertFalse(MessagesRuntime.active)
        assertEquals(OffReason.NOT_PUBLISHED, MessagesRuntime.gate.offReason)
        assertEquals("no call to the in-app message API", emptyList<String>(), messageCalls())
        assertEquals(View.GONE, place.visibility)
        // A test key is asked (in memory) whether this phone was paired before; that read is the module's only thread
        assertTrue("threads: ${MessageThreads.threadsStarted}", MessageThreads.threadsStarted <= 1)
    }

    @Test
    fun aLiveKeyWithNothingPublishedLooksOnceForASavedPairingAndMakesNoCall() {
        configureCore("cg_sdk_live_integration")
        ClikgateMessages.setSigningKeys(com.clikgate.messages.testkit.TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        screenWithPlace()
        await { paths.contains("/v1/sdk/config") }
        advance(12_000)
        settle(300)
        assertFalse(MessagesRuntime.active)
        // The one look, off the main thread, whether this phone was paired in an earlier launch
        assertTrue("threads: ${MessageThreads.threadsStarted}", MessageThreads.threadsStarted <= 1)
        assertEquals(emptyList<String>(), messageCalls())
    }

    @Test
    fun theFirstPublishedMessageWakesTheModuleThroughTheCoresOwnConfig() {
        messagesOn = true
        configureCore()
        ClikgateMessages.setSigningKeys(com.clikgate.messages.testkit.TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        screenWithPlace()
        await(what = "the core to fetch its config") { paths.contains("/v1/sdk/config") }
        // No call of the module's own told it: it read the core's switch when it looked again
        await(what = "the module to wake") {
            advance(500)
            MessagesRuntime.active
        }
        assertEquals(ActivationGate.MODE_TEST, MessagesRuntime.gate.current!!.mode)
        assertEquals(emptyList<String>(), messageCalls())

        // The server later answers "off" (paused, stopped): the module sleeps and the core fetches its config again
        val configs = paths.count { it == "/v1/sdk/config" }
        messagesOn = false
        MessageThreads.onState { MessagesRuntime.gate.serverSaysOff() }
        await(what = "the module to sleep") { !MessagesRuntime.active }
        await(what = "the core to ask for its config again") { paths.count { it == "/v1/sdk/config" } > configs }
        advance(12_000)
        settle(200)
        assertFalse(MessagesRuntime.active)
    }

    @Test
    fun theOffSwitchWorksBeforeTheModuleEvenKnowsTheApp() {
        messagesOn = true
        ClikgateMessages.setEnabled(false)
        configureCore()
        ClikgateMessages.setSigningKeys(com.clikgate.messages.testkit.TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        screenWithPlace()
        await { paths.contains("/v1/sdk/config") }
        advance(12_000)
        settle(300)
        assertFalse(MessagesRuntime.active)
        assertFalse(ClikgateMessages.isEnabled)
        assertEquals(emptyList<String>(), messageCalls())
        ClikgateMessages.setEnabled(true)
        await { MessagesRuntime.active }
    }

    @Test
    fun aMessagesButtonReachesTheAppsOwnDeepLinkListenerWithoutANetworkCall() {
        configureCore()
        await { paths.contains("/v1/sdk/config") }
        val received = CopyOnWriteArrayList<ClikgateDeepLink>()
        CoreBridge.resetForTests()
        assertTrue(CoreBridge.available())
        assertTrue("whether the app listens can be told from this core", CoreBridge.listenerKnown())
        // The app gave the core no listener yet: the page can't reach it, so the button's fallback opens instead,
        // and nothing is left waiting to jump out when a listener arrives later
        assertFalse(CoreBridge.hasListener())
        assertFalse(CoreBridge.deliver("/too/early", emptyMap()))
        Clikgate.onDeepLink { received.add(it) }
        settle(200)
        assertTrue("nothing was kept for later", received.isEmpty())
        assertTrue(CoreBridge.hasListener())
        val before = paths.size
        assertTrue(CoreBridge.deliver("/wallet/fund", mapOf("amount" to "5000")))
        await(what = "the deep link") { received.isNotEmpty() }
        val link = received.single()
        assertEquals("/wallet/fund", link.path)
        assertEquals(mapOf<String, Any?>("amount" to "5000"), link.data)
        assertEquals("in_app_message", link.matchType)
        assertFalse(link.isDeferred)
        assertNull("no click is invented for it", link.clickId)
        settle(200)
        assertEquals("opening a page from a message asks the server nothing", emptyList<String>(), paths.drop(before).filter { it.contains("resolve") })
    }
}
