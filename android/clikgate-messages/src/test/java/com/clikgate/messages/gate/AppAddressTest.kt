package com.clikgate.messages.gate

import com.clikgate.messages.internal.gate.AppAddress
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The reader of app paths and app links: the narrow form that the phone and the organisation's signer both read,
 * so that they agree on what the path and the parameters of an address are. What a phone opens for a whole deep
 * link is in the shared cases (`SigningVectorsTest`).
 */
internal class AppAddressTest {
    @Test
    fun anAppPathIsSegmentsAndParametersInTheirNarrowForm() {
        val paths = listOf(
            "/", "/wallet/fund", "/wallet/fund?amount=5000&source={campaign_name}", "/offers/black-friday_2026.v2~x",
            "/wallet/fund?amount", "/wallet/fund?note=Black%20Friday", "/...", "/a/..../b", "/?x=1", "/a?x=&y=", "/a?x=a+b",
            "/a?x=%c3%a9%C3%A9", "/a?x=%F0%9F%98%80", "/a?x=%EF%BB%BF", "/a?x=%ED%9F%BF%EE%80%80", "/a?x=%F4%8F%BF%BF", "/a?x={a}",
            "/a?x={" + "a".repeat(40) + "}", "/a?x=1{a_b}2{c}", "/a?" + "n".repeat(100) + "=1", "/a?X.y_z~0-1=1", "/a?x=%7E%2B%21%40",
        )
        for (path in paths) assertTrue(path, AppAddress.isPath(path))
        val others = listOf(
            // The path
            "", "wallet/fund", "/wallet//fund", "/wallet/fund/", "//", "/wallet/../admin", "/wallet/./x", "/.", "/..",
            "/wallet/{campaign_name}", "/wallet/f%75nd", "/a%20b", "/a;b", "/a:b", "/a@b", "/a+b", "/a!b", "/a=b", "/a&b", "/a*b",
            // The characters
            "/wallet/fund#top", "/wallet/fund#", "/wallet fund", "/wallet\\fund", "/w\u00e4llet", "/a?x=\u00e9", "/a\tb", "/a\u007fb",
            // The parameters
            "/a?", "/a?x=1&", "/a?&x=1", "/a?=1", "/a?x=1&&y=2", "/a?x=1?y=2", "/a?x=a=b", "/wallet/fund?a=1&a=2",
            "/wallet/fund?a=1/2", "/a?x=a:b", "/a?x=a@b", "/a?x=a*b", "/a?x=a!b", "/a?x=a'b", "/a?x=a,b", "/a?x=a;b", "/a?x=a\$b",
            "/a?x y=1", "/a?x%20=1", "/a?{a}=1", "/a?" + "n".repeat(101) + "=1",
            // An escape that isn't one, or that stands for what would split the address again, or for a control character
            "/a?x=%", "/a?x=%4", "/a?x=%zz", "/a?x=%4g", "/wallet/fund?amount=5000%26to%3D0123456789", "/wallet/fund?amount=50%2500",
            "/wallet/fund?note=a%2Fb", "/wallet/fund?note=a%2fb", "/wallet/fund?note=a%23b", "/wallet/fund?note=a%3Fb", "/a?x=a%3Db",
            "/a?x=%00", "/a?x=%1f", "/a?x=%0A", "/a?x=%7F",
            // Escapes that aren't UTF-8
            "/a?x=%FF", "/a?x=%80", "/a?x=%C3", "/a?x=%C3%28", "/a?x=%C0%80", "/a?x=%C1%BF", "/a?x=%E0%80%80", "/a?x=%E0%9F%BF",
            "/a?x=%ED%A0%80", "/a?x=%ED%BF%BF", "/a?x=%F0%80%80%80", "/a?x=%F0%8F%BF%BF", "/a?x=%F4%90%80%80", "/a?x=%F5%80%80%80",
            "/a?x=%E2%82", "/a?x=%F0%9F%98", "/a?x=%C3%A9%C3",
            // A placeholder that isn't one
            "/a?x={}", "/a?x={A}", "/a?x={a1}", "/a?x={a", "/a?x=a}", "/a?x={a b}", "/a?x={{a}}", "/a?x={" + "a".repeat(41) + "}",
        )
        for (other in others) assertFalse(other, AppAddress.isPath(other))
        // 2,000 characters at most
        assertTrue(AppAddress.isPath("/" + "a".repeat(1999)))
        assertFalse(AppAddress.isPath("/" + "a".repeat(2000)))
        assertTrue(AppAddress.isPath("/a?x=" + "b".repeat(1995)))
        assertFalse(AppAddress.isPath("/a?x=" + "b".repeat(1996)))
    }

    @Test
    fun anAppLinkIsReadAsThePathAfterItsScheme() {
        assertEquals("payease", AppAddress.schemeOf("payease://wallet/fund?amount=5000"))
        assertEquals("payease", AppAddress.schemeOf("payease://home"))
        assertEquals("com.payease.app", AppAddress.schemeOf("com.payease.app://x"))
        assertEquals("a+b.c-d1", AppAddress.schemeOf("a+b.c-d1://x?c={campaign_name}"))
        assertEquals("a" + "b".repeat(31), AppAddress.schemeOf("a" + "b".repeat(31) + "://x"))
        val others = listOf(
            "payease://", "payease:///wallet", "payease://?x=1", "payease:wallet", "payease:/wallet", "PayEase://wallet", "payeasE://wallet",
            "1pay://x", "-pay://x", "+pay://x", ".pay://x", "pay_ease://x", "pay ease://x", "://x", "a" + "b".repeat(32) + "://x",
            "payease://wallet#top", "payease://wallet fund", "payease://a//b", "payease://a/../b", "payease://a/", "payease://a?x=a%26b",
            "payease://a\\b", "pay:ease://x", "payease://x://y", "payease://{campaign_name}/x", "payease://a?x=%FF", "",
        )
        for (other in others) assertNull(other, AppAddress.schemeOf(other))
        assertEquals("payease", AppAddress.schemeOf("payease://" + "a".repeat(1990)))
        assertNull(AppAddress.schemeOf("payease://" + "a".repeat(1991)))
    }

    @Test
    fun anAppLinkInItsWebFormNamesThePageAfterItsHost() {
        assertEquals("/offers/black-friday", AppAddress.pageOf("https://app.payease.com/offers/black-friday"))
        assertEquals("/offers/black-friday?ref=bf&c={campaign_name}", AppAddress.pageOf("https://go.payease.com/offers/black-friday?ref=bf&c={campaign_name}"))
        assertEquals("/", AppAddress.pageOf("https://app.payease.com"))
        assertEquals("/", AppAddress.pageOf("https://app.payease.com/"))
        assertEquals("/?ref=bf", AppAddress.pageOf("https://app.payease.com?ref=bf"))
        assertEquals("/offers?flag", AppAddress.pageOf("https://app.payease.com/offers?flag"))
        // A host is lowercase labels of letters, digits and inner hyphens, at least two, the last starting with a letter
        val label = "a".repeat(63)
        val longest = ("a".repeat(49) + ".").repeat(5) + "com"
        assertEquals(253, longest.length)
        for (host in listOf("payease.com", "a.b", "xn--bcher-kva.example", "a-b.c-d.e1", "1.2.3.a4", "$label.com", longest)) {
            assertEquals(host, "/x", AppAddress.pageOf("https://$host/x"))
        }
        val hosts = listOf(
            "App.PayEase.com", "app.payease.COM", "192.168.1.10", "127.0.0.1", "2130706433", "0x7f.0x0.0x0.0x1", "localhost", "payease",
            "app.payease.com.", ".payease.com", "app..com", "-app.com", "app-.com", "app.-com", "app.c-", "app_x.com", "app.1com",
            "example.1", "${label}a.com", "a" + longest, "app.payease.com:443", "app.payease.com:", "user@app.payease.com",
            "user:pw@app.payease.com", "", "[::1]", "app.payease.com%2F", "\u00e4pp.com", "app.com\\", "app.com ",
        )
        for (host in hosts) assertNull(host, AppAddress.pageOf("https://$host/x"))
        // What follows the host reads as an app path, so there is no fragment and nothing only a web page could have
        val others = listOf(
            "https://app.payease.com/offers/", "https://app.payease.com/offers#top", "https://app.payease.com/offers#", "https://app.payease.com#top",
            "https://app.payease.com/offers/black%20friday", "https://app.payease.com/offers?to=a%26b", "https://app.payease.com/a/../b",
            "https://app.payease.com//evil.example", "https://app.payease.com\\offers", "https://app.payease.com/a;b", "https://app.payease.com/a?x=a:b",
            "https://app.payease.com?", "HTTPS://app.payease.com/offers", "Https://app.payease.com/offers", "http://app.payease.com/offers",
            "https:/app.payease.com/offers", "https:app.payease.com/offers", "//app.payease.com/offers", " https://app.payease.com/offers",
            "https://app.payease.com/offers ", "https://",
        )
        for (other in others) assertNull(other, AppAddress.pageOf(other))
        // The whole address has at most 2,000 characters
        assertEquals(2000, ("https://app.payease.com/" + "a".repeat(1976)).length)
        assertEquals("/" + "a".repeat(1976), AppAddress.pageOf("https://app.payease.com/" + "a".repeat(1976)))
        assertNull(AppAddress.pageOf("https://app.payease.com/" + "a".repeat(1977)))
    }

    @Test
    fun onceItsValuesAreFilledInAnAddressMayHoldAnyEscapeAndNoPlaceholder() {
        // A value is written percent-encoded as one component, so what it holds can't split the address again
        assertTrue(AppAddress.isPath("/a?x=Ade%20%26%20Sons%2F%3F%3D%23%25", true))
        assertFalse(AppAddress.isPath("/a?x=Ade%20%26%20Sons"))
        assertEquals("payease", AppAddress.schemeOf("payease://a?x=a%2Fb", true))
        assertNull(AppAddress.schemeOf("payease://a?x=a%2Fb"))
        // Nothing else is read more loosely
        for (other in listOf("/a?x={campaign_name}", "/a?x=%00", "/a?x=%7F", "/a?x=%FF", "/a/b%2Fc", "/a//b", "/a?x=a/b", "/a?x=1&x=2", "/a#b", "/a?x=a b")) {
            assertFalse(other, AppAddress.isPath(other, true))
        }
        // Values make an address longer: twice the length it was signed with, at most
        assertTrue(AppAddress.isPath("/a?x=" + "b".repeat(3000), true))
        assertFalse(AppAddress.isPath("/a?x=" + "b".repeat(3000)))
        assertFalse(AppAddress.isPath("/a?x=" + "b".repeat(3996), true))
    }
}
