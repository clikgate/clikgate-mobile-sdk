package com.clikgate.messages.richpush.internal

import android.content.Context
import com.clikgate.Clikgate
import com.clikgate.ClikgateError
import com.clikgate.ClikgateRequestContext
import com.clikgate.ClikgateResult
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
internal open class Net(private val app: Context? = null) {
    /** [retryAfter]: the seconds a `Retry-After` header asked for (0: none). */
    class Answer(@JvmField val status: Int, @JvmField val body: ByteArray, @JvmField val etag: String? = null, @JvmField val retryAfter: Long = 0)

    /**
     * True since the core last said no call may be made for this installation (opted out, consent not given, the
     * SDK key refused, the SDK blocked): nothing is kept to send then. "Not ready yet" (the core not configured in
     * this process, the install still pending, a slow answer) isn't that.
     */
    @Volatile
    open var refused = false

    /** The core's request context, or null when the core makes no calls now. Waits [waitMs] at most. */
    open fun context(waitMs: Long = 3_000): ClikgateRequestContext? {
        if (Host.isMain()) return null
        val latch = CountDownLatch(1)
        val out = AtomicReference<ClikgateResult<ClikgateRequestContext>?>()
        try {
            Clikgate.requestContext(false) { result ->
                out.set(result)
                latch.countDown()
            }
            latch.await(waitMs, TimeUnit.MILLISECONDS)
        } catch (_: Throwable) {
        }
        return resolve(out.get())
    }

    /** What the core answered (null: no answer in time), as a context to call with, or null. */
    fun resolve(result: ClikgateResult<ClikgateRequestContext>?): ClikgateRequestContext? {
        if (result is ClikgateResult.Success) {
            refused = false
            Host.seen(app, result.value)
            return result.value
        }
        val code = (result as? ClikgateResult.Failure)?.error?.code
        if (code in REFUSED) {
            refused = true
            Host.forget(app)
            return null
        }
        // Not configured in this process yet (a push that started the app): what an earlier process was given
        return if (code == ClikgateError.NOT_CONFIGURED) Host.saved(app) else null
    }

    /**
     * One call to [path] (it starts with `/v1/sdk/`). A [body] is sent as JSON. Null when no call may be made, the
     * network failed, the time ran out or the answer was larger than [maxBytes].
     */
    open fun call(ctx: ClikgateRequestContext, method: String, path: String, body: ByteArray?, maxBytes: Int, timeMs: Long, etag: String? = null): Answer? {
        if (!path.startsWith("/v1/sdk/") || Host.isMain()) return null
        var conn: HttpURLConnection? = null
        val ends = System.nanoTime() + timeMs * 1_000_000
        // A server that answers a little at a time can't hold the call past its time
        val cut = Host.later(timeMs) {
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
            cut()
            try {
                conn?.disconnect()
            } catch (_: Throwable) {
            }
        }
    }

    companion object {
        private val REFUSED = setOf(
            ClikgateError.OPTED_OUT, ClikgateError.CONSENT_REQUIRED, ClikgateError.INVALID_SDK_KEY, ClikgateError.SDK_DISABLED,
            ClikgateError.SDK_VERSION_BLOCKED,
        )
    }
}
