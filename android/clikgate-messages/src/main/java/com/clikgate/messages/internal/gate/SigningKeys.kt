package com.clikgate.messages.internal.gate

import java.math.BigInteger
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.PublicKey
import java.security.Signature
import java.security.spec.X509EncodedKeySpec

/** What one of the organisation's signing keys is for. */
internal enum class KeyRole(@JvmField val text: String) {
    /** The main key: signs Live messages. A backup key can revoke it. */
    LIVE("live"),

    /** Signs Live messages too, and the notices that revoke a main key. It can't be revoked itself. */
    BACKUP("backup"),

    /** Signs Test messages, previews and "Show now". Never accepted by an app with a live SDK key. */
    TEST("test"),
}

/**
 * One of the organisation's own public keys, built into the app at setup (`cgpk_live_…`, `cgpk_backup_…`,
 * `cgpk_test_…`). These are the only keys a message is ever checked against: there is no key of Clikgate's, and
 * nothing the network sends can add one.
 */
internal class TrustedKey(
    @JvmField val role: KeyRole,
    /** [SigningKeys.ED25519] or [SigningKeys.P256]. The algorithm comes from the key, never from a message. */
    @JvmField val algorithm: Int,
    /** Ed25519: the 32-byte key. P-256: X then Y, 32 bytes each. */
    @JvmField val bytes: ByteArray,
    /** What a signature names its key by: the same for this key whatever its role. */
    @JvmField val keyId: String,
) {
    private var platformKey: PublicKey? = null

    /** True when this key signs for an app in [mode] (`live` or `test`). Live and Test never cross. */
    fun fits(mode: String): Boolean = if (mode == ActivationGate.MODE_TEST) role == KeyRole.TEST else role != KeyRole.TEST

    /**
     * True only when [signature] (64 bytes) is this key's signature of [input]: Ed25519 over the input, or ECDSA
     * P-256 over its SHA-256 as R then S. Off the main thread. Never throws.
     */
    fun verify(input: ByteArray, signature: ByteArray): Boolean {
        if (signature.size != 64) return false
        if (algorithm == SigningKeys.ED25519) return Ed25519.verify(bytes, input, signature)
        return try {
            val key = platformKey ?: KeyFactory.getInstance("EC").generatePublic(X509EncodedKeySpec(SigningKeys.P256_PREFIX + bytes)).also { platformKey = it }
            val check = Signature.getInstance("SHA256withECDSA")
            check.initVerify(key)
            check.update(input)
            // The platform takes both forms of S, as the format asks
            check.verify(SigningKeys.rawToDer(signature))
        } catch (_: Throwable) {
            false
        }
    }
}

/**
 * The organisation's public keys as text, and the pieces a signature check needs.
 *
 * `cgpk_<role>_<body>`, where the body is the lowercase base32 (no padding) of: one algorithm byte, the key, and
 * the first 4 bytes of SHA-256 over the prefix, the algorithm byte and the key. The checksum covers the prefix, so
 * a key can't be relabelled from test to live by hand.
 */
internal object SigningKeys {
    const val ED25519 = 1
    const val P256 = 2

    /** An app trusts at most this many keys. */
    const val MAX_KEYS = 8

    /** What goes in front of X and Y to make the form the platform reads a P-256 public key from. */
    @JvmField
    val P256_PREFIX: ByteArray = hex("3059301306072a8648ce3d020106082a8648ce3d03010703420004")

    private const val ALPHABET = "abcdefghijklmnopqrstuvwxyz234567"
    private const val PUBLIC = "cgpk_"
    private const val SECRET = "cgsk_"
    private const val CHECKSUM = 4
    private val FIELD = BigInteger("ffffffff00000001000000000000000000000000ffffffffffffffffffffffff", 16)
    private val CURVE_B = BigInteger("5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b", 16)

    /**
     * The keys in [texts] that are public keys in the right form, at most [MAX_KEYS], each once. One that isn't is
     * left out; [refused] hears why (a code, never the key itself). A key has one spelling: a text with anything
     * before or after it (a space, a line break) isn't one.
     */
    fun read(texts: List<String>, refused: ((String) -> Unit)? = null): List<TrustedKey> {
        val out = ArrayList<TrustedKey>()
        for (text in texts) {
            if (out.size >= MAX_KEYS) break
            val slot = arrayOfNulls<TrustedKey>(1)
            val problem = parse(text, slot)
            val key = slot[0]
            if (key == null) {
                refused?.invoke(problem ?: "not_a_key")
            } else if (out.none { it.keyId == key.keyId }) {
                // The same key given twice (also under two roles) is trusted once, as it was given first
                out.add(key)
            }
        }
        return out
    }

    /** The public key [text] holds, or null. */
    fun parse(text: String): TrustedKey? = arrayOfNulls<TrustedKey>(1).also { parse(text, it) }[0]

    /** Why [text] isn't a public key (the shared error codes), or null when it is one. */
    fun problem(text: String): String? = parse(text, arrayOfNulls(1))

    private fun parse(text: String, out: Array<TrustedKey?>): String? {
        val secret = text.startsWith(SECRET)
        if (!secret && !text.startsWith(PUBLIC)) return "not_a_key"
        val rest = text.substring(PUBLIC.length)
        val role = KeyRole.values().firstOrNull { rest.startsWith(it.text + "_") } ?: return "not_a_key"
        val encoded = rest.substring(role.text.length + 1)
        if (encoded.isEmpty() || encoded.length > 200 || !encoded.all { it in 'a'..'z' || it in '2'..'7' }) return "not_a_key"
        // A secret key has no place in an app: it is refused before anything of it is read
        if (secret) return "public_key_expected"
        val body = base32Decode(encoded)
        if (body == null || body.size < 1 + CHECKSUM) return "invalid_encoding"
        val algorithm = body[0].toInt() and 0xff
        val key = body.copyOfRange(1, body.size - CHECKSUM)
        val prefix = (PUBLIC + role.text + "_").toByteArray(Charsets.US_ASCII)
        val digest = MessageDigest.getInstance("SHA-256")
        digest.update(prefix)
        digest.update(body[0])
        val sum = digest.digest(key)
        for (i in 0 until CHECKSUM) if (sum[i] != body[body.size - CHECKSUM + i]) return "invalid_checksum"
        if (algorithm != ED25519 && algorithm != P256) return "unknown_algorithm"
        if (key.size != (if (algorithm == ED25519) 32 else 64)) return "invalid_length"
        if (algorithm == P256 && !onCurve(key)) return "invalid_key"
        out[0] = TrustedKey(role, algorithm, key, keyId(algorithm, key))
        return null
    }

    /** The key ID: the first 10 bytes of SHA-256 over the algorithm byte and the public key, in base32. */
    fun keyId(algorithm: Int, publicBytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256")
        digest.update(algorithm.toByte())
        return base32Encode(digest.digest(publicBytes).copyOf(10))
    }

    /** True when X and Y (32 bytes each) are a point of the P-256 curve. */
    private fun onCurve(xy: ByteArray): Boolean {
        val x = BigInteger(1, xy.copyOfRange(0, 32))
        val y = BigInteger(1, xy.copyOfRange(32, 64))
        if (x >= FIELD || y >= FIELD) return false
        val right = x.multiply(x).subtract(BigInteger.valueOf(3)).multiply(x).add(CURVE_B).mod(FIELD)
        return y.multiply(y).mod(FIELD) == right
    }

    /**
     * What a key signs for a document: `clikgate-signature-v1`, the [purpose], the key ID and the SHA-256 of the
     * document ([digestHex], 64 lowercase hex), each followed by a line feed. A signature made for one purpose
     * never verifies for another, and the key ID is inside what is signed.
     */
    fun signingInput(purpose: String, keyId: String, digestHex: String): ByteArray =
        ("clikgate-signature-v1\n$purpose\n$keyId\n$digestHex\n").toByteArray(Charsets.US_ASCII)

    /** The 64 bytes of a signature as it travels (base64url, no padding, 86 characters), or null. */
    fun signatureBytes(text: String): ByteArray? {
        if (text.length != 86) return null
        val bytes = Base64Url.decode(text) ?: return null
        if (bytes.size != 64) return null
        // One spelling only: the four spare bits of the last character are zero
        val last = text[85]
        val value = when (last) {
            in 'A'..'Z' -> last - 'A'
            in 'a'..'z' -> last - 'a' + 26
            in '0'..'9' -> last - '0' + 52
            '-' -> 62
            else -> 63
        }
        return if (value and 15 == 0) bytes else null
    }

    /** R then S (64 bytes) as the DER form the platform's ECDSA check reads. */
    fun rawToDer(raw: ByteArray): ByteArray {
        val r = derInteger(raw, 0)
        val s = derInteger(raw, 32)
        val out = ByteArray(2 + r.size + s.size)
        out[0] = 0x30
        out[1] = (r.size + s.size).toByte()
        System.arraycopy(r, 0, out, 2, r.size)
        System.arraycopy(s, 0, out, 2 + r.size, s.size)
        return out
    }

    private fun derInteger(raw: ByteArray, from: Int): ByteArray {
        var start = from
        val end = from + 32
        while (start < end - 1 && raw[start].toInt() == 0) start++
        val pad = if (raw[start].toInt() and 0x80 != 0) 1 else 0
        val length = end - start
        val out = ByteArray(2 + pad + length)
        out[0] = 0x02
        out[1] = (pad + length).toByte()
        System.arraycopy(raw, start, out, 2 + pad, length)
        return out
    }

    fun base32Encode(bytes: ByteArray): String {
        val out = StringBuilder((bytes.size * 8 + 4) / 5)
        var buffer = 0
        var bits = 0
        for (b in bytes) {
            buffer = (buffer shl 8) or (b.toInt() and 0xff)
            bits += 8
            while (bits >= 5) {
                bits -= 5
                out.append(ALPHABET[(buffer ushr bits) and 31])
            }
            buffer = buffer and ((1 shl bits) - 1)
        }
        if (bits > 0) out.append(ALPHABET[(buffer shl (5 - bits)) and 31])
        return out.toString()
    }

    /** Strict: lowercase letters and 2 to 7 only, no padding, spare bits zero, so every key has one spelling. */
    fun base32Decode(text: String): ByteArray? {
        val rest = text.length % 8
        if (rest == 1 || rest == 3 || rest == 6) return null
        val out = ByteArray(text.length * 5 / 8)
        var buffer = 0
        var bits = 0
        var at = 0
        for (c in text) {
            val value = when (c) {
                in 'a'..'z' -> c - 'a'
                in '2'..'7' -> c - '2' + 26
                else -> return null
            }
            buffer = (buffer shl 5) or value
            bits += 5
            if (bits >= 8) {
                bits -= 8
                out[at++] = ((buffer ushr bits) and 0xff).toByte()
                buffer = buffer and ((1 shl bits) - 1)
            }
        }
        return if (buffer == 0) out else null
    }

    fun hex(bytes: ByteArray): String {
        val out = StringBuilder(bytes.size * 2)
        for (b in bytes) {
            val v = b.toInt() and 0xff
            out.append(HEX[v ushr 4]).append(HEX[v and 15])
        }
        return out.toString()
    }

    private fun hex(text: String): ByteArray = ByteArray(text.length / 2) { text.substring(it * 2, it * 2 + 2).toInt(16).toByte() }

    private const val HEX = "0123456789abcdef"
}
