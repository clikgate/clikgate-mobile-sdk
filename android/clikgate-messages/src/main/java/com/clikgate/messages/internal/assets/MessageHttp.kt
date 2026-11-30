package com.clikgate.messages.internal.assets

import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.internal.gate.CoreAccess
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * The message module's only way to the network: `/v1/sdk/inapp/...` calls on Clikgate's SDK API, with the core's
 * request headers. Every call first asks the core whether calls may be made at all (opt-out, consent, a refused
 * key), follows no redirect, has time limits and a size limit, and never throws. Nothing about a call is logged.
 *
 * Network thread only: never call it on the main thread.
 */
internal class MessageHttp(private val core: CoreAccess) {
    class Answer(
        @JvmField val status: Int,
        @JvmField val body: ByteArray,
        @JvmField val etag: String?,
        @JvmField val signature: String?,
    )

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
     * One call. [path] starts with `/v1/sdk/inapp/`. Null when no call may be made, the network failed or the
     * answer was larger than [maxBytes].
     */
    fun call(method: String, path: String, body: ByteArray?, headers: Map<String, String>, maxBytes: Int): Answer? {
        if (!path.startsWith(PREFIX)) return null
        val ctx = context() ?: return null
        var conn: HttpURLConnection? = null
        try {
            conn = open(ctx, path)
            conn.requestMethod = method
            conn.setRequestProperty("Accept", "application/json")
            for ((k, v) in headers) conn.setRequestProperty(k, v)
            if (body != null) {
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                conn.setFixedLengthStreamingMode(body.size)
                conn.outputStream.use { it.write(body) }
            }
            val status = conn.responseCode
            val stream = if (status >= 400) conn.errorStream else conn.inputStream
            val bytes = stream?.use { read(it, maxBytes) } ?: ByteArray(0)
            return Answer(status, bytes, conn.getHeaderField("ETag"), conn.getHeaderField("Clikgate-Signature"))
        } catch (_: Throwable) {
            return null
        } finally {
            try {
                conn?.disconnect()
            } catch (_: Throwable) {
            }
        }
    }

    /** Downloads `GET [path]` and hands the body to [block] as it arrives. Null when it couldn't start. */
    fun <T> download(path: String, block: (InputStream) -> T): T? {
        if (!path.startsWith(PREFIX)) return null
        val ctx = context() ?: return null
        var conn: HttpURLConnection? = null
        try {
            conn = open(ctx, path)
            conn.requestMethod = "GET"
            if (conn.responseCode != 200) return null
            return conn.inputStream.use(block)
        } catch (_: Throwable) {
            return null
        } finally {
            try {
                conn?.disconnect()
            } catch (_: Throwable) {
            }
        }
    }

    private fun open(ctx: ClikgateRequestContext, path: String): HttpURLConnection {
        val conn = URL(ctx.apiBaseUrl.trimEnd('/') + path).openConnection() as HttpURLConnection
        conn.connectTimeout = CONNECT_MS
        conn.readTimeout = READ_MS
        conn.useCaches = false
        conn.instanceFollowRedirects = false
        for ((k, v) in ctx.headers()) conn.setRequestProperty(k, v)
        return conn
    }

    private fun read(input: InputStream, maxBytes: Int): ByteArray {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(8 * 1024)
        while (true) {
            val n = input.read(buffer)
            if (n < 0) break
            if (out.size() + n > maxBytes) throw IllegalStateException()
            out.write(buffer, 0, n)
        }
        return out.toByteArray()
    }

    companion object {
        const val PREFIX = "/v1/sdk/inapp/"
        private const val CONNECT_MS = 10_000
        private const val READ_MS = 15_000
        private const val CONTEXT_WAIT_MS = 5_000L
    }
}

/** Downloads images from `GET /v1/sdk/inapp/assets/{sha256}` on the SDK API (never from an address in a message). */
internal class HttpAssetFetcher(private val http: MessageHttp) : AssetFetcher {
    override fun fetch(sha256: String, sink: (InputStream) -> AssetStore.Ingest): AssetStore.Ingest? {
        if (!AssetStore.isSha(sha256)) return null
        return http.download(MessageHttp.PREFIX + "assets/" + sha256, sink)
    }
}
