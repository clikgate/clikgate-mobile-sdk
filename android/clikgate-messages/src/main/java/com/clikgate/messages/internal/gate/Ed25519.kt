package com.clikgate.messages.internal.gate

import java.math.BigInteger
import java.security.MessageDigest

/**
 * Ed25519 signature checking (RFC 8032), for the signed manifest. Android has no Ed25519 before version 13, so
 * this is a small checker of its own: it only verifies (public data only, so it needn't run in constant time)
 * and is slow enough to be kept off the main thread. Never throws.
 */
internal object Ed25519 {
    private val P = BigInteger.ONE.shiftLeft(255).subtract(BigInteger.valueOf(19))
    private val L = BigInteger.ONE.shiftLeft(252).add(BigInteger("27742317777372353535851937790883648493"))
    private val D = BigInteger.valueOf(-121665).multiply(BigInteger.valueOf(121666).modInverse(P)).mod(P)
    private val D2 = D.shiftLeft(1).mod(P)
    private val SQRT_M1 = BigInteger.valueOf(2).modPow(P.subtract(BigInteger.ONE).shiftRight(2), P)
    private val EXP = P.add(BigInteger.valueOf(3)).shiftRight(3)
    private val TWO = BigInteger.valueOf(2)

    /** The base point: y = 4/5, x even. */
    private val BASE: Array<BigInteger> = decode(
        ByteArray(32) { if (it == 0) 0x58 else 0x66 },
    )!!

    /** True only when [signature] (64 bytes) is [publicKey]'s (32 bytes) signature of [message]. */
    fun verify(publicKey: ByteArray, message: ByteArray, signature: ByteArray): Boolean = try {
        check(publicKey, message, signature)
    } catch (_: Throwable) {
        false
    }

    private fun check(publicKey: ByteArray, message: ByteArray, signature: ByteArray): Boolean {
        if (publicKey.size != 32 || signature.size != 64) return false
        val rBytes = signature.copyOfRange(0, 32)
        val s = little(signature.copyOfRange(32, 64))
        if (s >= L) return false
        val a = decode(publicKey) ?: return false
        val r = decode(rBytes) ?: return false
        val digest = MessageDigest.getInstance("SHA-512")
        digest.update(rBytes)
        digest.update(publicKey)
        digest.update(message)
        val h = little(digest.digest()).mod(L)
        val left = multiply(s, BASE)
        val right = add(r, multiply(h, a))
        return same(left, right)
    }

    private fun little(bytes: ByteArray): BigInteger = BigInteger(1, bytes.reversedArray())

    /** A point from its 32 bytes, as (X, Y, Z, T); null when the bytes aren't a point in standard form. */
    private fun decode(bytes: ByteArray): Array<BigInteger>? {
        val copy = bytes.copyOf()
        val sign = (copy[31].toInt() ushr 7) and 1
        copy[31] = (copy[31].toInt() and 0x7f).toByte()
        val y = little(copy)
        if (y >= P) return null
        val y2 = y.multiply(y).mod(P)
        val u = y2.subtract(BigInteger.ONE).mod(P)
        val v = D.multiply(y2).add(BigInteger.ONE).mod(P)
        val x2 = u.multiply(v.modInverse(P)).mod(P)
        var x: BigInteger
        if (x2.signum() == 0) {
            if (sign == 1) return null
            x = BigInteger.ZERO
        } else {
            x = x2.modPow(EXP, P)
            if (x.multiply(x).subtract(x2).mod(P).signum() != 0) x = x.multiply(SQRT_M1).mod(P)
            if (x.multiply(x).subtract(x2).mod(P).signum() != 0) return null
            if (x.testBit(0) != (sign == 1)) x = P.subtract(x)
        }
        return arrayOf(x, y, BigInteger.ONE, x.multiply(y).mod(P))
    }

    private fun add(p: Array<BigInteger>, q: Array<BigInteger>): Array<BigInteger> {
        val a = p[1].subtract(p[0]).multiply(q[1].subtract(q[0])).mod(P)
        val b = p[1].add(p[0]).multiply(q[1].add(q[0])).mod(P)
        val c = p[3].multiply(D2).multiply(q[3]).mod(P)
        val d = p[2].multiply(TWO).multiply(q[2]).mod(P)
        val e = b.subtract(a)
        val f = d.subtract(c)
        val g = d.add(c)
        val h = b.add(a)
        return arrayOf(e.multiply(f).mod(P), g.multiply(h).mod(P), f.multiply(g).mod(P), e.multiply(h).mod(P))
    }

    private fun double(p: Array<BigInteger>): Array<BigInteger> {
        val a = p[0].multiply(p[0]).mod(P)
        val b = p[1].multiply(p[1]).mod(P)
        val c = p[2].multiply(p[2]).multiply(TWO).mod(P)
        val h = a.add(b)
        val xy = p[0].add(p[1])
        val e = h.subtract(xy.multiply(xy)).mod(P)
        val g = a.subtract(b)
        val f = c.add(g)
        return arrayOf(e.multiply(f).mod(P), g.multiply(h).mod(P), f.multiply(g).mod(P), e.multiply(h).mod(P))
    }

    private fun multiply(k: BigInteger, p: Array<BigInteger>): Array<BigInteger> {
        var r = arrayOf(BigInteger.ZERO, BigInteger.ONE, BigInteger.ONE, BigInteger.ZERO)
        for (i in k.bitLength() - 1 downTo 0) {
            r = double(r)
            if (k.testBit(i)) r = add(r, p)
        }
        return r
    }

    private fun same(p: Array<BigInteger>, q: Array<BigInteger>): Boolean =
        p[0].multiply(q[2]).subtract(q[0].multiply(p[2])).mod(P).signum() == 0 &&
            p[1].multiply(q[2]).subtract(q[1].multiply(p[2])).mod(P).signum() == 0
}

/** base64url without padding (RFC 4648 §5), as the manifest signature and the public keys are written. */
internal object Base64Url {
    fun decode(text: String): ByteArray? {
        val clean = text.trimEnd('=')
        if (clean.length % 4 == 1) return null
        val out = ByteArray(clean.length * 3 / 4)
        var bits = 0
        var count = 0
        var at = 0
        for (c in clean) {
            val v = when (c) {
                in 'A'..'Z' -> c - 'A'
                in 'a'..'z' -> c - 'a' + 26
                in '0'..'9' -> c - '0' + 52
                '-' -> 62
                '_' -> 63
                else -> return null
            }
            bits = (bits shl 6) or v
            count += 6
            if (count >= 8) {
                count -= 8
                out[at++] = ((bits ushr count) and 0xff).toByte()
            }
        }
        return if (at == out.size) out else out.copyOf(at)
    }
}
