package com.clikgate.messages.layout

import com.clikgate.messages.internal.layout.TextBreaker
import com.clikgate.messages.internal.layout.TextRules
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The text rules with their written lists (L50 to L57): which characters break a line, the clusters a long word is
 * broken between, the letters that get letter spacing and how a text is cleaned before layout. Every expected value
 * is the reference engine's, with a "font" of half an em per code point at size 10.
 */
internal class TextRulesTest {
    private val halfEm = { line: String -> line.codePointCount(0, line.length) * 5.0 }

    private fun lines(text: String, width: Double) = TextBreaker.breakLines(text, width, null, halfEm)

    @Test
    fun aLineBreaksOnlyAtTheWrittenBreakSpacesAndANoBreakSpaceIsALetter() {
        // L52: U+00A0, U+2007 and U+202F join their words
        assertEquals(listOf("a b", "c"), lines("a b c", 20.0).lines)
        assertEquals(listOf("a b c", "d"), lines("a b c d", 30.0).lines)
        // U+3000 (and the other written break spaces) separate words
        assertEquals(listOf("x", "y"), lines("x　y", 5.0).lines)
        // Hyphens and slashes are letters (L58)
        assertEquals(listOf("ab-c", "d/ef"), lines("ab-cd/ef", 20.0).lines)
        // L54: a no-break space alone is a line; only break spaces and line breaks make a blank text
        assertEquals(listOf(" "), lines(" ", 50.0).lines)
        assertEquals(0, lines(" 　\n ", 50.0).lines.size)
    }

    @Test
    fun aLongWordBreaksBetweenClustersOfTheWrittenList() {
        // L53: never before a mark
        assertEquals(listOf("é", "é", "é"), lines("ééé", 10.0).lines)
        // A skin tone stays with its emoji, and a flag's two letters stay together, pair by pair
        assertEquals(listOf("👍🏽", "👍🏽"), lines("👍🏽👍🏽", 10.0).lines)
        assertEquals(listOf("🇳🇬", "🇬🇧"), lines("🇳🇬🇬🇧", 10.0).lines)
        // Never next to a zero-width joiner: a word joined that way is one cluster, wider than its line
        val joined = lines("a‍b‍c", 10.0)
        assertEquals(listOf("a‍b‍c"), joined.lines)
        assertEquals(25.0, joined.widths[0], 0.0)
        assertEquals(listOf("é", "x‍y", "🇳🇬", "🇬🇧", "z"), TextRules.clusters("éx‍y🇳🇬🇬🇧z"))
    }

    @Test
    fun marksGetNoLetterSpacing() {
        // L50: a mark of the list sits on the letter before it
        assertEquals(2, TextRules.letters("é҃a"))
        assertEquals(1, TextRules.letters(" "))
    }

    @Test
    fun theDirectionMarksAroundAFilledInValueAreNoLetterAndNoCutPoint() {
        // U+200E, U+200F and U+2066 to U+2069 join the cluster they touch (L50, L53): no letter spacing, no cut
        assertEquals(listOf("⁨A", "d", "a⁩"), TextRules.clusters("⁨Ada⁩"))
        assertEquals(listOf("‎a", "b‏"), TextRules.clusters("‎ab‏"))
        assertEquals(listOf("x⁩", "⁦y"), TextRules.clusters("x⁩⁦y"))
        assertEquals(3, TextRules.letters("⁨Ada⁩"))
        assertEquals(0, TextRules.letters("⁨⁩"))
        // A long word is never cut next to one; with a measure that gives them no width, as a font does
        val noWidth = { line: String -> line.codePoints().filter { it != 0x2068 && it != 0x2069 }.count() * 5.0 }
        assertEquals(listOf("⁨ab", "cd⁩"), TextBreaker.breakLines("⁨abcd⁩", 10.0, null, noWidth).lines)
        // An opener after a letter starts the next cluster: a mark after it doesn't join back across it
        assertEquals(listOf("a", "⁨́", "b"), TextRules.clusters("a⁨́b"))
        // L54: a text of direction marks only (with break spaces and line breaks) is blank, a line of them is a line
        assertEquals(0, lines("⁨⁩ ‎\n‏", 50.0).lines.size)
        assertEquals(listOf("a", "⁨⁩"), lines("a\n⁨⁩", 50.0).lines)
        // Cleaning (L57) keeps them
        assertEquals("a⁨b⁩‎‏⁦⁧", TextRules.clean("a⁨b⁩‎‏⁦⁧\u0007"))
    }

    @Test
    fun aParagraphIsSetFromItsFirstStrongLetterOutsideAFilledInValue() {
        fun rtl(text: String) = TextRules.rtl(text, 0, text.length)
        assertEquals(false, rtl("Welcome ⁨أحمد⁩"))
        assertEquals(true, rtl("مرحبا ⁨Ada⁩"))
        assertEquals(false, rtl("⁨أحمد⁩ 12 Welcome"))
        assertEquals(true, rtl("⁨Ada⁩ שלום"))
        // No strong letter: from the left
        assertEquals(false, rtl("123 - 456"))
        assertEquals(false, rtl(""))
        // Only the paragraph asked about
        assertEquals(true, TextRules.rtl("Hi\nمرحبا", 3, 8))
    }

    @Test
    fun aTextIsCleanedBeforeLayoutOnly() {
        // L57: line separators become a line break, a tab a space, every other control character goes
        assertEquals("a\nb\nc\nd\ne\nf ghij", TextRules.clean("a\r\nb\rc d e\u0085f\tg\u0007h\u009Fi\u007Fj"))
        assertEquals("plain words stay as they are", TextRules.clean("plain words stay as they are"))
        // L33: a label's natural width trims break spaces at either end, not no-break spaces
        assertEquals("NEW", TextRules.trim("  NEW　"))
        assertEquals(" NEW", TextRules.trim(" NEW "))
    }
}
