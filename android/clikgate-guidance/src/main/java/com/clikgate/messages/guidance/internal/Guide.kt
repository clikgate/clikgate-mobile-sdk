package com.clikgate.messages.guidance.internal

import android.app.Activity
import android.app.Application
import android.content.Context
import android.graphics.Rect
import android.net.ConnectivityManager
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.view.View
import android.view.WindowInsets
import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.internal.assets.AssetNeed
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.gate.ActivationGate
import com.clikgate.messages.internal.gate.LinkTarget
import com.clikgate.messages.internal.gate.MessageSeal
import com.clikgate.messages.internal.gate.SealedMessage
import com.clikgate.messages.internal.gate.SigningKeys
import com.clikgate.messages.internal.gate.SigningState
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.manifest.Entry
import com.clikgate.messages.internal.manifest.Languages
import com.clikgate.messages.internal.manifest.Manifest
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.manifest.Rules
import com.clikgate.messages.internal.manifest.Updates
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.SmallFiles
import java.io.File
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicBoolean
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONObject

/** One guidance message whose signature held: the in-app entry Clikgate Engage's limits read, and what it points at. */
internal class Item(
    @JvmField val entry: Entry,
    /** `tooltip`, `spotlight` or `coach_marks`. */
    @JvmField val format: String,
    /** The screen it shows on; null for any. */
    @JvmField val screen: String?,
    @JvmField val message: JSONObject,
    @JvmField val preview: Boolean,
) {
    val ref: MessageRef get() = entry.ref

    /** The steps: one for a tooltip or a spotlight, two to five for coach marks. Each is (step id, anchor, layout). */
    val steps: List<Step> by lazy { Step.of(this) }
}

internal class Step(@JvmField val id: String?, @JvmField val anchor: String, @JvmField val placement: String, @JvmField val content: JSONObject) {
    companion object {
        /** The layout keys Clikgate Engage reads for a message; the guidance's own keys are taken out first. */
        private val LAYOUT = arrayOf("schema_version", "design_mode", "root", "dark", "dismiss", "text_overflow")

        fun of(item: Item): List<Step> {
            val c = item.entry.content
            fun layout(root: Any?): JSONObject {
                val out = JSONObject()
                for (k in LAYOUT) if (c.has(k)) out.put(k, c.opt(k))
                if (root != null) out.put("root", root)
                return out
            }
            if (item.format != "coach_marks") {
                val a = c.optJSONObject("anchor") ?: return emptyList()
                return listOf(Step(null, a.optString("name"), a.optString("placement", "auto"), layout(null)))
            }
            val steps = c.optJSONArray("steps") ?: return emptyList()
            if (steps.length() !in 2..5) return emptyList()
            return (0 until steps.length()).map { i ->
                val s = steps.optJSONObject(i) ?: return emptyList()
                val a = s.optJSONObject("anchor") ?: return emptyList()
                Step(s.optString("id").takeIf { it.isNotEmpty() } ?: return emptyList(), a.optString("name"), a.optString("placement", "auto"), layout(s.opt("root")))
            }
        }
    }
}

/**
 * The add-on at work. It asks Clikgate for the guidance list (on app open and as often as the list says, never more
 * than the in-app manifest is asked), checks every message with Clikgate Engage's own signature check, and on each
 * screen shows the first message whose element is there: never on top of an in-app message, a story, the keyboard
 * or another guidance message, and within Clikgate Engage's own limits. A message whose element isn't on screen shows
 * nothing and is reported as "anchor not found".
 */
internal object Guide {
    const val ADDON = "guidance_widgets"
    private val FORMATS = setOf("tooltip", "spotlight", "coach_marks")
    private const val TICK_MS = 1_000L
    private const val SETTLE_MS = 1_000L

    @Volatile
    private var app: Application? = null
    private var store: Store? = null
    /** The add-on's way to the network (tests put their own here). */
    @JvmField
    var net = Net()

    /** Clikgate Engage is on and hasn't stopped for this launch (tests answer it). */
    @JvmField
    var engageOn: () -> Boolean = { Updates.on() }

    /** The version Clikgate's version check last answered: the list is asked for again when it changes. */
    @JvmField
    var engageVersion: () -> String? = { Updates.latest }

    /** The messages whose signatures held, newest list. Main thread reads; replaced whole. */
    @Volatile
    var items: List<Item> = emptyList()
        internal set

    @Volatile
    private var manifest: Manifest? = null
    private var etag: String? = null
    @Volatile
    private var fetchedAt = 0L
    @Volatile
    private var listedFor: String? = null
    @Volatile
    private var waitUntil = 0L
    private var failures = 0
    private val asking = AtomicBoolean()
    /** Per message: when its pictures may be asked for again, and how many tries failed in a row. */
    private val pictureWait = HashMap<String, LongArray>()
    private val picturesThisHour = ArrayList<Long>()
    private val fetchesThisHour = ArrayList<Long>()

    @Volatile
    private var off = false

    private var resumed: WeakReference<Activity>? = null

    /** The message on screen now (main thread). */
    var showing: Overlay? = null

    /** Reported "anchor not found" this session, as `id:version`. */
    private val skipped = HashSet<String>()

    /** Messages whose drawing failed this session (`id:version`): not tried again until the next one. */
    private val failed = HashSet<String>()

    /** Messages that were up this session (`id:version`): none of them comes back by itself, however it went. */
    private val closed = HashSet<String>()

    /** Messages whose pictures are being fetched now. */
    private val fetching = HashSet<String>()

    private var anchorsLater = false
    private val missingSince = HashMap<String, Long>()
    private var ticking = false
    private var reportedAnchors = HashMap<String, Pair<String, Long>>()

    fun start(context: android.content.Context, version: String) {
        if (app != null) return
        val a = context.applicationContext as? Application ?: return
        prepare(a)
        a.registerActivityLifecycleCallbacks(Lifecycle)
        Anchors.changed = Runnable { MessageThreads.postMain({ reportAnchors() }, 1_500L) }
        Lane.run {
            loadSaved()
            val ctx = net.context(10_000L) ?: return@run
            AddonReport.report(net, ctx, store!!, ADDON, version, JSONArray().put("tooltip").put("spotlight").put("coach_marks"), appVersion(), System::currentTimeMillis)
            fetch(ctx)
        }
        MessageThreads.onMain { MessagesRuntime.tracker.current?.let { Lifecycle.onActivityResumed(it) } }
    }

    // ------------------------------------------------------------------------------------------------ the list

    /** Where the add-on keeps what it holds (tests start here too). */
    fun prepare(a: Application) {
        app = a
        store = Store(a)
    }

    private fun loadSaved() {
        val s = store ?: return
        val saved = synchronized(s.lock) { s.read(s.manifestFile, MAX_MANIFEST.toLong()) } ?: return
        val ctx = net.context(5_000L) ?: return
        take(saved, ctx)
    }

    /**
     * Due: at the first start, then only once Clikgate Engage's version check answered something new (the in-app
     * list's own rhythm, never more often), outside a failed call's wait, not while Clikgate Engage is off or stopped
     * for this launch, and with data saver on (or 2G) at most once in 10 minutes.
     */
    fun due(now: Long = SystemClock.elapsedRealtime()): Boolean =
        !off && now >= waitUntil && engageOn() && (fetchedAt == 0L || engageVersion() != listedFor) &&
            (fetchedAt == 0L || !saving() || now - fetchedAt >= SAVER_MS)

    /** Asks for the list when it is due, one call at a time. Work thread. */
    fun fetch(ctx: ClikgateRequestContext) {
        if (!due() || !asking.compareAndSet(false, true)) return
        try {
            ask(ctx)
        } finally {
            asking.set(false)
        }
    }

    private fun ask(ctx: ClikgateRequestContext) {
        val now = SystemClock.elapsedRealtime()
        if (!hourly(fetchesThisHour, now, 30)) return
        fetchedAt = now
        val version = engageVersion()
        val path = "/v1/sdk/guidance/manifest" + (appVersion()?.let { "?app_version=" + android.net.Uri.encode(it.take(50)) } ?: "")
        val answer = net.call(ctx, "GET", path, null, MAX_MANIFEST, 20_000L, etag)
        when (answer?.status) {
            200 -> {
                val json = try {
                    JSONObject(String(answer.body, Charsets.UTF_8))
                } catch (_: Exception) {
                    return failed(answer, now)
                }
                etag = answer.etag
                take(json, ctx)
                val s = store
                if (s != null) synchronized(s.lock) { s.write(s.manifestFile, json) }
                answered(version)
            }
            304 -> answered(version)
            403 -> {
                // Switched off for the organisation: nothing is shown, and nothing more is asked until the next start
                off = true
                items = emptyList()
            }
            401 -> {
                // The key refused: the core is told (its own rule stops its calls), and the list waits an hour
                try {
                    com.clikgate.Clikgate.reportServerError("invalid_sdk_key", null)
                } catch (_: Throwable) {
                }
                waitUntil = now + HOUR_MS
            }
            else -> failed(answer, now)
        }
    }

    private fun answered(version: String?) {
        listedFor = version
        failures = 0
        waitUntil = 0L
    }

    /** No answer, or one that isn't the list: 60 s doubling to an hour, at least what Retry-After asks up to 15 minutes. */
    private fun failed(answer: Net.Answer?, now: Long) {
        failures++
        waitUntil = now + wait(failures, answer)
    }

    private fun wait(failures: Int, answer: Net.Answer?): Long {
        var ms = minOf(60_000L shl minOf(failures - 1, 6), HOUR_MS)
        if (answer != null && answer.retryAfter > 0) ms = maxOf(ms, minOf(answer.retryAfter * 1_000L, 900_000L))
        return ms
    }

    /** True, and counted, while fewer than [most] calls of [list] were made in the last hour. */
    private fun hourly(list: ArrayList<Long>, now: Long, most: Int): Boolean = synchronized(list) {
        list.removeAll { now - it > HOUR_MS }
        if (list.size >= most) return false
        list.add(now)
        true
    }

    /** Checks every message of [json] and keeps those whose signature holds. */
    fun take(json: JSONObject, ctx: ClikgateRequestContext, now: Long = System.currentTimeMillis()) {
        val a = app ?: return
        val s = store ?: return
        val mode = if (ActivationGate.isTestKey(ctx.sdkKey)) ActivationGate.MODE_TEST else ActivationGate.MODE_LIVE
        val engage = SigningState(SigningState.fileFor(File(a.noBackupFilesDir, "clikgate_messages"), mode))
        val keys = SigningKeys.read(MessagesRuntime.signingKeys).filter { !engage.isRevoked(it.keyId) }
        // The organisation's signed settings, as Clikgate Engage took them in (it only keeps settings whose signature
        // held): their limits, quiet screens and allowed web domains count for guidance too
        val m = Manifest(json).also { m ->
            engage.held?.let { h ->
                try {
                    m.rule(JSONObject(h.optString("signed")), h)
                } catch (_: Exception) {
                }
            }
        }
        val out = ArrayList<Item>()
        synchronized(s.lock) {
            s.root.mkdirs()
            // The add-on's own memory: revoked keys, and the newest version seen of each message (versions only go up)
            val state = SigningState(SigningState.fileFor(s.root, mode))
            val seal = MessageSeal(keys, mode, a.packageName, state)
            seal.revocations(json.optJSONArray("revocations"))
            seal.withdrawals(json.optJSONArray("withdrawals"))
            val list = json.optJSONArray("messages") ?: JSONArray()
            val density = a.resources.displayMetrics.density
            for (i in 0 until minOf(list.length(), 50)) {
                val delivery = list.optJSONObject(i) ?: continue
                val sealed = seal.open(delivery, now, null, false, null) as? SealedMessage ?: continue
                val message = sealed.message
                val format = message.optString("format")
                if (format !in FORMATS) continue
                val ref = MessageRef(sealed.id, sealed.version, sealed.variant)
                delivery.optJSONObject("grant")?.optString("id")?.takeIf { it.isNotEmpty() }?.let { ref.grant = it }
                delivery.optString("grant_id").takeIf { it.isNotEmpty() }?.let { ref.grant = it }
                val e = Entry(message, delivery, ref, MessageFormat.DIALOG, sealed.notAfterMs, sealed.digest.hashCode(), sealed.notBeforeMs)
                val links = HashMap<String, LinkTarget>()
                message.optJSONObject("links")?.let { all ->
                    for (id in all.keys()) {
                        val link = all.optJSONObject(id) ?: continue
                        val deep = link.optJSONObject("deep_link")
                        val data = HashMap<String, String>()
                        deep?.optJSONObject("data")?.let { d -> for (k in d.keys()) (d.opt(k) as? String)?.let { data[k] = it } }
                        links[id] = LinkTarget(deep?.optString("path")?.takeIf { it.isNotEmpty() }, data, link.optString("web_url").takeIf { it.isNotEmpty() }, true)
                    }
                }
                e.policy = ActionPolicy.read(m.policy, links, Messages.actions.keys.toSet()) { Messages.ownsUri(it) }
                val needs = HashMap<String, AssetNeed>()
                message.optJSONObject("assets")?.let { assets ->
                    for (id in assets.keys()) AssetNeed.from(assets.optJSONObject(id) ?: continue, density, false, id)?.let { needs[id] = it }
                }
                e.needs = needs
                out.add(Item(e, format, message.optString("screen").takeIf { it.isNotEmpty() }, message, sealed.preview))
            }
            // A message is used only once what its check noted is on the disk
            if (!state.save()) return
        }
        manifest = m
        items = out.sortedByDescending { it.entry.priority }
        // Pictures are fetched when their screen is in front ([pictures]), not all at once
        trimPictures(out)
        MessageThreads.onMain { tick() }
    }

    /**
     * Fetches the pictures of [item], off the main thread, unless the phone's data saver holds back downloads on this
     * network: then the message waits, as Clikgate Engage's own pictures do.
     */
    fun pictures(item: Item) {
        val key = item.ref.key
        val now = SystemClock.elapsedRealtime()
        // A picture that couldn't be had waits its turn (60 s doubling to an hour)
        if (key in failed || synchronized(pictureWait) { (pictureWait[key]?.get(0) ?: 0L) > now } || !fetching.add(key)) return
        Lane.run {
            try {
                if (saving()) return@run
                val ctx = net.context(5_000L) ?: return@run
                for (need in item.entry.needs.values) {
                    if (picture(need) != null) continue
                    if (!hourly(picturesThisHour, SystemClock.elapsedRealtime(), 60)) return@run
                    val got = fetchPicture(ctx, need)
                    if (got === GONE) {
                        // Not there any more, or not the signed bytes: this guide isn't tried again this session
                        MessageThreads.onMain { failed(item) }
                        return@run
                    }
                    if (got != null) {
                        synchronized(pictureWait) {
                            val w = pictureWait.getOrPut(key) { LongArray(2) }
                            w[1]++
                            w[0] = SystemClock.elapsedRealtime() + wait(w[1].toInt(), got)
                        }
                        return@run
                    }
                }
                synchronized(pictureWait) { pictureWait.remove(key) }
            } finally {
                MessageThreads.onMain { fetching.remove(key) }
            }
        }
    }

    /** Data Saver on a metered network: Clikgate Engage's own rule for what it fetches. */
    @android.annotation.SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    private fun saving(): Boolean = try {
        val cm = app?.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val now = cm.activeNetworkInfo
        (Build.VERSION.SDK_INT >= 24 && cm.isActiveNetworkMetered && cm.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED) ||
            (now != null && now.type == ConnectivityManager.TYPE_MOBILE && now.subtype in TWO_G)
    } catch (_: Throwable) {
        true
    }

    /** Keeps the pictures the messages listed now use, within [MAX_PICTURES_BYTES], and takes the rest off the phone. */
    private fun trimPictures(listed: List<Item>) {
        val s = store ?: return
        val used = listed.flatMapTo(HashSet()) { i -> i.entry.needs.values.map { it.sha256 } }
        val files = File(s.root, "pictures").listFiles()?.sortedByDescending { it.lastModified() } ?: return
        var total = 0L
        for (f in files) {
            total += f.length()
            if (f.name !in used || total > MAX_PICTURES_BYTES) f.delete()
        }
    }

    /** The picture [need] names when it is on the phone with its signed size; null otherwise. */
    private fun picture(need: AssetNeed): File? {
        val s = store ?: return null
        val file = File(File(s.root, "pictures"), need.sha256)
        return if (file.exists() && file.length() == need.bytes) file else null
    }

    /**
     * Fetches the picture [need] names, kept only when its bytes have the signed checksum. Null when it came; [GONE]
     * when it isn't there any more (404, 410), is too large or isn't the signed bytes; else the failed answer.
     */
    private fun fetchPicture(ctx: ClikgateRequestContext, need: AssetNeed): Net.Answer? {
        val s = store ?: return NO_ANSWER
        if (need.bytes > MAX_PICTURE) return GONE
        val answer = net.call(ctx, "GET", "/v1/sdk/inapp/assets/" + need.sha256, null, need.bytes.toInt(), 20_000L) ?: return NO_ANSWER
        if (answer.status == 404 || answer.status == 410) return GONE
        if (answer.status != 200) return answer
        if (answer.body.size.toLong() != need.bytes || SigningKeys.hex(MessageDigest.getInstance("SHA-256").digest(answer.body)) != need.sha256) return GONE
        val file = File(File(s.root, "pictures"), need.sha256)
        file.parentFile?.mkdirs()
        SmallFiles.write(file, answer.body, sync = false)
        return null
    }

    /** The pictures of [item] that are on the phone, by asset id; null when one is still missing. Any thread. */
    fun images(item: Item): Map<String, ImageSource>? {
        val out = HashMap<String, ImageSource>()
        for ((id, need) in item.entry.needs) {
            val file = picture(need) ?: return null
            out[id] = ImageSource(file, need.sha256, need.pixelWidth.toFloat(), need.pixelHeight.toFloat())
        }
        return out
    }

    // ------------------------------------------------------------------------------------------------ showing

    /**
     * Looks at the screen in front once a second while there is something that could show, or while a guide is up
     * (an in-app message or the keyboard that comes up over it closes it). Main thread.
     */
    fun tick() {
        if (ticking || resumed?.get() == null) return
        if (items.isEmpty() && showing == null) return
        ticking = true
        MessageThreads.postMain({
            ticking = false
            // The screen in front when the second is over, whichever it is: a screen that came to the front
            // during the second is looked at too
            val front = resumed?.get() ?: return@postMain
            val up = showing
            if (up != null) {
                // A guide never stays under or over an in-app message, a story or the keyboard
                if (MessagesRuntime.overlayShowing || keyboard(front)) up.end(null)
            } else {
                look(front)
            }
            tick()
        }, TICK_MS)
    }

    /** What is done with the screen in front each second when no guide is up (tests watch it). */
    @JvmField
    var look: (Activity) -> Unit = { consider(it) }

    /** The guide of [item] was up: it doesn't come back this session. */
    fun closed(item: Item) {
        closed.add(item.ref.key)
    }

    /** The guide of [item] couldn't be drawn: it isn't tried again this session. */
    fun failed(item: Item) {
        failed.add(item.ref.key)
    }

    private fun consider(activity: Activity) {
        if (showing != null || off || !MessagesRuntime.active) return
        val screen = Messages.screen
        val candidates = items.filter { it.screen == null || it.screen == screen }
        if (candidates.isEmpty()) return
        // Clikgate Engage's own limits and rules, read where they are kept (its state thread)
        MessageThreads.onState {
            val fresh = freshSession()
            val m = manifest ?: return@onState
            val now = System.currentTimeMillis()
            val appVersion = appVersion()
            val language = Languages.appLanguage(activity) ?: "en"
            val phone = Languages.phoneLanguage() ?: language
            val allowed = candidates.filter { item ->
                val e = item.entry
                val trigger = item.message.optJSONObject("trigger")?.optString("type")
                (trigger == null || trigger == "screen_view") && !e.followOnOnly && !e.startsLater &&
                    MessageSeal.mayShow(false, item.preview, e.notBeforeMs, e.notAfterMs, now, false) &&
                    Rules.scheduled(e.schedule, now) && Rules.conditions(e.conditions, appVersion, language, phone) &&
                    Messages.ledger.blocked(e, m, now, true) == null && !m.quiet(screen)
            }
            MessageThreads.onMain {
                if (fresh) newSession()
                val open = allowed.filter { mayShow(it) }
                if (open.isNotEmpty()) pick(activity, open)
            }
        }
    }

    /**
     * True once for each new session of Clikgate Engage. It starts a session with a fresh count of what it showed:
     * when the mark kept in that count is gone, this is a new session for guidance too. Its state thread.
     */
    fun freshSession(): Boolean {
        val fresh = !Messages.ledger.shownThisSession(SESSION_MARK)
        if (fresh) Messages.ledger.markShown(SESSION_MARK)
        return fresh
    }

    /** Not up before this session, and its drawing didn't fail in it. */
    fun mayShow(item: Item): Boolean = item.ref.key !in failed && item.ref.key !in closed

    private fun pick(activity: Activity, allowed: List<Item>) {
        if (showing != null || resumed?.get() !== activity || activity.isFinishing) return
        // Never on top of an in-app message, a story or the keyboard
        if (MessagesRuntime.overlayShowing || keyboard(activity)) return
        val root = activity.window?.decorView ?: return
        val now = SystemClock.elapsedRealtime()
        for (item in allowed) {
            val step = item.steps.firstOrNull() ?: continue
            val key = item.ref.key
            val rect = Anchors.find(step.anchor, root)
            if (rect == null) {
                val since = missingSince.getOrPut(key) { now }
                if (now - since >= SETTLE_MS) notFound(item, step)
                continue
            }
            missingSince.remove(key)
            if (images(item) == null) {
                pictures(item)
                continue
            }
            showing = Overlay.show(activity, item, rect) ?: continue
            tick()
            return
        }
    }

    /** The element [step] points at isn't on screen: nothing is shown, and it is said once a session. */
    fun notFound(item: Item, step: Step) {
        if (!skipped.add(item.ref.key + ":" + (step.id ?: ""))) return
        val fields = JSONObject().put("reason", "anchor_not_found").put("detail", step.anchor)
        step.id?.let { fields.put("slide_id", it) }
        MessageThreads.onState { Messages.events.add("inapp_render_skipped", item.ref, fields) }
    }

    fun keyboard(activity: Activity): Boolean = try {
        val root = activity.window.decorView
        if (Build.VERSION.SDK_INT >= 30) {
            root.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true
        } else {
            val r = Rect()
            root.getWindowVisibleDisplayFrame(r)
            root.height - r.bottom > root.height / 4
        }
    } catch (_: Throwable) {
        false
    }

    // ------------------------------------------------------------------------------------------------ anchors report

    /** In Test mode, the names marked on the screen in front, when they changed (at most once a minute a screen). */
    private fun reportAnchors() {
        val front = resumed?.get() ?: return
        val screen = Messages.screen ?: return
        val names = Anchors.names(front.window?.decorView ?: return)
        if (names.isEmpty()) return
        val joined = names.joinToString(",")
        val now = SystemClock.elapsedRealtime()
        val last = reportedAnchors[screen]
        if (last != null && last.first == joined) return
        if (last != null && now - last.second < 60_000L) {
            // At most once a minute a screen: a change inside the minute is sent when it is over
            if (!anchorsLater) {
                anchorsLater = true
                MessageThreads.postMain({
                    anchorsLater = false
                    reportAnchors()
                }, 60_000L - (now - last.second))
            }
            return
        }
        reportedAnchors[screen] = joined to now
        val body = JSONObject().put("screens", JSONArray().put(JSONObject().put("screen", screen.take(100)).put("anchors", JSONArray(names))))
        appVersion()?.let { body.put("app_version", it) }
        Lane.run {
            val ctx = net.context(5_000L) ?: return@run
            // A live key never reports
            if (!ActivationGate.isTestKey(ctx.sdkKey)) return@run
            net.call(ctx, "POST", "/v1/sdk/guidance/anchors", body.toString().toByteArray(Charsets.UTF_8), 4_096, 10_000L)
        }
    }

    private fun appVersion(): String? {
        val a = app ?: return null
        return try {
            a.packageManager.getPackageInfo(a.packageName, 0).versionName
        } catch (_: Throwable) {
            null
        }
    }

    internal object Lifecycle : Application.ActivityLifecycleCallbacks {
        override fun onActivityResumed(activity: Activity) {
            resumed = WeakReference(activity)
            missingSince.clear()
            if (due()) Lane.run { net.context(5_000L)?.let { fetch(it) } }
            tick()
            MessageThreads.postMain({ reportAnchors() }, 1_500L)
        }

        override fun onActivityPaused(activity: Activity) {
            if (resumed?.get() === activity) resumed = null
            showing?.takeIf { it.activity === activity }?.end(null)
        }

        override fun onActivityStarted(activity: Activity) {}
        override fun onActivityStopped(activity: Activity) {}

        override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
        override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
        override fun onActivityDestroyed(activity: Activity) {}
    }

    /** A new session of Clikgate Engage: "anchor not found" may be said again, and every guide may show again. */
    fun newSession() {
        skipped.clear()
        failed.clear()
        closed.clear()
    }

    private const val MAX_MANIFEST = 1_048_576
    private const val HOUR_MS = 3_600_000L
    private const val SAVER_MS = 600_000L
    private val TWO_G = intArrayOf(1, 2, 4, 7, 11, 16)
    private val GONE = Net.Answer(410, ByteArray(0))
    private val NO_ANSWER = Net.Answer(0, ByteArray(0))
    private const val MAX_PICTURE = 2L * 1024 * 1024
    private const val MAX_PICTURES_BYTES = 10L * 1024 * 1024
    /** Kept in Clikgate Engage's count of what showed this session; no message has this key. */
    const val SESSION_MARK = "\u0000guidance-session"
}
