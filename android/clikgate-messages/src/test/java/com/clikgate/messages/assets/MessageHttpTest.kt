package com.clikgate.messages.assets

import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.internal.assets.MessageHttp
import com.clikgate.messages.internal.gate.CoreAccess
import com.clikgate.messages.testkit.MessageTest
import java.io.InputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okio.Buffer
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * The module's calls against a real local server: an answer is given up as soon as it is larger than the call
 * allows, while it is still arriving, and a call that is still going when its time is up ends, wherever it is.
 */
@RunWith(RobolectricTestRunner::class)
internal class MessageHttpTest : MessageTest() {
    private lateinit var server: MockWebServer
    private var raw: ServerSocket? = null

    /** The core, saying calls may be made to [url]. */
    private class Core(private val url: String) : CoreAccess {
        override val configured: Boolean = true
        override fun featureOn(): Boolean = true
        override fun context(callback: (ClikgateRequestContext?) -> Unit) = callback(
            ClikgateRequestContext("11111111-2222-3333-4444-555555555555", "cg_sdk_live_0123456789", "production", url, null, null, "android/test", null),
        )
        override fun reportOff() {}
    }

    @Before
    fun startServer() {
        server = MockWebServer()
        server.start()
    }

    @After
    fun stopServer() {
        try {
            raw?.close()
        } catch (_: Throwable) {
        }
        server.shutdown()
    }

    private fun http(url: String = server.url("/").toString().trimEnd('/'), callMs: Long = 2_000, readMs: Int = 1_000) =
        MessageHttp(Core(url), callMs, readMs)

    /** [block] on a thread of its own: its result and how long it took, or a failure when it doesn't end in [limitMs]. */
    private fun <T> timed(limitMs: Long = 15_000, block: () -> T): Pair<T?, Long> {
        val out = AtomicReference<T?>()
        val start = System.nanoTime()
        val worker = Thread { out.set(block()) }
        worker.isDaemon = true
        worker.start()
        worker.join(limitMs)
        assertFalse("the call was still going after $limitMs ms", worker.isAlive)
        return out.get() to (System.nanoTime() - start) / 1_000_000
    }

    private fun bytes(n: Int): Buffer = Buffer().write(ByteArray(n) { 'x'.code.toByte() })

    private fun manifest(h: MessageHttp, maxBytes: Int) = h.call("GET", MessageHttp.PREFIX + "manifest", null, emptyMap(), maxBytes)

    @Test
    fun anAnswerWithinTheLimitIsReadWholeWithItsStatusAndTag() {
        server.enqueue(MockResponse().setBody("{\"ok\":true}").setHeader("ETag", "\"v1\""))
        val (answer, _) = timed { manifest(http(), 1024) }
        assertNotNull(answer)
        assertEquals(200, answer!!.status)
        assertEquals("{\"ok\":true}", String(answer.body))
        assertEquals("\"v1\"", answer.etag)
        // An error answer within the limit is read too: the caller decides what it means
        server.enqueue(MockResponse().setResponseCode(503).setBody("{\"error\":\"busy\"}"))
        val (error, _) = timed { manifest(http(), 1024) }
        assertEquals(503, error!!.status)
        assertArrayEquals("{\"error\":\"busy\"}".toByteArray(), error.body)
    }

    @Test
    fun aLargeAnswerThatArrivesSlowlyIsGivenUpOnceItPassesTheLimitNotReadToItsEnd() {
        // 4 MB in pieces of 64 KB every 100 ms, without saying its length: all of it would take more than 6 seconds
        server.enqueue(MockResponse().setChunkedBody(bytes(4 * 1024 * 1024), 16 * 1024).throttleBody(64L * 1024, 100, TimeUnit.MILLISECONDS))
        val (answer, ms) = timed { manifest(http(callMs = 30_000, readMs = 10_000), 64 * 1024) }
        assertNull("larger than the limit: no answer", answer)
        assertTrue("given up after the first pieces, in $ms ms", ms < 2_500)
    }

    @Test
    fun anAnswerThatSaysItIsLargerThanTheLimitIsRefusedBeforeAnyOfItIsRead() {
        // 200 KB at 1 KB a second: reading even the 64 KB allowed would take a minute
        server.enqueue(MockResponse().setBody(bytes(200 * 1024)).throttleBody(1024, 1, TimeUnit.SECONDS))
        val (answer, ms) = timed { manifest(http(callMs = 30_000, readMs = 10_000), 64 * 1024) }
        assertNull(answer)
        assertTrue("refused from its length alone, in $ms ms", ms < 2_000)
    }

    @Test
    fun anErrorAnswerIsBoundedTheSameWay() {
        server.enqueue(MockResponse().setResponseCode(500).setChunkedBody(bytes(4 * 1024 * 1024), 16 * 1024).throttleBody(64L * 1024, 100, TimeUnit.MILLISECONDS))
        val (big, bigMs) = timed { manifest(http(callMs = 30_000, readMs = 10_000), 64 * 1024) }
        assertNull(big)
        assertTrue("an error body is given up as it passes the limit, in $bigMs ms", bigMs < 2_500)
        server.enqueue(MockResponse().setResponseCode(502).setBody(bytes(200 * 1024)).throttleBody(1024, 1, TimeUnit.SECONDS))
        val (declared, declaredMs) = timed { manifest(http(callMs = 30_000, readMs = 10_000), 64 * 1024) }
        assertNull(declared)
        assertTrue("and refused from its length alone, in $declaredMs ms", declaredMs < 2_000)
        // An error answer that never ends ends at the call's time limit
        server.enqueue(MockResponse().setResponseCode(500).setChunkedBody(bytes(1024 * 1024), 1024).throttleBody(16, 100, TimeUnit.MILLISECONDS))
        val (endless, endlessMs) = timed { manifest(http(callMs = 1_500, readMs = 1_000), 1024 * 1024) }
        assertNull(endless)
        assertTrue("ended at the time limit, in $endlessMs ms", endlessMs in 1_400L..4_000L)
    }

    @Test
    fun anAnswerThatTricklesInEndsAtTheCallsTimeLimit() {
        // A few bytes every 100 ms: each read is quick, so only the limit for the whole call can end it
        server.enqueue(MockResponse().setChunkedBody(bytes(1024 * 1024), 1024).throttleBody(16, 100, TimeUnit.MILLISECONDS))
        val (answer, ms) = timed { manifest(http(callMs = 1_500, readMs = 1_000), 1024 * 1024) }
        assertNull(answer)
        assertTrue("ended at the time limit, in $ms ms", ms in 1_400L..4_000L)
    }

    @Test
    fun headersThatTrickleInForEverEndAtTheCallsTimeLimitForCallsAndImageDownloads() {
        // A server that starts its answer and then sends one byte of a header every 200 ms, without end
        val socket = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
        raw = socket
        val accepted = AtomicInteger()
        val serving = Thread {
            while (!socket.isClosed) {
                val client = try {
                    socket.accept()
                } catch (_: Throwable) {
                    break
                }
                accepted.incrementAndGet()
                Thread {
                    try {
                        client.use { c ->
                            val out = c.getOutputStream()
                            out.write("HTTP/1.1 200 OK\r\nX-Slow: ".toByteArray())
                            out.flush()
                            repeat(300) {
                                Thread.sleep(200)
                                out.write('a'.code)
                                out.flush()
                            }
                        }
                    } catch (_: Throwable) {
                    }
                }.apply { isDaemon = true }.start()
            }
        }
        serving.isDaemon = true
        serving.start()
        val url = "http://127.0.0.1:${socket.localPort}"
        val (answer, ms) = timed { manifest(http(url, callMs = 1_500, readMs = 1_000), 1024) }
        assertNull(answer)
        assertTrue("cut off at the time limit, in $ms ms", ms in 1_400L..4_000L)
        val (posted, postMs) = timed {
            http(url, callMs = 1_500, readMs = 1_000).call("POST", MessageHttp.PREFIX + "events", "{}".toByteArray(), emptyMap(), 1024)
        }
        assertNull(posted)
        assertTrue("a call with a body too, in $postMs ms", postMs in 1_400L..4_000L)
        val read = AtomicInteger()
        val (image, imageMs) = timed {
            http(url, callMs = 1_500, readMs = 1_000).download(MessageHttp.PREFIX + "assets/" + "0".repeat(64)) { input: InputStream ->
                read.addAndGet(input.readBytes().size)
            }
        }
        assertNull(image)
        assertEquals(0, read.get())
        assertTrue("an image download too, in $imageMs ms", imageMs in 1_400L..4_000L)
        assertEquals("no call was made again after it was cut off", 3, accepted.get())
    }
}
