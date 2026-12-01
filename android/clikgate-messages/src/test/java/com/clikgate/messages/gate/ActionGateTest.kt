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

/**
 * The action safety check on the phone: only allowed schemes and forms, whatever the manifest says. A page of the
 * app is opened by the phone itself, which asks nobody where an address leads and holds no list of hosts for it.
 */
@RunWith(RobolectricTestRunner::class)
internal class ActionGateTest {
    private val link = "lnk_01ARZ3NDEKTSV4RRFFQ69G5FAV"

    /** This app handles payease:// links, and nothing else. */
    private val owns = { uri: String -> uri.startsWith("payease://") }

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
        assertEquals("payease://wallet/fund", appLink.resolved(emptyMap()))
        // The app's link in its web form names a page of the app: it opens by its path, like the path above
        val webForm = ActionGate.check(deep("https://go.payease.example/offers?ref=bf"), policy)
        assertEquals(SafeAction.Kind.APP_PATH, webForm.kind)
        assertEquals("/offers?ref=bf", webForm.target)
        assertEquals("/offers?ref=bf", webForm.resolved(emptyMap()))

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
    fun onlyThisAppsOwnSchemesOpenAsALinkAndAnHttpsAddressOpensOnlyAsThePageItNames() {
        // Another app's scheme: never opened
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("otherbank://transfer?to=me")))
        // An https address is the app's link in its web form. Whatever its host, what opens is the page that its
        // path names, in this app: the host is compared with nothing, and nothing is asked of it or of the phone
        val asked = ArrayList<String>()
        val policies = listOf(
            ActionPolicy(ownsUri = { asked.add(it); true }), ActionPolicy(ownsUri = { asked.add(it); false }),
            ActionPolicy(appSchemes = setOf("payease"), ownsUri = { asked.add(it); false }),
        )
        for (host in listOf("go.payease.example", "evil.example", "go.payease.example.evil.example", "payease.ciz.to", "xn--bcher-kva.example")) {
            for (p in policies) {
                val page = ActionGate.check(deep("https://$host/phish?to=me"), p)
                assertEquals(host, SafeAction.Kind.APP_PATH, page.kind)
                assertEquals(host, "/phish?to=me", page.target)
                assertEquals(host, "/phish?to=me", page.resolved(emptyMap()))
            }
        }
        assertTrue("an https address is never looked up as a link that some app handles: $asked", asked.isEmpty())
        // When the app's schemes are known, they decide first
        val listed = ActionPolicy(appSchemes = setOf("payease"), ownsUri = owns)
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("payease2://x"), listed))
        assertEquals(SafeAction.Kind.APP_LINK, ActionGate.check(deep("payease://x"), listed).kind)
        // The scheme is the app's but this app version doesn't handle the link: not unsafe, just not there
        val older = ActionPolicy(appSchemes = setOf("payease"), ownsUri = { false })
        assertEquals(SkipReason.ACTION_UNAVAILABLE, refused(deep("payease://new/screen"), older))
        // ...and with a fallback, the fallback is what opens
        val fallback = ActionGate.check(deep("payease://new/screen", "fallback" to obj("path" to "/home")), older)
        assertEquals(SafeAction.Kind.APP_PATH, fallback.kind)
        assertEquals("/home", fallback.target)
        // A scheme no message may open stays shut even when the app registered it
        val greedy = ActionPolicy(appSchemes = setOf("tel", "intent", "whatsapp", "market", "android-app", "jar", "chrome", "view-source", "payease"), ownsUri = { true })
        for (a in listOf("tel://08031234567", "intent://scan", "whatsapp://send?text=hi", "market://details?id=x", "android-app://com.other/x", "jar://x", "chrome://flags", "view-source://x")) {
            assertEquals(a, SkipReason.ACTION_UNSAFE, refused(deep(a), greedy))
        }
        assertEquals(SafeAction.Kind.APP_LINK, ActionGate.check(deep("payease://x"), greedy).kind)
    }

    @Test
    fun anAddressThatOpensNothingLeavesItsPlaceToTheFallback() {
        val nothing = listOf(
            "javascript:alert(1)", "/a//b", "/a#top", "/a?x=a%26b", "https://10.0.0.1/x", "https://app.payease.example/x#top",
            "https://app.payease.example:8443/x", "otherapp://steal", "tel://0803", "payease://", "", "/offers?c={anything_else}",
        )
        for (bad in nothing) {
            assertEquals(bad, SkipReason.ACTION_UNSAFE, refused(deep(bad)))
            val byPath = ActionGate.check(deep(bad, "fallback" to obj("path" to "/home")), policy)
            assertEquals(bad, SafeAction.Kind.APP_PATH, byPath.kind)
            assertEquals(bad, "/home", byPath.target)
            assertNull(bad, byPath.fallback)
            val byPage = ActionGate.check(deep(bad, "fallback" to obj("url" to "https://payease.example/help")), policy)
            assertEquals(bad, SafeAction.Kind.WEB, byPage.kind)
            assertEquals(bad, "https://payease.example/help", byPage.target)
            // A fallback path is read by the same points: one that opens nothing either leaves nothing to open
            assertEquals(bad, SkipReason.ACTION_UNSAFE, refused(deep("/home", "fallback" to obj("path" to bad))))
        }
        // The same when the path isn't a text at all, or isn't there
        assertEquals("/home", ActionGate.check(obj("type" to "deep_link", "path" to 5, "fallback" to obj("path" to "/home")), policy).target)
        assertEquals(SkipReason.ACTION_UNSAFE, refused(obj("type" to "deep_link", "path" to 5)))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(obj("type" to "deep_link")))
        // A fallback in the app's web form is a page too
        val webForm = ActionGate.check(deep("payease-next://new", "fallback" to obj("path" to "https://app.payease.example/home?from=msg")), policy)
        assertEquals(SafeAction.Kind.APP_PATH, webForm.kind)
        assertEquals("/home?from=msg", webForm.target)
        // A page that opens keeps its fallback for the app version that doesn't know it
        val both = ActionGate.check(deep("https://app.payease.example/new", "fallback" to obj("url" to "https://payease.example/new")), policy)
        assertEquals("/new", both.target)
        assertEquals(SafeAction.Kind.WEB, both.fallback!!.kind)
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
        // What a link opens in the app is an app path: in any other form it is refused, whatever its web address
        for (other in listOf("payease://x", "https://go.payease.example/x", "/x#top", "/a//b", "/a/", "/a?x=a%26b", "/a?c={anything_else}", "x", "")) {
            assertEquals(other, SkipReason.ACTION_UNSAFE, refused(action, withLink(LinkTarget(other, emptyMap(), "https://shop.example/p", true))))
        }
        val pinned = ActionGate.check(action, withLink(LinkTarget("/products/42?c={campaign_name}", mapOf("ref" to "summer"), "https://shop.example/p", true)))
        assertEquals(SafeAction.Kind.APP_PATH, pinned.kind)
        assertEquals("/products/42?c=Black%20Friday", pinned.resolved(mapOf("campaign_name" to "Black Friday")))
        assertEquals(mapOf("ref" to "summer"), pinned.data)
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
    fun theAllowedWebsitesComeFromTheManifestAndAnythingOddAllowsNoWebPage() {
        fun read(settings: String?) = ActionPolicy.read(settings?.let { JSONObject(it) }, policy.links, policy.customKeys, owns)
        val go = deep("https://go.payease.example/offers")
        val shop = web("https://shop.payease.example/p/1")
        val elsewhere = web("https://example.org/page")

        // What the server sends: "only these websites" (or null for any)
        val listed = read("""{"action_policy":{"allowed_web_domains":["payease.example"]}}""")
        assertEquals(setOf("payease.example"), listed.webDomains)
        assertEquals(SafeAction.Kind.WEB, ActionGate.check(shop, listed).kind)
        assertEquals(SkipReason.ACTION_UNSAFE, refused(elsewhere, listed))
        assertEquals("an action the app registered still works", SafeAction.Kind.CUSTOM, ActionGate.check(obj("type" to "custom", "key" to "open_kyc"), listed).kind)
        assertEquals(SafeAction.Kind.APP_PATH, ActionGate.check(obj("type" to "clikgate_link", "link_id" to link), listed).kind)

        val anyWebsite = read("""{"action_policy":{"allowed_web_domains":null}}""")
        assertNull(anyWebsite.webDomains)
        assertEquals(SafeAction.Kind.WEB, ActionGate.check(elsewhere, anyWebsite).kind)

        // No list of hosts decides how a page of the app may be named: a manifest that sends one changes nothing
        for (hosts in listOf("""["go.payease.example"]""", """["other.example"]""", "[]", "null", """"go.payease.example"""", "7")) {
            val p = read("""{"action_policy":{"link_hosts":$hosts,"allowed_web_domains":null}}""")
            val page = ActionGate.check(go, p)
            assertEquals(hosts, SafeAction.Kind.APP_PATH, page.kind)
            assertEquals(hosts, "/offers", page.target)
            assertNull(hosts, p.webDomains)
        }

        // No policy at all: the phone's own checks alone
        for (none in listOf(null, "{}", """{"action_policy":null}""")) {
            val p = read(none)
            assertNull(p.webDomains)
            assertEquals(SafeAction.Kind.APP_PATH, ActionGate.check(go, p).kind)
            assertEquals(SafeAction.Kind.WEB, ActionGate.check(elsewhere, p).kind)
        }

        // A policy that isn't what it should be allows no web page, and what isn't a domain name is dropped
        for (odd in listOf(
            """{"action_policy":"all"}""", """{"action_policy":[]}""",
            """{"action_policy":{"allowed_web_domains":"*"}}""",
            """{"action_policy":{"allowed_web_domains":[null,{},1,"localhost","10.0.0.1","*","exa mple.com","xn--bcher-kva.example/x"]}}""",
        )) {
            val p = read(odd)
            assertEquals(odd, emptySet<String>(), p.webDomains)
            assertEquals(SkipReason.ACTION_UNSAFE, refused(shop, p))
            // A page of the app isn't a web page: it opens as before
            assertEquals(odd, SafeAction.Kind.APP_PATH, ActionGate.check(go, p).kind)
        }
        // A missing "allowed_web_domains" means the same as null; a punycode host is a domain like any other, and
        // a trailing dot and upper case are the same host
        assertNull(read("""{"action_policy":{}}""").webDomains)
        val puny = read("""{"action_policy":{"allowed_web_domains":["xn--bcher-kva.example","GO.Payease.Example."]}}""")
        assertEquals(setOf("xn--bcher-kva.example", "go.payease.example"), puny.webDomains)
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
        val path = ActionGate.check(deep("/offers/list?c={campaign_name}&from={partner_display_name}"), policy)
        assertEquals("/offers/list?c=Black%20Friday&from=Ade%20%26%20Sons", path.resolved(mapOf("campaign_name" to "Black Friday", "partner_display_name" to "Ade & Sons")))
        // A value can't add a path, a parameter, a host or a scheme
        assertEquals("/offers/list?c=..%2F..%2Fadmin%3Fx%3D1%26y%3D2&from=", path.resolved(mapOf("campaign_name" to "../../admin?x=1&y=2")))
        // It is written as one component: only letters, digits and . _ ~ - stand as themselves
        assertEquals(
            "/offers/list?c=a.b_c~d-e%2A%2B%27%28%29%21%25%C3%A9%F0%9F%98%80&from=",
            path.resolved(mapOf("campaign_name" to "a.b_c~d-e*+'()!%\u00e9\ud83d\ude00")),
        )
        // A value with a control character in it is never handed to the app
        assertNull(path.resolved(mapOf("campaign_name" to "a\u0000b")))
        assertNull(path.resolved(mapOf("campaign_name" to "a\nb")))
        // The same for the app's link in its web form, which is the page of its path
        val webForm = ActionGate.check(deep("https://app.payease.example/offers/list?c={campaign_name}"), policy)
        assertEquals("/offers/list?c=a%2Fb%3Fx%3D1", webForm.resolved(mapOf("campaign_name" to "a/b?x=1")))
        val page = ActionGate.check(web("https://payease.example/go?c={campaign_name}"), policy)
        assertEquals("https://payease.example/go?c=%40evil.example%2F", page.resolved(mapOf("campaign_name" to "@evil.example/")))
        // Only the five placeholders exist, and never where they could choose the page, the host or the scheme
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("/offers/{anything_else}")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("/offers?c={anything_else}")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("/offers/{campaign_name}")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("/offers?{campaign_name}=1")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("https://{campaign_name}.evil.example/")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("https://app.payease.example/{campaign_name}")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(web("https://{campaign_name}.evil.example/")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(web("https://payease.example/{campaign_name}")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("{campaign_name}://x")))
        assertEquals(SkipReason.ACTION_UNSAFE, refused(deep("payease://{campaign_name}/x")))
        val appLink = ActionGate.check(deep("payease://offers/list?c={campaign_name}"), policy)
        assertEquals("payease://offers/list?c=a%2Fb", appLink.resolved(mapOf("campaign_name" to "a/b")))
    }
}
