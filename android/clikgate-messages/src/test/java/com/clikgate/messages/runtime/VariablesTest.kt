package com.clikgate.messages.runtime

import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.manifest.Languages
import com.clikgate.messages.internal.manifest.Rules
import com.clikgate.messages.internal.runtime.LocalNames
import com.clikgate.messages.internal.runtime.LocalValueSource
import com.clikgate.messages.internal.runtime.LocalValues
import com.clikgate.messages.internal.runtime.Variables
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** `{{name}}` and `{{name|fallback}}` in a message's words: Clikgate's own values and the app's. */
@RunWith(RobolectricTestRunner::class)
internal class VariablesTest : MessageTest() {
    @Test
    fun aUseIsReadWithItsNameAndItsOwnFallback() {
        val use = Variables.at("Hi {{ first_name | there }}!", 3)!!
        assertEquals("first_name", use.name)
        assertEquals(" there ", use.own)
        assertEquals("Hi {{ first_name | there }}".length, use.end)
        assertNull(Variables.at("Hi {{first_name|the}re}}", 3))
        assertNull(Variables.at("{first_name}", 0))
        assertNull(Variables.at("{{first_name", 0))
        assertNull(Variables.at("{{a{b}}", 0))
        assertEquals(listOf("a", "b", "c"), Variables.names("{{a}} and {{ b|x }} then {{c}} {{d"))
    }

    @Test
    fun aNameIsALetterThenLettersDigitsOrUnderscores() {
        assertTrue(Variables.valid("first_name"))
        assertTrue(Variables.valid("a" + "b".repeat(39)))
        assertFalse(Variables.valid("a" + "b".repeat(40)))
        assertFalse(Variables.valid("1st"))
        assertFalse(Variables.valid("_x"))
        assertFalse(Variables.valid("first-name"))
        assertFalse(Variables.valid(""))
    }

    @Test
    fun clikgatesValuesInDoubleBracesTakeTheValueThenTheUsesFallbackThenTheMessages() {
        val double = Languages.Double(mapOf("campaign_name" to "Payday"), mapOf("reward_amount" to "a reward"))
        assertEquals("Payday!", Languages.fill("{{campaign_name}}!", emptyMap(), null, double))
        assertEquals("Get your bonus", Languages.fill("Get {{reward_amount|your bonus}}", emptyMap(), null, double))
        assertEquals("Get a reward", Languages.fill("Get {{reward_amount}}", emptyMap(), null, double))
        assertFalse(double.missing)
        assertEquals("From ", Languages.fill("From {{partner_display_name}}", emptyMap(), null, double))
        assertTrue("nothing to put in: the message isn't shown", double.missing)
    }

    @Test
    fun theAppsOwnNamesAreLeftForThePhoneAndSingleBracesStillWork() {
        val double = Languages.Double(emptyMap(), emptyMap())
        assertEquals("Hi {{first_name|there}}", Languages.fill("Hi {{first_name|there}}", emptyMap(), null, double))
        assertEquals("Payday", Languages.fill("{campaign_name}", mapOf("campaign_name" to "Payday"), null, double))
        assertFalse(double.missing)
    }

    private fun filled(texts: Map<String, String>, names: LocalNames, values: Map<String, String?>): Map<String, String> {
        LocalValues.source = LocalValueSource { _, reply -> reply(values) }
        val input = RenderInput(
            MessageFormat.INLINE_CARD, message(container("root", heading(), text())), texts, emptyMap(), ActionPolicy(), Rig.env(), Double.NaN, names,
        )
        val out = AtomicReference<RenderInput>()
        val done = CountDownLatch(1)
        LocalValues.fill(input, names, { done.countDown() }) {
            out.set(it)
            done.countDown()
        }
        assertTrue(done.await(5, TimeUnit.SECONDS))
        return out.get().texts
    }

    @Test
    fun theAppsValuesGoInDoubleBracesWithTheUsesFallbackBeforeTheMessages() {
        LocalValues.declared = setOf("first_name", "tier")
        val names = LocalNames(setOf("first_name", "tier"), mapOf("first_name" to "friend", "tier" to "member"))
        val out = filled(
            mapOf("heading" to "Hi {{ first_name }}", "body" to "{{tier|valued}} and {{first_name|you}} and {{tier}}"),
            names, mapOf("first_name" to "Ada", "tier" to null),
        )
        assertEquals("Hi ⁨Ada⁩", out["heading"])
        assertEquals("valued and ⁨Ada⁩ and member", out["body"])
    }

    @Test
    fun aTabletIsAScreenWhoseSmallerSideIsAtLeast600Dp() {
        assertEquals(Rules.PHONE, Rules.deviceType(1080, 2400, 3f))
        assertEquals(Rules.TABLET, Rules.deviceType(1600, 2560, 2f))
        assertEquals("turned sideways too", Rules.TABLET, Rules.deviceType(2560, 1600, 2f))
        assertEquals(Rules.PHONE, Rules.deviceType(1198, 2000, 2f))
        assertEquals(Rules.TABLET, Rules.deviceType(1200, 2000, 2f))
    }

    @Test
    fun aDeviceConditionPicksPhonesOrTablets() {
        val tablets = org.json.JSONObject().put("conditions", org.json.JSONArray().put(obj("type" to "device", "values" to org.json.JSONArray().put("tablet"))))
        assertTrue(Rules.conditions(tablets, "1.0", "en", "en", Rules.TABLET))
        assertFalse(Rules.conditions(tablets, "1.0", "en", "en", Rules.PHONE))
        assertFalse("a phone unless told", Rules.conditions(tablets, "1.0", "en", "en"))
        tablets.getJSONArray("conditions").getJSONObject(0).put("negate", true)
        assertTrue(Rules.conditions(tablets, "1.0", "en", "en", Rules.PHONE))
    }
}
