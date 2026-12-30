package com.clikgate.messages.richpush

import com.clikgate.messages.richpush.internal.Push
import com.clikgate.messages.richpush.testkit.Designs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** Reading a push's data: everything in it could have been written by anyone who can send to the app. */
@RunWith(RobolectricTestRunner::class)
internal class PushTest {
    private val now = Designs.NOW

    private fun read(data: Map<String, String>) = Push.read(data, now)

    @Test
    fun aDesignPushIsRead() {
        val p = read(Designs.push("cg_a" to "b", "cg_l" to "https://payease.example/pay", "cg_e" to "1797100000", "cg_ch" to "offers")) as Push.Draw
        assertEquals(Designs.DELIVERY, p.delivery)
        assertEquals(Designs.GROUP, p.group)
        assertEquals(Designs.ID, p.designId)
        assertEquals(3, p.version)
        assertEquals("b", p.variant)
        assertEquals("Your reward is ready", p.fallbackTitle)
        assertEquals("Open the app to claim it", p.fallbackText)
        assertEquals("https://payease.example/pay", p.fallbackLink)
        assertEquals(1_797_100_000_000L, p.expiresMs)
        assertEquals("offers", p.channel)
    }

    @Test
    fun onlyItsOwnPushesAreTaken() {
        assertTrue(Push.isOurs(mapOf("cg_t" to "rp")))
        assertTrue(Push.isOurs(mapOf("cg_t" to "rpc")))
        assertFalse(Push.isOurs(mapOf("cg_t" to "fp")))
        assertFalse(Push.isOurs(mapOf("title" to "hello")))
        assertFalse(Push.isOurs(null))
        assertFalse(ClikgateRichPush.isRichPush(mapOf("cg_t" to "fp")))
    }

    @Test
    fun aPushWithoutItsPlainTitleIsNeverOne() {
        assertNull(read(Designs.push() - "cg_ft"))
        assertNull(read(Designs.push("cg_ft" to "   ")))
    }

    @Test
    fun idsOfTheWrongShapeAreRefusedNotCut() {
        assertNull(read(Designs.push("cg_m" to "iam_short")))
        assertNull(read(Designs.push("cg_m" to "msg_01JE0000000000000000000007")))
        assertNull(read(Designs.push("cg_v" to "0")))
        assertNull(read(Designs.push("cg_v" to "three")))
        assertNull(read(Designs.push("cg_a" to "z")))
        // Without a group, the delivery names the notification; without either, there is nothing to name it by
        assertEquals(Designs.DELIVERY, read(Designs.push() - "cg_g")!!.group)
        assertNull(read(Designs.push() - "cg_g" - "cg_d"))
    }

    @Test
    fun theWordsOfThePlainVersionAreKeptToTheirLimits() {
        val p = read(Designs.push("cg_ft" to "x".repeat(100), "cg_fb" to "y".repeat(400))) as Push.Draw
        assertEquals(65, p.fallbackTitle.length)
        assertEquals(240, p.fallbackText.length)
    }

    @Test
    fun valuesAreTakenOnlyInTheirOwnShape() {
        val ends = now / 1000 + 3_600
        val p = read(Designs.push("cg_x" to """{"ends_at":$ends,"progress":40,"reward_amount":"₦5,000","campaign_name":"December","unknown":"x"}""")) as Push.Draw
        assertEquals(ends, p.endsAt)
        assertEquals(40, p.progress)
        assertEquals("₦5,000", p.values["reward_amount"])
        assertEquals("December", p.values["campaign_name"])
        assertFalse(p.values.containsKey("unknown"))
    }

    @Test
    fun numbersOutsideTheirLimitsAreLeftOut() {
        val far = now / 1000 + 400L * 86_400
        val past = now / 1000 - 2L * 86_400
        for (x in listOf("""{"ends_at":$far}""", """{"ends_at":$past}""", """{"ends_at":"${now / 1000}"}""", """{"progress":101}""", """{"progress":-1}""", """{"progress":40.5}""")) {
            val p = read(Designs.push("cg_x" to x)) as Push.Draw
            assertNull(x, p.endsAt)
            assertNull(x, p.progress)
        }
    }

    @Test
    fun aTextValueOfTheWrongShapeIsLeftOut() {
        val p = read(Designs.push("cg_x" to """{"reward_amount":"call 08012345678 now https://x.example","first_name_of_referrer":"Ada"}""")) as Push.Draw
        assertFalse(p.values.containsKey("reward_amount"))
        assertEquals("Ada", p.values["first_name_of_referrer"])
    }

    @Test
    fun valuesOverTheirSizeAreAllLeftOut() {
        val p = read(Designs.push("cg_x" to """{"progress":40,"campaign_name":"${"a".repeat(600)}"}""")) as Push.Draw
        assertNull(p.progress)
        assertTrue(p.values.isEmpty())
    }

    @Test
    fun valuesThatArentJsonAreIgnoredAndThePushStillShows() {
        val p = read(Designs.push("cg_x" to "{not json")) as Push.Draw
        assertTrue(p.values.isEmpty())
    }

    @Test
    fun aCleanUpIsRead() {
        val base = mapOf("cg_t" to "rpc", "cg_g" to Designs.GROUP, "cg_m" to Designs.ID, "cg_v" to "3")
        assertTrue((read(base + ("cg_c" to "done")) as Push.CleanUp).done)
        assertFalse((read(base + ("cg_c" to "dismiss")) as Push.CleanUp).done)
        assertNull(read(base + ("cg_c" to "explode")))
        assertNull(read(base))
    }
}
