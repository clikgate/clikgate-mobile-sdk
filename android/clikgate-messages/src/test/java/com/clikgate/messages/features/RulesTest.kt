package com.clikgate.messages.features

import com.clikgate.messages.internal.manifest.Entry
import com.clikgate.messages.internal.manifest.Languages
import com.clikgate.messages.internal.manifest.Ledger
import com.clikgate.messages.internal.manifest.Manifest
import com.clikgate.messages.internal.manifest.Rules
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.obj
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** The rules the phone applies itself: schedules, phone conditions, limits, languages. */
@RunWith(RobolectricTestRunner::class)
internal class RulesTest {
    private val monday9 = 1_764_579_600_000L // 2025-12-01T09:00:00Z, a Monday

    @Test
    fun schedulesKeepToTheirDatesDaysAndHoursInTheirTimeZone() {
        assertTrue(Rules.scheduled(JSONObject(), monday9))
        assertFalse(Rules.scheduled(obj("starts_at" to "2025-12-02T00:00:00Z"), monday9))
        assertFalse(Rules.scheduled(obj("ends_at" to "2025-12-01T09:00:00Z"), monday9))
        assertTrue(Rules.scheduled(obj("days_of_week" to arr(1), "timezone" to "UTC"), monday9))
        assertFalse(Rules.scheduled(obj("days_of_week" to arr(6, 7), "timezone" to "UTC"), monday9))
        assertTrue(Rules.scheduled(obj("hours_from" to 8, "hours_to" to 10, "timezone" to "UTC"), monday9))
        assertFalse(Rules.scheduled(obj("hours_from" to 8, "hours_to" to 10, "timezone" to "Africa/Lagos"), monday9 + 3_600_000))
        // Hours across midnight
        assertTrue(Rules.scheduled(obj("hours_from" to 22, "hours_to" to 10, "timezone" to "UTC"), monday9))
    }

    @Test
    fun phoneConditionsCheckTheAppVersionAndLanguages() {
        val c = obj("match" to "all", "conditions" to arr(obj("type" to "app_version", "op" to "gte", "value" to "3.4"), obj("type" to "app_language", "values" to arr("yo"))))
        assertTrue(Rules.conditions(c, "3.4.0", "yo-NG", "en"))
        assertFalse(Rules.conditions(c, "3.3.9", "yo", "en"))
        assertFalse(Rules.conditions(c, "3.5", "en", "yo"))
        val any = obj("match" to "any", "conditions" to arr(obj("type" to "phone_language", "values" to arr("ha")), obj("type" to "app_language", "values" to arr("fr"), "negate" to true)))
        assertTrue(Rules.conditions(any, null, "en", "en"))
        assertFalse(Rules.conditions(any, null, "fr", "en"))
        assertEquals(0, Rules.compareVersions("3.4", "3.4.0"))
        assertTrue(Rules.languageIn("yo-NG", listOf("yo")))
        assertFalse(Rules.languageIn("en", listOf("en-NG")))
    }

    @Test
    fun theLanguageShownFollowsExactThenBaseThenTheMessagesThenTheOrganisationsDefault() {
        val keys = listOf("en", "fr", "yo")
        assertEquals("yo" to false, Languages.choose("yo-NG", keys, "en", "en", false, false))
        assertEquals("fr" to false, Languages.choose("fr", keys, "en", "en", false, false))
        assertEquals("en" to true, Languages.choose("ha", keys, "en", "fr", false, false))
        assertEquals("fr" to true, Languages.choose("ha", keys, null, "fr", false, false))
        assertNull("don't show if not translated", Languages.choose("ha", keys, "en", "en", true, false))
        assertNull("Pidgin never falls back to English by itself", Languages.choose("pcm", keys, "en", "en", false, false))
        assertEquals("en" to true, Languages.choose("pcm", keys, "en", "en", false, true))
        assertEquals("fr" to true, Languages.choose("pcm", keys, "en", "fr", false, false))
        assertEquals("en-NG", Languages.normalize("en_ng"))
        assertEquals("zh-Hant-TW", Languages.normalize("zh-hant-tw"))
        assertNull(Languages.normalize("english!"))
        assertTrue(Languages.rtl("ar-EG"))
        assertFalse(Languages.rtl("ha"))
    }

    @Test
    fun placeholdersTakeTheirValueThenTheFallbackThenNothing() {
        val text = "{first_name_of_referrer} invited you to {campaign_name} {not_a_placeholder}"
        assertEquals("Ada invited you to Black Friday {not_a_placeholder}", Languages.fill(text, mapOf("first_name_of_referrer" to "Ada", "campaign_name" to "Black Friday"), null))
        assertEquals("A friend invited you to  {not_a_placeholder}", Languages.fill(text, emptyMap(), obj("first_name_of_referrer" to "A friend")))
        // A placeholder is exactly {name}: a brace before it is only a brace, and nothing near a name is one
        val friday = mapOf("campaign_name" to "Black Friday")
        assertEquals("{unknown Black Friday", Languages.fill("{unknown {campaign_name}", friday, null))
        assertEquals("{{Black Friday}}", Languages.fill("{{{campaign_name}}}", friday, null))
        assertEquals("{campaign_name", Languages.fill("{campaign_name", friday, null))
        assertEquals("{ campaign_name} {Campaign_Name} {campaign_names} {}", Languages.fill("{ campaign_name} {Campaign_Name} {campaign_names} {}", friday, null))
        // One pass: what was put in is never looked at for placeholders again
        assertEquals(
            "{campaign_name} from {first_name_of_referrer}",
            Languages.fill("{first_name_of_referrer} from {campaign_name}", mapOf("first_name_of_referrer" to "{campaign_name}", "campaign_name" to "{first_name_of_referrer}"), null),
        )
        // What isn't signed is a piece of its own in a text: between a first strong isolate and its end
        assertEquals("\u2068Ada\u2069", Languages.piece("Ada"))
    }

    private fun entry(id: String, vararg extra: Pair<String, Any?>): Entry {
        val o = obj("id" to id, "limits" to JSONObject(), *extra)
        return Entry(o, o, MessageRef(id, 1), MessageFormat.DIALOG)
    }

    @Test
    fun limitsCountEveryMessageOverARolling24HoursAnd7DaysAndOnePopUpASession() {
        val m = Manifest(obj("active" to true, "settings" to obj("limits" to obj("per_day" to 1, "per_week" to 3, "overlays_per_session" to 1))))
        val ledger = Ledger(null)
        val a = entry("iam_a")
        val now = 10 * Ledger.DAY_MS
        assertNull(ledger.blocked(a, m, now, overlay = false))
        ledger.view("iam_b", now - 1000)
        assertEquals("daily limit reached", ledger.blocked(a, m, now, overlay = false))
        assertNull("a day later", ledger.blocked(a, m, now + Ledger.DAY_MS, overlay = false))
        ledger.view("iam_c", now - 2 * Ledger.DAY_MS)
        ledger.view("iam_d", now - 3 * Ledger.DAY_MS)
        assertEquals("weekly limit reached", ledger.blocked(a, m, now + Ledger.DAY_MS, overlay = false))
        assertNull("eight days on", ledger.blocked(a, m, now + 8 * Ledger.DAY_MS, overlay = false))
        ledger.overlays = 1
        assertEquals("session limit reached", ledger.blocked(a, m, now + 8 * Ledger.DAY_MS, overlay = true))
        // A message's own caps
        val capped = entry("iam_e", "limits" to obj("max_per_person" to 1, "stop_after_tap" to true, "per_day" to 9, "per_week" to 9))
        ledger.view("iam_e", now)
        assertEquals("limit reached", ledger.blocked(capped, m, now, overlay = false))
        // "Reset limits for this device"
        assertTrue(ledger.reset(now + 1))
        assertNull(ledger.blocked(capped, m, now + 2, overlay = false))
        ledger.tap("iam_e")
        assertEquals("tapped before", ledger.blocked(capped, m, now + 2, overlay = false))
        // Kept on the phone
        val again = Ledger(ledger.json())
        assertEquals("tapped before", again.blocked(capped, m, now + 2, overlay = false))
        assertTrue(again.takeGoal("iam_g", 5))
        assertFalse(again.takeGoal("iam_g", 5))
    }

    @Test
    fun aScheduleWithDaysOrHoursCanChangeItsAnswerAtTheNextHourOfItsOwnTimeZone() {
        fun at(text: String) = java.time.Instant.parse(text).toEpochMilli()
        // 16:30 in Lagos (UTC+1): the allowed hours can end at 17:00 there
        val lagos = obj("hours_from" to 9, "hours_to" to 17, "timezone" to "Africa/Lagos")
        assertEquals(at("2026-03-02T16:00:00Z"), Rules.nextHour(lagos, at("2026-03-02T15:30:00Z")))
        assertTrue(Rules.scheduled(lagos, at("2026-03-02T15:59:59Z")))
        assertFalse(Rules.scheduled(lagos, at("2026-03-02T16:00:00Z")))
        // A zone that is half an hour off: its hours, and its midnight, fall on the half hour elsewhere
        val kolkata = obj("days_of_week" to arr(1), "timezone" to "Asia/Kolkata")
        assertEquals(at("2026-03-02T18:30:00Z"), Rules.nextHour(kolkata, at("2026-03-02T18:10:00Z")))
        assertTrue("Monday there until midnight there", Rules.scheduled(kolkata, at("2026-03-02T18:29:59Z")))
        assertFalse(Rules.scheduled(kolkata, at("2026-03-02T18:30:00Z")))
        // Only a start and an end: nothing changes on the hour
        assertEquals(0L, Rules.nextHour(obj("starts_at" to "2026-03-01T00:00:00Z", "ends_at" to "2026-04-01T00:00:00Z"), at("2026-03-02T18:10:00Z")))
        assertEquals(0L, Rules.nextHour(obj(), at("2026-03-02T18:10:00Z")))
        assertEquals(0L, Rules.nextHour(obj("hours_from" to JSONObject.NULL, "hours_to" to JSONObject.NULL, "days_of_week" to arr()), 0L))
    }

    @Test
    fun limitsNeverGoAboveTheMostAnOrganisationCanSet() {
        val m = Manifest(obj("active" to true, "settings" to obj("limits" to obj("per_day" to 9999, "per_week" to 9999, "overlays_per_session" to 9999))))
        assertEquals(Manifest.MAX_PER_DAY, m.perDay)
        assertEquals(Manifest.MAX_PER_WEEK, m.perWeek)
        assertEquals(Manifest.MAX_PER_SESSION, m.perSession)
        // A message's own limits are held to the same ceilings
        val ledger = Ledger(null)
        val now = 10 * Ledger.DAY_MS
        val greedy = entry("iam_g", "limits" to obj("per_day" to 9999, "per_week" to 9999))
        repeat(Manifest.MAX_PER_DAY) { ledger.view("iam_$it", now - 1000 - it) }
        assertEquals("daily limit reached", ledger.blocked(greedy, m, now, overlay = false))
    }

    @Test
    fun aMessageThatAsksForTypedTextNeverCoversAScreenNamedWithABuiltInQuietWord() {
        val typed = entry("iam_t", "content" to obj("blocks" to arr(obj("type" to "question", "questions" to arr(obj("id" to "q1", "kind" to "short_text"))))))
        val choice = entry("iam_c", "content" to obj("blocks" to arr(obj("type" to "question", "questions" to arr(obj("id" to "q1", "kind" to "single_choice"))))))
        assertTrue(Manifest.typedOnQuiet(typed, "LoginScreen"))
        assertTrue(Manifest.typedOnQuiet(typed, "payment_review"))
        assertFalse(Manifest.typedOnQuiet(typed, "home"))
        assertFalse(Manifest.typedOnQuiet(typed, null))
        assertFalse(Manifest.typedOnQuiet(choice, "LoginScreen"))
        // Text a message shows can't pass for a question's kind: quotes inside a string are escaped
        val quoted = entry("iam_q", "translations" to obj("en" to obj("t1" to "\"kind\":\"short_text\"")))
        assertFalse(Manifest.typedOnQuiet(quoted, "LoginScreen"))
    }

    @Test
    fun quietScreensAreTheListedOnesAndAnyNamedWithAQuietWord() {
        val m = Manifest(obj("active" to true, "settings" to obj("quiet" to obj("screens" to arr("checkout"), "words" to arr("login", "pin")))))
        assertTrue(m.quiet("checkout"))
        assertTrue(m.quiet("PinEntry"))
        assertFalse(m.quiet("home"))
        assertTrue("the default words", Manifest(obj("active" to true)).quiet("payment_review"))
        // Words the manifest lists are added to the built-in ones and never take their place: nobody signed them
        assertTrue(m.quiet("payment_review"))
        assertTrue(m.quiet("OtpScreen"))
        assertTrue(Manifest(obj("active" to true, "settings" to obj("quiet" to obj("words" to arr())))).quiet("PasswordReset"))
    }

    @Test
    fun aMessagesOwnLimitOnlyNarrowsTheOrganisations() {
        val m = Manifest(obj("active" to true, "settings" to obj("limits" to obj("per_day" to 2, "per_week" to 3))))
        val now = 10 * Ledger.DAY_MS
        val ledger = Ledger(null)
        val wide = entry("iam_w", "limits" to obj("per_day" to 9, "per_week" to 9))
        val narrow = entry("iam_n", "limits" to obj("per_day" to 1, "per_week" to 2))
        val none = entry("iam_z", "limits" to obj("per_day" to 0, "per_week" to -1))
        ledger.view("iam_a", now - 1000)
        assertEquals("daily limit reached", ledger.blocked(narrow, m, now, overlay = false))
        assertNull(ledger.blocked(wide, m, now, overlay = false))
        assertNull("no limit of its own: the organisation's", ledger.blocked(none, m, now, overlay = false))
        ledger.view("iam_b", now - 500)
        assertEquals("a wider limit of its own is not used", "daily limit reached", ledger.blocked(wide, m, now, overlay = false))
        assertEquals("daily limit reached", ledger.blocked(none, m, now, overlay = false))
        ledger.view("iam_c", now - 2 * Ledger.DAY_MS)
        assertEquals("weekly limit reached", ledger.blocked(wide, m, now + Ledger.DAY_MS, overlay = false))
        assertEquals("weekly limit reached", ledger.blocked(none, m, now + Ledger.DAY_MS, overlay = false))
    }

    @Test
    fun aPhoneThatOnceTookInSignedSettingsNeverTrustsUnsignedOnesAgain() {
        val unsigned = obj(
            "limits" to obj("per_day" to 50, "per_week" to 200, "overlays_per_session" to 5),
            "quiet" to obj("screens" to arr("home"), "words" to arr("promo")),
            "action_policy" to obj("allowed_web_domains" to arr("payease.com", "evil.example")),
        )
        fun web(m: Manifest) = com.clikgate.messages.internal.gate.ActionPolicy.read(m.policy, emptyMap(), null) { false }.webDomains
        val m = Manifest(obj("active" to true, "settings" to unsigned))
        assertEquals(listOf(50, 200, 5), listOf(m.perDay, m.perWeek, m.perSession))
        // Signed settings in force: used whole, and only they can turn the built-in quiet words off
        val signed = obj(
            "not_after" to 1_798_675_260L,
            "settings" to obj(
                "limits" to obj("per_day" to 2, "per_week" to 5, "overlays_per_session" to 1),
                "quiet" to obj("defaults" to false, "screens" to arr("checkout"), "words" to arr("cvv")),
                "web_domains" to arr("payease.com", "help.payease.com"),
            ),
        )
        m.rule(signed, signed.getJSONObject("settings"))
        assertEquals(listOf(2, 5, 1), listOf(m.perDay, m.perWeek, m.perSession))
        assertEquals(1_798_675_260_000L, m.until)
        assertTrue(m.quiet("checkout"))
        assertTrue(m.quiet("CvvEntry"))
        assertFalse("the unsigned screens and words don't count", m.quiet("home") || m.quiet("PromoPage"))
        assertFalse("the built-in words are off, by the organisation's signed choice", m.quiet("LoginScreen"))
        assertEquals(setOf("payease.com", "help.payease.com"), web(m))
        // They ended, or their key was revoked: the lowest limits, the built-in words on, web domains only narrowed
        m.rule(null, signed.getJSONObject("settings"))
        assertEquals(listOf(1, 3, 1), listOf(m.perDay, m.perWeek, m.perSession))
        assertEquals(0L, m.until)
        assertTrue(m.quiet("LoginScreen") && m.quiet("home") && m.quiet("PromoPage"))
        assertFalse(m.quiet("checkout"))
        assertEquals(setOf("payease.com"), web(m))
        // An unsigned policy that isn't what it should be allows no web page there either
        val broken = Manifest(obj("active" to true, "settings" to obj("action_policy" to "all")))
        broken.rule(null, signed.getJSONObject("settings"))
        assertEquals(emptySet<String>(), web(broken))
        // And with no unsigned list, the signed list held last
        val bare = Manifest(obj("active" to true))
        bare.rule(null, signed.getJSONObject("settings"))
        assertEquals(setOf("payease.com", "help.payease.com"), web(bare))
        // A phone that holds no settings any more, only the version it once took in: the unsigned list as it is
        m.rule(null, JSONObject())
        assertEquals(listOf(1, 3, 1), listOf(m.perDay, m.perWeek, m.perSession))
        assertEquals(setOf("payease.com", "evil.example"), web(m))
    }
}
