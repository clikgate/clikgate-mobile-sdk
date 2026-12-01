package com.clikgate.messages.layout

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.view.View
import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.blocks.Fonts
import com.clikgate.messages.internal.blocks.Words
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.manifest.Languages
import com.clikgate.messages.internal.runtime.PreviewRenderer
import com.clikgate.messages.internal.safety.MainBudget
import com.clikgate.messages.internal.theme.AppTheme
import com.clikgate.messages.internal.theme.Styles
import com.clikgate.messages.internal.view.Mounter
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import java.text.Bidi
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * How a text's lines are set (L53, L62): every line of a paragraph takes the paragraph's direction, from its
 * first strong letter outside a filled-in value, whatever the app's, the phone's or the language's direction; a
 * filled-in value is a piece of its own (U+2068 ... U+2069) that keeps the words around
 * it in their order, takes no width and, when it wraps, is closed at the end of a line and opened again on the next.
 * The lines as laid out never change: only what is drawn.
 */
@RunWith(RobolectricTestRunner::class)
internal class ParagraphDirectionTest : MessageTest() {
    private val lrm = '‎'
    private val rlm = '‏'
    private val open = '⁨'
    private val close = '⁩'

    /** The lines of a text block laid out [padding] units in from each side, and the strings drawn for them. */
    private class Drawn(val lines: List<String>, val strings: List<String>)

    private fun draw(words: String, rtl: Boolean = false, padding: Int = 16): Drawn {
        MainBudget.enforce = false
        val design = message(container("root", text(text = "t"), style = obj("padding" to padding, "background" to "#FFFFFF")))
        val components = BlockComponents().also { Blocks.registerInto(it) }
        val input = Rig.input(design, texts = mapOf("t" to words), env = Rig.env(rtl = rtl))
        val r = PreviewRenderer.render(app, input, LayoutEngine(components, Styles { AppTheme() }), Mounter(components), ImageMemory(64L * 1024 * 1024, false))
        val (frame, surface) = r.frames[0]
        surface.measure(View.MeasureSpec.makeMeasureSpec(frame.widthPx, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(frame.heightPx, View.MeasureSpec.EXACTLY))
        surface.layout(0, 0, frame.widthPx, frame.heightPx)
        val strings = ArrayList<String>()
        val canvas = object : Canvas(Bitmap.createBitmap(frame.widthPx, frame.heightPx, Bitmap.Config.ARGB_8888)) {
            override fun drawText(text: String, x: Float, y: Float, paint: Paint) {
                strings.add(text)
                super.drawText(text, x, y, paint)
            }
        }
        surface.draw(canvas)
        val lines = (frame.blocks.first { it.block.id == "b" }.payload as Words).lines
        r.session.close()
        return Drawn(lines, strings)
    }

    /** [line] as it reads on screen from left to right (the Unicode bidirectional algorithm), marks left out. */
    private fun visual(line: String): String {
        val bidi = Bidi(line, Bidi.DIRECTION_DEFAULT_LEFT_TO_RIGHT)
        val n = bidi.runCount
        val levels = ByteArray(n) { bidi.getRunLevel(it).toByte() }
        val runs = Array<Any>(n) { i ->
            val run = line.substring(bidi.getRunStart(i), bidi.getRunLimit(i))
            if (bidi.getRunLevel(i) % 2 == 1) run.reversed() else run
        }
        Bidi.reorderVisually(levels, 0, runs, 0, n)
        return runs.joinToString("").filter { it != lrm && it != rlm && it !in open..close && it != '⁦' && it != '⁧' }
    }

    @Test
    fun aNameInTheOtherScriptKeepsTheWordsAroundItInTheirOrder() {
        // An Arabic name in an English sentence: the sentence reads from the left, the name in the middle
        val english = draw("Welcome " + Languages.piece("أحمد") + ", fund now")
        assertEquals(1, english.strings.size)
        assertEquals(lrm, english.strings[0][0])
        assertEquals("Welcome " + "أحمد".reversed() + ", fund now", visual(english.strings[0]))
        // An English name in an Arabic sentence, also in an app laid out left to right: it reads from the right
        for (rtl in listOf(false, true)) {
            val arabic = draw("مرحبا " + Languages.piece("Ada") + " ادفع الآن", rtl = rtl)
            assertEquals(rlm, arabic.strings[0][0])
            // From the right: the first word right-most, the name after it, read left to right
            assertEquals("مرحبا Ada ادفع الآن".reversed().replace("adA", "Ada"), visual(arabic.strings[0]))
        }
    }

    @Test
    fun everyLineOfAParagraphTakesTheParagraphsDirection() {
        // An Arabic paragraph whose later lines start with a word in Latin letters is still set from the right
        val words = (0 until 12).joinToString(" ") { if (it % 3 == 0) "مرحبا" else "Clikgate" }
        val drawn = draw(words, padding = 120)
        assertTrue("the paragraph wraps: ${drawn.lines}", drawn.lines.size > 2)
        val latinFirst = drawn.lines.indices.filter { it > 0 && drawn.lines[it].startsWith("Clikgate") }
        assertTrue("a later line starts with a Latin word: ${drawn.lines}", latinFirst.isNotEmpty())
        for (i in drawn.lines.indices) assertEquals("line $i", rlm, drawn.strings[i][0])
        // A second paragraph has its own direction
        val two = draw("مرحبا بك\nWelcome")
        assertEquals(listOf(rlm, lrm), two.strings.map { it[0] })
    }

    @Test
    fun aTextWithNoStrongLetterIsSetFromTheLeft() {
        for (rtl in listOf(false, true)) {
            val drawn = draw("123 456 - 789", rtl = rtl)
            assertEquals(lrm, drawn.strings.single()[0])
            assertEquals("123 456 - 789", drawn.strings.single().substring(1))
        }
        // A strong letter inside a filled-in value doesn't set the paragraph: the first one outside it does
        assertEquals(lrm, draw(Languages.piece("أحمد") + " 12 Welcome").strings.single()[0])
        assertEquals(lrm, draw(Languages.piece("أحمد") + " 12").strings.single()[0])
        assertEquals(rlm, draw(Languages.piece("Ada") + " مرحبا").strings.single()[0])
    }

    @Test
    fun aValueThatWrapsIsClosedAtTheEndOfALineAndOpenedOnTheNext() {
        val value = "one two three four five six seven eight nine ten"
        val drawn = draw("Join " + Languages.piece(value) + " today", padding = 120)
        assertTrue("the value wraps: ${drawn.lines}", drawn.lines.size >= 3)
        // The lines as laid out are the text's own: nothing added
        assertEquals("Join " + Languages.piece(value) + " today", drawn.lines.joinToString(" "))
        // A line that ends inside the value closes it, and the next line opens it again
        var inside = false
        var wrapped = 0
        for (i in drawn.lines.indices) {
            val line = drawn.lines[i]
            val after = (if (inside) 1 else 0) + line.count { it == open } - line.count { it == close }
            val expected = (if (inside) "$open" else "") + line + (if (after > 0) "$close" else "")
            assertEquals("line $i", "$lrm$expected", drawn.strings[i])
            if (after > 0) wrapped++
            inside = after > 0
        }
        assertTrue("the value is cut at least twice", wrapped >= 2)
    }

    @Test
    fun theMarksTakeNoWidthAndNoLetterSpacing() {
        val plain = Fonts.Meter(400, 16.0, 0.0)
        assertEquals(plain.width("Ada Lovelace"), plain.width("${open}Ada Lovelace$close"), 1e-9)
        assertEquals(plain.width("Ada"), plain.width("${lrm}Ada$rlm"), 1e-9)
        val spaced = Fonts.Meter(400, 16.0, 1.0)
        assertEquals(spaced.width("Ada"), spaced.width("${open}Ada$close"), 1e-9)
    }
}
