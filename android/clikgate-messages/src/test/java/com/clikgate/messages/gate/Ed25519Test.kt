package com.clikgate.messages.gate

import com.clikgate.messages.internal.gate.Base64Url
import com.clikgate.messages.internal.gate.Ed25519
import com.clikgate.messages.internal.safety.StateStore
import java.io.File
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.Signature
import java.util.Base64
import java.util.Random
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** The Ed25519 checker (one of the two kinds of signing key), against RFC 8032's test vectors and the JDK's own Ed25519. */
@RunWith(RobolectricTestRunner::class)
internal class Ed25519Test {
    @get:Rule
    val folder = TemporaryFolder()

    private fun hex(s: String): ByteArray = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }

    private class Signer {
        val pair: KeyPair = KeyPairGenerator.getInstance("Ed25519").generateKeyPair()
        /** The raw 32-byte public key (the last 32 bytes of its standard encoding). */
        val public: ByteArray = pair.public.encoded.let { it.copyOfRange(it.size - 32, it.size) }
        val publicText: String = Base64.getUrlEncoder().withoutPadding().encodeToString(public)

        fun sign(message: ByteArray): ByteArray = Signature.getInstance("Ed25519").run {
            initSign(pair.private)
            update(message)
            sign()
        }

        fun header(id: String, message: ByteArray): String =
            "keyid=\"$id\", sig=\"${Base64.getUrlEncoder().withoutPadding().encodeToString(sign(message))}\""
    }

    @Test
    fun rfc8032Vectors() {
        // TEST 1 (empty message), TEST 2 (one byte), TEST 3 (two bytes)
        val vectors = listOf(
            Triple(
                "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "",
                "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b",
            ),
            Triple(
                "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", "72",
                "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00",
            ),
            Triple(
                "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025", "af82",
                "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a",
            ),
        )
        for ((key, message, signature) in vectors) {
            assertTrue(Ed25519.verify(hex(key), hex(message), hex(signature)))
            // Any change to the message or the signature fails
            assertFalse(Ed25519.verify(hex(key), hex(message) + 1, hex(signature)))
            val bad = hex(signature).also { it[10] = (it[10].toInt() xor 1).toByte() }
            assertFalse(Ed25519.verify(hex(key), hex(message), bad))
        }
        assertFalse("another key's signature", Ed25519.verify(hex(vectors[1].first), hex(vectors[0].second), hex(vectors[0].third)))
    }

    @Test
    fun agreesWithThePlatformImplementationOnRandomKeysAndMessages() {
        val random = Random(33)
        repeat(12) { round ->
            val signer = Signer()
            val message = ByteArray(random.nextInt(2_000)).also(random::nextBytes)
            val signature = signer.sign(message)
            assertTrue("round $round", Ed25519.verify(signer.public, message, signature))
            val flip = random.nextInt(64)
            val tampered = signature.copyOf().also { it[flip] = (it[flip].toInt() xor (1 shl random.nextInt(8))).toByte() }
            assertFalse("round $round, bit flipped in byte $flip", Ed25519.verify(signer.public, message, tampered))
            if (message.isNotEmpty()) {
                val other = message.copyOf().also { it[0] = (it[0] + 1).toByte() }
                assertFalse(Ed25519.verify(signer.public, other, signature))
            }
        }
    }

    @Test
    fun malformedInputIsRefusedAndNeverThrows() {
        val signer = Signer()
        val message = "manifest".toByteArray()
        val good = signer.sign(message)
        assertFalse(Ed25519.verify(ByteArray(31), message, good))
        assertFalse(Ed25519.verify(signer.public, message, ByteArray(63)))
        assertFalse(Ed25519.verify(signer.public, message, ByteArray(64)))
        assertFalse(Ed25519.verify(ByteArray(32) { 0xFF.toByte() }, message, good))
        // S not below the group order (a second encoding of the same signature) is refused
        val l = hex("edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010")
        val high = good.copyOf()
        var carry = 0
        for (i in 0 until 32) {
            val sum = (high[32 + i].toInt() and 0xff) + (l[i].toInt() and 0xff) + carry
            high[32 + i] = sum.toByte()
            carry = sum ushr 8
        }
        assertFalse(Ed25519.verify(signer.public, message, high))
    }

    @Test
    fun base64UrlAsTheServerWritesIt() {
        val random = Random(7)
        for (size in 0..70) {
            val bytes = ByteArray(size).also(random::nextBytes)
            assertArrayEquals(bytes, Base64Url.decode(Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)))
            assertArrayEquals(bytes, Base64Url.decode(Base64.getUrlEncoder().encodeToString(bytes)))
        }
        assertNull(Base64Url.decode("ab+/"))
        assertNull(Base64Url.decode("a"))
        assertNull(Base64Url.decode("ab cd"))
    }
}
