package com.clikgate.messages.gate

import com.clikgate.messages.internal.gate.Address
import com.clikgate.messages.internal.gate.SigningState
import java.io.File
import java.nio.file.Files
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * What the phone remembers about signatures stays small and readable whatever a server sends beside what was
 * signed, and the version of the signed settings is never the part that is let go.
 */
@RunWith(RobolectricTestRunner::class)
internal class SigningMemoryTest {
    private val dir: File = Files.createTempDirectory("signing").toFile()
    private val file = SigningState.fileFor(dir, "live")

    private fun signatures(n: Int) = JSONArray((1..n).map { JSONObject().put("kid", "kid$it").put("sig", "sig$it") })

    @Test
    fun onlyTheSignedTextAndItsSignaturesAreKept() {
        val state = SigningState(file)
        state.saw(SigningState.SETTINGS, 4)
        // What came beside the signed text: a megabyte nobody signed
        val carried = JSONObject().put("signed", "{\"v\":1}").put("signatures", signatures(8)).put("x", "/".repeat(1_048_576))
        assertTrue(state.hold(carried))
        assertTrue(state.save())
        val kept = JSONObject(file.readText()).getJSONObject("settings")
        assertEquals(setOf("signed", "signatures"), kept.keys().asSequence().toSet())
        assertEquals("{\"v\":1}", kept.getString("signed"))
        assertEquals(8, kept.getJSONArray("signatures").length())
        assertEquals("kid8", kept.getJSONArray("signatures").getJSONObject(7).getString("kid"))
        assertTrue("small: ${file.length()}", file.length() < 1_000)
        // A new launch reads all of it back
        val next = SigningState(file)
        assertTrue(next.whole)
        assertEquals(4, next.newest(SigningState.SETTINGS))
        assertEquals(kept.toString(), next.held.toString())
    }

    @Test
    fun moreThanSettingsCanEverBeIsNotKeptAndTheMemoryIsNeverLost() {
        val state = SigningState(file)
        state.revoke("abcdefghijklmnop")
        // As full as the memory gets: every version it can hold, under names as long as a name can be
        for (i in 1..SigningState.MAX_VERSIONS) state.saw("m".repeat(59) + (10_000 + i), Int.MAX_VALUE)
        state.saw(SigningState.SETTINGS, 3)
        assertTrue(state.hold(JSONObject().put("signed", "small").put("signatures", signatures(1))))
        assertTrue(state.save())
        // Too much beside or inside what is kept: refused, and what was held stays
        assertFalse(state.hold(JSONObject().put("signed", "x".repeat(140_000)).put("signatures", signatures(1))))
        assertFalse(state.hold(JSONObject().put("signed", "s").put("signatures", JSONArray().put(JSONObject().put("kid", "k").put("more", "/".repeat(140_000))))))
        // The largest that is kept, in letters that take three bytes each
        assertTrue(state.hold(JSONObject().put("signed", "\u20ac".repeat(131_000)).put("signatures", signatures(1))))
        assertTrue(state.save())
        assertTrue("readable: ${file.length()} bytes", file.length() < 2L * 1024 * 1024)
        val next = SigningState(file)
        assertTrue(next.whole)
        assertTrue(next.isRevoked("abcdefghijklmnop"))
        assertEquals(3, next.newest(SigningState.SETTINGS))
        assertEquals(131_000, next.held!!.getString("signed").length)
    }

    @Test
    fun theSettingsVersionIsNeverLetGo() {
        val state = SigningState(file)
        state.saw(SigningState.SETTINGS, 7)
        state.saw("first", 2)
        for (i in 1..SigningState.MAX_VERSIONS) state.saw("m$i", 1)
        assertEquals(7, state.newest(SigningState.SETTINGS))
        assertEquals("the message seen longest ago went", 0, state.newest("first"))
        assertEquals(1, state.newest("m2"))
        assertTrue(state.save())
        val next = SigningState(file)
        for (i in 1..50) next.saw("n$i", 1)
        assertEquals(7, next.newest(SigningState.SETTINGS))
        assertEquals(0, next.newest("m50"))
    }

    @Test
    fun aHostEndsInALabelThatStartsWithALetter() {
        for (ok in listOf("example.com", "a.b1", "shop.example.co.uk", "xn--bcher-kva.example")) assertTrue(ok, Address.isDomain(ok))
        for (no in listOf("a.1b", "example.1", "127.0.0.1", "0x7f.0x0.0x0.0x1", "localhost", "example.c", "a..b", "-a.com", "a_b.com", "")) {
            assertFalse(no, Address.isDomain(no))
        }
    }
}
