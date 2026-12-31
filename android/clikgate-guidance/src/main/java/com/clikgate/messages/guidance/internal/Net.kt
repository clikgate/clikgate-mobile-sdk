package com.clikgate.messages.guidance.internal

import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.internal.gate.CoreAccess
import com.clikgate.messages.internal.gate.RealCore
import com.clikgate.messages.internal.safety.MessageThreads
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * The add-on's only way to the network: calls on Clikgate's SDK API (`/v1/sdk/...`), never to an address a push or
 * a design names. Every call first asks the core whether calls may be made at all (opt-out, consent, a refused
 * key), follows no redirect, has a time limit for the whole call and a size limit, and never throws. Nothing about
 * a call is logged. A call says which app and installation it comes from (SDK key, SDK version, installation id)
 * and nothing else: never the identity token or the user id the app gave the core.
 *
 * Never on the main thread.
 */
internal open class Net(private val core: CoreAccess = RealCore) {
    /** [retryAfter]: the seconds a `Retry-After` header asked for (0: none). */
    class Answer(@JvmField val status: Int, @JvmField val body: ByteArray, @JvmField val etag: String? = null, @JvmField val retryAfter: Long = 0)

    /** The core's request context, or null when the core makes no calls now. Waits [waitMs] at most. */
    open fun context(waitMs: Long = 3_000): ClikgateRequestContext? {
        if (MessageThreads.isMain()) return null
        val latch = CountDownLatch(1)
        val out = AtomicReference<ClikgateRequestContext?>()
        try {
            core.context { ctx ->
                out.set(ctx)
                latch.countDown()
            }
            latch.await(waitMs, TimeUnit.MILLISECONDS)
        } catch (_: Throwable) {
        }
        return out.get()
    }

    /**
     * One call to [path] (it starts with `/v1/sdk/`). A [body] is sent as JSON. Null when no call may be made, the
     * network failed, the time ran out or the answer was larger than [maxBytes].
     */
    open fun call(ctx: ClikgateRequestContext, method: String, path: String, body: ByteArray?, maxBytes: Int, timeMs: Long, etag: String? = null): Answer? {
        if (!path.startsWith("/v1/sdk/") || MessageThreads.isMain()) return null
        var conn: HttpURLConnection? = null
        val ends = System.nanoTime() + timeMs * 1_000_000
        // A server that answers a little at a time can't hold the call past its time
        val cut = MessageThreads.onStateLater(timeMs) {
            try {
                conn?.disconnect()
            } catch (_: Throwable) {
            }
        }
        try {
            val c = URL(ctx.apiBaseUrl.trimEnd('/') + path).openConnection() as HttpURLConnection
            conn = c
            c.connectTimeout = timeMs.toInt()
            c.readTimeout = timeMs.toInt()
            c.useCaches = false
            c.instanceFollowRedirects = false
            c.requestMethod = method
            c.setRequestProperty("Accept", "application/json")
            // Named one by one, never copied from the core's list, which also carries the customer's identity token
            c.setRequestProperty("Clikgate-SDK-Key", ctx.sdkKey)
            c.setRequestProperty("Clikgate-SDK-Version", ctx.sdkVersion)
            ctx.nativeSdkVersion?.let { c.setRequestProperty("Clikgate-SDK-Native-Version", it) }
            c.setRequestProperty("Clikgate-Installation-Id", ctx.installationId)
            etag?.let { c.setRequestProperty("If-None-Match", it) }
            if (body != null) {
                c.doOutput = true
                c.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                c.setFixedLengthStreamingMode(body.size)
                c.outputStream.use { it.write(body) }
            }
            val status = c.responseCode
            if ((c.getHeaderField("Content-Length")?.trim()?.toLongOrNull() ?: -1L) > maxBytes) return null
            val stream = if (status >= 400) c.errorStream else c.inputStream
            val out = ByteArrayOutputStream()
            stream?.use { input ->
                val buffer = ByteArray(8 * 1024)
                while (true) {
                    if (System.nanoTime() > ends) return null
                    val n = input.read(buffer)
                    if (n < 0) break
                    if (out.size() + n > maxBytes) return null
                    out.write(buffer, 0, n)
                }
            }
            return Answer(status, out.toByteArray(), c.getHeaderField("ETag")?.takeIf { it.length <= 200 }, c.getHeaderField("Retry-After")?.trim()?.toLongOrNull()?.coerceIn(0, 86_400) ?: 0)
        } catch (_: Throwable) {
            return null
        } finally {
            cut?.cancel(false)
            try {
                conn?.disconnect()
            } catch (_: Throwable) {
            }
        }
    }
}
