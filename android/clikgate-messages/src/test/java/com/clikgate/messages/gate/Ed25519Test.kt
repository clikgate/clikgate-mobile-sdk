package com.clikgate.messages.gate

import com.clikgate.messages.internal.gate.Base64Url
import com.clikgate.messages.internal.gate.Ed25519
import com.clikgate.messages.internal.gate.KeyRing
import com.clikgate.messages.internal.gate.ManifestSeal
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

/** The manifest's signature check, against RFC 8032's test vectors and the JDK's own Ed25519. */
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

    @Test
    fun aManifestIsTrustedOnlyWhenAPinnedKeySignedItsExactBytes() {
        val clikgate = Signer()
        val attacker = Signer()
        val store = StateStore(File(folder.root, "state.json"))
        val ring = KeyRing(production = true, store = store, pinned = mapOf("im1" to clikgate.publicText))
        val body = """{"schema_version":1,"active":true,"messages":[]}""".toByteArray()

        assertTrue(ManifestSeal.verify(body, clikgate.header("im1", body), ring))
        assertEquals("im1", ManifestSeal.keyId(clikgate.header("im1", body)))
        // Changed in transit, signed by someone else, unsigned, or naming a key the SDK doesn't know
        assertFalse(ManifestSeal.verify(body + ' '.code.toByte(), clikgate.header("im1", body), ring))
        assertFalse(ManifestSeal.verify(body, attacker.header("im1", body), ring))
        assertFalse(ManifestSeal.verify(body, null, ring))
        assertFalse(ManifestSeal.verify(body, "", ring))
        assertFalse(ManifestSeal.verify(body, attacker.header("im2", body), ring))
        assertFalse(ManifestSeal.verify(body, "keyid=im1, sig=abc", ring))
        assertFalse(ManifestSeal.verify(body, "sig=\"abc\"", ring))
        assertFalse(ManifestSeal.verify(body, "keyid=\"im1\", sig=\"" + "A".repeat(500) + "\"", ring))
    }

    @Test
    fun onProductionANewKeyIsLearnedOnlyFromKeysSignedByAKeyAlreadyTrusted() {
        val current = Signer()
        val next = Signer()
        val attacker = Signer()
        val store = StateStore(File(folder.root, "state.json"))
        val ring = KeyRing(production = true, store = store, pinned = mapOf("im1" to current.publicText))
        val manifest = "{}".toByteArray()

        // Someone in the middle offers their own key: not signed by a trusted key, so not learned
        val forged = """{"object":"inapp_signing_keys","keys":{"im1":"${current.publicText}","evil":"${attacker.publicText}"}}""".toByteArray()
        assertFalse(ring.learn(forged, null))
        assertFalse(ring.learn(forged, attacker.header("evil", forged)))
        assertFalse(ManifestSeal.verify(manifest, attacker.header("evil", manifest), ring))

        // Clikgate rotates: the keys answer is signed with the current key
        val rotation = """{"object":"inapp_signing_keys","keys":{"im1":"${current.publicText}","im2":"${next.publicText}"}}""".toByteArray()
        assertTrue(ring.learn(rotation, current.header("im1", rotation)))
        assertTrue(ManifestSeal.verify(manifest, next.header("im2", manifest), ring))
        // ...and it is still trusted after a restart
        val restarted = KeyRing(production = true, store = StateStore(File(folder.root, "state.json")), pinned = mapOf("im1" to current.publicText))
        assertTrue(ManifestSeal.verify(manifest, next.header("im2", manifest), restarted))
    }

    @Test
    fun aDevelopmentServerUsesItsOwnKeysAndPinsDoNotApplyThere() {
        val dev = Signer()
        val store = StateStore(File(folder.root, "state.json"))
        val ring = KeyRing(production = false, store = store, pinned = mapOf("im1" to Signer().publicText))
        val manifest = "{}".toByteArray()
        assertFalse(ManifestSeal.verify(manifest, dev.header("im1", manifest), ring))
        val keys = """{"object":"inapp_signing_keys","keys":{"im1":"${dev.publicText}"}}""".toByteArray()
        assertTrue(ring.learn(keys, null))
        assertTrue(ManifestSeal.verify(manifest, dev.header("im1", manifest), ring))
        assertFalse(ring.learn("not json".toByteArray(), null))
        assertFalse(ring.learn("""{"keys":{"x":"tooshort"}}""".toByteArray(), null))
    }

    @Test
    fun keysLearnedFromADevelopmentServerAreNeverUsedForClikgatesOwnApi() {
        val dev = Signer()
        val file = File(folder.root, "state.json")
        val manifest = """{"schema_version":1,"active":true,"messages":[]}""".toByteArray()
        // The app talked to a development server first, which listed its own key
        val devRing = KeyRing(production = false, store = StateStore(file), pinned = emptyMap())
        val answer = """{"object":"inapp_signing_keys","keys":{"im1":"${dev.publicText}"},"current":"im1","keys_list":[{"kid":"im1","alg":"Ed25519","public_key":"${dev.publicText}","status":"current"}]}"""
        assertTrue(devRing.learn(answer.toByteArray(), null))
        assertTrue(ManifestSeal.verify(manifest, dev.header("im1", manifest), devRing))
        // The same phone, now on Clikgate's API: that key is worth nothing there, whatever was saved
        val real = Signer()
        val production = KeyRing(production = true, store = StateStore(file), pinned = mapOf("im2" to real.publicText))
        assertFalse(ManifestSeal.verify(manifest, dev.header("im1", manifest), production))
        assertTrue(ManifestSeal.verify(manifest, real.header("im2", manifest), production))
        // And an unsigned key list never adds a key on production
        assertFalse(production.learn(answer.toByteArray(), null))
        assertFalse(ManifestSeal.verify(manifest, dev.header("im1", manifest), production))
        // With no key pinned at all, nothing from production is ever accepted
        val unpinned = KeyRing(production = true, store = StateStore(file), pinned = emptyMap())
        assertFalse(ManifestSeal.verify(manifest, real.header("im2", manifest), unpinned))
        assertFalse(unpinned.learn(answer.toByteArray(), null))
        // The development server's keys are still there for the development server
        assertTrue(ManifestSeal.verify(manifest, dev.header("im1", manifest), KeyRing(production = false, store = StateStore(file), pinned = emptyMap())))
    }

    @Test
    fun aKeyAnnouncedAsTheNextOneIsTrustedBeforeItSignsAndAnOlderListNeverBringsAKeyBack() {
        val current = Signer()
        val next = Signer()
        val retired = Signer()
        val file = File(folder.root, "state.json")
        val ring = KeyRing(production = true, store = StateStore(file), pinned = mapOf("im1" to current.publicText))
        fun list(made: String, vararg keys: Pair<String, Signer>): ByteArray {
            val all = keys.joinToString(",") { "\"${it.first}\":\"${it.second.publicText}\"" }
            return """{"object":"inapp_signing_keys","keys":{$all},"current":"${keys[0].first}","generated_at":"$made"}""".toByteArray()
        }
        val manifest = """{"schema_version":1,"active":true,"messages":[]}""".toByteArray()
        // Weeks before the rotation, the list (signed by the key in use) announces the next key
        assertFalse(ManifestSeal.verify(manifest, next.header("im2", manifest), ring))
        val announced = list("2026-12-01T10:00:00Z", "im1" to current, "im2" to next)
        assertTrue(ring.learn(announced, current.header("im1", announced)))
        assertTrue("trusted before it signs anything", ManifestSeal.verify(manifest, next.header("im2", manifest), ring))
        // A list made before that one (it still names a key since retired) changes nothing, however well it is signed
        val older = list("2026-11-01T10:00:00Z", "im1" to current, "im0" to retired)
        assertFalse(ring.learn(older, current.header("im1", older)))
        assertFalse(ManifestSeal.verify(manifest, retired.header("im0", manifest), ring))
        assertTrue(ManifestSeal.verify(manifest, next.header("im2", manifest), ring))
        // After the switch the list is signed by the new key, which this phone knows by now; also after a restart
        val restarted = KeyRing(production = true, store = StateStore(file), pinned = mapOf("im1" to current.publicText))
        val switched = list("2026-12-31T10:00:00Z", "im2" to next, "im1" to current)
        assertTrue(restarted.learn(switched, next.header("im2", switched)))
        assertTrue("the same list again is as good", restarted.learn(switched, next.header("im2", switched)))
        assertFalse("and the one before it is too old now", restarted.learn(announced, current.header("im1", announced)))
        // A phone that never saw the announcement can't take the new key from a list only the new key signed
        val asleep = KeyRing(production = true, store = StateStore(File(folder.root, "other.json")), pinned = mapOf("im1" to current.publicText))
        assertFalse(asleep.learn(switched, next.header("im2", switched)))
        assertFalse(ManifestSeal.verify(manifest, next.header("im2", manifest), asleep))
    }

    @Test
    fun theKeyListIsAskedForOnceADay() {
        val file = File(folder.root, "state.json")
        val ring = KeyRing(production = true, store = StateStore(file), pinned = mapOf("im1" to Signer().publicText))
        val now = 1_800_000_000_000L
        assertTrue("never asked yet", ring.due(now))
        ring.checked(now)
        assertFalse(ring.due(now + 1))
        assertFalse(ring.due(now + KeyRing.REFRESH_MS - 1))
        assertTrue(ring.due(now + KeyRing.REFRESH_MS))
        assertEquals(24 * 60 * 60 * 1000L, KeyRing.REFRESH_MS)
        // Remembered across launches, so a launch isn't a reason to ask
        assertFalse(KeyRing(production = true, store = StateStore(file), pinned = emptyMap()).due(now + 60_000))
        // A clock set back doesn't stop it for ever
        assertTrue(ring.due(now - 60_000))
    }

    @Test
    fun onlyClikgatesOwnApiAddressIsProduction() {
        assertTrue(KeyRing.isProduction("https://sdk.clikgate.com"))
        assertTrue(KeyRing.isProduction("https://sdk.clikgate.com/"))
        assertFalse(KeyRing.isProduction("http://sdk.clikgate.com"))
        assertFalse(KeyRing.isProduction("https://sdk.clikgate.com.evil.example"))
        assertFalse(KeyRing.isProduction("https://evil.example/sdk.clikgate.com"))
        assertFalse(KeyRing.isProduction("https://user@sdk.clikgate.com"))
        assertFalse(KeyRing.isProduction("http://10.0.2.2:8000"))
    }

    private operator fun ByteArray.plus(extra: Int): ByteArray = this + extra.toByte()
}
