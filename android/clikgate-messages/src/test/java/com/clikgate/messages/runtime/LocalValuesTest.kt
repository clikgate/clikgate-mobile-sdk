package com.clikgate.messages.runtime

import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.runtime.LocalNames
import com.clikgate.messages.internal.runtime.LocalTexts
import com.clikgate.messages.internal.runtime.LocalValueSource
import com.clikgate.messages.internal.runtime.LocalValues
import com.clikgate.messages.internal.runtime.MessagePictures
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** The values an app gives for a message: asked late, by name, as plain text, and never kept. */
@RunWith(RobolectricTestRunner::class)
internal class LocalValuesTest : MessageTest() {
    private val asked = CopyOnWriteArrayList<List<String>>()
    private val names = LocalNames(setOf("first_name", "balance", "tier"), mapOf("first_name" to "there", "balance" to "your balance"))
    private val web = obj("type" to "web", "url" to "https://example.com/{first_name}", "open_in" to "browser")
    private val content = message(container("root", heading(), text(), button(action = web)))

    private fun input(texts: Map<String, String>, local: LocalNames? = names): RenderInput =
        RenderInput(MessageFormat.INLINE_CARD, content, texts, emptyMap(), ActionPolicy(), Rig.env(), Double.NaN, local)

    private fun answer(values: Map<*, *>?) {
        LocalValues.source = LocalValueSource { needed, reply ->
            asked.add(needed)
            reply(values)
        }
    }

    /** Fills [input] and waits for the result. */
    private fun filled(input: RenderInput): RenderInput {
        val out = AtomicReference<RenderInput>()
        val done = CountDownLatch(1)
        LocalValues.fill(input, input.local!!, { done.countDown() }) {
            out.set(it)
            done.countDown()
        }
        assertTrue("the texts came back", done.await(5, TimeUnit.SECONDS))
        return out.get()
    }

    @Test
    fun valuesGoInByNameJustForTheNamesTheMessageUsesAndTheAppDeclared() {
        LocalValues.declared = setOf("first_name", "balance", "tier", "unused")
        // Given in another order, with more than was asked for: matched by name all the same
        answer(mapOf("tier" to "Gold", "balance" to "₦12,400", "first_name" to "Ada", "unused" to "x", "pin" to "1234"))
        val out = filled(input(mapOf("heading" to "Hi {first_name}", "body" to "Your balance is {balance}.", "button" to "Fund now")))
        assertEquals("Hi ⁨Ada⁩", out.texts["heading"])
        assertEquals("Your balance is ⁨₦12,400⁩.", out.texts["body"])
        assertEquals("Fund now", out.texts["button"])
        assertEquals("asked once, only for what the message uses", listOf(listOf("first_name", "balance")), asked.toList())
        assertEquals(setOf("heading", "body"), (out.texts as LocalTexts).fromApp)
    }

    @Test
    fun aMessageWithoutLocalNamesNeverAsks() {
        LocalValues.declared = setOf("first_name")
        answer(mapOf("first_name" to "Ada"))
        val plain = input(mapOf("heading" to "Hello", "body" to "No names here {campaign_name} {", "button" to "OK"))
        assertSame("the same input goes on, untouched", plain, filled(plain))
        // And the pipeline doesn't even look when the message lists none
        assertNull(input(mapOf("heading" to "Hi {first_name}"), local = null).local)
        assertTrue(asked.isEmpty())
    }

    @Test
    fun whatIsMissingUsesTheTextsOwnFallbackThenTheMessagesThenNothing() {
        LocalValues.declared = setOf("first_name", "balance", "tier")
        answer(mapOf("first_name" to null, "balance" to "   "))
        val out = filled(input(mapOf("heading" to "Hi {first_name|friend}", "body" to "{first_name}: {balance}, {tier}.", "button" to "{tier|Member} offers")))
        assertEquals("Hi friend", out.texts["heading"])
        assertEquals("there: your balance, .", out.texts["body"])
        assertEquals("Member offers", out.texts["button"])
        assertTrue((out.texts as LocalTexts).fromApp.isEmpty())
    }

    @Test
    fun aNameTheAppDidNotDeclareIsNeverAskedForAndNoAppFunctionMeansFallbacks() {
        LocalValues.declared = setOf("balance")
        answer(mapOf("first_name" to "Mallory", "balance" to "₦5"))
        var out = filled(input(mapOf("heading" to "Hi {first_name}", "body" to "{balance}", "button" to "OK")))
        assertEquals("an undeclared name keeps its fallback whatever the app returns", "Hi there", out.texts["heading"])
        assertEquals(listOf(listOf("balance")), asked.toList())
        LocalValues.source = null
        out = filled(input(mapOf("heading" to "Hi {first_name}", "body" to "{balance}", "button" to "OK")))
        assertEquals("your balance", out.texts["body"])
    }

    @Test
    fun onlyPlainTextGoesInCutToSixtyCharactersWithControlCharactersTakenOut() {
        assertNull(LocalValues.clean(12_400, 60))
        assertNull(LocalValues.clean(listOf("Ada"), 60))
        assertNull(LocalValues.clean(StringBuilder("Ada"), 60))
        assertNull(LocalValues.clean(null, 60))
        assertNull(LocalValues.clean("\n\t \u0000", 60))
        assertEquals("AdaLovelace", LocalValues.clean("Ada\nLove\u0000lace‮⁦⁩‏﻿", 60))
        assertEquals("x".repeat(60), LocalValues.clean("x".repeat(500), 60))
        assertEquals("a character outside the basic plane counts once and is never cut in half", "😀".repeat(3), LocalValues.clean("😀".repeat(9), 3))
        assertEquals("a lone half of a character is dropped", "ab", LocalValues.clean("a\uD83Db", 60))
        // The organisation may lower the limit; nothing raises it
        LocalValues.declared = setOf("first_name")
        answer(mapOf("first_name" to "Adaeze-Chimamanda"))
        val short = LocalNames(setOf("first_name"), limit = 6)
        assertEquals("⁨Adaeze⁩", filled(input(mapOf("heading" to "{first_name}"), short)).texts["heading"])
        val long = LocalNames(setOf("first_name"), limit = 5_000)
        answer(mapOf("first_name" to "y".repeat(400)))
        assertEquals(62, filled(input(mapOf("heading" to "{first_name}"), long)).texts["heading"]!!.length)
    }

    @Test
    fun aValueIsNeverReadAgainForNamesAndNeverReachesWhatATapDoes() {
        LocalValues.declared = setOf("first_name", "balance")
        answer(mapOf("first_name" to "{balance}", "balance" to "https://evil.example/?x={first_name}"))
        val before = input(mapOf("heading" to "Hi {first_name}", "body" to "{balance}", "button" to "Open"))
        val layout = before.content.toString()
        val out = filled(before)
        assertEquals("Hi ⁨{balance}⁩", out.texts["heading"])
        assertEquals("⁨https://evil.example/?x={first_name}⁩", out.texts["body"])
        // The layout (its actions, links and picture addresses) is the signed one, byte for byte
        assertSame(before.content, out.content)
        assertEquals(layout, out.content.toString())
        assertSame(before.images, out.images)
        assertSame(before.policy, out.policy)
        assertFalse("the button's address was not filled in", out.content.toString().contains("Ada"))
    }

    @Test
    fun anAnswerThatIsNotAMapThrowsOrComesTooLateGivesFallbacksOnTime() {
        LocalValues.declared = setOf("first_name")
        val texts = mapOf("heading" to "Hi {first_name}")
        answer(null)
        assertEquals("Hi there", filled(input(texts)).texts["heading"])
        LocalValues.source = LocalValueSource { _, _ -> throw IllegalStateException("Ada's own secret") }
        assertEquals("Hi there", filled(input(texts)).texts["heading"])
        // Slow: the message goes on without it after 300 ms, and a late answer changes nothing
        val late = AtomicReference<(Map<*, *>?) -> Unit>()
        val release = CountDownLatch(1)
        LocalValues.source = LocalValueSource { _, reply ->
            late.set(reply)
            release.await(10, TimeUnit.SECONDS)
        }
        val start = System.nanoTime()
        val out = filled(input(texts))
        val ms = (System.nanoTime() - start) / 1_000_000
        assertEquals("Hi there", out.texts["heading"])
        assertTrue("waited about 300 ms: $ms", ms in 250..2_000)
        // While the app's function is still running it isn't asked again: fallbacks at once
        val again = System.nanoTime()
        assertEquals("Hi there", filled(input(texts)).texts["heading"])
        assertTrue((System.nanoTime() - again) / 1_000_000 < 200)
        late.get()(mapOf("first_name" to "Ada"))
        release.countDown()
        assertEquals("the late answer went nowhere", "Hi there", out.texts["heading"])
        // Once it has returned, the next drawing asks again and gets what is true then
        Thread.sleep(100)
        answer(mapOf("first_name" to "Ada"))
        assertEquals("Hi ⁨Ada⁩", filled(input(texts)).texts["heading"])
    }

    @Test
    fun valuesAreAskedForAtEveryDrawingAndNothingKeepsThem() {
        LocalValues.declared = setOf("balance")
        val texts = mapOf("heading" to "{balance}")
        answer(mapOf("balance" to "₦100"))
        assertEquals("⁨₦100⁩", filled(input(texts)).texts["heading"])
        answer(mapOf("balance" to "₦250"))
        assertEquals("⁨₦250⁩", filled(input(texts)).texts["heading"])
        assertEquals(2, asked.size)
        // Nothing of the module holds a value once the drawing's own texts are gone
        for (field in LocalValues::class.java.declaredFields) {
            field.isAccessible = true
            val held = field.get(LocalValues)
            assertFalse("${field.name} holds a value", held.toString().contains("₦"))
        }
    }

    @Test
    fun theMessageIsDrawnWithTheValuesAndAPictureOfItCoversThem() {
        startModule()
        LocalValues.declared = setOf("first_name")
        answer(mapOf("first_name" to "Ada"))
        val session = MessageSession(MessageRef(Layouts.MESSAGE_ID, 1))
        val drawn = AtomicReference<MessageSurfaceView>()
        val plain = message(container("root", heading(), text()))
        val texts = mapOf("heading" to "Hi {first_name}", "body" to "Welcome back.")
        val activity = org.robolectric.Robolectric.buildActivity(android.app.Activity::class.java).setup().get()
        MessagesRuntime.pipeline.prepare(session, RenderInput(MessageFormat.INLINE_CARD, plain, texts, emptyMap(), ActionPolicy(), Rig.env(), Double.NaN, LocalNames(setOf("first_name")))) { prepared ->
            assertEquals("Hi ⁨Ada⁩", prepared.input.texts["heading"])
            val frame = prepared.plan.frames[0]
            val ctx = com.clikgate.messages.internal.layout.MountContext(session, frame, prepared.input.env, prepared.input.texts, prepared.bitmaps) { _, _ -> }
            drawn.set(MessagesRuntime.mounter.mountNow(activity, frame, ctx))
        }
        await(what = "the message with the app's value") { drawn.get() != null }
        val surface = drawn.get()
        surface.measure(0, 0)
        surface.layout(0, 0, surface.measuredWidth, surface.measuredHeight)
        val heading = surface.viewOf("h")!!
        val body = surface.viewOf("b")!!
        fun picture(): android.graphics.Bitmap {
            val bitmap = android.graphics.Bitmap.createBitmap(surface.width, surface.height, android.graphics.Bitmap.Config.ARGB_8888)
            surface.draw(android.graphics.Canvas(bitmap))
            return bitmap
        }
        val veil = 0xFFB8B8B8.toInt()
        val open = picture()
        assertFalse("drawn for the person, the text is there", open.getPixel(heading.left + 1, heading.top + 1) == veil)
        MessagePictures.veiled = true
        val covered = try {
            picture()
        } finally {
            MessagePictures.veiled = false
        }
        for (x in intArrayOf(heading.left, (heading.left + heading.right) / 2, heading.right - 1)) {
            for (y in intArrayOf(heading.top, (heading.top + heading.bottom) / 2, heading.bottom - 1)) {
                assertEquals("the text with the app's value is covered at $x,$y", veil, covered.getPixel(x, y))
            }
        }
        assertEquals(
            "a text without one is drawn as ever",
            open.getPixel((body.left + body.right) / 2, (body.top + body.bottom) / 2),
            covered.getPixel((body.left + body.right) / 2, (body.top + body.bottom) / 2),
        )
        assertFalse(covered.getPixel(body.left + 1, body.top + 1) == veil && open.getPixel(body.left + 1, body.top + 1) != veil)
        session.close()
        idle()
    }

    @Test
    fun messagesPreparedInTheSameMomentAllGetTheAppsValuesWithOneQuestionOutAtATime() {
        LocalValues.declared = setOf("first_name", "balance", "tier")
        val inside = java.util.concurrent.atomic.AtomicInteger()
        val most = java.util.concurrent.atomic.AtomicInteger()
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        LocalValues.source = LocalValueSource { needed, reply ->
            most.accumulateAndGet(inside.incrementAndGet()) { a, b -> maxOf(a, b) }
            asked.add(needed)
            entered.countDown()
            // The first question takes a moment, as an app's own code may
            if (asked.size == 1) release.await(5, TimeUnit.SECONDS)
            Thread.sleep(20)
            inside.decrementAndGet()
            reply(mapOf("first_name" to "Ada", "balance" to "₦5", "tier" to "Gold"))
        }
        val out = List(3) { AtomicReference<RenderInput>() }
        val done = CountDownLatch(3)
        fun fill(i: Int, texts: Map<String, String>) {
            val input = input(texts)
            LocalValues.fill(input, input.local!!, { done.countDown() }) {
                out[i].set(it)
                done.countDown()
            }
        }
        // A rotating place prepares its messages in one go; a second place on the screen does at the same moment
        fill(0, mapOf("heading" to "Hi {first_name}"))
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        fill(1, mapOf("heading" to "Hi {first_name}", "body" to "{balance}"))
        fill(2, mapOf("heading" to "{tier} member"))
        release.countDown()
        assertTrue("every message got its texts", done.await(5, TimeUnit.SECONDS))
        assertEquals("Hi ⁨Ada⁩", out[0].get().texts["heading"])
        assertEquals("the second message is not left with its fallback", "Hi ⁨Ada⁩", out[1].get().texts["heading"])
        assertEquals("⁨₦5⁩", out[1].get().texts["body"])
        assertEquals("⁨Gold⁩ member", out[2].get().texts["heading"])
        assertEquals("the app's function was never running twice at once", 1, most.get())
        assertEquals("those that came while a question was out share the next", listOf(listOf("first_name"), listOf("first_name", "balance", "tier")), asked.toList())
    }

    @Test
    fun aMapOfTheAppsThatFailsWhenReadGivesFallbacksAndCountsAsNoFailureOfTheAddOn() {
        LocalValues.declared = setOf("first_name")
        val failing = object : java.util.AbstractMap<String, String>() {
            override val entries: MutableSet<MutableMap.MutableEntry<String, String>> get() = throw IllegalStateException("the app's own")
            override fun get(key: String): String? = throw IllegalStateException("the app's own")
        }
        answer(failing)
        com.clikgate.messages.internal.safety.Guard.faults = null
        val before = com.clikgate.messages.internal.safety.Safety.tripped
        repeat(4) { assertEquals("Hi there", filled(input(mapOf("heading" to "Hi {first_name}"))).texts["heading"]) }
        assertFalse("the app's own failure doesn't stop the add-on", !before && com.clikgate.messages.internal.safety.Safety.tripped)
    }
}
