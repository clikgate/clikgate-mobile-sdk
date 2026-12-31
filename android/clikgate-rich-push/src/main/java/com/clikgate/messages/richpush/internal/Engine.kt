package com.clikgate.messages.richpush.internal

import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Build
import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.internal.manifest.Languages
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import org.json.JSONArray
import org.json.JSONObject

/**
 * What the add-on does with a push, a tap and an app start. Never on the main thread; never throws out.
 *
 * A design push is shown at once: drawn from what the phone already holds when it can be, else first as its plain
 * version, which the design then replaces in place (without a second sound) as soon as the design and its pictures
 * are in and checked. On a phone whose battery saver ends the work early, the person has still seen the push.
 */
internal class Engine(
    private val context: Context,
    val net: Net = Net(context.applicationContext),
    private val clock: () -> Long = System::currentTimeMillis,
) {
    fun now(): Long = clock()

    val store = Store(context)
    val drawer = Drawer(context)
    private val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    /** Clikgate said rich push is off for this organisation: nothing more is asked until the next app start. */
    @Volatile
    private var off = false

    /** Draws or cleans up [push] within [budgetMs]. */
    fun handle(push: Push, budgetMs: Long = BUDGET_MS) {
        val ends = clock() + budgetMs
        if (push is Push.Draw) {
            if (push.expiresMs != 0L && clock() >= push.expiresMs) return
            // Cleaned up before it arrived (the person had already paid): never shown
            if (synchronized(store.lock) { store.dismissed(push.group, clock()) }) return
            // The app's notifications, or the channel, are off: nothing would be seen, so nothing is fetched or said
            if (!drawer.canShow(push.channel)) return
        }
        val ctx = net.context(minOf(2_000L, budgetMs))
        when (push) {
            is Push.CleanUp -> cleanUp(push, ctx, ends)
            is Push.Draw -> draw(push, ctx, ends)
        }
        if (ctx != null) flush(ctx, ends)
    }

    /** A push that can't be drawn as a design: its plain version, as any push is shown. Nothing is reported. */
    fun plainOnly(push: Push.Draw) {
        if (synchronized(store.lock) { store.dismissed(push.group, clock()) } || !drawer.canShow(push.channel)) return
        notify(push.group, drawer.plain(push))
    }

    private fun draw(push: Push.Draw, ctx: ClikgateRequestContext?, ends: Long) {
        val cached = ctx != null && synchronized(store.lock) { store.design(push) } != null
        var shownPlain = false
        if (!cached) {
            // The plain version first: whatever happens next, the person has seen the push
            notify(push.group, drawer.plain(push))
            shownPlain = true
        }
        val got = if (ctx == null) Fallback.UNAVAILABLE else try {
            design(push, ctx, ends)
        } catch (_: Throwable) {
            Fallback.RENDER
        }
        if (got is Ready) {
            val ok = try {
                notify(push.group, drawer.rich(got.design, push, got.pictures, 0, quiet = shownPlain))
                true
            } catch (_: Throwable) {
                false
            }
            if (ok) {
                event("rich_push_shown", push, null)
                return
            }
        }
        if (!shownPlain) notify(push.group, drawer.plain(push))
        event("rich_push_fallback", push, JSONObject().put("reason", got as? String ?: Fallback.RENDER))
    }

    /**
     * Takes the push of [push]'s group off, or replaces it with its signed "done" state. Either way a reminder the
     * person asked for is called off, and a late original isn't shown for 7 days. False when a "done" for a push on
     * the phone couldn't be drawn yet (it is tried again at the next app open).
     */
    private fun cleanUp(push: Push.CleanUp, ctx: ClikgateRequestContext?, ends: Long): Boolean {
        val shown = shown(push.group)
        Taps.cancelReminder(context, push.group)
        if (!push.done) {
            manager.cancel(Drawer.tag(push.group), Drawer.ID)
            synchronized(store.lock) { store.dismiss(push.group, clock()) }
            if (shown == true) event("rich_push_cleaned", push, JSONObject().put("reason", "dismiss"))
            return true
        }
        // "Done" replaces a push that is on the phone, and nothing else
        if (shown == true) {
            val ready = ctx?.let { design(push, it, ends) } as? Ready ?: return false
            val title = ready.design.doneTitle ?: return true
            notify(push.group, drawer.done(push, title, ready.design.doneText ?: ""))
            event("rich_push_cleaned", push, JSONObject().put("reason", "done"))
        }
        synchronized(store.lock) { store.dismiss(push.group, clock()) }
        return true
    }

    /** True or false when the phone can say whether the push of [group] is on it (Android 6 and later); else null. */
    private fun shown(group: String): Boolean? = if (Build.VERSION.SDK_INT < 23) null else try {
        manager.activeNotifications.any { it.id == Drawer.ID && it.tag == Drawer.tag(group) }
    } catch (_: Throwable) {
        null
    }

    private fun notify(group: String, n: android.app.Notification) {
        manager.notify(Drawer.tag(group), Drawer.ID, n)
    }

    class Ready(@JvmField val design: Design, @JvmField val pictures: Map<String, Bitmap>)

    /**
     * The checked design with its pictures, or why there is none (one of [Fallback]). Of a carousel only picture
     * [slide] is decoded (the others are fetched and checked): a notification shows one at a time.
     */
    fun design(push: Push, ctx: ClikgateRequestContext, ends: Long, slide: Int = 0): Any {
        val message = signed(push, ctx, ends)
        if (message !is JSONObject) return message
        val language = Languages.appLanguage(context) ?: Languages.phoneLanguage() ?: "en"
        val settings = Host.settings(context, DesignSeal.modeOf(ctx.sdkKey))
        val design = Design.read(message, push, language, settings, ::ownsUri) ?: return Fallback.VALUE
        // A clean-up needs only the design's words
        if (push is Push.CleanUp) return Ready(design, emptyMap())
        if (design.template == Template.COUNTDOWN && design.endsAtMs <= clock() && design.endedText == null) return Fallback.EXPIRED
        val shownSlide = if (design.template == Template.CAROUSEL) design.slides[slide.coerceIn(0, design.slides.size - 1)].image.sha else null
        val pictures = HashMap<String, Bitmap>()
        for (asset in design.pictures) {
            if (pictures.containsKey(asset.sha)) continue
            val bytes = picture(ctx, asset.sha, asset.bytes, ends) ?: return if (clock() >= ends) Fallback.TIMEOUT else Fallback.ASSET
            if (shownSlide != null && asset.sha != shownSlide) continue
            pictures[asset.sha] = Pictures.decode(bytes, if (shownSlide != null) Pictures.SLIDE_SIDE else Pictures.MAX_SIDE) ?: return Fallback.ASSET
        }
        return Ready(design, pictures)
    }

    /** The checked `message` of the design [push] names (from the phone, else from Clikgate), or a [Fallback]. */
    private fun signed(push: Push, ctx: ClikgateRequestContext, ends: Long): Any {
        var envelope = synchronized(store.lock) { store.design(push) }
        // One kept on the phone is asked for again after five minutes, with its tag (unchanged: a 304), so a design
        // Clikgate ended and a revoked key reach the phone; without an answer the one kept is used
        val again = envelope != null && synchronized(store.lock) { store.designAge(push) } > FRESH_MS
        var tag: String? = null
        if (envelope == null || again) {
            if (off) return Fallback.UNAVAILABLE
            val path = "/v1/sdk/rich-push/designs/" + push.designId + "?v=" + push.version + (push.variant?.let { "&a=$it" } ?: "")
            val answer = net.call(ctx, "GET", path, null, DesignSeal.MAX_BYTES * 2, if (again) minOf(left(ends), AGAIN_MS) else left(ends), envelope?.optString("etag")?.takeIf { it.isNotEmpty() })
            note(answer)
            when (answer?.status) {
                null -> if (envelope == null) return if (clock() >= ends) Fallback.TIMEOUT else Fallback.UNAVAILABLE
                200 -> {
                    envelope = try {
                        JSONObject(String(answer.body, Charsets.UTF_8))
                    } catch (_: Exception) {
                        return Fallback.OTHER
                    }
                    tag = answer.etag ?: ""
                }
                304 -> synchronized(store.lock) { store.touchDesign(push) }
                // Unknown (404), withdrawn (410) or switched off (403): the plain version, and the kept one goes
                403, 404, 410 -> {
                    if (answer.status == 403) off = true
                    synchronized(store.lock) { store.dropDesign(push) }
                    return Fallback.UNAVAILABLE
                }
                else -> if (envelope == null) return Fallback.UNAVAILABLE
            }
        }
        val e = envelope ?: return Fallback.OTHER
        val out = seal(ctx).open(e, push, clock())
        if (out is JSONObject && tag != null) synchronized(store.lock) { store.keepDesign(push, e.put("etag", tag)) }
        return out
    }

    private fun seal(ctx: ClikgateRequestContext): DesignSeal {
        val mode = DesignSeal.modeOf(ctx.sdkKey)
        return DesignSeal(Host.keys(store), mode, context.packageName, File(context.noBackupFilesDir, "clikgate_messages"), store.root)
    }

    private fun picture(ctx: ClikgateRequestContext, sha: String, size: Int, ends: Long): ByteArray? {
        synchronized(store.lock) { store.picture(sha) }?.takeIf { it.size == size }?.let { return it }
        // Data Saver on a metered network, or 2G: no picture is downloaded, the push shows its plain version
        if (off || saving()) return null
        val answer = net.call(ctx, "GET", "/v1/sdk/rich-push/assets/$sha", null, size, left(ends))
        note(answer)
        answer ?: return null
        if (answer.status != 200 || answer.body.size != size || !Pictures.matches(sha, answer.body)) return null
        synchronized(store.lock) { store.keepPicture(sha, answer.body) }
        return answer.body
    }

    /**
     * The checked design for a redraw (a carousel's picture [slide], a reminder), from what the phone holds: a
     * [Ready], or why there is none (one of [Fallback]).
     */
    fun held(push: Push.Draw, slide: Int = 0): Any {
        val ctx = net.context(2_000L) ?: return Fallback.UNAVAILABLE
        if (synchronized(store.lock) { store.design(push) } == null) return Fallback.UNAVAILABLE
        return design(push, ctx, clock() + 3_000L, slide)
    }

    /** True when this app itself opens [uri] (a page of it, never another app's). */
    private fun ownsUri(uri: String): Boolean = try {
        context.packageManager.queryIntentActivities(Intent(Intent.ACTION_VIEW, Uri.parse(uri)).setPackage(context.packageName), 0x00010000).isNotEmpty()
    } catch (_: Throwable) {
        false
    }

    private fun left(ends: Long): Long = maxOf(500L, minOf(CALL_MS, ends - clock()))

    // ------------------------------------------------------------------------------------------------ events

    /**
     * Keeps one event to send: what happened and the delivery, design, version and variant it was for, and a
     * button's, slide's or answer's id. Never a value, a text, a person's id or anything about the phone.
     */
    fun event(type: String, push: Push, extra: JSONObject?) {
        // Opted out, or no consent: nothing is kept, and what waited goes. A core that isn't ready yet keeps it
        if (net.refused) return clear()
        val e = extra ?: JSONObject()
        e.put("event_id", UUID.randomUUID().toString()).put("type", type).put("at", iso(clock()))
            .put("delivery_id", push.delivery ?: JSONObject.NULL).put("design_id", push.designId).put("version", push.version)
            .put("variant", push.variant ?: JSONObject.NULL)
        // How Clikgate learns this installation had the push, so a clean-up the business's server asks for reaches it
        if (Ids.group(push.group)) e.put("group", push.group)
        synchronized(store.lock) {
            val list = store.read(store.eventsFile, MAX_EVENTS_BYTES)?.optJSONArray("events") ?: JSONArray()
            list.put(e)
            // The oldest go first once 500 wait
            while (list.length() > MAX_EVENTS) list.remove(0)
            store.write(store.eventsFile, JSONObject().put("events", list))
        }
    }

    private fun clear() {
        synchronized(store.lock) { store.eventsFile.delete() }
    }

    /** Sends what waits, a hundred at a time, while there is time. */
    fun flush(ctx: ClikgateRequestContext, ends: Long) {
        // One send at a time, and none while a failed call's wait runs
        if (waiting() || !flushing.compareAndSet(false, true)) return
        try {
            send(ctx, ends)
        } finally {
            flushing.set(false)
        }
    }

    private fun send(ctx: ClikgateRequestContext, ends: Long) {
        repeat(3) {
            if (off || ends - clock() < 1_000L) return
            val all = synchronized(store.lock) { store.read(store.eventsFile, MAX_EVENTS_BYTES)?.optJSONArray("events") } ?: return
            if (all.length() == 0) return
            val send = JSONArray()
            val ids = HashSet<String>()
            val oldest = clock() - MAX_AGE_MS
            for (i in 0 until minOf(all.length(), BATCH)) {
                val e = all.optJSONObject(i) ?: continue
                ids.add(e.optString("event_id"))
                // Older than 7 days: Clikgate doesn't take it any more
                if (parse(e.optString("at")) >= oldest) send.put(e)
            }
            val status = if (send.length() == 0) 200 else {
                val body = JSONObject().put("events", send).toString().toByteArray(Charsets.UTF_8)
                val answer = net.call(ctx, "POST", "/v1/sdk/rich-push/events", body, 16 * 1024, left(ends))
                went(answer)
                answer?.status ?: return
            }
            if (status == 403) off = true
            // Taken, or refused for good: either way never again. Busy, failing or the key refused: kept for later
            if (status >= 500 || status == 408 || status == 429 || status == 403 || status == 401) return
            synchronized(store.lock) {
                val list = store.read(store.eventsFile, MAX_EVENTS_BYTES)?.optJSONArray("events") ?: return
                val kept = JSONArray()
                for (i in 0 until list.length()) list.optJSONObject(i)?.takeIf { it.optString("event_id") !in ids }?.let { kept.put(it) }
                store.write(store.eventsFile, JSONObject().put("events", kept))
            }
        }
    }

    // ------------------------------------------------------------------------------------------------ app start

    /**
     * At app start: tells Clikgate the add-on is in this app version (once per app and add-on version), takes off
     * or marks done the pushes whose flow is done, sends what waits and, when the network allows, fetches the app's
     * live designs ahead, so a push draws without a call.
     */
    fun started(addonVersion: String) {
        off = false
        val ctx = net.context(10_000L) ?: return
        val ends = clock() + 60_000L
        Taps.rearm(context, this)
        // A failed call's wait: nothing more is asked until it is over
        if (waiting()) return
        AddonReport.report(net, ctx, store, ADDON, addonVersion, Design.capabilities(Build.VERSION.SDK_INT), appVersion(), clock)
        cleanUps(ctx, ends)
        flush(ctx, ends)
        if (!saving()) warm(ctx, ends)
    }

    /** The clean-ups of the last 7 days for this installation, applied to the pushes on the phone. */
    private fun cleanUps(ctx: ClikgateRequestContext, ends: Long) {
        val (list, tag) = listed(ctx, "/v1/sdk/rich-push/cleanups", "cleanups", ends) ?: return
        var whole = true
        for (i in 0 until minOf(list.length(), 100)) {
            val c = list.optJSONObject(i) ?: continue
            val data = HashMap<String, Any?>()
            data[Push.TYPE] = Push.CLEAN_UP
            data[Push.GROUP] = c.opt("g")
            data[Push.HOW] = c.opt("c")
            data[Push.DESIGN] = c.opt("m")
            data[Push.VERSION] = c.opt("v")?.toString()
            data[Push.VARIANT] = c.opt("a") as? String
            val push = Push.read(data) as? Push.CleanUp ?: continue
            // Once: a clean-up already applied on this phone isn't applied again
            if (synchronized(store.lock) { store.dismissed(push.group, clock()) }) continue
            // Noted even for a push not on the phone, so neither a late original nor a reminder is shown
            if (!cleanUp(push, ctx, ends)) whole = false
        }
        // The list is marked as seen only once all of it was applied: a "done" that couldn't be drawn is tried again
        if (whole) tag(tag, "cleanups")
    }

    /** Fetches the app's live designs not yet on the phone, with their pictures. */
    private fun warm(ctx: ClikgateRequestContext, ends: Long) {
        if (waiting()) return
        val (list, tag) = listed(ctx, "/v1/sdk/rich-push/designs", "designs", ends) ?: return
        trouble = null
        for (i in 0 until minOf(list.length(), 20)) {
            val d = list.optJSONObject(i) ?: continue
            val variants = d.optJSONArray("variants")
            val each = if (variants == null || variants.length() == 0) listOf<String?>(null) else (0 until minOf(variants.length(), 5)).map { variants.optString(it) }
            for (v in each) {
                if (ends - clock() < 2_000L || off) return
                val data = HashMap<String, Any?>()
                data[Push.TYPE] = Push.CLEAN_UP
                data[Push.HOW] = "dismiss"
                data[Push.GROUP] = "pug_00000000000000000000000000"
                data[Push.DESIGN] = d.opt("id")
                data[Push.VERSION] = d.opt("version")?.toString()
                data[Push.VARIANT] = v
                val push = Push.read(data) ?: continue
                val message = signed(push, ctx, ends) as? JSONObject
                // The first call Clikgate didn't answer, or answered "not now": no more until the wait is over
                trouble?.let { return went(it) }
                message ?: continue
                if (message.opt("format") != "rich_push") continue
                val assets = message.optJSONObject("assets") ?: continue
                for (key in assets.keys()) {
                    val one = assets.optJSONObject(key)?.optJSONObject("variants")?.optJSONObject("1x") ?: continue
                    val sha = one.opt("sha256") as? String ?: continue
                    val size = one.opt("bytes") as? Int ?: continue
                    if (Design.isSha(sha) && size in 1..Store.MAX_PICTURE) picture(ctx, sha, size, ends)
                    trouble?.let { return went(it) }
                }
            }
        }
        // Only a list fetched through to its end is marked as seen
        tag(tag, "designs")
    }

    /**
     * A list Clikgate keeps for this installation, asked with the tag of the last answer, and the new tag: null when
     * it is unchanged (304) or couldn't be had.
     */
    private fun listed(ctx: ClikgateRequestContext, path: String, key: String, ends: Long): Pair<JSONArray, String?>? {
        if (off) return null
        val tags = synchronized(store.lock) { store.read(store.tagsFile, 4_096) } ?: JSONObject()
        val answer = net.call(ctx, "GET", path, null, 64 * 1024, left(ends), tags.optString(key).takeIf { it.isNotEmpty() })
        went(answer)
        answer ?: return null
        if (answer.status == 403) off = true
        if (answer.status != 200) return null
        val list = try {
            JSONObject(String(answer.body, Charsets.UTF_8)).optJSONArray(key)
        } catch (_: Exception) {
            null
        } ?: return null
        return list to answer.etag
    }

    private fun tag(etag: String?, key: String) {
        etag ?: return
        synchronized(store.lock) { store.write(store.tagsFile, (store.read(store.tagsFile, 4_096) ?: JSONObject()).put(key, etag)) }
    }

    /**
     * Data Saver on a metered network, or a 2G connection (Clikgate Engage's own test): then nothing is fetched ahead
     * and no picture is downloaded. The network state permission is the Clikgate SDK's (its manifest declares it).
     */
    @android.annotation.SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    fun saving(): Boolean = try {
        val cm = (context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager)
        val now = cm.activeNetworkInfo
        (Build.VERSION.SDK_INT >= 24 && cm.isActiveNetworkMetered && cm.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED) ||
            (now != null && now.type == ConnectivityManager.TYPE_MOBILE && now.subtype in TWO_G)
    } catch (t: Throwable) {
        t is SecurityException
    }

    // ------------------------------------------------------------------------------------------------ waits

    private val flushing = AtomicBoolean()

    /** A call that failed in a way that says "not now" (no answer, 401, 403, 429, 5xx); warming stops at it. */
    @Volatile
    private var trouble: Net.Answer? = null

    private fun bad(a: Net.Answer?): Boolean = a == null || a.status == 401 || a.status == 403 || a.status == 429 || a.status >= 500

    private fun note(a: Net.Answer?) {
        if (bad(a)) trouble = a ?: NONE
    }

    /** True while the wait after a failed call runs (kept on the phone, so a restart doesn't end it). */
    fun waiting(): Boolean = clock() < (synchronized(store.lock) { store.read(store.waitFile, 1_024) }?.optLong("until") ?: 0L)

    /**
     * How a call that isn't for a push being drawn went: a failure starts or lengthens the wait (60 s doubling to an
     * hour, an hour for a refused key, at least what Retry-After asks up to 15 minutes); an answer ends it.
     */
    private fun went(a: Net.Answer?) {
        note(a)
        synchronized(store.lock) {
            if (!bad(a)) {
                store.waitFile.delete()
                return
            }
            val step = (store.read(store.waitFile, 1_024)?.optInt("step") ?: 0) + 1
            val s = a?.status ?: 0
            var ms = if (s == 401 || s == 403) HOUR_MS else minOf(60_000L shl minOf(step - 1, 6), HOUR_MS)
            if (a != null && a.retryAfter > 0) ms = maxOf(ms, minOf(a.retryAfter * 1_000L, 900_000L))
            store.write(store.waitFile, JSONObject().put("until", clock() + ms).put("step", step))
        }
    }

    private fun appVersion(): String? = try {
        context.packageManager.getPackageInfo(context.packageName, 0).versionName
    } catch (_: Throwable) {
        null
    }

    private fun format(): SimpleDateFormat = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.ROOT).also { it.timeZone = TimeZone.getTimeZone("UTC") }

    private fun iso(ms: Long): String = format().format(Date(ms))

    private fun parse(s: String): Long = try {
        format().parse(s)?.time ?: 0L
    } catch (_: Exception) {
        0L
    }

    companion object {
        const val ADDON = "rich_push"
        /** Within the time Firebase gives a data message's handler. */
        const val BUDGET_MS = 8_000L
        private const val CALL_MS = 5_000L
        private const val HOUR_MS = 3_600_000L
        private val TWO_G = intArrayOf(1, 2, 4, 7, 11, 16)
        private val NONE = Net.Answer(0, ByteArray(0))
        private const val FRESH_MS = 300_000L
        private const val AGAIN_MS = 3_000L
        private const val BATCH = 100
        private const val MAX_EVENTS = 500
        private const val MAX_EVENTS_BYTES = 512L * 1024
        private const val MAX_AGE_MS = 7 * 24 * 60 * 60 * 1000L

    }
}
