package com.clikgate.messages.gate

import com.clikgate.messages.internal.gate.ActionGate
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.gate.Address
import com.clikgate.messages.internal.gate.LinkTarget
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.testkit.Layouts.obj
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** The action safety check on the phone: only allowed schemes and domains, whatever the manifest says. */
@RunWith(RobolectricTestRunner::class)
internal class ActionGateTest {
    private val link = "lnk_01ARZ3NDEKTSV4RRFFQ69G5FAV"

    /** This app handles payease:// links and https links on go.payease.example, and nothing else. */
    private val owns = { uri: String -> uri.startsWith("payease://") || uri.startsWith("https://go.payease.example/") }

    private val policy = ActionPolicy(
        customKeys = setOf("open_kyc"),
        links = mapOf(
            link to LinkTarget("/products/42", mapOf("ref" to "summer"), "https://shop.payease.example/p/42", true),
        ),
        ownsUri = owns,
    )

    private fun refused(action: Any?, policy: ActionPolicy = this.policy): SkipReason = try {
        ActionGate.check(action, policy)
        fail("accepted: $action")
        throw IllegalStateException()
    } catch (e: Refused) {
        e.reason
    }

    private fun web(url: String, vararg extra: Pair<String, Any?>) = obj("type" to "web", "url" to url, *extra)
    private fun deep(path: String, vararg extra: Pair<String, Any?>) = obj("type" to "deep_link", "path" to path, *extra)

    @Test
    fun theSevenAllowedActions() {
        val path = ActionGate.check(deep("/wallet/fund?amount=5000"), policy)
        assertEquals(SafeAction.Kind.APP_PATH, path.kind)
        assertEquals("/wallet/fund?amount=5000", path.resolved(emptyMap()))

        val appLink = ActionGate.check(deep("payease://wallet/fund"), policy)
        assertEquals(SafeAction.Kind.APP_LINK, appLink.kind)
        assertEquals(SafeAction.Kind.APP_LINK, ActionGate.check(deep("https://go.payease.example/offers"), policy).kind)

        val clikgateLink = ActionGate.check(obj("type" to "clikgate_link", "link_id" to link), policy)
        assertEquals(SafeAction.Kind.APP_PATH, clikgateLink.kind)
        assertEquals("/products/42", clikgateLink.target)
        assertEquals(mapOf("ref" to "summer"), clikgateLink.data)
        assertEquals(link, clikgateLink.linkId)
        assertEquals("its web address is what an older app version opens", SafeAction.Kind.WEB, clikgateLink.fallback!!.kind)

        val page = ActionGate.check(web("https://payease.example/help?x=1", "open_in" to "browser"), policy)
        assertEquals(SafeAction.Kind.WEB, page.kind)
        assertFalse(page.inApp)
        assertTrue(ActionGate.check(web("https://payease.example/help"), policy).inApp)

        assertEquals(SafeAction.Kind.MESSAGE, ActionGate.check(obj("type" to "message", "message_id" to "iam_01ARZ3NDEKTSV4RRFFQ69G5FAV"), policy).kind)
        assertEquals(SafeAction.Kind.REFERRAL_INVITE, ActionGate.check(obj("type" to "referral_invite"), policy).kind)
        assertEquals("rpg_01ARZ3NDEKTSV4RRFFQ69G5FAV", ActionGate.check(obj("type" to "referral_invite", "program_id" to "rpg_01ARZ3NDEKTSV4RRFFQ69G5FAV"), policy).target)
        val custom = ActionGate.check(obj("type" to "custom", "key" to "open_kyc", "values" to obj("step" to 2, "source" to "banner")), policy)
        assertEquals(mapOf("step" to "2", "source" to "banner"), custom.data)
        assertEquals(SafeAction.Kind.CLOSE, ActionGate.check(obj("type" to "close"), policy).kind)
    }

    @Test
    fun unsafeSchemesAreRefusedHoweverTheyAreSpelled() {
        val addresses = listOf(
            "javascript:alert(1)", "JavaScript:alert(1)", "javascript://example.com/%0aalert(1)", "data:text/html,<script>alert(1)</script>",
            "file:///data/data/com.app/shared_prefs/secrets.xml", "content://com.app.provider/secret", "intent://x#Intent;scheme=http;end",
            "http://payease.example/", "ftp://payease.example/x", "vbscript:x", "about:blank", "blob:https://x.example/1",
            "tel:+2348000000000", "sms:+2348000000000", "mailto:a@b.example", "market://details?id=x", "android-app://com.other/x",
            "otherapp://steal", "whatsapp://send?text=x", "ws://payease.example", "//payease.example/x", "payease.example/x", "",
            " https://payease.example", "https://payease.example/a b", "https://payease.example/\n", "https://payease.example/\\x",
        )
        for (a in addresses) {
            assertEquals("web: $a", SkipReason.ACTION_UNSAFE, refused(web(a)))
            assertEquals("deep link: $a", SkipReason.ACTION_UNSAFE, refused(deep(a)))
            assertEquals("fallback: $a", SkipReason.ACTION_UNSAFE, refused(deep("/home", "fallback" to obj("url" to a))))
        }
    }

    @Test
    fun rawIpAddressesAndNonDomainsAreRefusedInEverySpelling() {
        val hosts = listOf(
            "127.0.0.1", "10.0.2.2", "192.168.1.1:8443", "8.8.8.8", "2130706433", "0x7f000001", "0x7f.0x0.0x0.0x1", "0177.0.0.1",
            "127.1", "[::1]", "[2001:db8::1]", "[::ffff:127.0.0.1]", "localhost", "intranet", "payease", "1.2.3.4.5", "example.1",
            "-bad.example", "bad-.example", "a..example", ".example", "exa_mple.com", "xn--", "a".repeat(64) + ".example",
        )
        for (h in hosts) {
            assertEquals(h, SkipReason.ACTION_UNSAFE, refused(web("https://$h/path")))
            assertEquals(h, SkipReason.ACTION_UNSAFE, refused(deep("https://$h/path"), ActionPolicy(ownsUri = { true })))
        }
        assertFalse(Address.isDomain("0x7f.0x0.0x0.0x1"))
        assertTrue(Address.isDomain("payease.example"))
        assertTrue(Address.isDomain("xn--bcher-kva.example"))
    }

    @Test
    fun anAddressCanNeverHideItsRealHost() {
        for (a in listOf(
            "https://payease.example@evil.example/", "https://payease.example:pw@evil.example/", "https://evil.example\\@payease.example/",
            "https://payease.example%40evil.example/", "https://payease.example%2f@evil.example/", "https://payease.example:99999/",
            "https://payease.example:/", "https://payease.example:80a/", "https://пример.example/", "https://payease.example\u0000.evil.example/",
            "https://payease.example\t/", "https://payease.example/%zz", "https://payease.example/%4",
        )) {
            assertEquals(a, SkipReason.ACTION_UNSAFE, refused(web(a)))
        }
        // A trailing dot and upper case are the same host
        assertNotNull(ActionGate.check(web("https://PayEase.Example./help"), policy))
        assertEquals("payease.example", Address.parse("https://PayEase.Example./help")!!.host)
    }

    @Test
    fun onlyThisAppsOwnSchemesAndLinkDomainsOpenInTheApp() {
        // Another app's scheme, or a domain this app doesn't handle: never opened
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("otherbank://transfer?to=me")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("https://evil.example/phish")))
        // With the server's lists, the list decides first
        val listed = ActionPolicy(appSchemes = setOf("payease"), linkHosts = setOf("go.payease.example"), ownsUri = owns)
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("payease2://x"), listed))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("https://go.payease.example.evil.example/x"), listed))
        assertNotNull(ActionGate.check(deep("https://go.payease.example/x"), listed))
        // The server vouches for the link but this app version doesn't handle it: not unsafe, just not there
        val older = ActionPolicy(appSchemes = setOf("payease"), linkHosts = setOf("go.payease.example"), ownsUri = { false })
        assertEquals(SkipReason.ACTION_UNAVAILABLE, refused(deep("payease://new/screen"), older))
        // ...and with a fallback, the fallback is what opens
        val fallback = ActionGate.check(deep("payease://new/screen", "fallback" to obj("path" to "/home")), older)
        assertEquals(SafeAction.Kind.APP_PATH, fallback.kind)
        assertEquals("/home", fallback.target)
    }

    @Test
    fun webButtonsRespectTheAllowedDomains() {
        val limited = ActionPolicy(webDomains = setOf("payease.example"), links = policy.links, ownsUri = owns)
        assertNotNull(ActionGate.check(web("https://payease.example/a"), limited))
        assertNotNull(ActionGate.check(web("https://help.payease.example/a"), limited))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(web("https://notpayease.example/a"), limited))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(web("https://payease.example.evil.example/a"), limited))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("/home", "fallback" to obj("url" to "https://other.example/")), limited))
        // The organisation's own Clikgate link keeps its web address
        assertNotNull(ActionGate.check(obj("type" to "clikgate_link", "link_id" to link), limited).fallback)
    }

    @Test
    fun clikgateLinksOpenOnlyAsWhatTheManifestResolvedThemTo() {
        fun withLink(target: LinkTarget?) = ActionPolicy(links = if (target == null) emptyMap() else mapOf(link to target), ownsUri = owns)
        val action = obj("type" to "clikgate_link", "link_id" to link)
        assertEquals(SkipReason.ACTION_UNAVAILABLE, refused(action, withLink(null)))
        assertEquals(SkipReason.ACTION_UNAVAILABLE, refused(action, withLink(LinkTarget("/x", emptyMap(), null, false))))
        assertEquals(SkipReason.ACTION_UNAVAILABLE, refused(action, withLink(LinkTarget(null, emptyMap(), null, true))))
        // A link whose address isn't https never opens as a web page
        assertEquals(SkipReason.ACTION_UNAVAILABLE, refused(action, withLink(LinkTarget(null, emptyMap(), "http://shop.example/", true))))
        assertNull(ActionGate.check(action, withLink(LinkTarget("/x", emptyMap(), "javascript:alert(1)", true))).fallback)
        assertEquals(SkipReason.ACTION_UNSAFE, refused(action, withLink(LinkTarget("//evil.example/x", emptyMap(), null, true))))
        assertEquals(SafeAction.Kind.WEB, ActionGate.check(action, withLink(LinkTarget(null, emptyMap(), "https://shop.example/p", true))).kind)
        assertEquals(SkipReason.ACTION_UNSAFE, refused(obj("type" to "clikgate_link", "link_id" to "../../etc")))
    }

    @Test
    fun nothingButTheKnownFieldsOfTheKnownTypes() {
        assertEquals(SkipReason.ACTION_UNSAFE, refused(null))
        assertEquals(SkipReason.ACTION_UNSAFE, refused("close"))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(JSONObject()))
        assertEquals(SkipReason.UNKNOWN_ACTION, refused(obj("type" to "open_app", "package" to "com.other")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(obj("type" to "close", "url" to "https://x.example")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(obj("type" to "web", "url" to "https://x.example", "headers" to obj("a" to "b"))))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(obj("type" to "web", "url" to 5)))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(web("https://x.example", "open_in" to "webview")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(web("https://x.example", "add_utm" to "yes")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("/home", "fallback" to obj("path" to "/a", "url" to "https://x.example"))))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("/home", "fallback" to "https://x.example")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("/" + "a".repeat(2001))))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("/pa th")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(obj("type" to "message", "message_id" to "iam_short")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(obj("type" to "referral_invite", "program_id" to "x")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(obj("type" to "custom", "key" to "Open KYC")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(obj("type" to "custom", "key" to "open_kyc", "values" to obj("a" to obj("nested" to 1)))))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(obj("type" to "custom", "key" to "open_kyc", "values" to obj("a" to "x".repeat(201)))))
        // An action the app didn't register in this version isn't there (not unsafe)
        assertEquals(SkipReason.ACTION_UNAVAILABLE, refused(obj("type" to "custom", "key" to "open_loans")))
        assertEquals(SkipReason.ACTION_UNAVAILABLE, refused(obj("type" to "custom", "key" to "open_kyc"), ActionPolicy()))
    }

    @Test
    fun thePolicyComesFromTheManifestAndAnythingOddAllowsNothing() {
        fun read(settings: String?) = ActionPolicy.read(settings?.let { JSONObject(it) }, policy.links, policy.customKeys, owns)
        val go = deep("https://go.payease.example/offers")
        val shop = web("https://shop.payease.example/p/1")
        val elsewhere = web("https://example.org/page")

        // What the server sends: the organisation's link domains, and "only these websites" (or null for any)
        val listed = read("""{"action_policy":{"link_hosts":["go.payease.example"],"allowed_web_domains":["payease.example"]}}""")
        assertEquals(setOf("go.payease.example"), listed.linkHosts)
        assertEquals(setOf("payease.example"), listed.webDomains)
        assertEquals(SafeAction.Kind.APP_LINK, ActionGate.check(go, listed).kind)
        assertEquals(SafeAction.Kind.WEB, ActionGate.check(shop, listed).kind)
        assertEquals(SkipReason.ACTION_UNSAFE, refused(elsewhere, listed))
        assertEquals("an action the app registered still works", SafeAction.Kind.CUSTOM, ActionGate.check(obj("type" to "custom", "key" to "open_kyc"), listed).kind)
        assertEquals(SafeAction.Kind.APP_PATH, ActionGate.check(obj("type" to "clikgate_link", "link_id" to link), listed).kind)

        val anyWebsite = read("""{"action_policy":{"link_hosts":["GO.Payease.Example."],"allowed_web_domains":null}}""")
        assertEquals(setOf("go.payease.example"), anyWebsite.linkHosts)
        assertNull(anyWebsite.webDomains)
        assertEquals(SafeAction.Kind.WEB, ActionGate.check(elsewhere, anyWebsite).kind)
        // A link domain that isn't the organisation's is refused even though this app would handle it
        assertEquals(SkipReason.ACTION_UNSAFE, refused(go, read("""{"action_policy":{"link_hosts":["other.example"],"allowed_web_domains":null}}""")))
        // The list vouches for the domain; when this app version doesn't handle the link, it is only unavailable
        val vouched = read("""{"action_policy":{"link_hosts":["links.payease.example"],"allowed_web_domains":null}}""")
        assertEquals(SkipReason.ACTION_UNAVAILABLE, refused(deep("https://links.payease.example/x"), vouched))

        // An older server sends no policy: the phone's own checks alone
        for (none in listOf(null, "{}", """{"action_policy":null}""")) {
            val p = read(none)
            assertNull(p.linkHosts)
            assertNull(p.webDomains)
            assertEquals(SafeAction.Kind.APP_LINK, ActionGate.check(go, p).kind)
            assertEquals(SafeAction.Kind.WEB, ActionGate.check(elsewhere, p).kind)
        }

        // A policy that isn't what it should be allows nothing, and what isn't a domain name is dropped
        for (odd in listOf(
            """{"action_policy":"all"}""", """{"action_policy":[]}""",
            """{"action_policy":{"link_hosts":"go.payease.example","allowed_web_domains":"*"}}""",
            """{"action_policy":{"link_hosts":[1,"localhost","10.0.0.1","*","exa mple.com","xn--bcher-kva.example/x"],"allowed_web_domains":[null,{}]}}""",
        )) {
            val p = read(odd)
            assertEquals(odd, emptySet<String>(), p.linkHosts)
            assertEquals(odd, emptySet<String>(), p.webDomains)
            assertEquals(SkipReason.ACTION_UNSAFE, refused(go, p))
            assertEquals(SkipReason.ACTION_UNSAFE, refused(shop, p))
        }
        // A missing "allowed_web_domains" means the same as null; a punycode host is a domain like any other
        val puny = read("""{"action_policy":{"link_hosts":["xn--bcher-kva.example"]}}""")
        assertEquals(setOf("xn--bcher-kva.example"), puny.linkHosts)
        assertNull(puny.webDomains)
    }

    @Test
    fun anActionTypeThisSdkDoesNotKnowIsUnknownNotUnsafe() {
        // A newer server may add a kind of action: the message isn't shown, and the report says why
        assertEquals(SkipReason.UNKNOWN_ACTION, refused(obj("type" to "open_wallet")))
        assertEquals(SkipReason.UNKNOWN_ACTION, refused(obj("type" to "share", "text" to "hello")))
        // No type at all, or a type that isn't a word, was never a layout the server could have saved
        assertEquals(SkipReason.ACTION_UNSAFE, refused(obj("url" to "https://example.org")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(obj("type" to 7)))
        // A known type with a field it doesn't have stays refused as unsafe: nothing may ride along unread
        assertEquals(SkipReason.ACTION_UNSAFE, refused(obj("type" to "close", "url" to "https://example.org")))
    }

    @Test
    fun placeholdersAreFilledInSafely() {
        val path = ActionGate.check(deep("/offers/{campaign_name}?from={partner_display_name}"), policy)
        assertEquals("/offers/Black%20Friday?from=Ade%20%26%20Sons", path.resolved(mapOf("campaign_name" to "Black Friday", "partner_display_name" to "Ade & Sons")))
        // A value can't add a path, a parameter, a host or a scheme
        assertEquals("/offers/..%2F..%2Fadmin%3Fx%3D1%26y%3D2?from=", path.resolved(mapOf("campaign_name" to "../../admin?x=1&y=2")))
        val page = ActionGate.check(web("https://payease.example/go?c={campaign_name}"), policy)
        assertEquals("https://payease.example/go?c=%40evil.example%2F", page.resolved(mapOf("campaign_name" to "@evil.example/")))
        // Only the five placeholders exist, and never where they could choose the page or the host
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("/offers/{anything_else}")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(web("https://{campaign_name}.evil.example/")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(web("https://payease.example/{campaign_name}")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("{campaign_name}://x")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("payease://{campaign_name}/x")))
        val appLink = ActionGate.check(deep("payease://offers/list?c={campaign_name}"), policy)
        assertEquals("payease://offers/list?c=a%2Fb", appLink.resolved(mapOf("campaign_name" to "a/b")))
    }
}
