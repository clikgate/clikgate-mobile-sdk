package com.clikgate.messages.internal.assets

import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.internal.gate.CoreAccess
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * The message module's only way to the network: `/v1/sdk/inapp/...` calls on Clikgate's SDK API. Every call first
 * asks the core whether calls may be made at all (opt-out, consent, a refused key), follows no redirect, has time
 * limits (for each step and for the call as a whole) and a size limit, and never throws. Nothing about a call is
 * logged. An answer is read as it arrives and given up as soon as it is larger than the call allows (one that says
 * beforehand that it is, at once), and a call still going when its time is up is cut off wherever it is, also while
 * the server is still sending its headers.
 *
 * A call says which app and which installation it comes from (the SDK key, the SDK version, the installation
 * id) and nothing else. It never carries the identity token or the user id the app gave the core for its own
 * customer: messages are chosen without knowing who the person is.
 *
 * Network thread only: never call it on the main thread.
 */
internal class MessageHttp(
    private val core: CoreAccess,
    private val callMs: Long = CALL_MS,
    private val readMs: Int = READ_MS,
) {
    class Answer(
        @JvmField val status: Int,
        @JvmField val body: ByteArray,
        @JvmField val etag: String?,
    )

    /** The status of the answer to the last [call]; 0 when none came. Read on the thread that made the call. */
    @JvmField var status = 0

    /** The core's request context, or null when the core makes no calls now. Waits a few seconds at most. */
    fun context(): ClikgateRequestContext? {
        val latch = CountDownLatch(1)
        val out = AtomicReference<ClikgateRequestContext?>()
        try {
            core.context { ctx ->
                out.set(ctx)
                latch.countDown()
            }
            latch.await(CONTEXT_WAIT_MS, TimeUnit.MILLISECONDS)
        } catch (_: Throwable) {
        }
        return out.get()
    }

    /**
     * One call. [path] starts with `/v1/sdk/inapp/`. A [body] is sent as JSON unless [headers] name another
     * `Content-Type`. Null when no call may be made (once repeated errors have stopped the module for this launch,
     * none but the one that says the phone was unpaired), the network failed or the answer was larger than [maxBytes].
     */
    fun call(method: String, path: String, body: ByteArray?, headers: Map<String, String>, maxBytes: Int): Answer? {
        status = 0
        // The one call that still goes out then: the person had this phone forgotten, and Clikgate is to hear of it
        if (!path.startsWith(PREFIX) || (Safety.tripped && path != UNPAIR)) return null
        val ctx = context() ?: return null
        // For the whole call: a server that answers a little at a time must not hold the one network thread
        val deadline = Deadline.clock(callMs)
        var conn: HttpURLConnection? = null
        var cut: Future<*>? = null
        try {
            conn = open(ctx, path)
            cut = cutOff(conn)
            conn.requestMethod = method
            conn.setRequestProperty("Accept", "application/json")
            for ((k, v) in headers) conn.setRequestProperty(k, v)
            if (body != null) {
                conn.doOutput = true
                // A body is JSON unless the caller says what it is (a form with a picture names its own boundary)
                if (headers.keys.none { it.equals("Content-Type", ignoreCase = true) }) {
                    conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                }
                conn.setFixedLengthStreamingMode(body.size)
                conn.outputStream.use { it.write(body) }
            }
            val status = conn.responseCode
            this.status = status
            deadline.check()
            if (declared(conn) > maxBytes) return null
            val stream = if (status >= 400) conn.errorStream else conn.inputStream
            val bytes = stream?.use { read(it, maxBytes, deadline) } ?: ByteArray(0)
            return Answer(status, bytes, conn.getHeaderField("ETag"))
        } catch (_: Throwable) {
            return null
        } finally {
            end(cut, conn)
        }
    }

    /** Downloads `GET [path]` and hands the body to [block] as it arrives. Null when it couldn't start. */
    fun <T> download(path: String, block: (InputStream) -> T): T? {
        if (!path.startsWith(PREFIX) || Safety.tripped) return null
        val ctx = context() ?: return null
        var conn: HttpURLConnection? = null
        var cut: Future<*>? = null
        try {
            conn = open(ctx, path)
            cut = cutOff(conn)
            conn.requestMethod = "GET"
            if (conn.responseCode != 200) return null
            return conn.inputStream.use(block)
        } catch (_: Throwable) {
            return null
        } finally {
            end(cut, conn)
        }
    }

    /** The call is over, however it went: its time limit is taken off and its connection closed. */
    private fun end(cut: Future<*>?, conn: HttpURLConnection?) {
        cut?.cancel(false)
        try {
            conn?.disconnect()
        } catch (_: Throwable) {
        }
    }

    private fun open(ctx: ClikgateRequestContext, path: String): HttpURLConnection {
        val conn = URL(ctx.apiBaseUrl.trimEnd('/') + path).openConnection() as HttpURLConnection
        conn.connectTimeout = CONNECT_MS
        conn.readTimeout = readMs
        conn.useCaches = false
        conn.instanceFollowRedirects = false
        // Named one by one, never copied from the core's own list: that list also carries the identity token of
        // the business's customer, and whatever the core adds to it later
        conn.setRequestProperty(HEADER_KEY, ctx.sdkKey)
        conn.setRequestProperty(HEADER_VERSION, ctx.sdkVersion)
        ctx.nativeSdkVersion?.let { conn.setRequestProperty(HEADER_NATIVE_VERSION, it) }
        conn.setRequestProperty(HEADER_INSTALLATION, ctx.installationId)
        return conn
    }

    /**
     * Ends [conn] when the call's time is up, from another thread: a server that sends its headers, or its body, a
     * little at a time can't hold the network thread longer than that, whatever the time limit of each read.
     */
    private fun cutOff(conn: HttpURLConnection): Future<*>? = MessageThreads.onStateLater(callMs) {
        try {
            conn.disconnect()
        } catch (_: Throwable) {
        }
    }

    /** The length the answer says it has, or -1 when it doesn't say. */
    private fun declared(conn: HttpURLConnection): Long = conn.getHeaderField("Content-Length")?.trim()?.toLongOrNull() ?: -1L

    private fun read(input: InputStream, maxBytes: Int, deadline: Deadline): ByteArray {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(8 * 1024)
        while (true) {
            deadline.check()
            val n = input.read(buffer)
            if (n < 0) break
            if (out.size() + n > maxBytes) throw IllegalStateException()
            out.write(buffer, 0, n)
        }
        return out.toByteArray()
    }

    companion object {
        const val PREFIX = "/v1/sdk/inapp/"
        const val UNPAIR = PREFIX + "unpair"
        private const val CONNECT_MS = 10_000
        private const val READ_MS = 15_000
        private const val CONTEXT_WAIT_MS = 5_000L
        /** The longest one call may take from its first byte sent to its last byte read. */
        private const val CALL_MS = 60_000L
        private const val HEADER_KEY = "Clikgate-SDK-Key"
        private const val HEADER_VERSION = "Clikgate-SDK-Version"
        private const val HEADER_NATIVE_VERSION = "Clikgate-SDK-Native-Version"
        private const val HEADER_INSTALLATION = "Clikgate-Installation-Id"
    }
}

/** Downloads images from `GET /v1/sdk/inapp/assets/{sha256}` on the SDK API (never from an address in a message). */
internal class HttpAssetFetcher(private val http: MessageHttp) : AssetFetcher {
    override fun fetch(sha256: String, sink: (InputStream) -> AssetStore.Ingest): AssetStore.Ingest? {
        if (!AssetStore.isSha(sha256)) return null
        return http.download(MessageHttp.PREFIX + "assets/" + sha256, sink)
    }
}
