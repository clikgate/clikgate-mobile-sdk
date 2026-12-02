package com.clikgate.messages.testkit

import android.app.Activity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.gate.Compatibility
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.view.MessageSurfaceView
import org.json.JSONObject
import org.junit.After
import org.junit.Before
import org.robolectric.Robolectric
import org.robolectric.android.controller.ActivityController

/**
 * The whole module as an app has it: the real block components, styles, formats' controls, manifest handling,
 * rules, languages, events and actions, against [Backend] (a fake Clikgate API that signs its manifests).
 */
internal abstract class FeatureTest : MessageTest() {
    protected lateinit var backend: Backend
    protected lateinit var core: FakeCore
    protected lateinit var controller: ActivityController<Activity>
    protected lateinit var place: ClikgatePlaceView
    protected var now = 1_780_000_000_000L

    @Before
    fun startBackend() {
        backend = Backend()
        Messages.resetForTests()
        Messages.wireForTests = true
        Messages.clock = { now + (System.nanoTime() - started) / 1_000_000 }
        // One clock for the whole add-on, so a test can let a pairing run out too
        MessagesRuntime.clock = { Messages.clock() }
        // A changed version is fetched at once (the tests of the random wait set their own)
        com.clikgate.messages.internal.manifest.Updates.jitterForTests = { 0L }
        // The module's free space check: a phone with room for images
        org.robolectric.shadows.ShadowStatFs.registerStats(app.cacheDir, 100_000, 100_000, 100_000)
        if (System.getenv("CLIKGATE_TEST_LOG") != null) org.robolectric.shadows.ShadowLog.stream = System.out
    }

    private val started = System.nanoTime()

    /** Closes the screen, if there is one. */
    protected fun closeScreen() {
        try {
            if (::controller.isInitialized) controller.pause().stop().destroy()
        } catch (_: Throwable) {
        }
    }

    @After
    fun stopBackend() {
        closeScreen()
        MessagesRuntime.resetForTests()
        Messages.resetForTests()
        Messages.wireForTests = false
        backend.close()
    }

    /** The module, attached as an app does, with the core saying a message is published ([sdkKey]'s mode). */
    protected fun start(sdkKey: String = "cg_sdk_live_0123456789", screen: Boolean = true, key: String = "home_top"): FakeCore {
        // The Clikgate SDK the add-on is built against, saying its own version as the real one does
        core = FakeCore(feature = true, sdkKey = sdkKey, apiBaseUrl = backend.url, sdkVersion = "android/" + Compatibility.SDK_MIN)
        MessagesRuntime.core = core
        animations(false)
        if (screen) screen(key)
        ClikgateMessages.setSigningKeys(TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        await(what = "the module to wake") { MessagesRuntime.active }
        // The developer's debug log, as in a debuggable build with a test key (its lines are built in every test)
        com.clikgate.messages.internal.safety.MsgLog.debug = true
        return core
    }

    /** A screen with one place across it (360 dp wide). */
    protected fun screen(key: String = "home_top"): Activity {
        controller = Robolectric.buildActivity(Activity::class.java)
        val activity = controller.get()
        val column = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        place = ClikgatePlaceView(activity)
        place.placeKey = key
        column.addView(place, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        activity.setContentView(column)
        controller.setup()
        controller.windowFocusChanged(true)
        idle()
        return activity
    }

    protected fun content(): ViewGroup = controller.get().findViewById(android.R.id.content)

    /**
     * Pairs this phone with the dashboard, as "Preview on my phone" does (a test build or the app from the store):
     * the phone gets its preview ID. A preview of a draft is only ever taken by the phone it was signed for.
     */
    protected fun pairPhone() {
        var paired: Boolean? = null
        ClikgateMessages.pair("ABC123") { paired = it }
        // The phone asks the person holding it first, on the screen in front: "Pair"
        await(what = "the pairing question") { pairingQuestion() != null || paired != null }
        pairingQuestion()?.getButton(android.content.DialogInterface.BUTTON_POSITIVE)?.performClick()
        await(what = "the pairing") { paired == true }
        quiesce()
    }

    /** [value] as a text holds it when it was filled in from outside the signed words: a piece of its own. */
    protected fun piece(value: String): String = "\u2068" + value + "\u2069"

    /**
     * The app is closed: the module is as at a new launch, with nothing but what it kept on the phone. [start]
     * starts it again.
     */
    protected fun closeApp() {
        quiesce()
        closeScreen()
        idle()
        MessagesRuntime.resetForTests()
        com.clikgate.messages.internal.safety.MessageThreads.resetForTests()
        Messages.resetForTests()
        Messages.wireForTests = true
        Messages.clock = { now + (System.nanoTime() - started) / 1_000_000 }
        MessagesRuntime.clock = { Messages.clock() }
        com.clikgate.messages.internal.manifest.Updates.jitterForTests = { 0L }
    }

    /** The question the add-on asks before the phone is paired, while it is on the screen. */
    protected fun pairingQuestion(): android.app.AlertDialog? =
        org.robolectric.shadows.ShadowAlertDialog.getLatestAlertDialog()?.takeIf { it.isShowing }

    /** The message in the place, once it is there. */
    protected fun awaitMessage(what: String = "the message", timeoutMs: Long = 15_000): View {
        await(timeoutMs, what) { place.childCount == 1 && place.visibility == View.VISIBLE }
        idle()
        return place.getChildAt(0)
    }

    protected fun surface(): MessageSurfaceView = place.getChildAt(0) as MessageSurfaceView

    /** Lets the module ask for the manifest again now. */
    protected fun refetch() {
        com.clikgate.messages.internal.safety.MessageThreads.onState { Messages.fetch() }
    }

    protected fun events(type: String): List<JSONObject> = backend.events.filter { it.optString("type") == type }

    /**
     * Every event of [type] the module has made so far: those the server has, and those still waiting on the
     * phone (events are sent a moment after they happen). For checking that something was NOT counted.
     */
    protected fun eventsMade(type: String): List<JSONObject> {
        val waiting = java.util.concurrent.atomic.AtomicReference<List<JSONObject>>()
        com.clikgate.messages.internal.safety.MessageThreads.onState { waiting.set(Messages.waitingEventsForTests()) }
        await(what = "the waiting events") { waiting.get() != null }
        val seen = HashSet<String>()
        return (backend.events + waiting.get()).filter { it.optString("type") == type && seen.add(it.optString("event_id")) }
    }

    /** Lets [ms] pass on the module's own clock and on the main thread's. */
    protected fun pass(ms: Long) {
        now += ms
        advance(ms)
    }
}
