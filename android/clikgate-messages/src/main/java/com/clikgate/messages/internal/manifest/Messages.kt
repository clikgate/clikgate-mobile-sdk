package com.clikgate.messages.internal.manifest

import android.app.Activity
import android.app.ActivityManager
import android.app.Application
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.res.Configuration
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.os.Build
import android.view.View
import com.clikgate.Clikgate
import com.clikgate.messages.internal.actions.ActionLauncher
import com.clikgate.messages.internal.actions.AppPaths
import com.clikgate.messages.internal.actions.TapListener
import com.clikgate.messages.internal.assets.AssetNeed
import com.clikgate.messages.internal.assets.AssetsOf
import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.blocks.Chrome
import com.clikgate.messages.internal.blocks.Fonts
import com.clikgate.messages.ClikgateMessageTheme
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.events.EventQueue
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.gate.ActivationGate
import com.clikgate.messages.internal.gate.Compatibility
import com.clikgate.messages.internal.gate.CoreBridge
import com.clikgate.messages.internal.gate.ActiveMode
import com.clikgate.messages.internal.gate.LinkTarget
import com.clikgate.messages.internal.gate.MessageSeal
import com.clikgate.messages.internal.gate.PairByClick
import com.clikgate.messages.internal.gate.Placeholders
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.gate.SealFailure
import com.clikgate.messages.internal.gate.SealedMessage
import com.clikgate.messages.internal.gate.SigningKeys
import com.clikgate.messages.internal.gate.SigningState
import com.clikgate.messages.internal.host.Covering
import com.clikgate.messages.internal.host.OverlayHost
import com.clikgate.messages.internal.host.OverlayRequest
import com.clikgate.messages.internal.host.ScreenListener
import com.clikgate.messages.internal.layout.Block
import com.clikgate.messages.internal.layout.BlockAddOn
import com.clikgate.messages.internal.layout.CarouselSettings
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.LayoutParser
import com.clikgate.messages.internal.layout.Limits
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.ParsedMessage
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.story.Story
import com.clikgate.messages.internal.story.StoryCircle
import com.clikgate.messages.internal.story.StoryHeader
import com.clikgate.messages.internal.story.StoryHost
import com.clikgate.messages.internal.story.StoryParser
import com.clikgate.messages.internal.story.StoryPart
import com.clikgate.messages.internal.story.StoryRequest
import com.clikgate.messages.internal.story.StoryRow
import com.clikgate.messages.internal.story.StoryTitle
import com.clikgate.messages.internal.runtime.StoryListener
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.runtime.LocalNames
import com.clikgate.messages.internal.runtime.LocalValues
import com.clikgate.messages.internal.runtime.Variables
import com.clikgate.messages.internal.runtime.ActionSource
import com.clikgate.messages.internal.runtime.DisplayListener
import com.clikgate.messages.internal.runtime.MessageSource
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.runtime.PlaceContent
import com.clikgate.messages.internal.runtime.RenderRequest
import com.clikgate.messages.internal.runtime.SlideHost
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.MsgLog
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SmallFiles
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.internal.safety.StateStore
import com.clikgate.messages.internal.theme.AppTheme
import com.clikgate.messages.internal.theme.Styles
import java.io.File
import java.lang.ref.WeakReference
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ScheduledFuture
import org.json.JSONArray
import org.json.JSONObject

/**
 * Everything built on the renderer core, in one place: the manifest (fetched and kept per SDK key and mode; each
 * message in it used only when the organisation's own signature on it verifies),
 * what each place shows (schedule, phone conditions, limits, priority and ties, languages, images ready), when a
 * pop-up message shows (app open, a screen, seconds on a screen, a goal reached, a link that opened the app, the
 * dashboard's "Show now"), follow-ons, the events, the setup report and "Check my setup".
 *
 * Its own state lives on the module's state thread; what the app calls arrives on any thread and is handed over.
 */
internal object Messages : MessageSource, DisplayListener, SkipReporter, TapListener, ScreenListener {
    // ------------------------------------------------------------------------------- set by the app (any thread)
    @Volatile @JvmField var themeSetup: ClikgateMessageTheme? = null
    @Volatile @JvmField var languagesOverride: List<String>? = null
    @Volatile @JvmField var languageOverride: String? = null
    @Volatile @JvmField var screen: String? = null
    @Volatile @JvmField var debugWanted = false
    @Volatile @JvmField var attachCalled = false
    @JvmField val actions = ConcurrentHashMap<String, (Map<String, String>) -> Unit>()
    @JvmField val paths: MutableSet<String> = java.util.Collections.newSetFromMap(ConcurrentHashMap<String, Boolean>())
    private val screens: MutableSet<String> = java.util.Collections.newSetFromMap(ConcurrentHashMap<String, Boolean>())
    private val places = ConcurrentHashMap<String, String>()

    /** Tests: wire the module to a core that isn't the real one. */
    @Volatile @JvmField var wireForTests = false
    /** The click that last opened the app, from the core (replaced in tests). */
    @Volatile @JvmField var clickId: () -> String? = { Clikgate.attributionMetadata()["cg_click_id"] }
    /** The phone's own clock (replaced in tests). Schedules use Clikgate's time ([sched]) when the two are far apart. */
    @JvmField var clock: () -> Long = System::currentTimeMillis
    /** The clock that only runs forward, whatever the phone's date is set to (replaced in tests). */
    @Volatile @JvmField var uptime: () -> Long = android.os.SystemClock::elapsedRealtime
    /** The languages the app declares in its locale config, read once a launch (replaced in tests). */
    @Volatile @JvmField var localeConfig: (Context) -> List<String> = { Languages.appLanguages(it) }

    // ------------------------------------------------------------------------------- the screen in front (main thread)
    /** The name the app last gave each of its screens (activities), held weakly. */
    private val named = java.util.WeakHashMap<Activity, String>()
    /** The screen that is resumed now, if any. */
    private var resumedNow: WeakReference<Activity>? = null
    /** A name given while no screen was resumed (in `onCreate`, before `super.onResume()`): the next screen's. */
    private var nameWaiting: String? = null
    /** The app names its screens, and the one in front is one it never named (a payment SDK's, a lock screen). */
    @Volatile private var frontUnnamed = false
    @Volatile private var everNamed = false
    /** Watchers of showings not counted yet, waiting for the app to come back to the front. */
    private val parked = ArrayList<Runnable>()

    // ------------------------------------------------------------------------------- state thread
    @Volatile private var installed = false
    private var app: Application? = null
    private var dir: File? = null
    private var store: StateStore? = null
    /** The signature check for this app's keys and mode, and what it remembers for good (revoked keys, versions). */
    private var seal: MessageSeal? = null
    private var signing: SigningState? = null
    /** True when the app was given a signing key that fits its mode: without one nothing is fetched or shown. */
    @Volatile private var trusted = false
    @Volatile private var testKey = false
    @Volatile private var manifest: Manifest? = null
    private var etag: String? = null
    @JvmField var ledger = Ledger(null)
    @JvmField val events = EventQueue({ MessagesRuntime.http }, { MessagesRuntime.active && trusted }, { clock() })
    private val theme = AppTheme()
    private var lastFetch = 0L
    /** The placeholder values each message on show was filled with (its own, checked ones), for its buttons. */
    private val filled = HashMap<String, Map<String, String>>()
    @Volatile private var appLanguage = "en"
    @Volatile private var phoneLanguage = "en"
    @Volatile private var appLanguages: List<String> = emptyList()
    private var appVersion: String? = null
    private var openPending = false
    private var backgroundAt = 0L
    private val goalsDue = HashSet<String>()
    private var arrivalIds: Set<String> = emptySet()
    private var arrivalValues: Map<String, String> = emptyMap()
    /** Until when a link's messages and values may show, on the clock that only runs forward ([uptime]); 0: none. */
    private var arrivalUntil = 0L
    /** When the app last came to the front, on the same clock: a link that opened the app opened it then. */
    private var openedAt = 0L
    private val overrides = ConcurrentHashMap<String, String>()
    private val followOns = HashSet<String>()
    private var showNowDone: String? = null
    private var screenSince = 0L
    /** The naming of a screen ([screenSince]) that brought no pop-up because the app's host let none through; 0: none. */
    private var missedScreen = 0L
    /** The next moment by the clock at which what may show changes (a start or an end of some message); 0: none known. */
    private var nextMoment = 0L
    private var momentTimer: ScheduledFuture<*>? = null
    /** The pop-up message that is up, and whether it came by force (a preview, "Show now", a follow-on). Written on the main thread. */
    @Volatile private var popUpId: String? = null
    @Volatile private var popUpForced = false
    private var forcedShow = false
    /** The version of its message that the pop-up which is up, or on its way, was made from. Written on the main thread. */
    @Volatile private var popUpEntry: Entry? = null
    private var epoch = 0
    private var themeLoaded: String? = null
    /** What has been counted in each showing (a view of a message, of a slide), so nothing counts twice. */
    private val countedOnce = LinkedHashSet<String>()
    private val overlaysCounted = LinkedHashSet<Long>()

    /** The app's own variables: names and descriptions, never values. State thread. */
    private var localVariables: List<Pair<String, String?>> = emptyList()

    /** Stories opened by a tap on their circle, until they are shown: those count against no pop-up limit. */
    private val circleOpened = HashSet<String>()
    private val shownLanguage = HashMap<String, Pair<String, Boolean>>()
    private var reportScheduled = false
    @Volatile private var lastSwitchMs = -1L
    private var switchAt = 0L
    private val owns = HashMap<String, Boolean>()
    private var declared: List<String>? = null
    /** "%1$s of %2$s" in each language asked for. */
    private val progressWords = HashMap<String, String>()
    private var resyncAt = 0L

    // ------------------------------------------------------------------------------- wiring

    /** The app, from the first view or call of the module (a reference, nothing else happens). */
    @Volatile private var remembered: Application? = null

    fun remember(context: Context) {
        if (remembered == null) remembered = context.applicationContext as? Application
    }

    /** Plugs everything into the runtime's empty slots. State thread, the first time the module wakes. */
    fun install(runtime: MessagesRuntime) {
        this.app = remembered ?: return
        Blocks.registerInto(runtime.components)
        if (runtime.styles == null) runtime.styles = Styles { theme }
        if (runtime.source == null) runtime.source = this
        if (runtime.actions == null) runtime.actions = ActionLauncher(this)
        if (runtime.display == null) runtime.display = this
        if (runtime.overlayChrome == null) runtime.overlayChrome = Chrome
        if (runtime.carouselChrome == null) runtime.carouselChrome = Chrome
        if (runtime.storyChrome == null) runtime.storyChrome = StoryHeader { storyTitle(it) }
        if (runtime.storyListener == null) runtime.storyListener = StoryEvents
        Safety.setReporter(this)
        runtime.tracker.addListener(this)
        installed = true
        // The screen in front before the module listened: whatever name it was given is its own
        onMain {
            val front = runtime.tracker.current ?: return@onMain
            resumedNow = WeakReference(front)
            (nameWaiting ?: screen)?.let { named[front] = it }
            nameWaiting = null
        }
    }

    fun active(mode: ActiveMode) {
        val app = app ?: return
        if (!installed) return
        val folder = File(app.noBackupFilesDir, "clikgate_messages/" + mode.mode + "-" + mode.keyFingerprint)
        testKey = mode.mode == ActivationGate.MODE_TEST
        refreshDebug()
        if (folder != dir) {
            dir = folder
            // The folders of an SDK key or mode used before: their manifests, limits and events are of no use now
            folder.parentFile?.listFiles()?.forEach { f ->
                val old = f.name.startsWith(ActivationGate.MODE_LIVE + "-") || f.name.startsWith(ActivationGate.MODE_TEST + "-")
                if (old && f.isDirectory && f != folder) SmallFiles.delete(f)
            }
            store = StateStore(File(folder, "state.json"))
            ledger = Ledger(readJson(File(folder, "ledger.json")))
            events.use(File(folder, "events.json"))
            manifest = null
            etag = null
        }
        trust(app, mode.mode)
        appVersion = try {
            app.packageManager.getPackageInfo(app.packageName, 0).versionName
        } catch (_: Throwable) {
            null
        }
        loadTheme()
        openPending = true
        if (openedAt == 0L) openedAt = uptime()
        readLanguages()
        started()
    }

    /**
     * Reads the organisation's public keys the app was given, for [mode]. They are the only keys a message is
     * ever checked against. What the phone remembers about them for good (revoked keys, the newest version seen
     * of each message) is kept per mode, outside the folders that go when the SDK key changes.
     */
    private fun trust(app: Application, mode: String) {
        val keys = SigningKeys.read(MessagesRuntime.signingKeys) { why -> MsgLog.d("a signing key was left out: $why") }
        val remembered = SigningState(SigningState.fileFor(File(app.noBackupFilesDir, "clikgate_messages"), mode))
        signing = remembered
        seal = MessageSeal(keys, mode, app.packageName, remembered).also { trusted = it.usable }
    }

    /** The app gave its signing keys again (state thread): what is stored is checked with them, and asked for anew. */
    fun keysChanged() {
        val app = app ?: return
        val mode = MessagesRuntime.gate.current ?: return
        if (!installed) return
        trust(app, mode.mode)
        manifest = null
        etag = null
        MessagesRuntime.invalidate()
        started()
    }

    /** The debug log: asked for, a test key, and a debuggable app. */
    fun refreshDebug() {
        val app = app ?: return
        MsgLog.debug = debugWanted && testKey && (app.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
    }

    private fun started() {
        if (store == null) return
        // A message is shown only when one of the app's own keys signed it: with no key for this mode, no call is
        // made at all (no answer could ever be used)
        if (!trusted) {
            Updates.stop()
            return MsgLog.d("no signing key for this mode")
        }
        if (manifest == null) loadStored()
        watchNetwork()
        // The app's open: one version check, then the manifest at once (a person's own audiences change too)
        Updates.start(app ?: return)
        // (a manifest that failed a moment ago, before the module slept and woke, keeps its own wait)
        if (Updates.manifestDue()) fetch()
        // A preview phone waits for the dashboard's word once its manifest is in
        Updates.waitLoop()
        events.flush()
        considerOverlays(MOMENT_OPEN, null)
        checkArrival()
        scheduleReport()
    }

    fun dormant() {
        Updates.stop()
        momentTimer?.cancel(false)
        momentTimer = null
        val cb = network ?: return
        network = null
        try {
            (app?.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager)?.unregisterNetworkCallback(cb)
        } catch (_: Throwable) {
        }
    }

    private var network: ConnectivityManager.NetworkCallback? = null

    /** Back online: one version check, waiting images and events go on. */
    // The network state permission comes with the core SDK's manifest; without it nothing is registered
    @android.annotation.SuppressLint("MissingPermission")
    private fun watchNetwork() {
        if (network != null || Build.VERSION.SDK_INT < 24) return
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(n: Network) {
                MessageThreads.onState {
                    if (!MessagesRuntime.active) return@onState
                    Updates.reconnected()
                    if (MessagesRuntime.mayShow) MessagesRuntime.assets.retry()
                    events.flush()
                }
            }
        }
        try {
            (app?.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager)?.registerDefaultNetworkCallback(cb)
            network = cb
        } catch (_: Throwable) {
        }
    }

    fun paused(paused: Boolean) {
        if (!paused) {
            syncAssets()
            MessagesRuntime.invalidate()
        }
    }

    fun modeChanged() {
        dir?.let { SmallFiles.delete(it) }
        dir = null
        manifest = null
        events.clear()
        ledger = Ledger(null)
    }

    // ------------------------------------------------------------------------------- the manifest

    /**
     * The phone was just paired with the dashboard (state thread). Its first preview comes once the phone has been
     * confirmed there and the draft has been signed for it: while the dashboard's preview panel is open, the phone
     * hears of it at once ([Updates.waitLoop]).
     */
    fun paired() {
        if (MessagesRuntime.active && trusted && store != null) Updates.waitLoop()
    }

    /**
     * The person unpaired this phone (state thread): a preview that is on screen is taken off now, and a message
     * shown only because the dashboard asked this phone to goes by its own rules again.
     */
    fun unpaired() {
        checkClock(force = true)
    }

    /**
     * Asks for the manifest (state thread). [counted]: against the 30 an hour; a preview phone's fetch for what the
     * dashboard sent it isn't (its waits have their own cap). Each message in the answer is checked before use.
     */
    fun fetch(counted: Boolean = true) {
        if (!MessagesRuntime.active || !trusted || Safety.tripped) return
        lastFetch = clock()
        Updates.fetching = true
        val headers = HashMap<String, String>()
        headers["Clikgate-App-Language"] = appLanguage
        headers["Clikgate-Phone-Language"] = phoneLanguage
        val list = appLanguages.ifEmpty { listOf(appLanguage) }
        headers["Clikgate-App-Languages"] = list.take(MAX_LANGUAGES).joinToString(",")
        if (manifest != null) etag?.let { headers["If-None-Match"] = it }
        // The newest layout this build draws: block taps, stories and variables come with version 2
        headers["Clikgate-Layout-Schema"] = Limits.SCHEMA_VERSION.toString()
        // And the optional blocks the app can draw, from what is installed now: nothing without the blocks add-on
        BlockAddOn.installed?.let { headers["Clikgate-Layout-Blocks"] = it.names }
        // Which Clikgate Engage this is, and the oldest Clikgate SDK it works with (for "Check my setup"). In an app
        // made with another framework, beside them: the package that wraps the add-on there, which is what that
        // app's developer installs and updates, and the oldest version of the framework's SDK package it needs
        headers["Clikgate-Engage-Version"] = Compatibility.ENGAGE
        headers["Clikgate-Engage-Requires-SDK"] = Compatibility.SDK_MIN
        Compatibility.wrapper?.let { w ->
            headers["Clikgate-Engage-Wrapper"] = w[0] + "/" + w[1]
            headers["Clikgate-Engage-Wrapper-Requires-SDK"] = w[2]
        }
        val path = "manifest" + (appVersion?.let { "?app_version=" + Uri.encode(it.take(50)) } ?: "")
        MessageThreads.onNetwork({ MessageThreads.onState { Updates.fetched(false, null) } }) {
            // The version this manifest is at least as new as
            val asked = Updates.latest
            // At most 30 manifest calls an hour, counted right here, whatever asked for them
            // (the module was stopped while this waited its turn: no call, and no failure either)
            if (!Updates.on() || (counted && !Updates.take(Updates.manifests))) {
                // Not a failure: it is asked for again when the oldest call of the hour leaves it
                if (Updates.on()) MsgLog.d("30 manifest calls in an hour: waiting")
                return@onNetwork MessageThreads.onState({ Updates.capped() }) { Updates.capped() }
            }
            val answer = MessagesRuntime.http.call("GET", MSG + path, null, headers, MAX_MANIFEST)
            MessageThreads.onState({ Updates.fetched(false, null) }) { received(answer?.status ?: 0, answer?.body, answer?.etag, asked) }
        }
    }

    private fun received(status: Int, body: ByteArray?, tag: String?, asked: String?) {
        // The manifest itself carries no signature and is trusted for nothing a message says or does: it may stop
        // messages (which can't harm anyone), and it lists the messages, each with the organisation's signature
        val m = if (status == 200 && body != null) parse(body) else null
        Updates.fetched(status == 304 || m != null, asked)
        // Whatever the server said (nothing new, or nothing at all): the clock may have ended something meanwhile
        checkClock()
        // Nothing new: the manifest this phone holds still stands (its messages were checked when it came)
        if (m == null || body == null) return
        MessagesRuntime.gate.manifestSays(m.active, m.reason)
        etag = tag
        // What is for this person alone (a referrer's first name can be among it) is used from memory and never
        // written to the phone: the manifest is stored without it, and without the tag that would have the next
        // launch told "nothing new", so that launch asks for the manifest whole and the values come with it
        val own = m.values.isNotEmpty()
        if (own) m.json.remove("values")
        write(File(dir ?: return, "manifest.body"), if (own) m.json.toString().toByteArray() else body)
        write(File(dir ?: return, "manifest.meta"), JSONObject().put("etag", if (own) "" else tag ?: "").toString().toByteArray())
        accept(m, null)
    }

    private fun loadStored() {
        val d = dir ?: return
        // What this phone remembered of revoked keys and of the versions it has seen can't be read back: nothing it
        // has stored is shown. The manifest is asked for whole, and the one that comes fresh starts the memory again
        if (signing?.whole == false) return MsgLog.d("the signing memory can't be read: nothing stored is used")
        val meta = readJson(File(d, "manifest.meta")) ?: return
        val body = try {
            SmallFiles.bytes(File(d, "manifest.body"), MAX_MANIFEST - 1L)?.takeIf { it.isNotEmpty() }
        } catch (_: Throwable) {
            null
        } ?: return
        val m = parse(body) ?: return
        etag = meta.optString("etag").ifEmpty { null }
        // "Show now" was for the moment the dashboard asked. A manifest read back from the phone's storage asks
        // for nothing: not a pop-up at this start, and no message outside its own time
        m.showNow = null
        // Read back from the phone's own storage: the signature of bytes this phone checked before isn't worked out
        // again, but the key, the mode, the app, revocations and the end date are looked at every time
        accept(m, readJson(File(d, "manifest.checked")) ?: JSONObject())
    }

    private fun parse(body: ByteArray): Manifest? = try {
        val o = JSONObject(String(body, Charsets.UTF_8))
        val m = if (o.optInt("schema_version") == 1) Manifest(o) else null
        // More messages than a manifest may hold: it is refused whole. No part of it is used, and nothing is cut off
        if (m != null && m.raw.length() > MAX_MESSAGES) null else m
    } catch (_: Throwable) {
        null
    }

    /**
     * A manifest: its revocation notices are taken in first, then its withdrawal notices, then its signed settings;
     * then each message's signature is checked, its layout read strictly and every action checked. A message that fails any of it is left out with its reason while
     * the rest is used. Then the images are fetched and the places asked again.
     *
     * [checked] is null for a manifest from the network; for one read back from the phone's storage it holds
     * which key signed each message's bytes when they were checked before they were stored.
     */
    private fun accept(m: Manifest, checked: JSONObject?) {
        val app = app ?: return
        val seal = seal ?: return
        val remembered = signing ?: return
        if (checked != null && !remembered.whole) return
        seal.revocations(m.revocations)
        seal.withdrawals(m.json.optJSONArray("withdrawals"))
        // A manifest that says the messages are off still brings its notices: a key that was revoked and a message
        // that was withdrawn are remembered whatever else the server says, so it can't hold one back by saying "off"
        if (!m.active) {
            remembered.save()
            return
        }
        val now = clock()
        // The settings that count from here on: the signed ones, when they hold by both clocks
        m.rule(seal.settings(m.json.optJSONObject("signed_settings"), maxOf(now, now + Updates.skew)), seal.last)
        m.signers = seal.signers()
        val density = app.resources.displayMetrics.density
        val low = (app.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager)?.isLowRamDevice == true
        // This phone's preview ID while it is paired with the dashboard (a test build or the app from the store):
        // a preview of a draft is taken only when it was signed for this very ID
        val phone = MessagesRuntime.gate.previewId
        val asked = if (testKey && phone != null) m.showNow?.optString("message_id") else null
        var previews = 0
        val known: ((String) -> String?)? = if (checked == null) null else ({ digest -> Entry.text(checked, digest) })
        // The actions the app has registered, as they are whenever a button is checked: one registered later counts
        val customKeys: Set<String> = actions.keys
        val out = ArrayList<Entry>()
        val signedBy = JSONObject()
        for (i in 0 until m.raw.length()) {
            val o = m.raw.optJSONObject(i) ?: continue
            val id = o.optString("id")
            if (!ID.matches(id)) continue
            // A signed end holds by both clocks: the later one decides
            val opened = seal.open(o, maxOf(now, now + Updates.skew), phone, asked == id, known)
            if (opened !is SealedMessage) {
                val why = opened as? SealFailure ?: SealFailure.MALFORMED
                MsgLog.d("$id: signature check failed (${why.code})")
                // A message that ran out while it was stored on the phone simply goes; everything else is reported
                if (!(checked != null && why == SealFailure.EXPIRED)) {
                    // What the list says of the message is not to be trusted here: only what a report may carry
                    val variant = Entry.text(o, "variant")?.takeIf { it == "control" || (it.length == 1 && it[0] in 'a'..'z') }
                    Safety.note(MessageRef(id, o.optInt("version", 1).coerceAtLeast(1), variant), SkipReason.SIGNATURE_INVALID, why.code)
                }
                continue
            }
            if (opened.preview) previews++
            val message = opened.message
            // A story's parts are full-screen layouts: it is read as one of its own kind below
            val story = message.optString("format") == FORMAT_STORY
            val format = if (story) MessageFormat.FULL_SCREEN else MessageFormat.of(message.optString("format"))
            val ref = MessageRef(
                id, opened.version, opened.variant, Entry.text(message, "place_key")?.takeIf { format?.overlay == false }, opened.preview,
            )
            val reason = Guard.run(GuardSite.PARSE, null, SkipReason.INTERNAL_ERROR) {
                check(o, opened, ref, format, m.policy, customKeys, density, low, out, story)
            }
            if (reason != null) Safety.refuse(ref, reason) else signedBy.put(opened.digest, opened.keyId)
        }
        // The newest version of each message, and every key that was revoked, is remembered for good before any
        // message can be shown. When that can't be written (the phone's storage is full), nothing is shown at
        // all: not the messages that came, whose versions aren't remembered yet, and not the ones the phone held
        // before, which a key that was just revoked may have signed. What is on screen goes. The next call asks
        // for the manifest whole (never "anything new?"), and the save is tried again with it
        if (!remembered.save()) {
            MsgLog.d("the signing memory couldn't be saved: nothing is shown until it can")
            m.entries = emptyList()
            manifest = m
            etag = null
            // And it is asked for again at the next version check, though nothing new was published
            Updates.forget()
            checkClock(force = true)
            return
        }
        // A preview signed for this phone arrived: it is in use as a preview phone, and what it waited for is here
        if (previews > 0 && checked == null) {
            MessagesRuntime.gate.previewTaken()
        }
        dir?.let { write(File(it, "manifest.checked"), signedBy.toString().toByteArray()) }
        m.entries = out
        manifest = m
        // "Reset limits for this device" is a test tool: it counts on a paired test phone, and nowhere else
        if (testKey && MessagesRuntime.gate.isPaired && ledger.reset(m.limitsResetAt)) saveLedger()
        for (e in out) if (e.triggerType == "goal_reached" && e.goalAt > 0 && now - e.goalAt < Ledger.DAY_MS && ledger.takeGoal(e.id, e.goalAt)) goalsDue.add(e.id)
        saveLedger()
        syncAssets()
        showNow(m)
        // What is on screen is looked at against the manifest that just came. A pop-up whose message is no longer
        // in it (the team stopped it, or the key that signed it was revoked) leaves; the places ask again; the
        // clock is watched anew
        checkClock(force = true)
        considerOverlays(MOMENT_MANIFEST, null)
        scheduleReport()
    }

    // ------------------------------------------------------------------------------- starts and ends by the clock

    /**
     * A message is never on screen outside the time it was signed for, outside its schedule, or (a preview) on a
     * phone that is no longer a preview phone. Those ends come by the clock, with no word from the server: so the
     * next of them is waited for, and looked for again after every answer of the server (also "nothing new"),
     * when the app comes to the front, and at a tap. State thread.
     */
    private fun watchClock(now: Long) {
        nextMoment = nextMomentAfter(now)
        armClock(now)
    }

    /**
     * Has a start or an end passed? Then every place asks again, and a pop-up that may not stay goes: the one that
     * is up leaves, and one that is on its way (being prepared, waiting for its screen) is given up. That is
     * decided on the main thread, from what the overlay host has there. A pop-up that goes up after this is asked
     * once more at its last moment ([show]), so none falls between.
     */
    private fun checkClock(force: Boolean = false) {
        val m = manifest ?: return
        val now = sched()
        // The signed settings in force ended: the manifest is read again as at a launch, with the settings that
        // count now, so that every button is checked against the web domains that count now too
        if (ended(m) || m.ended) {
            m.ended = false
            m.showNow = null
            return accept(m, dir?.let { readJson(File(it, "manifest.checked")) } ?: JSONObject())
        }
        if (!force && (nextMoment == 0L || now < nextMoment)) return armClock(now)
        MessagesRuntime.invalidate()
        onMain {
            val at = sched()
            val up = MessagesRuntime.overlayShown
            if (up != null && !mayStay(up, at, false)) {
                MsgLog.d(up.messageId + ": its time is over: taken off the screen")
                MessagesRuntime.overlay.dismiss(OverlayHost.REASON_GONE)
            }
            val coming = MessagesRuntime.overlayPending
            if (coming != null && !mayStay(coming, at, forcedShow)) MessagesRuntime.overlay.cancelPending()
            // A story that is up is asked the same, as the version it was opened from
            if (MessagesRuntime.storyShowing) MessagesRuntime.stories.check()
        }
        watchClock(now)
    }

    /**
     * Have the signed settings in force ended, by either clock? Then they count no longer from this moment: the
     * limits and the quiet screens are the ones of a phone that holds none. State thread.
     */
    private fun ended(m: Manifest): Boolean {
        val now = clock()
        if (m.until == 0L || maxOf(now, now + Updates.skew) < m.until) return false
        m.rule(null, seal?.last ?: JSONObject())
        m.ended = true
        return true
    }

    private fun armClock(now: Long) {
        momentTimer?.cancel(false)
        momentTimer = null
        // Not while the app is away: it looks again when it is back in front
        if (nextMoment == 0L || !MessagesRuntime.tracker.foreground) return
        momentTimer = MessageThreads.onStateLater((nextMoment - now).coerceIn(0L, MOMENT_WAIT_MOST_MS) + MOMENT_SLACK_MS) {
            momentTimer = null
            checkClock()
        }
    }

    /** The earliest start or end after [now] among the messages this phone holds; 0 when there is none. */
    private fun nextMomentAfter(now: Long): Long {
        val m = manifest ?: return 0L
        var next = Long.MAX_VALUE
        var previews = false
        for (e in m.entries) {
            previews = previews || e.preview
            val k = Updates.skew
            for (at in longArrayOf(e.notBeforeMs, e.notAfterMs, e.notBeforeMs + k, e.notAfterMs + k, Entry.time(e.schedule, "starts_at"), Entry.time(e.schedule, "ends_at"), Entry.time(e.schedule, "starts_at") + k, Entry.time(e.schedule, "ends_at") + k,
                Rules.nextHour(e.schedule, now), Rules.nextHour(e.schedule, now - k) + k)) {
                if (at > now && at < next) next = at
            }
        }
        if (previews) MessagesRuntime.gate.pairingEnds.let { if (it > now && it < next) next = it }
        // The signed settings end by whichever clock is ahead ([ended])
        for (at in longArrayOf(m.until, m.until - Updates.skew)) if (at > now && at < next) next = at
        return if (next == Long.MAX_VALUE) 0L else next
    }

    /**
     * May the message that is on screen as [ref], or about to be, be there at [now]? A pop-up is judged as the
     * version it was made from; a message in a place as the version that is listed, which its place draws.
     */
    private fun mayStay(ref: MessageRef, now: Long, force: Boolean): Boolean {
        val m = manifest ?: return true
        return mayStay(popUpEntry?.takeIf { it.ref === ref } ?: m.entry(ref.messageId) ?: return false, now, force)
    }

    /**
     * May [e], the version of a message that is on screen or about to be, be there at [now]? Not when its message
     * left the manifest, after the end it was signed for, after its schedule's end (unless it was shown by force,
     * which no schedule decides: [force] says so for a pop-up that isn't up yet), nor a preview on a phone that
     * isn't a preview phone any more.
     *
     * When another version of the message is listed now, a pop-up of this one stays as it is: it is never changed
     * under the person, and the new version shows from the next time. Unless what was signed for it no longer
     * holds: the key that signed it was revoked, or isn't one of the app's keys for this mode. Then it goes,
     * whatever is listed under its id. Any thread.
     */
    private fun mayStay(e: Entry, now: Long, force: Boolean): Boolean {
        val m = manifest ?: return true
        val listed = m.entry(e.id) ?: return false
        if (listed.digest != e.digest && e.keyId !in m.signers) return false
        if (e.preview && !MessagesRuntime.gate.isPaired) return false
        val asked = asked(e, m)
        if (!signed(e, asked)) return false
        val forced = force || e.preview || asked || (popUpId == e.id && popUpForced) || overrides.containsValue(e.id)
        val end = Entry.time(e.schedule, "ends_at")
        // Both clocks: the later one decides when a schedule has ended
        return forced || end <= 0L || maxOf(now, now - Updates.skew) < end
    }

    override fun live(ref: MessageRef): Boolean = mayStay(ref, sched(), false)

    /** The time for schedules: Clikgate's when the phone's clock is more than a minute off it, else the phone's. */
    private fun sched(): Long = clock() + Updates.skew

    /**
     * Is [e] inside the time it was signed for? Only when the phone's clock and Clikgate's both say so: Clikgate's
     * time can end a message sooner, never keep it on or start it early. Any thread.
     */
    private fun signed(e: Entry, asked: Boolean): Boolean {
        val a = clock()
        return MessageSeal.mayShow(testKey, e.preview, e.notBeforeMs, e.notAfterMs, a, asked) &&
            MessageSeal.mayShow(testKey, e.preview, e.notBeforeMs, e.notAfterMs, a + Updates.skew, asked)
    }

    /** Clikgate's time moved against the phone's (state thread): what may be on screen is looked at again. */
    fun timeMoved() = checkClock(force = true)

    override fun ended() {
        MessageThreads.onState { checkClock(force = true) }
    }

    /**
     * One signed message, strictly. Everything is read from the signed text ([sealed]); [delivery] (the manifest's
     * entry) only gives who sees it and how often. Returns the reason it can't be used, or null when it was added
     * to [out].
     */
    private fun check(
        delivery: JSONObject, sealed: SealedMessage, ref: MessageRef, format: MessageFormat?, settings: JSONObject,
        customKeys: Set<String>, density: Float, low: Boolean, out: ArrayList<Entry>, story: Boolean = false,
    ): SkipReason? {
        val message = sealed.message
        // L87: first of all, a block this app doesn't draw: nothing of the message is shown, and the block is named
        message.optJSONObject("content")?.let(BlockAddOn::missing)?.let {
            Safety.note(ref, SkipReason.BLOCK_NOT_DRAWN, it)
            return null
        }
        if (format == null) return SkipReason.INVALID_LAYOUT
        if (message.optInt("schema_version", 1) !in 1..Limits.SCHEMA_VERSION) return SkipReason.SCHEMA_VERSION_UNSUPPORTED
        // A message a flow granted this person: until the grant ends, and counted for that grant
        val grant = delivery.optJSONObject("grant")
        var end = sealed.notAfterMs
        if (grant != null) {
            ref.grant = Entry.text(grant, "id")
            val until = Entry.time(grant, "ends_at")
            if (until > 0 && (end == 0L || until < end)) end = until
        }
        val e = Entry(message, delivery, ref, format, end, sealed.digest.hashCode(), sealed.notBeforeMs)
        e.digest = sealed.digest
        e.keyId = sealed.keyId
        // A Clikgate link opens what the message itself says it opens (as it was when the message was signed)
        val links = HashMap<String, LinkTarget>()
        message.optJSONObject("links")?.let { all ->
            for (id in all.keys()) {
                val link = all.optJSONObject(id) ?: continue
                val deep = link.optJSONObject("deep_link")
                val data = HashMap<String, String>()
                deep?.optJSONObject("data")?.let { d -> for (k in d.keys()) Manifest.scalar(d.opt(k))?.let { data[k] = it } }
                links[id] = LinkTarget(deep?.let { Entry.text(it, "path") }, data, Entry.text(link, "web_url"), true)
            }
        }
        e.policy = ActionPolicy.read(settings, links, customKeys) { ownsUri(it) }
        try {
            if (story) {
                val layout = StoryParser.read(e.content)
                e.story = layout
                e.parsed = layout.parsed
            } else {
                e.parsed = LayoutParser.parse(format, e.content)
            }
            // From layout version 2 a tap of a block or of the whole message that can't be done leaves only that
            // tap out, never the message: those are checked when it is laid out
            for (action in actionsOf(e.content, ArrayList(), e.parsed!!.version >= 2)) {
                try {
                    SafeAction.vet(action, e.policy)
                } catch (r: Refused) {
                    // Only this app version can't open it now (an action registered later): checked again at show time
                    if (r.reason != SkipReason.ACTION_UNAVAILABLE) throw r
                }
            }
        } catch (r: Refused) {
            return r.reason
        }
        val addresses = e.content.toString() + (message.optJSONObject("links")?.toString() ?: "")
        e.addressPlaceholders = SafeAction.PLACEHOLDERS.filter { "{$it}" in addresses }
        // Sizes and checksums of the pictures come from the signed message, and from nowhere else
        val needs = HashMap<String, AssetNeed>()
        val assets = message.optJSONObject("assets")
        if (assets != null) {
            for (assetId in assets.keys()) {
                val need = AssetNeed.from(assets.optJSONObject(assetId) ?: continue, density, low, assetId) ?: continue
                if (need.tooLarge) return SkipReason.IMAGE_TOO_LARGE
                needs[need.assetId] = need
            }
        }
        e.needs = needs
        out.add(e)
        return null
    }

    private fun actionsOf(o: Any?, out: ArrayList<JSONObject>, taps: Boolean = false): ArrayList<JSONObject> {
        when (o) {
            is JSONObject -> for (k in o.keys()) {
                val v = o.opt(k)
                if (taps && (k == "tap" || k == "tap_action")) continue
                if ((k == "action" || k == "tap_action") && v is JSONObject) out.add(v) else actionsOf(v, out, taps)
            }
            is JSONArray -> for (i in 0 until o.length()) actionsOf(o.opt(i), out, taps)
        }
        return out
    }

    /**
     * True when this app itself opens [uri]: an intent limited to its own package resolves, as `startActivity`
     * resolves it (only activities that take implicit intents). Any thread.
     */
    internal fun ownsUri(uri: String): Boolean {
        synchronized(owns) { owns[uri] }?.let { return it }
        val app = app ?: return false
        val yes = try {
            app.packageManager.queryIntentActivities(
                Intent(Intent.ACTION_VIEW, Uri.parse(uri)).setPackage(app.packageName), android.content.pm.PackageManager.MATCH_DEFAULT_ONLY,
            ).isNotEmpty()
        } catch (_: Throwable) {
            false
        }
        synchronized(owns) { if (owns.size < 200) owns[uri] = yes }
        return yes
    }

    /** Hands every live and coming message's images to the asset gate (which deletes the files no message uses). */
    private fun syncAssets() {
        val m = manifest ?: return
        if (!MessagesRuntime.mayShow) return
        val list = m.entries.map { AssetsOf(it.needs.values.toList(), !it.startsLater, Entry.time(it.schedule, "starts_at"), it.ref) }
        MessagesRuntime.assets.sync(list)
    }

    /** True while an image of a message this phone holds is still being downloaded. */
    fun downloading(): Boolean = manifest?.entries?.any { e -> e.needs.values.any { MessagesRuntime.assets.downloading(it.sha256) } } == true

    // ------------------------------------------------------------------------------- what a place shows

    override fun forPlace(placeKey: String, availableWidthPx: Int): PlaceContent? = forPlace(placeKey, availableWidthPx, null, emptySet())

    override fun forPlace(placeKey: String, availableWidthPx: Int, on: String?, showing: Set<String>): PlaceContent? {
        // The dashboard lists a place under the screen it sits on when its host says which that is, and else
        // under the screen the app was on when the place was first seen
        if (on != null) {
            if ((places.size < 200 || places.containsKey(placeKey)) && places.put(placeKey, on) != on) scheduleReport()
        } else if (places.size < 200 && places.putIfAbsent(placeKey, screen ?: "") == null) {
            scheduleReport()
        }
        val m = manifest
        if (m == null || !MessagesRuntime.mayShow) return null
        val now = sched()
        // A place with stories shows their circles
        storyRow(placeKey, m, now)?.let { return PlaceContent(emptyList(), null, it) }
        val chosen = ArrayList<Entry>()
        // What the dashboard asked this phone to show here, else a preview listed for this place on a preview phone
        // (listed for as long as it lasts; "Show now" comes with its first delivery only)
        val forced = overrides[placeKey]?.let { m.entry(it) }
            ?: m.entries.firstOrNull { it.preview && !it.overlay && it.place == placeKey && MessagesRuntime.gate.isPaired }
        if (forced != null) {
            chosen.add(forced)
        } else {
            val candidates = m.entries.filter { e -> !e.overlay && e.place == placeKey && !e.followOnOnly && eligible(e, m, now, false, e.id in showing) }
            chosen.addAll(pick(candidates, if (placeKey in m.rotating) ROTATING else 1))
        }
        if (chosen.isEmpty()) return null
        // The same messages in another language, theme or appearance, or a draft changed under its version, are
        // drawn again where they are
        val requests = ArrayList<RenderRequest>()
        for (e in chosen) {
            val ref = if (e.ref.placeKey == placeKey) e.ref else MessageRef(e.id, e.ref.version, e.ref.variant, placeKey, e.preview).also { it.grant = e.ref.grant }
            input(e, availableWidthPx)?.let { requests.add(RenderRequest(ref, it, "$epoch:$appLanguage:${e.stamp}")) }
        }
        if (requests.isEmpty()) return null
        val rotation = if (requests.size > 1) CarouselSettings(false, true, 5, true, "pill", true) else null
        return PlaceContent(requests, rotation)
    }

    /** The highest priority first, then the one shown least to this person, then the lowest id. */
    private fun pick(list: List<Entry>, count: Int): List<Entry> =
        list.sortedWith(compareByDescending<Entry> { it.priority }.thenBy { ledger.count(it.ref.counted) }.thenBy { it.id }).take(count)

    /** Why not, in the debug log. */
    private fun no(e: Entry, why: String): Boolean {
        if (MsgLog.debug) MsgLog.d(e.id + ": not shown: " + why)
        return false
    }

    /** [showing]: the place that asks has [e] up, so the limits that count when a showing starts don't end this one. */
    private fun eligible(e: Entry, m: Manifest, now: Long, overlay: Boolean, showing: Boolean = false): Boolean {
        if (e.preview) return false
        if (!within(e, now)) return false
        ended(m)
        ledger.blocked(e, m, now, overlay, showing)?.let { return no(e, it) }
        if (!Safety.mayShow(e.ref)) return no(e, "failed in this launch")
        return true
    }

    /** Everything the layout engine needs to draw [e] [widthPx] wide, or null when it can't show now. State thread. */
    fun input(e: Entry, widthPx: Int, content: JSONObject = e.content): RenderInput? {
        val m = manifest ?: return null
        val app = app ?: return null
        val parsed = e.parsed ?: return null
        val chosen = language(e, m) ?: run {
            no(e, "no translation")
            return null
        }
        val lang = chosen.first
        // The time a message was signed for holds for every way it can come up: a preview too, which is never
        // shown at or after its end. The one exception is a published Test message that the dashboard asked this
        // paired test phone to show now
        val asked = asked(e, m)
        if (!signed(e, asked)) {
            no(e, "outside the time it was signed for")
            return null
        }
        if (e.preview && !MessagesRuntime.gate.isPaired) {
            no(e, "a preview, and this phone is no longer a preview phone")
            return null
        }
        val words = e.translations.optJSONObject(lang)
        val pieces = HashSet<String>()
        val doubles = if (parsed.version >= 2) HashMap<String, String>() else null
        val values = placeholders(e, m, lang, words, pieces, doubles) ?: run {
            no(e, "a placeholder has no usable value and no fallback")
            return null
        }
        // In a text, what isn't signed is drawn as a piece of its own; in an address it is one encoded component
        val shown = if (pieces.isEmpty()) values else values.mapValues { if (it.key in pieces) Languages.piece(it.value) else it.value }
        val double = doubles?.let { d ->
            Languages.Double(shown.filterKeys { it in pieces }, d)
        }
        val texts = Languages.texts(parsed, words, shown, null, double) { key -> Languages.appString(app, key, appLanguage) }
        if (double?.missing == true) {
            no(e, "a variable has no value and no fallback")
            return null
        }
        val overrides = e.json.optJSONObject("image_overrides")?.optJSONObject(lang)
        val images = HashMap<String, ImageSource>()
        val carousel = e.format == MessageFormat.INLINE_CAROUSEL
        for (asset in assetIds(parsed)) {
            val need = e.needs[overrides?.optString(asset)?.ifEmpty { null } ?: asset] ?: e.needs[asset]
            if (need != null && MessagesRuntime.assets.ready(listOf(need))) {
                images[asset] = stored(need)
            } else {
                // Stored once but gone or damaged now (the system cleared the cache): asked for again at once, not
                // at the next change of the manifest
                if (need != null && !MessagesRuntime.assets.downloading(need.sha256) && clock() - resyncAt > RESYNC_MS) {
                    resyncAt = clock()
                    syncAssets()
                }
                if (!carousel) {
                    no(e, "image still downloading")
                    return null
                }
            }
        }
        synchronized(shownLanguage) { shownLanguage[e.id] = chosen }
        synchronized(filled) { filled[e.id] = values }
        val context: Context = MessagesRuntime.tracker.current ?: app
        // Custom designs and Image banners grow up to the organisation's cap; "Match my app" as the app's own text
        val density = context.resources.displayMetrics.density
        // L76: an inline banner or card is at most 600 dp wide, centred in a wider place
        val column = RenderEnvironment.column(e.format, widthPx, density)
        val env = RenderEnvironment(
            column, density, RenderEnvironment.textScale(context, m.textScaleCap),
            RenderEnvironment.matchTextScale(context), Languages.rtl(lang), dark(context), clock(), m.goalsDone,
        )
        BlockAddOn.installed?.opens(e, content, ledger)
        return RenderInput(e.format, content, texts, images, e.policy, env, local = localNames(e, m))
    }

    /**
     * The app's own variables [e] uses, as its signed `variables` lists them (`source` "app"), with the fallback
     * the team typed for each; null when it uses none. Only names and fallbacks: the values stay on the phone.
     */
    fun localNames(e: Entry, m: Manifest): LocalNames? {
        val listed = e.json.optJSONObject("variables") ?: return null
        val names = HashSet<String>()
        val fallbacks = HashMap<String, String>()
        for (name in listed.keys()) {
            val about = listed.optJSONObject(name) ?: continue
            if (about.optString("source") != "app" || !Variables.valid(name)) continue
            names.add(name)
            (about.opt("fallback") as? String)?.let { fallbacks[name] = it }
        }
        return if (names.isEmpty()) null else LocalNames(names, fallbacks, m.variableMaxLength)
    }

    /**
     * What each placeholder [e] uses is filled with, in [lang]: the value for this person when it has the narrow
     * shape its placeholder allows, else the words the organisation signed for that case. Null when a placeholder
     * has neither: the message isn't shown. The values come with the manifest (or with the answer about a link),
     * not with the signed text, so none of them is ever trusted to be what it should be. [pieces] gets the names
     * that were filled with something that isn't signed (a value, the phone's own count), not with a fallback.
     */
    private fun placeholders(
        e: Entry, m: Manifest, lang: String, words: JSONObject?, pieces: MutableSet<String>? = null, doubles: MutableMap<String, String>? = null,
    ): Map<String, String>? {
        val text = words?.toString() ?: ""
        val double = if (doubles != null && "{{" in text) Variables.names(text).toHashSet() else emptySet()
        val given = if (e.id in arrivalIds && arrivalLive()) m.values + arrivalValues else m.values
        val fallbacks = e.json.optJSONObject("placeholder_fallbacks")
        val listed = e.json.optJSONObject("variables")
        val out = HashMap<String, String>()
        for (name in SafeAction.PLACEHOLDERS) {
            val single = name in e.addressPlaceholders || "{$name}" in text
            if (!single && name !in double) continue
            val own = fallbacks?.optJSONObject(name)
            // The progress is the phone's own count, never a value from outside
            val value = if (name == GOAL_PROGRESS) goalProgress(e, m, lang) else Placeholders.accept(name, given[name])
            if (value != null) pieces?.add(name)
            // Else the fallback written for the language of the texts being shown, else the default language's
            val fallback = own?.let { Entry.text(it, lang) ?: Entry.text(e.json, "default_language")?.let { d -> Entry.text(it, d) } }
            if (name in double) {
                // `{{name}}`: the value, else that use's fallback, else the one the message lists, else this one
                (listed?.optJSONObject(name)?.opt("fallback") as? String ?: fallback)?.let { doubles?.put(name, it) }
            }
            if (value != null) {
                out[name] = value
            } else if (single) {
                out[name] = fallback ?: return null
            }
        }
        return out
    }

    /**
     * `{goal_progress}`: "2 of 3" in [lang], counted on the phone. The goals are those of the message's progress
     * blocks, else the message's own goals (a slide hidden when a goal is reached, the goal that brings it up); done
     * are those the manifest lists as reached. Null when the signed message names no goal: its fallback is shown.
     */
    private fun goalProgress(e: Entry, m: Manifest, lang: String): String? {
        val goals = LinkedHashSet<String>()
        fun walk(b: Block?) {
            if (b == null) return
            goals.addAll(b.goalKeys)
            for (c in b.children) walk(c)
        }
        for (f in e.parsed?.frames ?: emptyList()) {
            walk(f.root)
            walk(f.darkRoot)
        }
        if (goals.isEmpty()) {
            val slides = e.content.optJSONArray("slides")
            for (i in 0 until (slides?.length() ?: 0)) Entry.text(slides!!.optJSONObject(i) ?: continue, "hide_when_goal")?.let { goals.add(it) }
            e.trigger?.let { t -> Entry.text(t, "goal_key")?.let { goals.add(it) } }
        }
        if (goals.isEmpty()) return null
        val app = app ?: return null
        val locale = java.util.Locale.forLanguageTag(lang)
        val number = java.text.NumberFormat.getIntegerInstance(locale)
        val words = synchronized(progressWords) {
            progressWords.getOrPut(lang) {
                val config = Configuration(app.resources.configuration)
                config.setLocale(locale)
                app.createConfigurationContext(config).getString(com.clikgate.messages.R.string.clikgate_msg_goal_progress)
            }
        }
        return String.format(locale, words, number.format(goals.count { it in m.goalsDone }), number.format(goals.size))
    }

    private fun assetIds(p: ParsedMessage): Set<String> {
        val out = HashSet<String>()
        fun walk(b: Block?) {
            if (b == null) return
            b.assetId?.let { out.add(it) }
            b.style.background?.imageAssetId?.let { out.add(it) }
            for (c in b.children) walk(c)
        }
        for (f in p.frames) {
            walk(f.root)
            walk(f.darkRoot)
        }
        return out
    }

    private fun dark(context: Context): Boolean = when (theme.appearance) {
        0 -> false
        1 -> true
        else -> (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
    }

    // ------------------------------------------------------------------------------- pop-up messages

    /**
     * A moment that may bring up a bottom sheet, dialog or full-screen message: the highest-priority one that is
     * due shows, never on a quiet screen and never two at a time. State thread.
     */
    private fun considerOverlays(moment: Int, only: String?) {
        val m = manifest ?: return
        if (!MessagesRuntime.mayShow) return
        if (!MessagesRuntime.popUps) {
            // A screen named now is asked about again when the host lets pop-ups through (what waits for the app
            // to open, a goal or a link waits by itself)
            if (moment == MOMENT_SCREEN) missedScreen = screenSince
            MsgLog.d("the host lets no pop-up through now")
            return
        }
        val now = sched()
        val scr = screen
        if (!mayCover()) {
            MsgLog.d("quiet screen: no pop-up message")
            return
        }
        if (arrivalUntil > 0 && !arrivalLive()) clearArrival()
        val due = m.entries.filter { e ->
            e.overlay && !e.followOnOnly && (e.story == null || e.trigger != null) && (only == null || e.id == only) && when (e.triggerType) {
                "screen_view" -> moment == MOMENT_SCREEN && Entry.text(e.trigger!!, "screen") == scr
                "seconds_on_screen" -> moment == MOMENT_SECONDS && only != null
                "goal_reached" -> e.id in goalsDue
                "link_open" -> e.id in arrivalIds
                else -> openPending
            } && eligible(e, m, now, true)
        }
        val e = pick(due, 1).firstOrNull() ?: return
        show(e, false, false)
    }

    /**
     * The app's host says whether pop-up messages may come up over the app. No: the one that is up leaves, one on
     * its way is given up, and none is presented until it says yes. The moment that would have brought one up
     * isn't lost: it is asked about again then (the screen the app is on included, when it was named meanwhile or
     * its message was still on its way). Any thread.
     */
    fun popUps(allowed: Boolean) {
        if (MessagesRuntime.popUps == allowed) return
        MessagesRuntime.popUps = allowed
        if (!MessagesRuntime.active) return
        if (allowed) {
            MessageThreads.onState {
                val again = missedScreen != 0L && missedScreen == screenSince
                missedScreen = 0L
                considerOverlays(if (again) MOMENT_SCREEN else MOMENT_RESUME, null)
            }
        } else {
            onMain {
                // Let through again before this ran: nothing is taken down
                if (MessagesRuntime.popUps || !MessagesRuntime.overlayShowing) return@onMain
                if (MessagesRuntime.storyShowing) return@onMain MessagesRuntime.stories.dismiss(StoryHost.REASON_CLOSE)
                val pending = MessagesRuntime.overlay.withdraw() ?: return@onMain
                MessageThreads.onState { missed(pending.messageId) }
            }
        }
    }

    /**
     * The pop-up message [id] was chosen and didn't come up because the app's host lets none through: when it was
     * the screen the app is on that brought it, that screen is asked about again later. State thread.
     */
    private fun missed(id: String) {
        val e = manifest?.entry(id) ?: return
        if (e.triggerType == "screen_view" && Entry.text(e.trigger!!, "screen") == screen) missedScreen = screenSince
    }

    /**
     * May a pop-up message cover the screen in front now? Not a quiet one, and not one the app never named while
     * it names its others. Any thread; asked again on the main thread just before a message's views go up.
     */
    private fun mayCover(): Boolean = !frontUnnamed && manifest?.quiet(screen) != true

    /** A pop-up message came up: the moment that brought it is used (a message that never came up keeps it). */
    private fun used(id: String) {
        goalsDue.remove(id)
        val e = manifest?.entry(id) ?: return
        if (e.triggerType == "link_open") arrivalIds = arrivalIds - id
        if (e.triggerType == null || e.triggerType == "app_open") openPending = false
    }

    /**
     * Shows [e] over the screen in front (main thread). [force]: a preview, "Show now" or a follow-on (tried again
     * while the message it replaces leaves). [follow]: it counts no limit.
     */
    private fun show(e: Entry, force: Boolean, follow: Boolean, tries: Int = 0) {
        if (e.story != null) return openStories(listOf(e), 0, force, fromCircle = false)
        MessageThreads.onMain {
            Guard.mainDo(GuardSite.PRESENT, null) {
                val host = MessagesRuntime.overlay
                if (host.canShow()) {
                    // Asked again at the last moment, just before its views go up, because getting it ready takes
                    // time: the screen may have changed to a quiet one (a preview, "Show now" and a follow-on are
                    // asked for, so no screen is too quiet for them), and the message may have been stopped or the
                    // key that signed it revoked by the manifest that came meanwhile
                    val allowed: () -> Boolean = { (force || mayCover()) && !Manifest.typedOnQuiet(e, screen) && mayStay(e, sched(), force) }
                    val request = OverlayRequest(e.ref, e.format, allowed) { w -> input(e, w) }
                    if (host.show(request)) {
                        forcedShow = force
                        popUpEntry = e
                        if (follow) MessageThreads.onState { followOns.add(e.id) }
                    }
                } else if (!MessagesRuntime.popUps) {
                    // The app's host took pop-ups back between the choice and this moment
                    MsgLog.d("${e.id}: the host lets no pop-up through now")
                    if (!force) MessageThreads.onState { missed(e.id) }
                } else if (force && tries < SHOW_TRIES) {
                    // The message it replaces is still leaving
                    MessageThreads.postMain({ show(e, true, follow, tries + 1) }, 100L)
                }
            }
        }
    }

    /**
     * What the dashboard asked this phone to show now ("Preview on my phone", "Show now"). Only a phone paired with
     * the dashboard is ever told what to show: in a test build a preview or a published Test message, in the app
     * from the store a preview alone (which was signed for this very phone). On any other phone the manifest's
     * word for it means nothing: a message comes up at its own moment or not at all.
     */
    private fun showNow(m: Manifest) {
        val s = m.showNow ?: return
        val e = m.entry(s.optString("message_id")) ?: return
        if (!MessagesRuntime.gate.isPaired || !(e.preview || testKey)) return
        val key = e.id + m.generatedAt
        if (showNowDone == key) return
        showNowDone = key
        val honour = s.optBoolean("honour_rules") && s.optString("mode") != "preview"
        if (honour && !(Rules.conditions(e.conditions, appVersion, appLanguage, phoneLanguage, Rules.deviceType()) && ledger.blocked(e, m, clock(), e.overlay) == null)) return
        if (e.overlay) show(e, true, true) else e.place?.let { overrides[it] = e.id }
    }

    override fun followOn(messageId: String, source: ActionSource) {
        val from = source.session.ref
        MessageThreads.onState {
            val e = manifest?.entry(messageId) ?: return@onState MsgLog.d("$messageId: follow-on unknown")
            if (e.overlay) {
                show(e, true, true)
            } else {
                (from.placeKey ?: e.place)?.let { overrides[it] = e.id }
                followOns.add(e.id)
                MessagesRuntime.invalidate()
            }
        }
    }

    // ------------------------------------------------------------------------------- stories

    /**
     * The circles of the stories for [placeKey], or null when it has none to show: those whose dates, audience
     * and plan allow them now and whose every picture is on the phone and verified, unseen first, then by
     * priority. Showing them is not a view and counts no limit. State thread.
     */
    private fun storyRow(placeKey: String, m: Manifest, now: Long): StoryRow? {
        val app = app ?: return null
        val list = m.entries.filter { e ->
            e.story != null && e.place == placeKey && !e.followOnOnly && storyAllowed(e, m, now) &&
                MessagesRuntime.assets.ready(e.needs.values.toList())
        }
        if (list.isEmpty()) return null
        val ordered = list.sortedWith(
            compareBy<Entry> { seen(it) }.thenByDescending { it.priority }.thenBy { it.id },
        ).take(StoryRow.MAX)
        val circles = ordered.mapNotNull { e ->
            val label = storyLabel(e) ?: return@mapNotNull null
            StoryCircle(e.ref, label, thumbnail(e), seen(e))
        }
        if (circles.isEmpty()) return null
        val shown = ordered.filter { e -> circles.any { it.ref === e.ref } }
        val context: Context = MessagesRuntime.tracker.current ?: app
        val accent = theme.color("primary", dark(context))
        return StoryRow(circles, accent, Languages.rtl(appLanguage)) { index ->
            MessageThreads.onState { openStories(shown, index, false, fromCircle = true) }
        }
    }

    /** Is [e] inside the time it was signed for and its schedule, and is this app and phone among those it is for? */
    private fun within(e: Entry, now: Long): Boolean {
        if (!signed(e, false)) return no(e, "outside the time it was signed for")
        // The signed schedule (days, hours, start, end) allows it only when both clocks say so
        if (!Rules.scheduled(e.schedule, now) || !Rules.scheduled(e.schedule, now - Updates.skew)) return no(e, "schedule")
        if (!Rules.conditions(e.conditions, appVersion, appLanguage, phoneLanguage, Rules.deviceType())) return no(e, "not in audience")
        return true
    }

    /** Has this person seen [e] as it is now? */
    private fun seen(e: Entry): Boolean = ledger.seen(e.id + ":" + e.ref.version)

    /** Did the dashboard ask this paired test phone to show the published Test message [e] now? */
    private fun asked(e: Entry, m: Manifest): Boolean =
        testKey && MessagesRuntime.gate.isPaired && m.showNow?.optString("message_id") == e.id

    /** What lets a story show now, besides its limits (a circle shows whatever they say). */
    private fun storyAllowed(e: Entry, m: Manifest, now: Long): Boolean {
        if (e.preview && !MessagesRuntime.gate.isPaired) return false
        if (!within(e, now)) return false
        if (!Safety.mayShow(e.ref)) return no(e, "failed in this launch")
        return m.active
    }

    /** The language [e] is shown in to this person (and whether it is a fallback); null when it has none for them. */
    private fun language(e: Entry, m: Manifest) = Languages.choose(
        appLanguage, e.translations.keys().asSequence().toList(), Entry.text(e.json, "default_language"), m.defaultLanguage,
        e.json.optString("language_fallback") == "hide", e.json.optBoolean("pcm_falls_back_to_english"),
    )

    /** [need]'s picture as it is stored on the phone. */
    private fun stored(need: AssetNeed) = ImageSource(MessagesRuntime.assetStore.file(need.sha256), need.sha256, need.width, need.height)

    /** A story's label in the language it is shown in; null when it has no words for it (it isn't shown). */
    private fun storyLabel(e: Entry): String? {
        val m = manifest ?: return null
        val layout = e.story ?: return null
        val chosen = language(e, m) ?: return null
        return (e.translations.optJSONObject(chosen.first)?.opt(layout.labelId) as? String)?.trim()?.takeIf { it.isNotEmpty() }
    }

    /** The circle's picture: the story's own, else the first picture of the part it names (or of its first part). */
    private fun thumbnail(e: Entry): ImageSource? {
        val layout = e.story ?: return null
        val asset = layout.thumbnailAsset ?: run {
            val part = layout.parts.firstOrNull { it.id == layout.thumbnailPart } ?: layout.parts.first()
            firstImage(part.parsed.frames.first().root)
        } ?: return null
        val need = e.needs[asset] ?: return null
        if (!MessagesRuntime.assets.ready(listOf(need))) return null
        return stored(need)
    }

    private fun firstImage(b: Block): String? {
        b.assetId?.let { return it }
        for (c in b.children) firstImage(c)?.let { return it }
        return null
    }

    /**
     * Opens the story at [start] of [row] over the screen in front (any thread): a tap on a circle ([fromCircle]),
     * a trigger, "Show now" or a follow-on ([force]). Each part is drawn from the signed, verified story alone.
     */
    private fun openStories(row: List<Entry>, start: Int, force: Boolean, fromCircle: Boolean) {
        val stories = row.map { e ->
            val layout = e.story!!
            val parts = layout.parts.map { part -> StoryPart(part.id, part.durationMs) { w -> input(e, w, part.content) }.also { it.background = part.background } }
            // Asked again as it goes up: the screen may have turned quiet (a tap on a circle is asked for), and the
            // story may have been stopped meanwhile
            val allowed = { up: Boolean -> (up || force || fromCircle || mayCover()) && !Manifest.typedOnQuiet(e, screen) && mayStay(e, sched(), force) }
            Story(e.ref, parts, seen(e), allowed)
        }
        onMain {
            Guard.mainDo(GuardSite.PRESENT, null) {
                val host = MessagesRuntime.stories
                if (fromCircle) synchronized(circleOpened) { circleOpened.add(row[start].id) }
                if (!host.show(StoryRequest(stories, start))) {
                    synchronized(circleOpened) { circleOpened.remove(row[start].id) }
                    MsgLog.d("${row[start].id}: the story can't open now")
                }
            }
        }
    }

    /** "Preview on my phone" for a story: every part pictured and checked as it comes up. Main thread. */
    private fun storyPreview(ref: MessageRef, showId: Long, partId: String?, index: Int, count: Int, left: Boolean) {
        if (!ref.preview || !MessagesRuntime.gate.isPaired) return
        val e = manifest?.entry(ref.messageId) ?: return
        val fingerprint = e.delivery.optString("fingerprint").takeIf { FINGERPRINT.matches(it) } ?: return
        val language = synchronized(shownLanguage) { shownLanguage[ref.messageId] }?.first
        PhonePreviews.askPart(ref, showId, watching[showId]?.get(), fingerprint, language, partId, index, count, left)
    }

    /** The words of a story's header: the app's name and the story's label. Main thread. */
    private fun storyTitle(story: Story): StoryTitle? {
        val app = app ?: return null
        val e = manifest?.entry(story.ref.messageId) ?: return null
        val label = storyLabel(e) ?: return null
        val name = try {
            app.applicationInfo.loadLabel(app.packageManager).toString().trim()
        } catch (_: Throwable) {
            ""
        }
        return StoryTitle(name, label, Languages.rtl(appLanguage))
    }

    /**
     * How far people get in a story: the parts reached, where it was closed and whether it was watched to the end.
     * Ids only: nothing of what a story says and nothing about the person.
     */
    private object StoryEvents : StoryListener {
        override fun onPart(ref: MessageRef, showId: Long, partId: String, index: Int, count: Int, first: Boolean) {
            if (!first) return
            storyPreview(ref, showId, partId, index, count, false)
            MessageThreads.onState { events.add("inapp_story_part_view", ref, JSONObject().put("slide_id", partId)) }
        }

        override fun onLeft(ref: MessageRef, showId: Long, partId: String?, index: Int, reason: String, watched: Boolean) {
            storyPreview(ref, showId, partId, index, 0, true)
            MessageThreads.onState {
                if (watched) {
                    events.add("inapp_story_complete", ref, null)
                } else {
                    events.add("inapp_story_close", ref, partId?.let { JSONObject().put("slide_id", it) })
                }
            }
        }
    }

    // ------------------------------------------------------------------------------- screens, sessions, links

    /** The screen the person is on now. Any thread. */
    fun screenShown(name: String) {
        screen = name
        everNamed = true
        onMain { nameFront(name) }
        val fresh = screens.size < 500 && screens.add(name)
        // Nothing starts while the module is off: the screen is only remembered
        if (!MessagesRuntime.active) return
        MessageThreads.onState {
            val since = clock()
            screenSince = since
            if (fresh) scheduleReport()
            val m = manifest ?: return@onState
            // A goal may have just been reached: a fresh manifest says so (at most once a minute)
            // A goal may have just been reached: a fresh manifest says so (a best-effort refresh with its own small
            // allowance, so it never takes the calls that updates need)
            if (goalWatched(m) && Updates.mayGoalFetch()) fetch()
            considerOverlays(MOMENT_SCREEN, null)
            for (e in m.entries) {
                if (e.triggerType != "seconds_on_screen" || Entry.text(e.trigger!!, "screen") != name) continue
                val seconds = e.trigger.optInt("seconds", 0).coerceIn(1, 600)
                MessageThreads.onStateLater(seconds * 1000L) { if (screen == name && screenSince == since) considerOverlays(MOMENT_SECONDS, e.id) }
            }
        }
    }

    private fun goalWatched(m: Manifest): Boolean = m.entries.any { it.triggerType == "goal_reached" }

    /**
     * Main thread: [name] belongs to the screen that is resumed now, or, when none is (the app names its screen in
     * `onCreate` or before `super.onResume()`), to the next one that resumes. A pop-up message on its way to a
     * quiet screen is given up; the moment that brought it stays, so it shows on the next screen that isn't.
     */
    private fun nameFront(name: String) {
        val front = resumedNow?.get()
        if (front != null) {
            named[front] = name
            frontUnnamed = false
        } else {
            nameWaiting = name
        }
        if (!mayCover() && MessagesRuntime.overlayShowing) MessagesRuntime.overlay.cancelPending()
    }

    override fun onResumed(activity: Activity) {
        resumedNow = WeakReference(activity)
        nameWaiting?.let { named[activity] = it }
        nameWaiting = null
        // Back on a screen the app named before (it may name it only once, in onCreate): that name again
        val name = named[activity]
        if (name != null) screen = name
        frontUnnamed = name == null && everNamed
        wakeWatchers()
        MessageThreads.onState {
            if (!MessagesRuntime.active) return@onState
            readLanguages(activity)
            considerOverlays(MOMENT_RESUME, null)
        }
    }

    override fun onPaused(activity: Activity) {
        if (resumedNow?.get() === activity) resumedNow = null
    }

    override fun onForeground(foreground: Boolean) {
        val now = clock()
        val up = uptime()
        if (foreground) wakeWatchers()
        // When this task breaks, the checks still follow the app to the front or away
        MessageThreads.onState({ if (MessagesRuntime.active) Updates.foreground(foreground) }) {
            if (!foreground) {
                backgroundAt = now
                Updates.foreground(false)
                momentTimer?.cancel(false)
                momentTimer = null
                return@onState
            }
            openedAt = up
            if (!MessagesRuntime.active) return@onState
            // What ended by the clock while the app was away is taken off the screen it comes back to
            checkClock()
            // Back after half an hour away: a new session, with its own pop-up message. What a link brought
            // belongs to the session it opened
            if (backgroundAt > 0 && now - backgroundAt > SESSION_GAP_MS) {
                ledger.newSession()
                openPending = true
                clearArrival()
            }
            backgroundAt = 0
            Updates.foreground(true)
            events.flush()
            checkArrival()
        }
    }

    /** After the app opens or comes back: the link that opened it, read from the core a few times. */
    private fun checkArrival() {
        for (delay in ARRIVAL_CHECKS) {
            MessageThreads.onStateLater(delay) {
                onMain {
                    val click = try {
                        clickId()
                    } catch (_: Throwable) {
                        null
                    }
                    if (click != null) MessageThreads.onState { arrived(click) }
                }
            }
        }
    }

    /**
     * A link opened the app (state thread): asked once for each click. The call says how long ago the app came
     * to the front, counted on the clock that only runs forward, and the server answers with the link's
     * messages only while that, and its own record of the click, are recent. A click from last week that this
     * phone only now asks about (the first time the module wakes) gets nothing.
     */
    private fun arrived(click: String) {
        // The click of the dashboard's pairing link brings no message. Nothing is sent for it before the person has
        // answered the pairing question, and after that only the pairing is
        if (PairByClick.isPairingClick(click)) return
        if (!trusted || ledger.arrival == click || click.length !in 4..64) return
        ledger.arrival = click
        saveLedger()
        val ago = ((uptime() - openedAt) / 1000L).coerceIn(0L, ARRIVAL_AGO_MOST)
        val body = JSONObject().put("click_id", click).put("opened_seconds_ago", ago).toString().toByteArray(Charsets.UTF_8)
        MessageThreads.onNetwork {
            val a = MessagesRuntime.http.call("POST", MSG + "arrival", body, emptyMap(), 64 * 1024) ?: return@onNetwork
            val answered = uptime()
            if (a.status != 200) return@onNetwork
            val o = try {
                JSONObject(String(a.body, Charsets.UTF_8))
            } catch (_: Throwable) {
                return@onNetwork
            }
            MessageThreads.onState {
                // How long the messages may still show, counted from the moment the answer arrived. Nothing left
                // (the open was too long ago): nothing is shown and none of the link's values are used
                val left = o.optLong("expires_in_seconds", ARRIVAL_SECONDS).coerceIn(0L, ARRIVAL_SECONDS)
                if (left <= 0L) return@onState clearArrival()
                arrivalIds = Manifest.strings(o.optJSONArray("message_ids")).toSet()
                val v = HashMap<String, String>()
                o.optJSONObject("values")?.let { j -> for (k in j.keys()) Manifest.scalar(j.opt(k))?.let { v[k] = it } }
                arrivalValues = v
                arrivalUntil = answered + left * 1000L
                // After the page the link opens has had a moment to load
                if (arrivalIds.isNotEmpty()) MessageThreads.onStateLater(ARRIVAL_WAIT_MS) { considerOverlays(MOMENT_ARRIVAL, null) }
            }
        }
    }

    /** True while what the last link brought may still show. */
    private fun arrivalLive(): Boolean = arrivalUntil > 0 && uptime() < arrivalUntil

    private fun clearArrival() {
        arrivalIds = emptySet()
        arrivalValues = emptyMap()
        arrivalUntil = 0
    }

    // ------------------------------------------------------------------------------- languages and theme

    /**
     * State thread: the app's language now, its languages and the phone's, as [given] (the screen in front) sees
     * them. The languages the app declares in its locale config don't change while it runs: read once a launch.
     */
    fun readLanguages(given: Context? = null) {
        val app = app ?: return
        val context: Context = given ?: MessagesRuntime.tracker.current ?: app
        val lang = Languages.normalize(languageOverride) ?: Languages.appLanguage(context) ?: "en"
        appLanguages = languagesOverride?.mapNotNull { Languages.normalize(it) } ?: declared ?: localeConfig(context).also { declared = it }
        phoneLanguage = Languages.phoneLanguage() ?: lang
        if (lang != appLanguage) {
            appLanguage = lang
            languageChanged()
        }
    }

    /** The app switched language: places draw again in it, and a pop-up message is drawn again (or closes). */
    private fun languageChanged() {
        switchAt = clock()
        epoch++
        scheduleReport()
        if (manifest == null) return
        redraw()
    }

    /** Everything on screen is drawn again as things are now: each place where it is, a pop-up in its place. */
    private fun redraw() {
        MessagesRuntime.invalidate()
        onMain { if (MessagesRuntime.overlayShowing) MessagesRuntime.overlay.redraw() }
    }

    /** The theme changed (or was first set): its fonts are loaded and every message drawn with it. State thread. */
    fun loadTheme() {
        val app = app ?: return
        val t = themeSetup
        // The same theme given again (an app sets it on every screen) changes nothing: nothing is drawn again
        val files = fontFiles
        val given = (t?.let { "${it.colors.toSortedMap()}|${it.darkColors.toSortedMap()}|${it.corner}|${it.mode}|${it.font}|${it.fontWeights.toSortedMap()}|${it.fontName}" } ?: "") +
            if (files.isEmpty()) "" else "|" + files.toSortedMap()
        if (given == themeLoaded) return
        themeLoaded = given
        if (t != null) {
            theme.set(t.colors, t.darkColors)
            theme.corner = t.corner
            theme.appearance = t.mode
        }
        var faces = t?.faces(app)
        if (files.isNotEmpty()) {
            // Each weight's own file again, from where a host in another framework keeps its fonts
            val all = java.util.TreeMap<Int, android.graphics.Typeface>(faces ?: emptyMap())
            for ((weight, path) in files) {
                if (weight !in 100..900 || weight % 100 != 0) continue
                try {
                    val face = if (path.startsWith("/")) android.graphics.Typeface.createFromFile(path) else android.graphics.Typeface.createFromAsset(app.assets, path)
                    // The platform answers a file that isn't a font with its own font: that isn't this weight's file
                    if (face != null && face !== android.graphics.Typeface.DEFAULT) all[weight] = face
                } catch (_: Throwable) {
                    // A file that isn't there: that weight is drawn with the nearest one there is
                }
            }
            faces = all.ifEmpty { null }
        }
        Fonts.faces = faces
        epoch++
        redraw()
    }

    /**
     * Font files by weight (100 to 900), each a path inside the app's assets (`fonts/Inter-Bold.ttf`) or a file's
     * full path: for hosts in other frameworks, whose apps name fonts and keep them as files. Used together with
     * what the theme's font resources give; for a weight given both ways, the file counts.
     */
    @Volatile @JvmField var fontFiles: Map<Int, String> = emptyMap()

    /** The font's name for the setup report when the fonts come from files. */
    @Volatile @JvmField var fontFilesName: String? = null

    // ------------------------------------------------------------------------------- events

    override fun renderSkipped(ref: MessageRef, reason: SkipReason) = renderSkipped(ref, reason, null)

    override fun renderSkipped(ref: MessageRef, reason: SkipReason, detail: String?) {
        MessageThreads.onState {
            val extra = JSONObject().put("reason", reason.code)
            // Which check of the signature failed: one of eight fixed words, nothing of the message or the person
            if (detail != null) extra.put("detail", detail)
            events.add("inapp_render_skipped", ref, extra)
        }
    }

    override fun tapped(action: SafeAction, source: ActionSource) {
        val ref = source.session.ref
        val fields = JSONObject().put("action_type", if (action.linkId != null) "clikgate_link" else action.kind.wire)
        source.block?.let { fields.put("button_id", it.block.id) }
        action.linkId?.let { fields.put("link_id", it) }
        (source.partId ?: source.frame.slideId)?.let { fields.put("slide_id", it) }
        MessageThreads.onState {
            // From layout version 2 a tap on the whole message, or anywhere on a story's part, is named too
            if (source.block == null && (source.partId != null || (manifest?.entry(ref.messageId)?.parsed?.version ?: 1) >= 2)) {
                fields.put("button_id", LayoutEngine.WHOLE)
            }
            events.add("inapp_tap", ref, fields)
            // A preview's tap counts for nothing: "stop after a tap" is about the published message
            if (!ref.preview) {
                ledger.tap(ref.counted)
                saveLedger()
            }
            MessagesRuntime.invalidate()
        }
    }

    override fun onShown(ref: MessageRef, showId: Long, view: View) {
        val overlay = ref.placeKey == null
        if (overlay) {
            popUpForced = forcedShow
            popUpId = ref.messageId
        }
        MessageThreads.onState {
            if (switchAt > 0) {
                lastSwitchMs = clock() - switchAt
                switchAt = 0
            }
            // A story opened: its circle is grey from now on, everywhere it is shown
            if (manifest?.entry(ref.messageId)?.story != null && !ref.preview) {
                ledger.saw(ref.messageId + ":" + ref.version)
                saveLedger()
                MessagesRuntime.invalidate()
            }
            // A pop-up that comes back on a rebuilt screen (a rotation) is the same showing. A story opened from its
            // circle never counts against the pop-up limits
            val tapped = synchronized(circleOpened) { circleOpened.remove(ref.messageId) }
            if (overlay && !tapped && once(overlaysCounted, showId) && ref.messageId !in followOns) ledger.overlays++
            if (overlay) used(ref.messageId)
            // A preview leaves no trace in what the phone remembers of the message
            if (!ref.preview) ledger.markShown(ref.counted)
        }
        watching[showId] = WeakReference(view)
        mains[showId] = ref.messageId
        Watch(ref, showId, null, whole = true).run()
        preview(ref, view)
    }

    /** The same showing, drawn again (a new language or theme, a new width): whoever watches it looks at the new views. */
    override fun onRedrawn(ref: MessageRef, showId: Long, view: View) {
        if (watching.containsKey(showId)) watching[showId] = WeakReference(view)
        preview(ref, view)
    }

    /**
     * A message previewed from the dashboard on this paired phone (a test build or the app from the store): its
     * picture goes back to the dashboard. Never from a phone that isn't paired.
     */
    private fun preview(ref: MessageRef, view: View) {
        if (!ref.preview || !MessagesRuntime.gate.isPaired) return
        // A story is pictured part by part (see storyPreview)
        if (manifest?.entry(ref.messageId)?.story != null) return
        val fingerprint = manifest?.entry(ref.messageId)?.delivery?.optString("fingerprint") ?: return
        if (!FINGERPRINT.matches(fingerprint)) return
        PhonePreviews.ask(ref, view, fingerprint, synchronized(shownLanguage) { shownLanguage[ref.messageId] }?.first)
    }

    private fun <T> once(set: LinkedHashSet<T>, item: T): Boolean {
        if (!set.add(item)) return false
        if (set.size > COUNTED_KEPT) set.remove(set.first())
        return true
    }

    override fun onHidden(ref: MessageRef, showId: Long, reason: String) {
        watching.remove(showId)
        mains.remove(showId)
        if (ref.placeKey == null && popUpId == ref.messageId) popUpId = null
        if (reason == "close" || reason == "outside" || reason == "swipe" || reason == "back") {
            // A story says where it was closed with its own event
            MessageThreads.onState { if (manifest?.entry(ref.messageId)?.story == null) events.add("inapp_dismiss", ref, null) }
        }
    }

    override fun onSlide(ref: MessageRef, showId: Long, slideId: String?, index: Int) {
        if (!watching.containsKey(showId)) return
        val main = mains[showId] == ref.messageId
        // The first message of a rotating place is already watched since it was shown
        if (main && slideId == null) return
        // A place rotating several messages counts a view of each message whose slide is seen. Either is watched
        // from now until it leaves the front; when it comes back it is watched again, from the start
        Watch(ref, showId, if (main) slideId else null, whole = false).run()
    }

    private val watching = ConcurrentHashMap<Long, WeakReference<View>>()
    private val mains = ConcurrentHashMap<Long, String>()

    /**
     * Counts one view. A view is the message (or a slide) on screen for a full second without a break, at least
     * half of it visible, in front of the person: the app in the foreground, its window in focus (no dialog and
     * no other screen over it), nothing of the app's own painted over it in its window ([Covering]), no pop-up
     * message of the module over a message in a place, the place on the screen the app is on (when its host said
     * which screen it sits on), and in a carousel the slide itself in front.
     *
     * It looks four times a second and measures by the clock: the second runs from the first look that found
     * the message there to a later look at least 1,000 ms after it, and the event carries the time measured. A
     * look that doesn't find it there starts the count again.
     *
     * [whole]: the showing itself, watched for as long as it is up. Otherwise a slide, or a message of a place
     * that rotates several: watched from the moment it comes to the front until it leaves it. Main thread.
     */
    private class Watch(val ref: MessageRef, val showId: Long, val slide: String?, val whole: Boolean) : Runnable {
        /** When the unbroken run of looks that found it on screen began (the main thread's clock); 0: not there at the last look. */
        private var since = 0L

        override fun run() {
            Guard.mainDo(GuardSite.TIMER, null) { step() }
        }

        private fun step() {
            // The showing's views as they are now (it may have been drawn again since)
            val v = watching[showId]?.get() ?: return
            // Nobody can see it (the app is in the background, its screen is covered by another): no looking four
            // times a second until the app or the screen is back
            if (!MessagesRuntime.tracker.foreground || (v.isAttachedToWindow && v.windowVisibility != View.VISIBLE)) {
                since = 0L
                if (parked.size < COUNTED_KEPT) parked.add(this)
                return
            }
            val front = (v as? SlideHost)?.inFront(ref.messageId, slide) ?: true
            if (!whole && !front) return
            val r = android.graphics.Rect()
            val area = v.width.toLong() * v.height
            val percent = if (area > 0 && v.isShown && v.getGlobalVisibleRect(r)) (r.width().toLong() * r.height() * 100 / area).toInt() else 0
            // A message in a place is under any pop-up message that is up, whatever its own rectangle says, and
            // nobody sees a place that sits on another screen of the app than the one the app is on
            val covered = ref.placeKey != null && (MessagesRuntime.overlayCovering || elsewhere(v))
            var there = front && percent >= 50 && !covered && v.hasWindowFocus() && MessagesRuntime.tracker.foreground
            var seen = percent
            if (there) {
                // What the app itself has put over the message hides it too: a cover of its own, a sheet, another
                // screen laid over this one. (Another window over it has taken the focus, which is asked above)
                seen = percent * Covering.open(v, r) / 100
                there = seen >= 50
            }
            val now = android.os.SystemClock.uptimeMillis()
            if (!there) {
                since = 0L
            } else if (since == 0L) {
                since = now
            } else if (now - since >= VIEW_MS) {
                val ms = now - since
                MessageThreads.onState { counted(ref, showId, slide, seen, ms) }
                return
            }
            MessageThreads.postMain(this, STEP_MS)
        }
    }

    /**
     * True when the place that holds [content] sits on a screen of the app that isn't the one the app is on now,
     * as far as both are known: its host said where the place is, and the app names its screens. Main thread.
     */
    private fun elsewhere(content: View): Boolean {
        val on = (content.parent as? ClikgatePlaceView)?.host?.screen ?: return false
        val now = screen ?: return false
        return on != now
    }

    /** The app or a screen came back to the front: the watchers that waited for it look again. Main thread. */
    private fun wakeWatchers() {
        if (parked.isEmpty()) return
        val waiting = ArrayList(parked)
        parked.clear()
        for (w in waiting) MessageThreads.postMain(w, STEP_MS)
    }

    private fun counted(ref: MessageRef, showId: Long, slide: String?, percent: Int, visibleMs: Long) {
        val fields = JSONObject().put("visible_ms", visibleMs.coerceIn(VIEW_MS, VIEW_MS_MOST)).put("visible_percent", percent.coerceIn(0, 100))
        val id = ref.messageId
        // Once per showing: coming back to a slide, a rotation or a redraw is not another view
        if (!once(countedOnce, "$showId:$id:${slide ?: ""}")) return
        if (slide != null) {
            fields.put("slide_id", slide)
            return events.add("inapp_slide_view", ref, fields)
        }
        synchronized(shownLanguage) { shownLanguage[id] }?.let { (lang, fallback) ->
            fields.put("language", lang)
            if (fallback) fields.put("used_fallback", true)
        }
        events.add("inapp_view", ref, fields)
        // Previews and follow-ons count no limit
        if (!ref.preview && !followOns.remove(id)) {
            ledger.view(ref.counted, clock())
            saveLedger()
        }
    }

    // ------------------------------------------------------------------------------- report and setup check

    private fun scheduleReport() {
        if (reportScheduled || !trusted) return
        reportScheduled = true
        val task = MessageThreads.onStateLater(REPORT_DELAY_MS) {
            reportScheduled = false
            report(null)
        }
        if (task == null) reportScheduled = false
    }

    /** What the app tells Clikgate about itself (sent when it changed). [check] adds "Check my setup" (test keys). */
    fun report(check: JSONObject?) {
        val app = app ?: return
        if (!MessagesRuntime.active || !trusted) return
        val t = themeSetup
        val colors = JSONObject()
        for (i in AppTheme.TOKENS.indices) {
            if (t == null || AppTheme.TOKENS[i] !in t.colors) continue
            colors.put(AppTheme.TOKENS[i], String.format("#%06X", theme.light[i] and 0xFFFFFF))
        }
        val faces = Fonts.faces
        val th = JSONObject().put("system_font", faces == null).put("weights", JSONArray(Fonts.weights().toList()))
            .put("colors", colors).put("corner_radius", theme.corner.toDouble()).put("mode", arrayOf("light", "dark", "system")[theme.appearance])
        if (faces != null) (t?.name(app) ?: fontFilesName)?.let { th.put("font_family", it) }
        val pl = JSONArray()
        for ((k, at) in places) {
            val place = JSONObject().put("key", k)
            if (at.isNotEmpty()) place.put("screen", at)
            pl.put(place)
        }
        val o = JSONObject().put("engage_version", Compatibility.ENGAGE).put("requires_clikgate_sdk", Compatibility.SDK_MIN)
            .put("theme", th).put("places", pl).put("screens", JSONArray(screens.toList()))
            .put("custom_actions", JSONArray(actions.keys.toList())).put("paths", JSONArray(paths.toList()))
            .put("languages", JSONArray(appLanguages.ifEmpty { listOf(appLanguage) }.take(MAX_LANGUAGES))).put("language", appLanguage)
        appVersion?.let { o.put("app_version", it.take(50)) }
        // The names of the app's own variables and what they are: never a value
        val variables = variablesJson()
        if (variables.length() > 0) o.put("variables", variables)
        reportVariables(variables)
        // The Clikgate SDK the add-on runs with, as the SDK itself says it
        MessagesRuntime.gate.sdkVersion?.let { o.put("clikgate_sdk_version", it) }
        // The IDs of the public keys built into this app version, so "Check my setup" can tell a key that is missing
        seal?.let { o.put("signing_key_ids", JSONArray(it.keyIds)) }
        val hash = o.toString().hashCode().toString()
        if (check == null && store?.string("report") == hash) return
        if (check != null && testKey) o.put("setup_check", check)
        send("report", o, hash, check == null)
    }

    /** Sends [o] to [path]. When Clikgate took it and [keep] says so, [hash] is remembered under the same name. */
    private fun send(path: String, o: JSONObject, hash: String, keep: Boolean) {
        val body = o.toString().toByteArray(Charsets.UTF_8)
        MessageThreads.onNetwork {
            val a = MessagesRuntime.http.call("POST", MSG + path, body, emptyMap(), 16 * 1024)
            if (a == null || a.status !in 200..299) return@onNetwork
            // The report that was taken is an answer from Clikgate, for the timer too
            if (path == "report") Updates.ok()
            if (keep) MessageThreads.onState { store?.put(path, hash) }
        }
    }

    /**
     * The app's own variables, as `setLocalVariables` named them: names and descriptions only. Their values stay
     * on the phone ([LocalValues]); nothing here ever holds one. Any thread.
     */
    fun localVariables(list: List<Pair<String, String?>>) {
        val clean = list.filter { Variables.valid(it.first) }.distinctBy { it.first }.take(MAX_VARIABLES)
            .map { it.first to it.second?.trim()?.take(200)?.ifEmpty { null } }
        LocalValues.declared = clean.map { it.first }.toSet()
        MessageThreads.onState {
            localVariables = clean
            MsgLog.d("Local variables: names reported, values never sent")
            report(null)
            MessagesRuntime.invalidate()
        }
    }

    private fun variablesJson(): JSONArray {
        val out = JSONArray()
        for ((name, description) in localVariables) out.put(JSONObject().put("name", name).also { o -> description?.let { o.put("description", it) } })
        return out
    }

    /** Sends the variables' names and descriptions with the app version, when they changed. State thread. */
    private fun reportVariables(variables: JSONArray) {
        if (variables.length() == 0) return
        val o = JSONObject().put("variables", variables)
        appVersion?.let { o.put("app_version", it.take(50)) }
        val hash = o.toString().hashCode().toString()
        if (store?.string("variables") == hash) return
        send("variables", o, hash, true)
    }

    /** "Check my setup": every step, checked on this phone. State thread. */
    fun setupCheck(): LinkedHashMap<String, Boolean> {
        val out = LinkedHashMap<String, Boolean>()
        val m = manifest
        out["sdk_version"] = true
        out["theme"] = themeSetup != null
        // An app whose host lets no pop-up through (its own overlay host isn't on the screen) has none
        out["overlay_host"] = attachCalled && MessagesRuntime.popUps
        out["places"] = places.isNotEmpty()
        out["screens"] = screens.isNotEmpty()
        var paths = CoreBridge.available() && CoreBridge.hasListener()
        var custom = true
        var coverage = true
        if (m != null) {
            val keys = actions.keys.toSet()
            for (e in m.entries) {
                for (a in actionsOf(e.content, ArrayList())) {
                    try {
                        val safe = SafeAction.vet(a, e.policy)
                        // A page this app version doesn't list among its paths opens the button's fallback: one
                        // without a fallback would do nothing
                        if (safe.kind == SafeAction.Kind.APP_PATH && safe.fallback == null && !knowsPath(safe.target ?: "")) paths = false
                    } catch (_: Refused) {
                        if (a.optString("type") == "custom" && a.optString("key") !in keys) custom = false else paths = false
                    }
                }
                coverage = coverage && covered(e)
            }
        }
        out["paths"] = paths
        out["custom_actions"] = custom
        out["signing_keys"] = trusted
        out["languages"] = appLanguages.isNotEmpty() || languagesOverride != null
        out["language_switch"] = lastSwitchMs in -1L..1000L
        out["font_coverage"] = coverage
        return out
    }

    /** True when the app's font has every letter of every language version of [e]. */
    private fun covered(e: Entry): Boolean {
        if (Build.VERSION.SDK_INT < 23) return true
        val p = android.graphics.Paint()
        p.typeface = Fonts.face(Fonts.picked(400))
        for (lang in e.translations.keys()) {
            val words = e.translations.optJSONObject(lang) ?: continue
            for (k in words.keys()) {
                val text = words.optString(k)
                var i = 0
                while (i < text.length) {
                    val cp = text.codePointAt(i)
                    i += Character.charCount(cp)
                    if (Character.isWhitespace(cp) || Character.getType(cp) == Character.NON_SPACING_MARK.toInt()) continue
                    if (!p.hasGlyph(String(Character.toChars(cp)))) return false
                }
            }
        }
        return true
    }

    // ------------------------------------------------------------------------------- tools

    /**
     * Deletes the stored images and manifest, and forgets suspected crashes: the first download again. A test
     * tool: it works with a test SDK key and does nothing in the app people have (a live key). State thread.
     */
    fun clearCache() {
        if (!MessagesRuntime.active || !testKey) return
        MessagesRuntime.assetStore.clear()
        MessagesRuntime.gate.sentinel?.forgive()
        dir?.let {
            File(it, "manifest.body").delete()
            File(it, "manifest.meta").delete()
            File(it, "manifest.checked").delete()
        }
        manifest = null
        etag = null
        MessagesRuntime.invalidate()
        fetch()
    }

    /** The values the message [ref] was filled with when it was drawn: checked values and signed fallbacks only. */
    override fun values(ref: MessageRef): Map<String, String> = synchronized(filled) { filled[ref.messageId] } ?: emptyMap()

    override fun custom(key: String): ((Map<String, String>) -> Unit)? = actions[key]

    /** True when [path] is one the app registered (or it registered none: then every path goes to its listener). */
    override fun knowsPath(path: String): Boolean = paths.isEmpty() || AppPaths.known(path, paths)

    fun saveLedger() {
        write(File(dir ?: return, "ledger.json"), ledger.json().toString().toByteArray())
    }

    /**
     * A stored JSON object, or null when there is none. A file that is empty or damaged (a sudden power-off can
     * leave one) is deleted, and the module goes on as if it had never been written.
     */
    private fun readJson(f: File): JSONObject? {
        val text = try {
            SmallFiles.text(f, MAX_MANIFEST - 1L)
        } catch (_: Throwable) {
            null
        } ?: return null
        return try {
            JSONObject(text)
        } catch (_: Throwable) {
            f.delete()
            null
        }
    }

    /** Writes [f] whole or not at all: a temporary file, synced to the disk, then renamed into place. */
    private fun write(f: File, bytes: ByteArray) {
        try {
            SmallFiles.write(f, bytes, sync = true)
        } catch (_: Throwable) {
        }
    }

    /** Runs [block] on the main thread, inside the guard. */
    fun onMain(block: () -> Unit) {
        MessageThreads.onMain { Guard.mainDo(GuardSite.CALLBACK, null, block) }
    }

    /** Tests only: what the last link brought, while it may still show. */
    fun linkValuesForTests(): Map<String, String> = if (arrivalLive()) arrivalValues else emptyMap()

    /** Tests only: the events that haven't been sent yet. State thread. */
    fun waitingEventsForTests(): List<JSONObject> = events.waitingForTests()

    /** Tests only. */
    fun resetForTests() {
        installed = false
        app = null
        dir = null
        manifest = null
        etag = null
        trusted = false
        seal = null
        signing = null
        synchronized(filled) { filled.clear() }
        ledger = Ledger(null)
        events.clear()
        overrides.clear()
        followOns.clear()
        countedOnce.clear()
        overlaysCounted.clear()
        themeLoaded = null
        goalsDue.clear()
        clearArrival()
        openedAt = 0
        uptime = android.os.SystemClock::elapsedRealtime
        showNowDone = null
        screenSince = 0
        missedScreen = 0
        nextMoment = 0
        momentTimer?.cancel(false)
        momentTimer = null
        popUpId = null
        popUpForced = false
        forcedShow = false
        popUpEntry = null
        Updates.resetForTests()
        lastFetch = 0
        backgroundAt = 0
        reportScheduled = false
        lastSwitchMs = -1
        switchAt = 0
        themeSetup = null
        languagesOverride = null
        languageOverride = null
        appLanguage = "en"
        screen = null
        debugWanted = false
        attachCalled = false
        actions.clear()
        paths.clear()
        screens.clear()
        places.clear()
        synchronized(owns) { owns.clear() }
        watching.clear()
        mains.clear()
        parked.clear()
        PhonePreviews.resetForTests()
        progressWords.clear()
        named.clear()
        resumedNow = null
        nameWaiting = null
        frontUnnamed = false
        everNamed = false
        declared = null
        resyncAt = 0
        localeConfig = { Languages.appLanguages(it) }
        clickId = { Clikgate.attributionMetadata()["cg_click_id"] }
        clock = System::currentTimeMillis
        Fonts.faces = null
        fontFiles = emptyMap()
        fontFilesName = null
        remembered = null
        Compatibility.wrapper = null
        ActionLauncher.resetForTests()
    }

    private const val MSG = "/v1/sdk/inapp/"
    /** The largest manifest taken (200 messages fit in far less). */
    private const val MAX_MANIFEST = 1024 * 1024
    private const val MAX_MESSAGES = 200
    private const val GOAL_PROGRESS = "goal_progress"
    private const val FORMAT_STORY = "story"
    private const val MAX_VARIABLES = 200
    /** The most languages the server takes in a header or a report. */
    private const val MAX_LANGUAGES = 100
    /** At most this often, a missing image of a message about to show makes the images be checked again. */
    private const val RESYNC_MS = 60_000L
    /** A timer for the next start or end never waits longer than this before it looks again (the phone's clock may be set). */
    private const val MOMENT_WAIT_MOST_MS = 60 * 60_000L
    private const val MOMENT_SLACK_MS = 20L
    private const val SESSION_GAP_MS = 30 * 60_000L
    private const val ROTATING = 5
    private const val COUNTED_KEPT = 500
    private const val SHOW_TRIES = 30
    private const val REPORT_DELAY_MS = 5_000L
    private const val ARRIVAL_WAIT_MS = 1_500L
    private const val STEP_MS = 250L
    private const val VIEW_MS = 1_000L
    private const val VIEW_MS_MOST = 60_000L
    /** The longest a link's messages may show after the open, and the most the phone reports as "opened ago". */
    private const val ARRIVAL_SECONDS = 30L
    private const val ARRIVAL_AGO_MOST = 86_400L
    private val ARRIVAL_CHECKS = longArrayOf(500L, 1_500L, 3_000L, 6_000L, 12_000L)
    private val ID = Regex("^iam_[0-9A-Za-z]{26}$")
    private val FINGERPRINT = Regex("^[0-9a-f]{64}$")

    private const val MOMENT_OPEN = 0
    private const val MOMENT_MANIFEST = 1
    private const val MOMENT_SCREEN = 2
    private const val MOMENT_SECONDS = 3
    private const val MOMENT_ARRIVAL = 4
    private const val MOMENT_RESUME = 5
}
