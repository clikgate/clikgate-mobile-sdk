package com.clikgate.messages.gate

import com.clikgate.messages.internal.gate.Placeholders
import com.clikgate.messages.internal.gate.ValueTables
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * The tables the app checks values filled in on the phone with are the shared ones (`shared/signing/data.json`),
 * entry by entry: the letters and their scripts, how each letter reads, the marks, the secret words, the
 * currencies and each value's limits; and the link schemes no button may open. A difference means
 * `android/scripts/make_value_tables.py` has to be run.
 */
@RunWith(RobolectricTestRunner::class)
internal class ValueTablesTest {
    private val data: JSONObject by lazy {
        val stream = javaClass.classLoader!!.getResourceAsStream("signing/data.json")
        assertTrue("shared/signing/data.json is on the test classpath", stream != null)
        JSONObject(String(stream!!.readBytes(), Charsets.UTF_8))
    }

    private fun strings(list: JSONArray): List<String> = (0 until list.length()).map { list.getString(it) }

    private fun hex(c: Int) = "U+" + Integer.toHexString(c).uppercase().padStart(4, '0')

    @Test
    fun everyCodePointIsALetterOfTheScriptTheSharedTablesSayAndReadsAsTheySay() {
        val scripts = data.getJSONArray("value_letters")
        val names = ValueTables.SCRIPTS.split(' ')
        assertEquals((0 until scripts.length()).map { scripts.getJSONObject(it).getString("script") }, names)
        // Every letter a value may hold: its script, and how it reads
        val script = HashMap<Int, Int>()
        val reads = HashMap<Int, String>()
        for (n in 0 until scripts.length()) {
            val ranges = scripts.getJSONObject(n).getJSONArray("ranges")
            for (r in 0 until ranges.length()) {
                val range = ranges.getJSONObject(r)
                val from = range.getInt("from")
                val to = range.getInt("to")
                val bases = range.optJSONArray("bases")
                if (bases != null) assertEquals(to - from + 1, bases.length())
                for (c in from..to) {
                    assertTrue("${hex(c)} is a letter of one script only", script.put(c, n) == null)
                    reads[c] = bases?.getString(c - from) ?: "."
                }
            }
        }
        assertTrue("the letters: ${script.size}", script.size > 40_000)
        assertTrue("letters with a Latin reading", reads.values.count { it != "." } >= 800)
        // The whole of Unicode, so that nothing else is a letter either
        var letters = 0
        for (c in 0..0x10FFFF) {
            val expected = script[c] ?: -1
            val got = Placeholders.scriptOf(c)
            if (got != expected) fail("${hex(c)}: script $got, the shared tables say $expected")
            val read = Placeholders.reading(c)
            if (read != (reads[c] ?: ".")) fail("${hex(c)} reads as \"$read\", the shared tables say \"${reads[c]}\"")
            if (expected >= 0) letters++
        }
        assertEquals(script.size, letters)
    }

    @Test
    fun theMarksTheWordsTheCurrenciesAndTheLimitsAreTheSharedOnes() {
        assertEquals(data.getString("unicode_version"), ValueTables.UNICODE)
        assertEquals(data.getInt("table_version"), ValueTables.VERSION)

        val marks = data.getJSONArray("value_marks")
        val flat = ArrayList<Int>()
        for (i in 0 until marks.length()) for (j in 0..1) flat.add(marks.getJSONArray(i).getInt(j))
        assertArrayEquals(flat.toIntArray(), ValueTables.MARKS)
        assertEquals(data.getInt("value_max_marks"), ValueTables.MAX_MARKS)
        val own = ArrayList<Int>()
        val scripts = data.getJSONArray("value_letters")
        for (n in 0 until scripts.length()) {
            val list = scripts.getJSONObject(n).getJSONArray("marks")
            for (i in 0 until list.length()) {
                own.add(list.getJSONArray(i).getInt(0))
                own.add(list.getJSONArray(i).getInt(1))
                own.add(n)
            }
        }
        assertArrayEquals(own.toIntArray(), ValueTables.SCRIPT_MARKS)

        assertEquals(strings(data.getJSONArray("value_secret_words")), ValueTables.SECRETS.split('|'))
        assertEquals(strings(data.getJSONArray("currency_signs")).joinToString(""), ValueTables.CURRENCY_SIGNS)
        assertEquals(strings(data.getJSONArray("currency_words")), ValueTables.CURRENCY_WORDS.trim().split(' '))
        assertEquals(strings(data.getJSONArray("currency_prefixes")), ValueTables.CURRENCY_PREFIXES.trim().split(' '))
        for (list in listOf(ValueTables.CURRENCY_WORDS, ValueTables.CURRENCY_PREFIXES)) assertTrue(list.startsWith(" ") && list.endsWith(" "))

        // What reads as a letter: one letter, two ("w" is the two "v" it is drawn as) or none at all (")")
        val looks = data.getJSONObject("skeleton")
        assertEquals(looks.length(), ValueTables.LOOKS.length)
        assertEquals(ValueTables.LOOKS.length, ValueTables.LOOKS_AS.size)
        for ((i, c) in ValueTables.LOOKS.withIndex()) assertEquals("$c", looks.getString(c.toString()), ValueTables.LOOKS_AS[i])
        assertEquals(strings(data.getJSONArray("inner_signs")).joinToString(""), ValueTables.INNER_SIGNS)

        // The words a name of several words may not hold, the short forms a full stop may follow, and the years
        assertEquals(
            strings(data.getJSONArray("value_request_words")) + strings(data.getJSONArray("value_contact_words")),
            ValueTables.PHRASE_WORDS.split('|'),
        )
        assertEquals(strings(data.getJSONArray("value_abbreviations")), ValueTables.ABBREVIATIONS.trim().split(' '))
        assertTrue(ValueTables.ABBREVIATIONS.startsWith(" ") && ValueTables.ABBREVIATIONS.endsWith(" "))
        assertEquals(data.getJSONArray("value_years").getInt(0), ValueTables.YEAR_FROM)
        assertEquals(data.getJSONArray("value_years").getInt(1), ValueTables.YEAR_TO)
        assertEquals(2, data.getJSONArray("value_years").length())

        val shapes = data.getJSONObject("value_shapes")
        assertEquals(shapes.keys().asSequence().toList(), ValueTables.NAMES.toList())
        val step = ValueTables.LIMIT_STEP
        for ((i, name) in ValueTables.NAMES.withIndex()) {
            val shape = shapes.getJSONObject(name)
            assertEquals(name, shape.getInt("max_characters"), ValueTables.LIMITS[i * step])
            assertEquals(name, shape.getInt("max_words"), ValueTables.LIMITS[i * step + 1])
            assertEquals(name, shape.getInt("max_digits"), ValueTables.LIMITS[i * step + 2])
            assertEquals(name, if (shape.getBoolean("year")) 1 else 0, ValueTables.LIMITS[i * step + 3])
            assertEquals(name, if (shape.getBoolean("phrase")) 1 else 0, ValueTables.LIMITS[i * step + 4])
            assertEquals(name, strings(shape.getJSONArray("punctuation")).joinToString(""), ValueTables.PUNCTUATION[i])
            assertEquals("$name: nothing else decides a shape", setOf("max_characters", "max_words", "max_digits", "year", "phrase", "punctuation"), shape.keys().asSequence().toSet())
        }
        assertEquals(ValueTables.NAMES.size * step, ValueTables.LIMITS.size)
        assertEquals(ValueTables.NAMES.size, ValueTables.PUNCTUATION.size)
    }

    @Test
    fun theSchemesNoButtonMayOpenAreTheSharedOnes() {
        val schemes = strings(data.getJSONArray("unsafe_schemes"))
        assertTrue("the schemes: ${schemes.size}", schemes.size >= 45)
        assertEquals(schemes, ValueTables.UNSAFE_SCHEMES.trim().split(' '))
        assertTrue(ValueTables.UNSAFE_SCHEMES.startsWith(" ") && ValueTables.UNSAFE_SCHEMES.endsWith(" "))
        for (scheme in listOf("http", "https", "javascript", "intent", "tel", "whatsapp", "zoomus")) assertTrue(scheme, " $scheme " in ValueTables.UNSAFE_SCHEMES)
    }
}
