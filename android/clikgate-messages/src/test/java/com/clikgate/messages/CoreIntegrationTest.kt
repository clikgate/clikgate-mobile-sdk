package com.clikgate.messages

import android.app.Activity
import android.content.DialogInterface
import android.content.Intent
import android.net.Uri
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
import com.clikgate.messages.testkit.TestKeys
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
import org.robolectric.shadows.ShadowAlertDialog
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

    /** The organisation's link domains, as the config names them, and what Clikgate answers about a link. */
    @Volatile
    private var linkDomains = ""

    @Volatile
    private var resolved = "{}"
    private val bodies = CopyOnWriteArrayList<Pair<String, String>>()

    @Before
    fun startServer() {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.path!!.substringBefore('?')
                // The body before the path: a test that has seen a call's path finds its body too
                bodies.add(path to request.body.readUtf8())
                paths.add(path)
                return when (path) {
                    "/v1/sdk/config" -> MockResponse().setBody(
                        """{"app_id":"app_1","environment":"sandbox","link_domains":[$linkDomains],"features":{"deep_linking":true""" +
                            (if (messagesOn) ""","inapp_messages":true""" else "") + "}}",
                    )
                    "/v1/sdk/resolve" -> MockResponse().setBody(resolved)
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
        launchCheck()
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
        assertEquals("only the launch's one small check", listOf("/v1/sdk/inapp/version"), messageCalls())
        assertEquals(View.GONE, place.visibility)
        // A test key is asked (in memory) whether this phone was paired before, and the launch's check is made
        assertTrue("threads: ${MessageThreads.threadsStarted}", MessageThreads.threadsStarted <= 2)
    }

    @Test
    fun aLiveKeyWithNothingPublishedLooksOnceForASavedPairingAndMakesNoCall() {
        launchCheck()
        configureCore("cg_sdk_live_integration")
        ClikgateMessages.setSigningKeys(com.clikgate.messages.testkit.TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        screenWithPlace()
        await { paths.contains("/v1/sdk/config") }
        advance(12_000)
        settle(300)
        assertFalse(MessagesRuntime.active)
        // The one look, off the main thread, whether this phone was paired in an earlier launch
        assertTrue("threads: ${MessageThreads.threadsStarted}", MessageThreads.threadsStarted <= 2)
        assertEquals(listOf("/v1/sdk/inapp/version"), messageCalls())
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

    @Test
    fun theDashboardsPairingLinkGoesThroughTheSdkLikeAnyLinkAndThePhoneAsksBeforeItPairs() {
        // The organisation's link domain, and what Clikgate answers about the pairing link on it: a link ID and a
        // click ID that no other link has, and the app's home as the page to open
        linkDomains = "\"links.payease.example\""
        val click = "clk_0000000000ABCDEFGHJKMNPQRS"
        val link = "lnk_PAIR0123456789ABCDEFGHJKMN"
        resolved = """{"matched":true,"match_type":"app_link","click_id":"$click","link":{"id":"$link"},""" +
            """"deep_link":{"url":"https://links.payease.example/_pair/ABCD2345","path":"/","data":{}}}"""
        // The app as people have it from the store, with nothing published
        configureCore("cg_sdk_live_integration")
        ClikgateMessages.setSigningKeys(TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        await { paths.contains("/v1/sdk/config") }
        settle(300)
        val received = CopyOnWriteArrayList<ClikgateDeepLink>()
        Clikgate.onDeepLink { received.add(it) }
        // The app does what it does for every link: it hands the SDK the intent it was opened with. Nothing else
        val opened = Intent(Intent.ACTION_VIEW, Uri.parse("https://links.payease.example/_pair/ABCD2345"))
        val controller = Robolectric.buildActivity(Activity::class.java, opened)
        controller.setup()
        Clikgate.handleIntent(controller.get(), controller.get().intent)
        await(what = "the app's own listener to get the link, as it gets every link") { received.isNotEmpty() }
        assertEquals("/", received.single().path)
        assertEquals(mapOf("cg_click_id" to click, "cg_link_id" to link), Clikgate.attributionMetadata())
        // The add-on finds the pairing link in what the SDK says of the last link, and asks the person
        fun question() = ShadowAlertDialog.getLatestAlertDialog()?.takeIf { it.isShowing }
        await(15_000, "the question") { question() != null }
        settle(300)
        assertTrue("the link alone sent nothing of the add-on's: ${messageCalls()}", messageCalls().isEmpty())
        assertFalse(MessagesRuntime.gate.isPaired)
        question()!!.getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the pairing call") { paths.contains("/v1/sdk/inapp/pair-by-click") }
        val sent = org.json.JSONObject(bodies.first { it.first == "/v1/sdk/inapp/pair-by-click" }.second)
        assertEquals(click, sent.getString("click_id"))
        assertEquals(link, sent.getString("link_id"))
        assertTrue(sent.getString("preview_id").startsWith("pvw_"))
        await(what = "the phone to be a preview phone") { MessagesRuntime.gate.isPaired }
        assertEquals(sent.getString("preview_id"), MessagesRuntime.gate.previewId)
        // An ordinary link afterwards is the app's alone
        resolved = """{"matched":true,"match_type":"app_link","click_id":"clk_01JD3X9K4Q8ZV5T2N6R7W0YBCE","link":{"id":"lnk_01JD3X9K4Q8ZV5T2N6R7W0YBCF"},""" +
            """"deep_link":{"url":"https://links.payease.example/wallet","path":"/wallet/fund","data":{}}}"""
        val calls = messageCalls().count { it.contains("pair") }
        Clikgate.handleIntent(controller.get(), Intent(Intent.ACTION_VIEW, Uri.parse("https://links.payease.example/wallet")))
        await(what = "the ordinary link") { received.size == 2 }
        assertEquals("/wallet/fund", received[1].path)
        controller.pause().stop()
        idle()
        controller.start().resume()
        advance(26_000)
        settle(300)
        assertNull("no question for a link that isn't a pairing link", question())
        assertEquals("and no pairing call", calls, messageCalls().count { it.contains("pair") })
        controller.pause().stop().destroy()
    }
}
