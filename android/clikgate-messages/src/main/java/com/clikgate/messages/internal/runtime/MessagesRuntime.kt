package com.clikgate.messages.internal.runtime

import android.annotation.SuppressLint
import android.app.Activity
import android.app.ActivityManager
import android.app.Application
import android.content.Context
import android.net.ConnectivityManager
import android.os.StatFs
import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.internal.assets.AssetGate
import com.clikgate.messages.internal.assets.AssetStore
import com.clikgate.messages.internal.assets.HttpAssetFetcher
import com.clikgate.messages.internal.assets.MessageHttp
import com.clikgate.messages.internal.gate.ActivationGate
import com.clikgate.messages.internal.gate.ActiveMode
import com.clikgate.messages.internal.gate.Compatibility
import com.clikgate.messages.internal.gate.CoreAccess
import com.clikgate.messages.internal.gate.GateListener
import com.clikgate.messages.internal.gate.OffReason
import com.clikgate.messages.internal.gate.OpenedLink
import com.clikgate.messages.internal.gate.PairByClick
import com.clikgate.messages.internal.gate.PairingConfirm
import com.clikgate.messages.internal.gate.RealCore
import com.clikgate.messages.internal.host.ActivityTracker
import com.clikgate.messages.internal.host.OverlayHost
import com.clikgate.messages.internal.story.StoryHost
import com.clikgate.messages.internal.host.ScreenListener
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.layout.Block
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.layout.ResolvedStyle
import com.clikgate.messages.internal.layout.StyleResolver
import com.clikgate.messages.internal.place.PlaceController
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.StateStore
import com.clikgate.messages.internal.safety.WorkClock
import com.clikgate.messages.internal.view.Mounter
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicLong

/** Made the first time it is asked for, and again after a reset (tests). */
internal class Once<T : Any>(private val make: () -> T) {
    @Volatile
    private var value: T? = null

    fun get(): T = value ?: synchronized(this) { value ?: make().also { value = it } }

    val made: Boolean get() = value != null

    fun reset() {
        value = null
    }
}

/**
 * The module's one instance: the gate, the threads, the stores and the places, and the slots the rest of the
 * module plugs into.
 *
 * Starting it ([attach]) costs a callback registration and a few memory reads on the main thread, and no network
 * call. Once a launch the gate then looks, off the main thread, whether the phone was paired for previews (a small
 * file of the add-on's own, which is read when it is there and never made by looking). Everything heavier is made
 * the first time the activation gate opens, off the main thread.
 */
internal object MessagesRuntime {
    @JvmField val tracker = ActivityTracker()
    @JvmField val places = CopyOnWriteArrayList<PlaceController>()
    @JvmField val components = BlockComponents()
    private val showIds = AtomicLong(1)

    @Volatile private var app: Application? = null
    @Volatile private var installed = false

    /** The core SDK (replaced in tests). */
    @Volatile @JvmField var core: CoreAccess = RealCore

    /** The clock the gate goes by: how long a pairing lasts, a pause for safety (replaced in tests). */
    @Volatile @JvmField var clock: () -> Long = System::currentTimeMillis

    // The slots the rest of the module fills in (see MessageFeatures)
    @Volatile @JvmField var source: MessageSource? = null
    @Volatile @JvmField var styles: StyleResolver? = null
    @Volatile @JvmField var actions: ActionPerformer? = null
    @Volatile @JvmField var display: DisplayListener? = null
    @Volatile @JvmField var overlayChrome: OverlayChrome? = null
    @Volatile @JvmField var carouselChrome: CarouselChrome? = null
    @Volatile @JvmField var storyChrome: StoryChrome? = null
    @Volatile @JvmField var storyListener: StoryListener? = null

    /**
     * False while the app's host lets no pop-up message over the app (an app made with another framework, whose
     * own overlay host isn't on the screen). True in every other app.
     */
    @Volatile @JvmField var popUps = true

    private val stateOnce = Once { StateStore(File(context().noBackupFilesDir, StateStore.FILE_NAME)) }

    /** The activation gate and the off switches. */
    @JvmField val gate = ActivationGate(
        object : CoreAccess {
            override val configured: Boolean get() = core.configured
            override fun featureOn(): Boolean = core.featureOn()
            override fun context(callback: (ClikgateRequestContext?) -> Unit) = core.context(callback)
            override fun reportOff() = core.reportOff()
            override fun lastLink(): OpenedLink? = core.lastLink()
        },
        { if (app == null) null else stateOnce.get() },
        { clock() },
        hasKeys = { signingKeys.isNotEmpty() },
    ).also {
        it.onSdkTooOld = { tellSdkTooOld(it) }
        it.asleepCheck = { mode -> com.clikgate.messages.internal.manifest.Updates.asleepCheck(mode) }
        it.front = { tracker.foreground }
    }

    /** Pairing by the dashboard's pairing link, which asks the person first. Main thread. */
    @JvmField val pairByClick = PairByClick({ core }, gate, { http }, { if (tracker.foreground) tracker.current else null })

    /**
     * The add-on didn't start because the Clikgate SDK in the app is older than it needs. Clikgate is told once
     * (the add-on's version, the SDK's, and the oldest SDK the add-on works with), so "Check my setup" in the
     * dashboard can say what to update. Nothing else is sent, and nothing else of the module runs.
     */
    private fun tellSdkTooOld(sdk: String?) {
        // An SDK too old to say its version is too old to be asked for a call
        if (sdk == null) return
        val body = "{\"engage_version\":\"" + Compatibility.ENGAGE + "\",\"clikgate_sdk_version\":\"" + sdk +
            "\",\"requires_clikgate_sdk\":\"" + Compatibility.SDK_MIN + "\"}"
        MessageThreads.onNetwork { http.call("POST", "/v1/sdk/inapp/report", body.toByteArray(Charsets.UTF_8), emptyMap(), 4 * 1024) }
    }

    /**
     * The organisation's public keys the app was given (`cgpk_…`), as text: read (off the main thread) when the
     * module wakes. Empty: the module stays off.
     */
    @Volatile @JvmField var signingKeys: List<String> = emptyList()

    private val memoryOnce = Once {
        val manager = context().getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val low = manager != null && (manager.isLowRamDevice || manager.memoryClass <= LOW_MEMORY_CLASS_MB)
        ImageMemory(Runtime.getRuntime().maxMemory(), low).also { m -> Safety.onMemoryPressure = Runnable { m.dropAll() } }
    }
    private val mounterOnce = Once { Mounter(components) }
    private val pipelineOnce = Once {
        val resolver = object : StyleResolver {
            override fun resolve(block: Block, mode: DesignMode, root: Boolean, env: RenderEnvironment): ResolvedStyle =
                (styles ?: throw Refused(SkipReason.INTERNAL_ERROR)).resolve(block, mode, root, env)
        }
        MessagePipeline(LayoutEngine(components, resolver), memory, gate)
    }
    private val overlayOnce = Once {
        OverlayHost(tracker, pipeline, mounter, ::nextShowId).also { host ->
            host.chrome = overlayChrome
            host.carousels = carouselChrome
            host.actions = actions
            host.listener = display
            host.allowed = { popUps }
            host.onChanged = { surroundings() }
            host.busy = { storiesOnce.made && stories.showing }
        }
    }
    private val storiesOnce: Once<StoryHost> = Once {
        StoryHost(tracker, pipeline, mounter, memory.lowMemoryPhone, ::nextShowId).also { host ->
            host.chrome = storyChrome
            host.actions = actions
            host.listener = display
            host.stories = storyListener
            host.allowed = { popUps }
            host.onChanged = { surroundings() }
            host.busy = { overlayOnce.made && overlay.showing }
        }
    }
    private val httpOnce = Once { MessageHttp(core) }
    private val assetStoreOnce = Once {
        AssetStore(File(context().cacheDir, AssetStore.DIR_NAME), { StatFs(context().cacheDir.path).availableBytes })
    }
    private val assetsOnce = Once {
        AssetGate(assetStore, HttpAssetFetcher(http), ::metered, allowed = { gate.mayShow }).also { it.onStored = { invalidate() } }
    }

    val memory: ImageMemory get() = memoryOnce.get()
    val mounter: Mounter get() = mounterOnce.get()
    val pipeline: MessagePipeline get() = pipelineOnce.get()

    /** Bottom sheets, dialogs and full-screen messages. Main thread. */
    val overlay: OverlayHost get() = overlayOnce.get()

    /** Stories: one at a time, full-screen, over the screen in front. Main thread. */
    val stories: StoryHost get() = storiesOnce.get()
    val http: MessageHttp get() = httpOnce.get()
    val assetStore: AssetStore get() = assetStoreOnce.get()

    /** The asset gate: which images are on the phone, and the downloads of those that aren't. */
    val assets: AssetGate get() = assetsOnce.get()

    /** True while the module is on (the gate is open): only then is anything read or fetched. */
    val active: Boolean get() = gate.isActive

    /** True while messages may be drawn and their images downloaded: on, and not paused by the organisation. */
    val mayShow: Boolean get() = gate.mayShow

    val storyShowing: Boolean get() = storiesOnce.made && stories.showing

    val overlayShowing: Boolean get() = (overlayOnce.made && overlay.showing) || (storiesOnce.made && stories.showing)

    /** True while a pop-up message is on the screen, over whatever the places show. */
    val overlayCovering: Boolean get() = (overlayOnce.made && overlay.covering) || (storiesOnce.made && stories.covering)

    /** The pop-up message that is up and staying, if any. Main thread. */
    val overlayShown: MessageRef? get() = if (overlayOnce.made) overlay.shown else null

    /** The pop-up message that is on its way but not up yet, if any. Main thread. */
    val overlayPending: MessageRef? get() = if (overlayOnce.made) overlay.pending else null

    val attached: Boolean get() = app != null

    /**
     * The number of the next showing. Pop-ups and places draw from this one counter: whoever counts views keeps
     * what it knows of a showing under its number, so no two showings of a launch may share one.
     */
    fun nextShowId(): Long = showIds.getAndIncrement()

    private fun context(): Application = app ?: throw IllegalStateException()

    /** Starts following the app's screens and looks at the gate. Safe to call again and again, from any thread. */
    fun attach(context: Context) {
        if (installed) return
        val application = context.applicationContext as? Application ?: return
        if (!MessageThreads.isMain()) {
            MessageThreads.postMain({ Guard.mainDo(GuardSite.LIFECYCLE, null) { attach(application) } })
            return
        }
        installed = true
        app = application
        tracker.install(application)
        tracker.addListener(Screens)
        gate.addListener(Gate)
        gate.rememberSwitch()
        gate.evaluate()
        lookAgain()
        // An app that starts the add-on with a screen already up hears of no coming to the front
        pairByClick.appInFront()
    }

    /**
     * The add-on was started with [activity] already in front (an app made with another framework starts it from
     * its own code): the module learns of that screen as if it had seen it start and come to the front. Any thread.
     */
    fun arrived(activity: Activity) {
        MessageThreads.onMain { tracker.arrived(activity) }
    }

    /** The core's config may arrive a moment after the app starts: look at the gate again shortly, twice. */
    private fun lookAgain() {
        for (delay in RECHECK_MS) {
            MessageThreads.postMain({ Guard.mainDo(GuardSite.LIFECYCLE, null) { gate.evaluate() } }, delay)
        }
    }

    /**
     * Something that decides what is shown changed (the manifest, an image arrived, the language, a limit): every
     * place on screen asks again. Any thread.
     */
    fun invalidate() {
        MessageThreads.onMain { for (p in places) p.refresh() }
    }

    private fun surroundings() {
        val under = overlayShowing
        val front = tracker.foreground
        for (p in places) p.surroundings(under, front)
    }

    // The permission comes with the core SDK's manifest; an app that removed it gets "metered" (the careful answer)
    @SuppressLint("MissingPermission")
    private fun metered(): Boolean = try {
        (context().getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager).isActiveNetworkMetered
    } catch (_: Throwable) {
        true
    }

    private object Screens : ScreenListener {
        override fun onResumed(activity: Activity) {
            gate.evaluate()
        }

        override fun onDestroyed(activity: Activity) {
            // A pairing question that is up on this screen goes with it
            PairingConfirm.screenGone(activity)
        }

        override fun onForeground(foreground: Boolean) {
            // Whoever measures time by the clock is told: it means nothing while the app is away
            WorkClock.inFront(foreground)
            // Did the dashboard's pairing link bring the person here? Asked also while nothing is published
            if (foreground) pairByClick.appInFront() else pairByClick.appAway()
            surroundings()
            if (!foreground || !active) return
            // What was given back for memory while the app was away comes back where it was
            if (emptied) {
                emptied = false
                invalidate()
            }
            MessageThreads.onState { assets.retry() }
        }

        override fun onMemory(critical: Boolean) {
            if (!active) return
            if (!critical) {
                memory.tightUntil = System.currentTimeMillis() + TIGHT_MS
                return
            }
            // In front, the person loses a message they were looking at: that is reported. In the background the
            // system asks every app for memory as a matter of course: the views and images are given back, but
            // nothing failed, so nothing is reported and no message is kept away
            val front = tracker.foreground
            if (!front) emptied = true
            Safety.lowMemory(report = front)
        }
    }

    /** Messages were taken down for memory while the app was in the background: places fill again on return. */
    @Volatile private var emptied = false

    private object Gate : GateListener {
        @Volatile @JvmField var wired = false

        override fun onActive(mode: ActiveMode) {
            if (!wired) {
                wired = true
                // The rest of the module plugs in the first time the gate opens, never at startup
                MessageFeatures.install(MessagesRuntime)
            }
            MessageFeatures.onActive(mode)
            invalidate()
        }

        override fun onDormant(reason: OffReason) {
            MessageFeatures.onDormant(reason)
            invalidate()
        }

        override fun onModeChanged() {
            MessageFeatures.onModeChanged()
            MessageThreads.onWork { assetStore.clear() }
        }

        override fun onPaired() {
            MessageFeatures.onPaired()
        }

        override fun onUnpaired() {
            MessageFeatures.onUnpaired()
        }

        override fun onPaused(paused: Boolean) {
            MessageFeatures.onPaused(paused)
            // Downloads that waited for the pause to end go on
            if (!paused && assetsOnce.made) assets.retry()
            invalidate()
        }
    }

    /** Tests only: a module that has never been touched. */
    fun resetForTests() {
        Safety.hideAll()
        places.clear()
        source = null
        styles = null
        actions = null
        display = null
        overlayChrome = null
        carouselChrome = null
        storyChrome = null
        storyListener = null
        LocalValues.resetForTests()
        popUps = true
        components.clear()
        signingKeys = emptyList()
        core = RealCore
        clock = System::currentTimeMillis
        gate.resetForTests()
        PairingConfirm.resetForTests()
        pairByClick.resetForTests()
        Gate.wired = false
        tracker.resetForTests(app)
        installed = false
        app = null
        emptied = false
        WorkClock.frontSince = System.nanoTime()
        showIds.set(1)
        PlaceController.resetForTests()
        for (once in arrayOf(stateOnce, memoryOnce, mounterOnce, pipelineOnce, overlayOnce, storiesOnce, httpOnce, assetStoreOnce, assetsOnce)) once.reset()
    }

    private const val LOW_MEMORY_CLASS_MB = 96
    private const val TIGHT_MS = 60_000L
    private val RECHECK_MS = longArrayOf(2_000L, 10_000L)
}
