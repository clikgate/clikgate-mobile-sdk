package com.clikgate.messages.gate

import com.clikgate.messages.internal.gate.KeyRole
import com.clikgate.messages.internal.gate.SigningKeys
import com.clikgate.messages.testkit.Signer
import com.clikgate.messages.testkit.TestKeys
import java.math.BigInteger
import java.util.Base64
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * The organisation's public keys as the app is given them, and the two kinds of signature they check: against the
 * published keys, key IDs and signatures of the shared signing format.
 */
@RunWith(RobolectricTestRunner::class)
internal class SigningKeysTest {
    private val example: ByteArray = javaClass.classLoader!!.getResourceAsStream("signing/example-message.txt")!!.readBytes()
    private val exampleDigest = "e1fc7494be2ea114a1828de36e06084cf280a0dd6e218ca2ba9851193433b3e6"

    private fun b64(bytes: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)

    @Test
    fun thePublishedKeysReadAsWhatTheyAre() {
        val live = SigningKeys.parse("cgpk_live_agtu4odsredx3bo54ljijntclfrhie7h5q3lvve7o2vstaiavdfxyjkogipq")!!
        assertEquals(KeyRole.LIVE, live.role)
        assertEquals(SigningKeys.ED25519, live.algorithm)
        assertEquals("njqwrd5z7c3fhqdz", live.keyId)
        assertEquals("a74e387289077d85dde2d284b66259627413e7ec36bad49f76ab298100a8cb7c", SigningKeys.hex(live.bytes))
        val backup = SigningKeys.parse("cgpk_backup_ah74gknfzbl3nongrulyig7547dvylwplkxdml4kpbkpgxd7anma7tw2r5tq")!!
        assertEquals(KeyRole.BACKUP, backup.role)
        assertEquals("j4ifijqjvixs2b3h", backup.keyId)
        val test = SigningKeys.parse("cgpk_test_ag4czli6otrd5tltm7zqpxywtjee5uani27a4o3brriw3yrb3pvuosewmnvq")!!
        assertEquals(KeyRole.TEST, test.role)
        assertEquals("2hiyfhg5v3ttnvud", test.keyId)
        val p256 = SigningKeys.parse(
            "cgpk_live_alg6ayxx2imka7n6y6lz3tmd6o2g2v3kj2rcruus22lk7k26osmrmjxwzbel5hmadhxsohgpx46jrncdumfh35nxkdwls5irlwm32tv7zvmz4ei",
        )!!
        assertEquals(SigningKeys.P256, p256.algorithm)
        assertEquals(64, p256.bytes.size)
        assertEquals("7lonzgln7ohtzive", p256.keyId)
        // The test kit writes the same text for the same key (its own encoder, not the SDK's)
        assertEquals("cgpk_live_agtu4odsredx3bo54ljijntclfrhie7h5q3lvve7o2vstaiavdfxyjkogipq", TestKeys.LIVE.publicText)
        assertEquals("njqwrd5z7c3fhqdz", TestKeys.LIVE.keyId)
        assertEquals(p256.keyId, TestKeys.LIVE_P256.keyId)
        // Live and Test never cross; a backup key signs Live messages
        assertTrue(live.fits("live") && backup.fits("live") && !test.fits("live"))
        assertTrue(test.fits("test") && !live.fits("test") && !backup.fits("test"))
    }

    @Test
    fun anythingThatIsNotAPublicKeyIsLeftOutWithItsReason() {
        val good = TestKeys.LIVE.publicText
        assertNull(SigningKeys.problem(good))
        assertEquals("not_a_key", SigningKeys.problem(""))
        assertEquals("not_a_key", SigningKeys.problem("cgpk_prod_abcdefgh"))
        assertEquals("not_a_key", SigningKeys.problem("cgpk_live_"))
        assertEquals("not_a_key", SigningKeys.problem(good.uppercase()))
        assertEquals("not_a_key", SigningKeys.problem(" $good"))
        assertEquals("not_a_key", SigningKeys.problem("$good="))
        // A secret key is never read, whatever is in it
        assertEquals("public_key_expected", SigningKeys.problem("cgsk_live_" + "a".repeat(60)))
        assertEquals("invalid_encoding", SigningKeys.problem("cgpk_live_abc"))
        assertEquals("invalid_encoding", SigningKeys.problem("cgpk_live_ab"))
        // One letter changed, and a test key relabelled as a live one: the checksum covers the prefix
        assertEquals("invalid_checksum", SigningKeys.problem(good.dropLast(1) + if (good.last() == 'q') 'a' else 'q'))
        assertEquals("invalid_checksum", SigningKeys.problem(TestKeys.TEST.publicText.replace("cgpk_test_", "cgpk_live_")))
        assertEquals("unknown_algorithm", SigningKeys.problem(Signer.text("cgpk_", "live", 3, ByteArray(32) { 7 })))
        assertEquals("invalid_length", SigningKeys.problem(Signer.text("cgpk_", "live", 1, ByteArray(31) { 7 })))
        assertEquals("invalid_length", SigningKeys.problem(Signer.text("cgpk_", "live", 2, ByteArray(32) { 7 })))
        // Two numbers that aren't a point of the curve
        assertEquals("invalid_key", SigningKeys.problem(Signer.text("cgpk_", "live", 2, ByteArray(64) { 7 })))
        val offByOne = TestKeys.LIVE_P256.publicBytes.copyOf().also { it[63] = (it[63] + 1).toByte() }
        assertEquals("invalid_key", SigningKeys.problem(Signer.text("cgpk_", "live", 2, offByOne)))
        assertNull(SigningKeys.problem(Signer.text("cgpk_", "live", 2, TestKeys.LIVE_P256.publicBytes)))

        val reasons = ArrayList<String>()
        val read = SigningKeys.read(listOf(good, "nonsense", good, TestKeys.BACKUP.publicText, "cgsk_live_" + "a".repeat(60))) { reasons.add(it) }
        assertEquals("each key once, the others left out", listOf("njqwrd5z7c3fhqdz", "j4ifijqjvixs2b3h"), read.map { it.keyId })
        assertEquals(listOf("not_a_key", "public_key_expected"), reasons)
        assertTrue("a reason never carries the key", reasons.none { it.contains("cg") })
        val many = (1..12).map { Signer.ed25519("live").publicText }
        assertEquals("an app trusts at most eight keys", 8, SigningKeys.read(many).size)
    }

    @Test
    fun thePublishedSignatureOfThePublishedMessageVerifies() {
        assertEquals(1870, example.size)
        val digest = SigningKeys.hex(java.security.MessageDigest.getInstance("SHA-256").digest(example))
        assertEquals(exampleDigest, digest)
        val input = SigningKeys.signingInput("inapp-message", "njqwrd5z7c3fhqdz", digest)
        assertEquals("clikgate-signature-v1\ninapp-message\nnjqwrd5z7c3fhqdz\n$exampleDigest\n", String(input, Charsets.US_ASCII))
        val live = SigningKeys.parse(TestKeys.LIVE.publicText)!!
        val signature = SigningKeys.signatureBytes("LciuR379noJ6x_9Z47T2cbvgcBBm0WhFSdhvCDbCKQd6E3LW6vjLMRpq3crj3aK7Jg3UeB2dbhqWtDHUwCc_AQ")!!
        assertTrue(live.verify(input, signature))
        // Ed25519 signatures are the same whoever makes them: the test kit's key makes this very one
        assertArrayEquals(signature, TestKeys.LIVE.raw("inapp-message", example))
        // Not for another purpose, another key ID, another document, or by another key
        assertFalse(live.verify(SigningKeys.signingInput("revocation", "njqwrd5z7c3fhqdz", digest), signature))
        assertFalse(live.verify(SigningKeys.signingInput("inapp-message", "j4ifijqjvixs2b3h", digest), signature))
        assertFalse(live.verify(SigningKeys.signingInput("inapp-message", "njqwrd5z7c3fhqdz", digest.replaceRange(0, 1, "f")), signature))
        assertFalse(SigningKeys.parse(TestKeys.BACKUP.publicText)!!.verify(input, signature))
        assertFalse(live.verify(input, signature.copyOf(63)))
        assertFalse(live.verify(input, ByteArray(64)))
    }

    @Test
    fun aP256KeyVerifiesItsSignaturesInBothFormsOfS() {
        val key = SigningKeys.parse(TestKeys.LIVE_P256.publicText)!!
        val input = SigningKeys.signingInput("inapp-message", key.keyId, exampleDigest)
        assertEquals("clikgate-signature-v1\ninapp-message\n7lonzgln7ohtzive\n$exampleDigest\n", String(input, Charsets.US_ASCII))
        val order = BigInteger("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551", 16)
        repeat(8) {
            val raw = TestKeys.LIVE_P256.raw("inapp-message", example)
            assertEquals(64, raw.size)
            assertTrue(key.verify(input, raw))
            // The other valid form of the same signature (S replaced by the order minus S)
            val s = order.subtract(BigInteger(1, raw.copyOfRange(32, 64))).toByteArray()
            val other = raw.copyOf()
            java.util.Arrays.fill(other, 32, 64, 0)
            val trimmed = if (s.size > 32) s.copyOfRange(s.size - 32, s.size) else s
            System.arraycopy(trimmed, 0, other, 64 - trimmed.size, trimmed.size)
            assertTrue("low S and high S are both accepted", key.verify(input, other))
            val changed = raw.copyOf().also { it[10] = (it[10] + 1).toByte() }
            assertFalse(key.verify(input, changed))
            assertFalse(key.verify(SigningKeys.signingInput("revocation", key.keyId, exampleDigest), raw))
        }
        // A key nobody else has, and never an Ed25519 key's signature
        val mine = Signer.p256("live")
        val parsed = SigningKeys.parse(mine.publicText)!!
        assertTrue(parsed.verify(SigningKeys.signingInput("inapp-message", parsed.keyId, exampleDigest), mine.raw("inapp-message", example)))
        assertFalse(key.verify(input, mine.raw("inapp-message", example, key.keyId)))
        assertFalse(key.verify(input, TestKeys.LIVE.raw("inapp-message", example, key.keyId)))
        assertFalse(key.verify(input, ByteArray(64)))
    }

    @Test
    fun aSignatureHasOneSpelling() {
        val raw = TestKeys.LIVE.raw("inapp-message", example)
        val text = b64(raw)
        assertEquals(86, text.length)
        assertArrayEquals(raw, SigningKeys.signatureBytes(text))
        assertNull(SigningKeys.signatureBytes(text.dropLast(1)))
        assertNull(SigningKeys.signatureBytes(text + "A"))
        assertNull(SigningKeys.signatureBytes(text.dropLast(1) + "="))
        assertNull(SigningKeys.signatureBytes(text.replaceRange(3, 4, "+")))
        assertNull(SigningKeys.signatureBytes(text.replaceRange(3, 4, " ")))
        // The same 64 bytes with spare bits set in the last character
        val last = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".indexOf(text.last())
        val loose = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"[last or 1]
        assertNull(SigningKeys.signatureBytes(text.dropLast(1) + loose))
    }

    @Test
    fun rAndSBecomeTheFormThePlatformReads() {
        fun hex(s: String) = Signer.hex(s)
        val small = ByteArray(64).also { it[31] = 1; it[63] = 2 }
        assertEquals("3006020101020102", SigningKeys.hex(SigningKeys.rawToDer(small)))
        val high = ByteArray(64) { 0xFF.toByte() }
        val der = SigningKeys.rawToDer(high)
        assertEquals(72, der.size)
        assertEquals("30460221" + "00" + "ff".repeat(32) + "0221" + "00" + "ff".repeat(32), SigningKeys.hex(der))
        val mixed = hex("00".repeat(30) + "7fff" + "80" + "00".repeat(31))
        assertEquals("3027" + "02027fff" + "022100" + "80" + "00".repeat(31), SigningKeys.hex(SigningKeys.rawToDer(mixed)))
        assertNotNull(SigningKeys.rawToDer(ByteArray(64)))
    }

    @Test
    fun base32IsStrict() {
        val random = java.util.Random(11)
        for (size in 0..70) {
            val bytes = ByteArray(size).also(random::nextBytes)
            val text = SigningKeys.base32Encode(bytes)
            assertEquals(Signer.base32(bytes), text)
            assertArrayEquals(bytes, SigningKeys.base32Decode(text))
        }
        assertNull(SigningKeys.base32Decode("a"))
        assertNull(SigningKeys.base32Decode("abc"))
        assertNull(SigningKeys.base32Decode("ab"))   // spare bits set
        assertNull(SigningKeys.base32Decode("AA"))
        assertNull(SigningKeys.base32Decode("a1"))
        assertNull(SigningKeys.base32Decode("aa=="))
        assertArrayEquals(byteArrayOf(0), SigningKeys.base32Decode("aa"))
    }
}
