package com.clikgate.messages.internal.gate

import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.SkipReason
import org.json.JSONObject

/** What a Clikgate link opens, from the manifest's `links` (its app page, else its web address). */
internal class LinkTarget(
    @JvmField val path: String?,
    @JvmField val data: Map<String, String>,
    @JvmField val webUrl: String?,
    @JvmField val active: Boolean,
)

/**
 * What this app and this organisation allow a button to open. [webDomains] comes from the manifest
 * (`settings.action_policy`, see [read]) and can only take web pages away; [ownsUri] is asked of the phone itself.
 * Nothing here says which hosts a page of the app may be named by: there is no such list (see [SafeAction]).
 */
internal class ActionPolicy(
    /**
     * The app's own URI schemes, lowercase. The manifest doesn't list them (an app knows its own), so this is
     * null on phones and [ownsUri] alone decides; tools that know the schemes may set it.
     */
    @JvmField val appSchemes: Set<String>? = null,
    /** When set (`allowed_web_domains`), web buttons may only open these domains and their subdomains. */
    @JvmField val webDomains: Set<String>? = null,
    /** The custom action keys the app registered in this launch. Null: none registered yet. */
    @JvmField val customKeys: Set<String>? = null,
    @JvmField val links: Map<String, LinkTarget> = emptyMap(),
    /**
     * True when this app itself handles the address: a VIEW intent limited to the app's own package resolves.
     * An address another app handles is never "owned", so a message can never open another app.
     */
    @JvmField val ownsUri: (String) -> Boolean = { false },
) {
    companion object {
        /**
         * The policy of a manifest: [settings] is its `settings` object, whose `action_policy` is
         * `{"allowed_web_domains": [...] | null}` (hosts in lowercase punycode). No `action_policy` at all: the
         * phone's own checks alone. One that is there but isn't what it should be allows no web page.
         */
        fun read(
            settings: JSONObject?,
            links: Map<String, LinkTarget>,
            customKeys: Set<String>?,
            ownsUri: (String) -> Boolean,
        ): ActionPolicy {
            if (settings == null || !settings.has("action_policy") || settings.isNull("action_policy")) {
                return ActionPolicy(null, null, customKeys, links, ownsUri)
            }
            val policy = settings.opt("action_policy") as? JSONObject
            val web = if (policy != null && (!policy.has("allowed_web_domains") || policy.isNull("allowed_web_domains"))) {
                null
            } else {
                hosts(policy?.opt("allowed_web_domains")) ?: emptySet()
            }
            return ActionPolicy(null, web, customKeys, links, ownsUri)
        }

        /** The real domain names in a list; null when it isn't a list. */
        private fun hosts(value: Any?): Set<String>? {
            val list = value as? org.json.JSONArray ?: return null
            val out = HashSet<String>()
            for (i in 0 until minOf(list.length(), MAX_HOSTS)) {
                val host = (list.opt(i) as? String)?.lowercase()?.trimEnd('.') ?: continue
                if (Address.isDomain(host) && host.all { it in 'a'..'z' || it in '0'..'9' || it == '.' || it == '-' }) out.add(host)
            }
            return out
        }

        private const val MAX_HOSTS = 200
    }
}

/**
 * A button's action after the safety check, and the only form an action is ever carried out in: it can only be
 * made by [SafeAction.vet], so nothing that skipped the check can be performed.
 *
 * Allowed: a page in the app, a Clikgate link (as its app page or its https address), an `https` web page, another
 * message, the referral share sheet, an action the app registered, and close. Refused: `javascript:`, `data:`,
 * `file:`, `intent:`, `content:`, `http:` and every other scheme, other apps' schemes, raw IP addresses in any
 * spelling, addresses with a user name, and anything that isn't exactly one of the allowed forms.
 *
 * **A page in the app** is named in one of three ways, told apart by how the address starts, and the phone opens
 * it by itself: it never asks Clikgate, or anyone, where an address leads, and holds no list of hosts for it.
 * 1. `/wallet/fund?amount=5000`: an app path ([AppAddress]), handed to the app's own deep link handler as written.
 * 2. `https://app.example.com/wallet/fund?amount=5000`: the app's link in its web form. The page is the path of
 *    the address, opened exactly as in 1. The host is compared with nothing; no link is resolved, no click is
 *    recorded, no browser is opened and no other app is asked.
 * 3. Anything else: a link on a scheme this app itself registered, never one of the schemes no message may open.
 *    It is opened inside this app and nowhere else.
 *
 * An address that fails its point opens nothing, and the fallback is next: a fallback path by the same points, a
 * fallback address as a web page. What a Clikgate link opens in the app is always an app path.
 */
internal class SafeAction private constructor(
    @JvmField val kind: Kind,
    /** The path, link or address as written (placeholders not filled in yet); the message id; the custom key. */
    @JvmField val target: String?,
    /** Fixed values: a Clikgate link's data, a custom action's values. */
    @JvmField val data: Map<String, String>,
    /** A web page opens in the in-app browser (else the phone's browser). */
    @JvmField val inApp: Boolean,
    /** What to open when this app version can't open [target]. */
    @JvmField val fallback: SafeAction?,
    /** The Clikgate link this action came from, for the tap's report. */
    @JvmField val linkId: String?,
    /** What a value filled in may never change: the host of a web page, the scheme of an app link. */
    private val anchor: String?,
) {
    enum class Kind(@JvmField val wire: String) {
        /** A page of the app by its path, handed to the app's own deep link handler. */
        APP_PATH("deep_link"),
        /** A link on the app's own scheme, opened with an intent limited to the app's package. */
        APP_LINK("deep_link"),
        WEB("web"),
        MESSAGE("message"),
        REFERRAL_INVITE("referral_invite"),
        CUSTOM("custom"),
        CLOSE("close"),
    }

    /**
     * [target] with the runtime placeholders filled in from [values] (each value percent-encoded as one component,
     * so a value can never add a path, a parameter, a host or a scheme), read again. Null when the result isn't
     * the same kind of address any more.
     */
    fun resolved(values: Map<String, String>): String? {
        val template = target ?: return null
        val filled = fill(template, values) ?: return null
        return when (kind) {
            Kind.APP_PATH -> filled.takeIf { AppAddress.isPath(it, true) }
            Kind.APP_LINK -> filled.takeIf { AppAddress.schemeOf(it, true) == anchor }
            Kind.WEB -> {
                val parsed = Address.parse(filled) ?: return null
                filled.takeIf { parsed.host == anchor && parsed.scheme == "https" }
            }
            else -> template
        }
    }

    companion object {
        const val MAX_LENGTH = AppAddress.MAX_LENGTH
        val PLACEHOLDERS: Set<String> = setOf(
            "first_name_of_referrer", "campaign_name", "partner_display_name", "reward_amount", "goal_progress",
        )
        private val TYPES = mapOf(
            "deep_link" to setOf("type", "path", "fallback"),
            "clikgate_link" to setOf("type", "link_id"),
            "web" to setOf("type", "url", "open_in", "add_utm"),
            "message" to setOf("type", "message_id"),
            "referral_invite" to setOf("type", "program_id"),
            "custom" to setOf("type", "key", "values"),
            "close" to setOf("type"),
        )
        /** Schemes of this platform that no message may open either, besides the shared list ([ValueTables.UNSAFE_SCHEMES]). */
        private const val MORE_UNSAFE_SCHEMES = " android-app jar chrome view-source "
        private const val HEX = "0123456789ABCDEF"
        private val KEY = Regex("^[a-z][a-z0-9_]{0,59}$")
        private val LINK_ID = Regex("^lnk_[0-9A-Za-z]{26}$")
        private val MESSAGE_ID = Regex("^iam_[0-9A-Za-z]{26}$")
        private val PROGRAM_ID = Regex("^[a-z]{2,4}_[0-9A-Za-z]{26}$")
        private val CURLY = Regex("\\{([^{}]*)\\}")

        private fun refuse(): Nothing = throw Refused(SkipReason.ACTION_UNSAFE)
        private fun unavailable(): Nothing = throw Refused(SkipReason.ACTION_UNAVAILABLE)

        /**
         * Checks one action of a layout. Returns its safe form, or throws [Refused] with
         * [SkipReason.ACTION_UNSAFE] (it may never be opened), [SkipReason.UNKNOWN_ACTION] (a type this SDK doesn't
         * know) or [SkipReason.ACTION_UNAVAILABLE] (this app version can't open it and there is no fallback).
         * A message with a refused action isn't shown at all.
         */
        fun vet(action: Any?, policy: ActionPolicy): SafeAction {
            if (action !is JSONObject) refuse()
            val type = action.opt("type") as? String ?: refuse()
            // A kind of action this SDK doesn't know (a newer layout) isn't "unsafe": it is unknown
            val fields = TYPES[type] ?: throw Refused(SkipReason.UNKNOWN_ACTION)
            val names = action.keys()
            while (names.hasNext()) if (names.next() !in fields) refuse()
            return when (type) {
                "deep_link" -> {
                    val fallback = if (action.has("fallback") && !action.isNull("fallback")) fallback(action.opt("fallback"), policy) else null
                    deepLink(action.opt("path"), fallback, policy)
                }
                "clikgate_link" -> {
                    val id = action.opt("link_id") as? String ?: refuse()
                    if (!LINK_ID.matches(id)) refuse()
                    val link = policy.links[id]?.takeIf { it.active } ?: unavailable()
                    // The organisation's own link: its web address isn't limited to the allowed web domains
                    val page = link.webUrl?.let { url -> runCatchingRefusal { web(url, true, policy, id, false) } }
                    val path = link.path ?: return page ?: unavailable()
                    // What a Clikgate link opens in the app is an app path, in no other form
                    if (!AppAddress.isPath(path) || !placeholdersKnown(path)) refuse()
                    SafeAction(Kind.APP_PATH, path, link.data, false, page, id, null)
                }
                "web" -> {
                    val openIn = if (action.has("open_in")) action.opt("open_in") else "in_app"
                    if (openIn != "in_app" && openIn != "browser") refuse()
                    if (action.has("add_utm") && action.opt("add_utm") !is Boolean) refuse()
                    web(action.opt("url"), openIn == "in_app", policy, null, true)
                }
                "message" -> {
                    val id = action.opt("message_id") as? String ?: refuse()
                    if (!MESSAGE_ID.matches(id)) refuse()
                    SafeAction(Kind.MESSAGE, id, emptyMap(), false, null, null, null)
                }
                "referral_invite" -> {
                    val program = if (action.isNull("program_id")) null else action.opt("program_id") as? String ?: refuse()
                    if (program != null && !PROGRAM_ID.matches(program)) refuse()
                    SafeAction(Kind.REFERRAL_INVITE, program, emptyMap(), false, null, null, null)
                }
                "custom" -> custom(action, policy)
                else -> SafeAction(Kind.CLOSE, null, emptyMap(), false, null, null, null)
            }
        }

        private inline fun runCatchingRefusal(block: () -> SafeAction): SafeAction? = try {
            block()
        } catch (_: Refused) {
            null
        }

        private fun fallback(value: Any?, policy: ActionPolicy): SafeAction {
            if (value !is JSONObject || value.length() != 1) refuse()
            return when {
                value.has("path") -> deepLink(value.opt("path"), null, policy)
                value.has("url") -> web(value.opt("url"), true, policy, null, true)
                else -> refuse()
            }
        }

        private fun placeholdersKnown(text: String): Boolean = CURLY.findAll(text).all { it.groupValues[1] in PLACEHOLDERS }

        /**
         * The page of the app that [value] names (the `path` of a deep link or of its fallback), in the three
         * forms a page can be named in. An address that fails its point opens nothing: [fallback] is next, and
         * with none the action is refused.
         */
        private fun deepLink(value: Any?, fallback: SafeAction?, policy: ActionPolicy): SafeAction {
            val text = value as? String
            if (text != null && placeholdersKnown(text)) {
                if (text.startsWith("/")) {
                    if (AppAddress.isPath(text)) return SafeAction(Kind.APP_PATH, text, emptyMap(), false, fallback, null, null)
                } else if (text.startsWith("https://")) {
                    // The app's link in its web form: the page is its path. The host is compared with nothing
                    val page = AppAddress.pageOf(text)
                    if (page != null) return SafeAction(Kind.APP_PATH, page, emptyMap(), false, fallback, null, null)
                } else {
                    val scheme = AppAddress.schemeOf(text)
                    val mine = scheme != null && !unsafe(scheme) && (policy.appSchemes == null || scheme in policy.appSchemes)
                    // Only this app may handle it: a link another app handles is never opened
                    if (mine && policy.ownsUri(sample(text))) return SafeAction(Kind.APP_LINK, text, emptyMap(), false, fallback, null, scheme)
                    // The scheme is known to be the app's, but this app version doesn't handle the link
                    if (mine && fallback == null && policy.appSchemes != null) unavailable()
                }
            }
            return fallback ?: refuse()
        }

        private fun unsafe(scheme: String): Boolean = " $scheme " in ValueTables.UNSAFE_SCHEMES || " $scheme " in MORE_UNSAFE_SCHEMES

        private fun web(value: Any?, inApp: Boolean, policy: ActionPolicy, linkId: String?, limited: Boolean): SafeAction {
            if (value !is String || value.isEmpty() || value.length > MAX_LENGTH) refuse()
            if (!placeholdersKnown(value)) refuse()
            if (Address.authorityOf(value).let { it == null || '{' in it || '}' in it }) refuse()
            val parsed = Address.parse(sample(value)) ?: refuse()
            if (parsed.scheme != "https" || !Address.isDomain(parsed.host)) refuse()
            // Placeholders belong in the query only: a value must never choose the page
            if ('{' in value.substringBefore('?')) refuse()
            if (limited && policy.webDomains != null && !hostIn(parsed.host, policy.webDomains)) refuse()
            return SafeAction(Kind.WEB, value, emptyMap(), inApp, null, linkId, parsed.host)
        }

        private fun custom(action: JSONObject, policy: ActionPolicy): SafeAction {
            val key = action.opt("key") as? String ?: refuse()
            if (!KEY.matches(key)) refuse()
            val out = LinkedHashMap<String, String>()
            if (action.has("values") && !action.isNull("values")) {
                val values = action.opt("values") as? JSONObject ?: refuse()
                if (values.length() > 10) refuse()
                val names = values.keys()
                while (names.hasNext()) {
                    val name = names.next()
                    val v = values.opt(name)
                    if (!KEY.matches(name)) refuse()
                    when (v) {
                        is String -> if (v.length > 200 || !placeholdersKnown(v)) refuse() else out[name] = v
                        is Number, is Boolean -> out[name] = v.toString()
                        else -> refuse()
                    }
                }
            }
            if (policy.customKeys == null || key !in policy.customKeys) unavailable()
            return SafeAction(Kind.CUSTOM, key, out, false, null, null, null)
        }

        private fun hostIn(host: String, domains: Set<String>): Boolean =
            domains.any { d -> host == d || host.endsWith(".$d") }

        /** The address with every placeholder replaced by a harmless letter, to check its shape. */
        private fun sample(template: String): String = CURLY.replace(template) { "x" }

        /** Null when [template] names a placeholder that isn't one of the five. */
        private fun fill(template: String, values: Map<String, String>): String? {
            var ok = true
            val out = CURLY.replace(template) { m ->
                val name = m.groupValues[1]
                if (name !in PLACEHOLDERS) ok = false
                component(values[name] ?: "")
            }
            return if (ok && out.length <= MAX_LENGTH * 2) out else null
        }

        /** [value] as one component of an address: all but letters, digits and `. _ ~ -` is percent-encoded. */
        private fun component(value: String): String {
            val out = StringBuilder(value.length + 8)
            for (byte in value.toByteArray(Charsets.UTF_8)) {
                val b = byte.toInt() and 0xff
                if (b < 0x80 && AppAddress.unreserved(b.toChar())) out.append(b.toChar()) else out.append('%').append(HEX[b shr 4]).append(HEX[b and 0xf])
            }
            return out.toString()
        }
    }
}

/**
 * A small, strict address reader. It accepts only `scheme://host[:port][/path][?query][#fragment]` in plain ASCII
 * and refuses everything else, so no later, more forgiving reader can see a different host than the one checked.
 */
internal class Address private constructor(@JvmField val scheme: String, @JvmField val host: String) {
    companion object {
        private const val REST = "!$&'()*+,;=:@/?%-._~"

        fun parse(text: String): Address? {
            if (text.isEmpty() || text.length > SafeAction.MAX_LENGTH * 2) return null
            for (c in text) if (c <= ' ' || c >= '\u007f' || c == '\\' || c == '"' || c == '<' || c == '>' || c == '^' || c == '`' || c == '|') return null
            val colon = text.indexOf("://")
            if (colon < 1) return null
            val scheme = text.substring(0, colon)
            if (!scheme[0].isAsciiLetter() || !scheme.all { it.isAsciiLetter() || it in '0'..'9' || it == '+' || it == '-' || it == '.' }) return null
            val authority = authorityOf(text) ?: return null
            var host = authority
            val port = authority.lastIndexOf(':')
            if (port >= 0) {
                val digits = authority.substring(port + 1)
                if (digits.isEmpty() || digits.length > 5 || !digits.all { it in '0'..'9' } || digits.toInt() !in 1..65535) return null
                host = authority.substring(0, port)
            }
            if (!host.all { it.isAsciiLetter() || it in '0'..'9' || it == '.' || it == '-' || it == '_' }) return null
            val rest = text.substring(colon + 3 + authority.length)
            if (rest.isNotEmpty() && rest[0] != '/' && rest[0] != '?' && rest[0] != '#') return null
            for (c in rest) if (!(c.isAsciiLetter() || c in '0'..'9' || c in REST || c == '#')) return null
            if (!percentsOk(rest)) return null
            return Address(scheme.lowercase(), host.lowercase().trimEnd('.'))
        }

        /** The part between `://` and the path: null when the text has none. No user name is ever accepted. */
        fun authorityOf(text: String): String? {
            val colon = text.indexOf("://")
            if (colon < 1) return null
            var end = text.length
            for (i in colon + 3 until text.length) {
                val c = text[i]
                if (c == '/' || c == '?' || c == '#') {
                    end = i
                    break
                }
            }
            val authority = text.substring(colon + 3, end)
            return if ('@' in authority) null else authority
        }

        private fun percentsOk(text: String): Boolean {
            var i = 0
            while (i < text.length) {
                if (text[i] == '%') {
                    if (i + 2 >= text.length || !text[i + 1].isHex() || !text[i + 2].isHex()) return false
                    i += 3
                } else {
                    i++
                }
            }
            return true
        }

        /**
         * A real domain name: at least two labels, the last one with a letter. Not an IP address in any spelling
         * (dotted, a single number, hexadecimal or octal parts) and not a single word (a machine's own name).
         */
        fun isDomain(host: String): Boolean {
            if (host.isEmpty() || host.length > 253 || '_' in host) return false
            val labels = host.split('.')
            if (labels.size < 2) return false
            for (l in labels) {
                if (l.isEmpty() || l.length > 63 || l.startsWith("-") || l.endsWith("-")) return false
            }
            val last = labels.last()
            if (!last.any { it.isAsciiLetter() } || last.length < 2) return false
            // Hexadecimal parts (0x7f.0x0.0x0.0x1) have letters but are still numbers
            if (labels.all { l -> l.all { it in '0'..'9' } || (l.startsWith("0x") && l.length > 2 && l.drop(2).all { it.isHex() }) }) return false
            return true
        }

        private fun Char.isAsciiLetter(): Boolean = this in 'a'..'z' || this in 'A'..'Z'
        private fun Char.isHex(): Boolean = this in '0'..'9' || this in 'a'..'f' || this in 'A'..'F'
    }
}

/** The action safety check, by its usual name. */
internal object ActionGate {
    /** See [SafeAction.vet]. */
    fun check(action: Any?, policy: ActionPolicy): SafeAction = SafeAction.vet(action, policy)
}
