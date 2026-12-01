package com.clikgate.messages.internal.assets

import com.clikgate.messages.internal.image.ImageDecoder
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.MsgLog
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import java.io.InputStream
import org.json.JSONObject

/** One image a message needs: the file for this phone's screen, by checksum. */
internal class AssetNeed(
    @JvmField val assetId: String,
    @JvmField val sha256: String,
    @JvmField val bytes: Long,
    /** The file's size in pixels. */
    @JvmField val pixelWidth: Int,
    @JvmField val pixelHeight: Int,
    /** The image's size in design units (its shape, when a layout doesn't give one). */
    @JvmField val width: Float,
    @JvmField val height: Float,
) {
    /**
     * True when the file is larger than a message image may be (its bytes, a side or its pixels in all). Such a
     * file is never downloaded; its message isn't shown, and says why ([SkipReason.IMAGE_TOO_LARGE]).
     */
    val tooLarge: Boolean get() = bytes > AssetStore.MAX_FILE_BYTES || ImageDecoder.tooLarge(pixelWidth, pixelHeight)

    companion object {
        /**
         * The file this phone downloads for one entry of a message's signed `assets` (keyed by the asset's [id]): the smallest of `1x`, `2x`, `3x`
         * that is at least the screen's density (a phone with little memory never takes `3x`); a file that is
         * [tooLarge] is passed over for the next size, and returned only when every size is. Null when the entry
         * has no usable file at all.
         */
        fun from(entry: JSONObject, density: Float, lowMemory: Boolean, id: String = entry.optString("asset_id")): AssetNeed? {
            val variants = entry.optJSONObject("variants") ?: return null
            val want = when {
                density <= 1.25f -> 1
                density <= 2.25f || lowMemory -> 2
                else -> 3
            }
            val order = when (want) {
                1 -> intArrayOf(1, 2, 3)
                2 -> intArrayOf(2, 3, 1)
                else -> intArrayOf(3, 2, 1)
            }
            var over: AssetNeed? = null
            for (d in order) {
                val v = variants.optJSONObject("${d}x") ?: continue
                val sha = v.optString("sha256")
                val bytes = v.optLong("bytes", 0)
                val w = v.optInt("width", 0)
                val h = v.optInt("height", 0)
                if (id.isEmpty() || !AssetStore.isSha(sha) || bytes <= 0 || w <= 0 || h <= 0) continue
                val unitsW = entry.optDouble("width", w.toDouble() / d).toFloat()
                val unitsH = entry.optDouble("height", h.toDouble() / d).toFloat()
                if (!(unitsW > 0f) || !(unitsH > 0f)) continue
                val need = AssetNeed(id, sha, bytes, w, h, unitsW, unitsH)
                if (!need.tooLarge) return need
                if (over == null) over = need
            }
            return over
        }
    }
}

/** The images one message needs, and when the message runs. */
internal class AssetsOf(
    @JvmField val needs: List<AssetNeed>,
    /** The message is live now (its images may never be removed to make room). */
    @JvmField val liveNow: Boolean,
    /** When a message that isn't live yet starts (wall clock); 0 when live. */
    @JvmField val startsAtMs: Long,
    /** The message, so that an image that can never be stored is reported for it. */
    @JvmField val ref: MessageRef? = null,
)

/** Downloads one image by checksum and hands its bytes to [sink]. Null when the download couldn't start. */
internal fun interface AssetFetcher {
    fun fetch(sha256: String, sink: (InputStream) -> AssetStore.Ingest): AssetStore.Ingest?
}

/**
 * The asset gate: a message is eligible only when its layout and **every** image it needs are stored on the phone
 * and checked against their checksums ([ready]). Nothing is ever shown half-loaded or with a blank image, and no
 * network call happens when a message is shown.
 *
 * When the manifest changes ([sync]) the missing images are downloaded in the background, one at a time:
 * - images of messages that are live now first, small ones before large ones;
 * - on a metered network, an image above [WIFI_PREFERRED_BYTES] waits [WIFI_WAIT_MS] for Wi-Fi, then downloads
 *   anyway;
 * - images of messages that start later download on Wi-Fi only, until a day before the start;
 * - nothing downloads while the phone is short of storage, or while the organisation has paused its messages;
 * - a failed download is tried again later ([RETRY_MS]), never in a tight loop.
 *
 * [sync], [retry] and the download results run on the state thread; downloads on the network thread.
 */
internal class AssetGate(
    private val store: AssetStore,
    private val fetcher: AssetFetcher,
    private val metered: () -> Boolean,
    private val clock: () -> Long = System::currentTimeMillis,
    /** False while nothing may be downloaded (the organisation paused its messages). */
    private val allowed: () -> Boolean = { true },
) {
    private class Want(val need: AssetNeed, var liveNow: Boolean, var startsAtMs: Long, val firstSeen: Long) {
        var refs = ArrayList<MessageRef>(1)
        var attempts = 0
        var nextTryAt = 0L
        var gaveUp = false
    }

    private val wants = LinkedHashMap<String, Want>()
    private var inFlight: String? = null
    private var waitScheduled = false
    private var retryScheduled = false

    /** Told (state thread) each time an image has been stored: a waiting message may have become eligible. */
    @Volatile
    @JvmField
    var onStored: (() -> Unit)? = null

    /** The manifest's messages changed. Keeps the store's in-use lists current and starts what is missing. */
    fun sync(messages: List<AssetsOf>) {
        val now = clock()
        val live = HashSet<String>()
        val all = HashSet<String>()
        val next = LinkedHashMap<String, Want>()
        for (m in messages) {
            for (n in m.needs) {
                if (n.tooLarge) {
                    // Never downloaded: the message that needs it waits for ever, and says why
                    m.ref?.let { Safety.note(it, SkipReason.IMAGE_TOO_LARGE) }
                    continue
                }
                all.add(n.sha256)
                if (m.liveNow) live.add(n.sha256)
                val known = next[n.sha256]
                val w = known ?: wants[n.sha256] ?: Want(n, m.liveNow, m.startsAtMs, now)
                if (known == null) w.refs = ArrayList(1)
                if (m.ref != null) w.refs.add(m.ref)
                if (m.liveNow) {
                    w.liveNow = true
                    w.startsAtMs = 0
                } else if (!w.liveNow && (w.startsAtMs == 0L || m.startsAtMs < w.startsAtMs)) {
                    w.startsAtMs = m.startsAtMs
                }
                next[n.sha256] = w
            }
        }
        wants.clear()
        wants.putAll(next)
        store.setInUse(live, all)
        MessageThreads.onWork {
            store.sweep()
            MessageThreads.onState { pump() }
        }
    }

    /** The network came back, or the app came to the front: failed downloads may be tried again now. */
    fun retry() {
        for (w in wants.values) if (!w.gaveUp) w.nextTryAt = 0
        pump()
    }

    /**
     * The gate itself: true only when every image in [needs] is stored whole and matches its checksum. Reads
     * files: never call it on the main thread.
     */
    fun ready(needs: List<AssetNeed>, deadline: Deadline? = null): Boolean {
        for (n in needs) if (!store.ready(n.sha256, n.bytes, deadline)) return false
        return true
    }

    private fun pump() {
        if (inFlight != null || !allowed()) return
        val now = clock()
        if (store.lowStorage()) return
        val onMetered = try {
            metered()
        } catch (_: Throwable) {
            true
        }
        var best: Want? = null
        var waiting = false
        var soonest = Long.MAX_VALUE
        for (w in wants.values) {
            if (w.gaveUp) continue
            if (now < w.nextTryAt) {
                soonest = minOf(soonest, w.nextTryAt)
                continue
            }
            val soon = w.liveNow || w.startsAtMs - now <= SOON_MS
            val big = w.need.bytes > WIFI_PREFERRED_BYTES
            val allowed = when {
                !onMetered -> true
                !soon -> false
                !big -> true
                else -> (now - w.firstSeen >= WIFI_WAIT_MS).also { if (!it) waiting = true }
            }
            if (!allowed) continue
            val b = best
            if (b == null || rank(w) < rank(b)) best = w
        }
        val pick = best
        if (pick == null) {
            if (waiting && !waitScheduled) {
                waitScheduled = true
                MessageThreads.onStateLater(WIFI_WAIT_MS) {
                    waitScheduled = false
                    pump()
                }
            }
            // A download that failed is asked for again when its time comes, not only when something else
            // happens to wake the gate (a new manifest, the network back, the app back in front)
            if (soonest != Long.MAX_VALUE && !retryScheduled) {
                retryScheduled = MessageThreads.onStateLater(soonest - now + 1) {
                    retryScheduled = false
                    pump()
                } != null
            }
            return
        }
        val sha = pick.need.sha256
        inFlight = sha
        // Whatever happens to the download, the gate hears about it and can go on to the next
        val lost = { MessageThreads.onState({ inFlight = null }) { finished(pick, null, fresh = true) } }
        val started = MessageThreads.onNetwork(lost) {
            // Already on the phone (another message's image, an earlier launch): nothing to download
            val had = store.ready(sha, pick.need.bytes)
            val result = if (had) {
                AssetStore.Ingest.STORED
            } else {
                try {
                    fetcher.fetch(sha) { input -> store.ingest(sha, pick.need.bytes, input, Deadline.clock(DOWNLOAD_MS)) }
                } catch (_: Throwable) {
                    null
                }
            }
            MessageThreads.onState({ inFlight = null }) { finished(pick, result, fresh = !had) }
        }
        if (!started) inFlight = null
    }

    /** Lower is sooner: live before coming, small before large. */
    private fun rank(w: Want): Long = (if (w.liveNow) 0L else 1L shl 40) + w.need.bytes

    private fun finished(w: Want, result: AssetStore.Ingest?, fresh: Boolean) {
        inFlight = null
        val sha = w.need.sha256
        when (result) {
            AssetStore.Ingest.STORED -> {
                if (wants[sha] === w) wants.remove(sha)
                if (fresh) {
                    MsgLog.d("image stored (${sha.take(8)})")
                    onStored?.invoke()
                }
            }
            AssetStore.Ingest.TOO_BIG -> {
                w.gaveUp = true
                tell(w, SkipReason.IMAGE_TOO_LARGE)
            }
            else -> {
                // Live messages fill the store, or what arrived isn't the image: the message waits, and says why
                if (result == AssetStore.Ingest.NO_ROOM) tell(w, SkipReason.ASSET_STORE_FULL)
                if (result == AssetStore.Ingest.CORRUPT) tell(w, SkipReason.ASSET_CORRUPT)
                w.attempts++
                w.nextTryAt = clock() + RETRY_MS[minOf(w.attempts - 1, RETRY_MS.size - 1)]
                MsgLog.d("image not stored (${sha.take(8)}): ${result?.name?.lowercase() ?: "no_answer"}")
            }
        }
        pump()
    }

    private fun tell(w: Want, reason: SkipReason) {
        for (ref in w.refs) Safety.note(ref, reason)
    }

    /** True when an image this gate still wants is missing (for the developer's "image still downloading" line). */
    fun downloading(sha256: String): Boolean = wants[sha256]?.gaveUp == false

    companion object {
        const val WIFI_PREFERRED_BYTES = 100 * 1024L
        const val WIFI_WAIT_MS = 2 * 60 * 1000L
        /** A message that starts within this time gets its images on any network. */
        const val SOON_MS = 24 * 60 * 60 * 1000L
        const val DOWNLOAD_MS = 60_000L
        val RETRY_MS = longArrayOf(60_000L, 5 * 60_000L, 30 * 60_000L, 60 * 60_000L)
    }
}
