package com.clikgate.messages.richpush.testkit

import java.math.BigDecimal
import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPrivateKeySpec
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Base64
import org.json.JSONArray
import org.json.JSONObject

/**
 * The one byte form of a signed document, as the organisation's signer writes it: keys in order, no spaces, five
 * escapes, numbers as plain decimals. Tests sign what this writes; the phone never writes it (it checks the bytes
 * it was given).
 */
internal object Canonical {
    fun write(value: Any?): String = StringBuilder().also { write(value, it) }.toString()

    private fun write(value: Any?, out: StringBuilder) {
        when (value) {
            null, JSONObject.NULL -> out.append("null")
            is Boolean -> out.append(value)
            is Int, is Long -> out.append(value)
            is Number -> out.append(BigDecimal(value.toString()).stripTrailingZeros().toPlainString())
            is String -> text(value, out)
            is JSONObject -> {
                out.append('{')
                var first = true
                for (key in value.keys().asSequence().sorted()) {
                    if (!first) out.append(',')
                    first = false
                    text(key, out)
                    out.append(':')
                    write(value.opt(key), out)
                }
                out.append('}')
            }
            is Map<*, *> -> write(JSONObject(value), out)
            is JSONArray -> {
                out.append('[')
                for (i in 0 until value.length()) {
                    if (i > 0) out.append(',')
                    write(value.opt(i), out)
                }
                out.append(']')
            }
            is Collection<*> -> write(JSONArray(value), out)
            else -> throw IllegalArgumentException("not a JSON value: ${value.javaClass}")
        }
    }

    private fun text(s: String, out: StringBuilder) {
        out.append('"')
        for (c in s) {
            when (c) {
                '"' -> out.append("\\\"")
                '\\' -> out.append("\\\\")
                '\n' -> out.append("\\n")
                '\r' -> out.append("\\r")
                '\t' -> out.append("\\t")
                else -> out.append(c)
            }
        }
        out.append('"')
    }
}

/** One of an organisation's signing keys, with its secret half: what its signing service holds. Tests only. */
internal class Signer private constructor(
    val role: String,
    /** 1: Ed25519. 2: ECDSA P-256. */
    val algorithm: Int,
    private val secret: PrivateKey,
    /** Ed25519: 32 bytes. P-256: X then Y. */
    val publicBytes: ByteArray,
) {
    /** `cgpk_<role>_…`: what goes into the app. */
    val publicText: String = text("cgpk_", role, algorithm, publicBytes)
    val keyId: String = base32(MessageDigest.getInstance("SHA-256").digest(byteArrayOf(algorithm.toByte()) + publicBytes).copyOf(10))

    /** The same key under another role (a backup key that became the main key, say). */
    fun `as`(other: String): Signer = Signer(other, algorithm, secret, publicBytes)

    /** The raw 64-byte signature of the signing input for [document] and [purpose]. */
    fun raw(purpose: String, document: ByteArray, kid: String = keyId): ByteArray {
        val digest = MessageDigest.getInstance("SHA-256").digest(document).joinToString("") { "%02x".format(it) }
        val input = "clikgate-signature-v1\n$purpose\n$kid\n$digest\n".toByteArray(Charsets.US_ASCII)
        val signature = Signature.getInstance(if (algorithm == 1) "Ed25519" else "SHA256withECDSAinP1363Format")
        signature.initSign(secret)
        signature.update(input)
        return signature.sign()
    }

    /** `{"kid": …, "sig": …}` as it travels. */
    fun sign(purpose: String, document: String): JSONObject =
        JSONObject().put("kid", keyId).put("sig", Base64.getUrlEncoder().withoutPadding().encodeToString(raw(purpose, document.toByteArray(Charsets.UTF_8))))

    companion object {
        private const val ALPHABET = "abcdefghijklmnopqrstuvwxyz234567"
        private val ED25519_PKCS8 = hex("302e020100300506032b657004220420")
        private val P256: ECParameterSpec = AlgorithmParameters.getInstance("EC").run {
            init(ECGenParameterSpec("secp256r1"))
            getParameterSpec(ECParameterSpec::class.java)
        }

        fun hex(s: String): ByteArray = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }

        fun base32(bytes: ByteArray): String {
            val out = StringBuilder()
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

        /** `<prefix><role>_` and the base32 of the algorithm byte, the key and the checksum over all three. */
        fun text(prefix: String, role: String, algorithm: Int, key: ByteArray): String {
            val head = "$prefix${role}_"
            val sum = MessageDigest.getInstance("SHA-256").digest(head.toByteArray(Charsets.US_ASCII) + byteArrayOf(algorithm.toByte()) + key).copyOf(4)
            return head + base32(byteArrayOf(algorithm.toByte()) + key + sum)
        }

        /** A new Ed25519 key nobody else has. */
        fun ed25519(role: String): Signer {
            val pair = KeyPairGenerator.getInstance("Ed25519").generateKeyPair()
            return Signer(role, 1, pair.private, pair.public.encoded.let { it.copyOfRange(it.size - 32, it.size) })
        }

        /** A new P-256 key nobody else has. */
        fun p256(role: String): Signer {
            val generator = KeyPairGenerator.getInstance("EC")
            generator.initialize(ECGenParameterSpec("secp256r1"))
            val pair = generator.generateKeyPair()
            val point = (pair.public as java.security.interfaces.ECPublicKey).w
            return Signer(role, 2, pair.private, fixed(point.affineX) + fixed(point.affineY))
        }

        private fun fixed(n: BigInteger): ByteArray = n.toByteArray().let { b ->
            if (b.size == 32) b else if (b.size > 32) b.copyOfRange(b.size - 32, b.size) else ByteArray(32 - b.size) + b
        }

        /**
         * A key of the shared signing vectors: its secret half is the SHA-256 of a label (so nobody mistakes it
         * for a real key), its public half is the one the vectors publish.
         */
        fun vector(role: String, algorithm: Int, label: String, publicText: String): Signer {
            val seed = MessageDigest.getInstance("SHA-256").digest(label.toByteArray(Charsets.US_ASCII))
            val body = publicText.substringAfterLast('_')
            val decoded = com.clikgate.messages.internal.gate.SigningKeys.base32Decode(body)!!
            val public = decoded.copyOfRange(1, decoded.size - 4)
            val secret = if (algorithm == 1) {
                KeyFactory.getInstance("Ed25519").generatePrivate(PKCS8EncodedKeySpec(ED25519_PKCS8 + seed))
            } else {
                KeyFactory.getInstance("EC").generatePrivate(ECPrivateKeySpec(BigInteger(1, seed), P256))
            }
            return Signer(role, algorithm, secret, public)
        }
    }
}

/** The keys of the shared signing vectors: an organisation's live, backup and test keys, and a P-256 live key. */
internal object TestKeys {
    val LIVE = Signer.vector("live", 1, "clikgate signing vectors: ed25519 live key 1", "cgpk_live_agtu4odsredx3bo54ljijntclfrhie7h5q3lvve7o2vstaiavdfxyjkogipq")
    val BACKUP = Signer.vector("backup", 1, "clikgate signing vectors: ed25519 backup key 1", "cgpk_backup_ah74gknfzbl3nongrulyig7547dvylwplkxdml4kpbkpgxd7anma7tw2r5tq")
    val TEST = Signer.vector("test", 1, "clikgate signing vectors: ed25519 test key 1", "cgpk_test_ag4czli6otrd5tltm7zqpxywtjee5uani27a4o3brriw3yrb3pvuosewmnvq")
    val LIVE_P256 = Signer.vector(
        "live", 2, "clikgate signing vectors: p256 live key 1",
        "cgpk_live_alg6ayxx2imka7n6y6lz3tmd6o2g2v3kj2rcruus22lk7k26osmrmjxwzbel5hmadhxsohgpx46jrncdumfh35nxkdwls5irlwm32tv7zvmz4ei",
    )

    /** What an app of this organisation is built with. */
    val PUBLIC: List<String> = listOf(LIVE.publicText, BACKUP.publicText, TEST.publicText)

    const val ORG = "org_01JE0000000000000000000000"
}
