package com.clikgate.richpush

import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * This package can't depend on Clikgate Engage, so it carries copies of Engage's checks (the signature on a
 * design, the signing keys, which actions and links are allowed, placeholders, languages). Each copy must stay
 * what Engage has: every piece of a copy (a run of lines between blank lines, package and import lines aside) has
 * to be found, line for line, in Engage's file of the same name. A copy may leave out what designs don't use, but
 * it can't change what it keeps. When Engage's file changes, this test fails until the copy is brought in line.
 */
class KitCopiesTest {
    private val kit = File("src/main/java/com/clikgate/richpush/internal/kit")
    private val engage = File("../clikgate-messages/src/main/java/com/clikgate/messages/internal")

    /** Each copy and the Engage file it is taken from. Kit.kt is this package's own code, not a copy. */
    private val copies = mapOf(
        "AppAddress.kt" to "gate/AppAddress.kt",
        "CoreBridge.kt" to "gate/CoreBridge.kt",
        "Ed25519.kt" to "gate/Ed25519.kt",
        "Languages.kt" to "manifest/Languages.kt",
        "MessageSeal.kt" to "gate/MessageSeal.kt",
        "Placeholders.kt" to "gate/Placeholders.kt",
        "SafeAction.kt" to "gate/SafeAction.kt",
        "SigningKeys.kt" to "gate/SigningKeys.kt",
        "SmallFiles.kt" to "safety/SmallFiles.kt",
        "ValueTables.kt" to "gate/ValueTables.kt",
        "Variables.kt" to "runtime/Variables.kt",
    )

    private fun lines(file: File): List<String> =
        file.readLines().map { it.trimEnd() }.filterNot { it.startsWith("package ") || it.startsWith("import ") }

    private fun pieces(lines: List<String>): List<List<String>> {
        val out = ArrayList<List<String>>()
        var piece = ArrayList<String>()
        for (line in lines) {
            if (line.isEmpty()) {
                if (piece.isNotEmpty()) out += piece
                piece = ArrayList()
            } else {
                piece += line
            }
        }
        if (piece.isNotEmpty()) out += piece
        return out
    }

    private fun contains(whole: List<String>, piece: List<String>): Boolean =
        (0..whole.size - piece.size).any { start -> piece.indices.all { whole[start + it] == piece[it] } }

    @Test
    fun everyCopyIsListed() {
        val present = kit.listFiles().orEmpty().map { it.name }.filter { it.endsWith(".kt") }.toSet()
        assertTrue("copies with no Engage file listed: ${present - copies.keys - "Kit.kt"}", (present - copies.keys - "Kit.kt").isEmpty())
        assertTrue("listed copies that are missing: ${copies.keys - present}", (copies.keys - present).isEmpty())
    }

    @Test
    fun everyPieceOfACopyIsEngagesOwn() {
        val wrong = ArrayList<String>()
        for ((copy, source) in copies) {
            val from = File(engage, source)
            assertTrue("$source not found in Clikgate Engage", from.isFile)
            val whole = lines(from)
            for (piece in pieces(lines(File(kit, copy)))) {
                if (!contains(whole, piece)) wrong += "$copy, from line \"${piece.first().trim()}\""
            }
        }
        if (wrong.isNotEmpty()) fail("these pieces differ from Clikgate Engage's:\n" + wrong.joinToString("\n"))
    }

    @Test
    fun everyCopyButTheLanguagesIsKeptWhole() {
        // The signature check, the action rules, the checks of the values a push carries and the core's door are
        // copied whole, not in part: a copy that left out one check would otherwise still pass
        for (copy in copies.keys - "Languages.kt") {
            assertTrue("$copy differs from Engage's", lines(File(kit, copy)) == lines(File(engage, copies.getValue(copy))))
        }
    }
}
