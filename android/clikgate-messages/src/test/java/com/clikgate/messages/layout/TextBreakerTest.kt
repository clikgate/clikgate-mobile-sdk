package com.clikgate.messages.layout

import com.clikgate.messages.internal.layout.TextBreaker
import com.clikgate.messages.internal.safety.BudgetExceeded
import com.clikgate.messages.internal.safety.Deadline
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * Text is broken into the same lines on every platform. The expected lines and widths here are what the preview
 * service's reference text breaker gives for the same texts, with a "font" of half an em per letter at size 10.
 */
internal class TextBreakerTest {
    private val halfEm = { line: String -> line.length * 5.0 }

    private fun check(text: String, width: Float, lines: List<String>, widths: List<Float>) {
        val broken = TextBreaker.breakLines(text, width.toDouble(), null, halfEm)
        assertEquals("lines of \"$text\" at $width", lines, broken.lines)
        assertEquals("widths of \"$text\" at $width", widths.map { it.toDouble() }, broken.widths.toList())
        assertEquals((widths.maxOrNull() ?: 0f).toDouble(), broken.widest, 0.0)
    }

    @Test
    fun wholeWordsFillALineAndSpacesAtItsEndDoNotCount() {
        check("Fund your wallet", 60f, listOf("Fund your", "wallet"), listOf(45f, 30f))
        check("Fund your wallet", 45f, listOf("Fund your", "wallet"), listOf(45f, 30f))
        check("Fund your wallet", 200f, listOf("Fund your wallet"), listOf(80f))
        check("Add money in a minute.", 50f, listOf("Add money", "in a", "minute."), listOf(45f, 20f, 35f))
        // Spaces inside a line are kept as written; at the end of a line, and before its first word, they are dropped
        check("a  b   c", 20f, listOf("a  b", "c"), listOf(20f, 5f))
        check("one two  ", 100f, listOf("one two"), listOf(35f))
        check("  lead", 100f, listOf("lead"), listOf(20f))
        // A word that fits exactly stays; one unit more and it moves down
        check("fits exactly", 60f, listOf("fits exactly"), listOf(60f))
        check("fits exactly!", 60f, listOf("fits", "exactly!"), listOf(20f, 40f))
        check("xxxxxxx y", 35f, listOf("xxxxxxx", "y"), listOf(35f, 5f))
    }

    @Test
    fun aLineBreakInTheTextStartsALineAndABlankLineStays() {
        check("first\nsecond line\n\nfourth", 50f, listOf("first", "second", "line", "", "fourth"), listOf(25f, 30f, 20f, 0f, 30f))
        check("trailing\n", 100f, listOf("trailing", ""), listOf(40f, 0f))
        check("\nleading", 100f, listOf("", "leading"), listOf(0f, 35f))
    }

    @Test
    fun aWordWiderThanTheLineBreaksBetweenLetters() {
        check("Supercalifragilistic", 30f, listOf("Superc", "alifra", "gilist", "ic"), listOf(30f, 30f, 30f, 10f))
        // What is left of the word shares its line with the words after it
        check("go Supercalifragilistic now", 30f, listOf("go", "Superc", "alifra", "gilist", "ic now"), listOf(10f, 30f, 30f, 30f, 30f))
        // A width under one unit counts as one unit: still one letter a line, never a loop
        check("ab", 0.2f, listOf("a", "b"), listOf(5f, 5f))
        // A letter made of two code units (an emoji) is never cut in half
        val emoji = "😀"
        val wide = TextBreaker.breakLines(emoji + emoji + emoji, 10.0, null) { it.codePointCount(0, it.length) * 10.0 }
        assertEquals(listOf(emoji, emoji, emoji), wide.lines)
    }

    @Test
    fun emptyTextHasNoLinesAndEveryKindOfSpaceSeparatesWords() {
        check("", 50f, emptyList(), emptyList())
        check("   \n  ", 50f, emptyList(), emptyList())
        check("a\u2003b c", 10f, listOf("a", "b", "c"), listOf(5f, 5f, 5f))
        // L52 makes a no-break space a letter: it joins its words, and the long word breaks after it
        check("a\u00A0b c", 10f, listOf("a\u00A0", "b", "c"), listOf(10f, 5f, 5f))
        check("tab\tsep", 15f, listOf("tab", "sep"), listOf(15f, 15f))
    }

    @Test
    fun breakingStopsWhenItsTimeIsUp() {
        val long = (0 until 400).joinToString(" ") { "word$it" }
        assertTrue(TextBreaker.breakLines(long, 100.0, Deadline(10_000), halfEm).lines.size > 50)
        try {
            TextBreaker.breakLines(long, 100.0, Deadline.clock(0).also { Thread.sleep(2) }, halfEm)
            fail("should have run out of time")
        } catch (e: BudgetExceeded) {
        }
    }
}
