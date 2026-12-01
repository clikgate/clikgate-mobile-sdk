import Foundation

/// A button's or tap's action as the layout description gives it. Not checked yet: it can't be run in this form.
///
/// A reference type: the parser fills it in and nothing changes it afterwards.
final class MsgActionSpec: @unchecked Sendable {
    let type: String
    var path: String?
    var fallbackPath: String?
    var fallbackURL: String?
    var linkId: String?
    var url: String?
    var openIn: String?
    var messageId: String?
    var programId: String?
    var key: String?
    /// A custom action's own values: text, numbers (`Double`) and yes-or-no values (`Bool`).
    var values: [String: Any] = [:]
    /// Where a Clikgate link leads, from the links signed with the message this action belongs to.
    var link: MsgLinkTarget?

    init(type: String) {
        self.type = type
    }

    private static let types = "deep_link clikgate_link web message referral_invite custom close"
    /// The fields each action type may carry besides `type`, in the order of ``types``. Anything else is refused.
    private static let fields = " path fallback| link_id| url open_in add_utm| message_id| program_id| key values|"

    /// Reads an action object. Unknown types and unknown fields are refused.
    static func parse(_ any: Any?) throws -> MsgActionSpec {
        let reader = MsgReader()
        let spec = read(any, reader)
        try reader.finish()
        guard let spec = spec else { throw MsgSkipReason.unknownAction }
        return spec
    }

    /// The same for a parser that is reading a larger thing with `r`.
    static func read(_ any: Any?, _ r: MsgReader) -> MsgActionSpec? {
        guard !r.isBroken else { return nil }
        let unknown = MsgSkipReason.unknownAction
        guard let json = any as? [String: Any], let type = r.string(json, "type"), let index = MsgWords.index(of: type, in: types) else {
            r.fail(unknown)
            return nil
        }
        r.only(json, "type" + fields.components(separatedBy: "|")[index], else: unknown)
        let spec = MsgActionSpec(type: type)
        spec.path = r.string(json, "path")
        let fallback = r.object(json, "fallback")
        r.only(fallback, "path url", else: unknown)
        spec.fallbackPath = r.string(fallback, "path")
        spec.fallbackURL = r.string(fallback, "url")
        spec.linkId = r.string(json, "link_id")
        spec.url = r.string(json, "url")
        spec.openIn = r.string(json, "open_in")
        _ = r.bool(json, "add_utm")   // applied by the server; only its type is checked here
        spec.messageId = r.string(json, "message_id")
        spec.programId = r.string(json, "program_id")
        spec.key = r.string(json, "key")
        for (name, raw) in r.object(json, "values") ?? [:] {
            if let number = raw as? NSNumber {
                spec.values[name] = MsgJSON.isBool(number) ? number.boolValue as Any : number.doubleValue as Any
            } else if raw is String {
                spec.values[name] = raw
            } else {
                r.fail(.actionUnsafe)
            }
        }
        return r.isBroken ? nil : spec
    }
}

/// Where a Clikgate link leads, as it was when the message was published and signed (the tap is the message's,
/// never a separate link click). A message's own signed links are the only source of a link's destination.
struct MsgLinkTarget: Sendable {
    var path: String?
    var data: [String: String] = [:]
    var webURL: String?
}

extension MsgActionSpec {
    /// Takes this action's destination from the links signed with its message
    /// (`{link id: {deep_link: {path, data} | null, web_url}}`).
    func resolve(_ links: [String: Any]?) {
        guard let id = linkId, let found = links?.at(id) as? [String: Any] else { return }
        let r = MsgReader(lenient: true), deep = r.object(found, "deep_link")
        link = MsgLinkTarget(path: r.string(deep, "path"), data: MsgManifest.strings(deep?.at("data")), webURL: r.string(found, "web_url"))
    }
}

/// What this app and organisation allow. Built from the app's own Info.plist and the verified manifest.
struct MsgActionPolicy: Sendable {
    /// The app's own URL schemes, lowercased.
    var appSchemes: [String] = []
    /// The organisation's own link domains, lowercased.
    var linkHosts: [String] = []
    /// When set, web buttons may only open these domains and their subdomains.
    var allowedWebDomains: [String]?
    /// The custom action keys the app registered; nil while that isn't known.
    var customKeys: [String]?
    /// The messages in the manifest (a follow-on must be one of them).
    var messageIds: [String] = []
}

/// An action that passed the safety check. Only ``MsgActionSafety`` can make one, and the code that opens links,
/// pages and share sheets accepts nothing else: there is no way to run an unchecked action.
final class MsgSafeAction: @unchecked Sendable {
    enum Kind: Int, Sendable {
        /// A page in the app, by path (`text`), with the link's own values (`data`). Handed to the app's own
        /// link handling.
        case appPath
        /// A full link (`url`) on the app's own scheme or on one of the organisation's link domains.
        case appURL
        /// An `https` page (`url`), in the in-app browser or the phone's browser (`inApp`).
        case web
        /// Another message, by id (`text`).
        case message
        /// The referral share sheet, for a programme (`text`) or the app's default one.
        case referralInvite
        /// The app's own action, by key (`text`), with its `values`.
        case custom
        case close
    }

    /// Where an action leads. Filled in by the check and never changed afterwards.
    final class Target: @unchecked Sendable {
        let kind: Kind
        fileprivate(set) var text: String?
        fileprivate(set) var url: URL?
        fileprivate(set) var data: [String: String] = [:]
        fileprivate(set) var inApp = true
        fileprivate(set) var values: [String: Any] = [:]

        fileprivate init(_ kind: Kind, _ text: String? = nil, url: URL? = nil) {
            self.kind = kind
            self.text = text
            self.url = url
        }
    }

    let target: Target
    /// What to open when the app doesn't know the path (deep links only).
    let fallback: Target?
    /// For reports: the action type and, for Clikgate links, the link id.
    let type: String
    let linkId: String?

    fileprivate init(_ target: Target, fallback: Target? = nil, type: String, linkId: String? = nil) {
        self.target = target
        self.fallback = fallback
        self.type = type
        self.linkId = linkId
    }
}

/// The phone-side safety check of every action.
///
/// The API checks actions when a message is saved and again when it's published. The phone checks them a third
/// time, on its own: when a manifest is read (a message with an action that fails is never shown) and again at
/// the moment of the tap. Accepted: app paths, links on the app's own schemes, `https` links on the organisation's
/// own domains, `https` web pages, Clikgate links by id, follow-on messages, the referral share sheet, custom
/// actions the app registered, and close. Everything else is refused: other schemes (`javascript:`, `data:`,
/// `file:`, `http:`, other apps), raw IP addresses in any spelling, addresses with a user name or password, and
/// placeholders outside the fixed list.
enum MsgActionSafety {
    static let placeholderWords = "first_name_of_referrer campaign_name partner_display_name reward_amount goal_progress"
    static var placeholders: [String] { placeholderWords.components(separatedBy: " ") }
    static let maxLength = 2_000

    /// Checks `spec` and, when it passes, returns the only form an action can be run in. `values` fills the
    /// placeholders (percent-encoded, so a value can never add a path, a query or a host); the result is checked
    /// again after filling. `values` nil: the check of a manifest's messages, before anybody's values are known.
    static func check(_ spec: MsgActionSpec, policy: MsgActionPolicy, values: [String: String]?) throws -> MsgSafeAction {
        try MsgFault.hit(.actionCheck)
        let unsafe = MsgSkipReason.actionUnsafe, unavailable = MsgSkipReason.actionUnavailable
        var target = MsgSafeAction.Target(.close)
        var fallback: MsgSafeAction.Target?
        var linkId: String?
        switch spec.type {
        case "deep_link":
            guard let path = spec.path else { throw unsafe }
            target = try appTarget(path, policy: policy, values: values)
            if let other = spec.fallbackPath {
                guard spec.fallbackURL == nil else { throw unsafe }
                fallback = try appTarget(other, policy: policy, values: values)
            } else if let page = spec.fallbackURL {
                fallback = try web(page, policy.allowedWebDomains, values)
            }
        case "clikgate_link":
            guard let id = spec.linkId, MsgPattern.isId(id, prefix: "lnk_") else { throw unsafe }
            guard let link = spec.link else { throw unavailable }
            linkId = id
            if let path = link.path {
                guard isAppPath(path) else { throw unsafe }
                target = try appTarget(path, policy: policy, values: values)
                target.data = link.data
            } else {
                guard let page = link.webURL else { throw unavailable }
                // The link's own destination: an https page, but not limited to the allowed web domains
                target = try web(page, nil, values)
            }
        case "web":
            guard let page = spec.url else { throw unsafe }
            target = try web(page, policy.allowedWebDomains, values)
            switch spec.openIn {
            case nil, "in_app": break
            case "browser": target.inApp = false
            default: throw unsafe
            }
        case "message":
            guard let id = spec.messageId, MsgPattern.isId(id, prefix: "iam_") else { throw unsafe }
            guard policy.messageIds.has(id) else { throw unavailable }
            target = MsgSafeAction.Target(.message, id)
        case "referral_invite":
            if let program = spec.programId, !MsgPattern.isProgramId(program) { throw unsafe }
            target = MsgSafeAction.Target(.referralInvite, spec.programId)
        case "custom":
            guard let key = spec.key, MsgPattern.isKey(key), spec.values.count <= 10 else { throw unsafe }
            if let known = policy.customKeys, !known.has(key) { throw unavailable }
            target = MsgSafeAction.Target(.custom, key)
            for (name, value) in spec.values {
                guard MsgPattern.isKey(name) else { throw unsafe }
                if let text = value as? String {
                    guard text.count <= 200, placeholdersAreKnown(text) else { throw unsafe }
                    target.values[name] = try fill(text, values: values, encode: true)
                } else {
                    target.values[name] = value
                }
            }
        case "close":
            break
        default:
            throw MsgSkipReason.unknownAction
        }
        return MsgSafeAction(target, fallback: fallback, type: spec.type, linkId: linkId)
    }

    // MARK: App pages

    /// A deep link: an app path, a link on the app's own scheme, or `https` on one of the organisation's domains.
    private static func appTarget(_ raw: String, policy: MsgActionPolicy, values: [String: String]?) throws -> MsgSafeAction.Target {
        let unsafe = MsgSkipReason.actionUnsafe
        guard !raw.isEmpty, raw.utf8.count <= maxLength, placeholdersAreKnown(raw) else { throw unsafe }
        let filled = try fill(raw, values: values, encode: true)
        if raw.hasPrefix("/") {
            guard isAppPath(raw), isAppPath(filled) else { throw unsafe }
            return MsgSafeAction.Target(.appPath, filled)
        }
        guard let parts = components(filled), let scheme = parts.scheme?.lowercased(), parts.user == nil, parts.password == nil,
              let url = parts.url else { throw unsafe }
        if scheme == "https" {
            guard let host = parts.host?.lowercased(), isDomainName(host), hostAllowed(host, policy.linkHosts) else { throw unsafe }
        } else if !policy.appSchemes.has(scheme) {
            throw unsafe
        }
        return MsgSafeAction.Target(.appURL, url: url)
    }

    /// `/wallet/fund?amount=5000`: starts with one `/`, no spaces, only URL characters (and `{}` for placeholders).
    static func isAppPath(_ path: String) -> Bool {
        let bytes = Array(path.utf8)
        guard bytes.first == UInt8(ascii: "/"), bytes.count <= maxLength, !path.hasPrefix("//") else { return false }
        var inQuery = false
        for c in bytes.dropFirst() {
            if c == UInt8(ascii: "?") {
                if !inQuery { inQuery = true }
                continue
            }
            guard MsgPattern.isAlphanumeric(c) || pathPunctuation.utf8.contains(c) else { return false }
        }
        return true
    }

    private static let pathPunctuation = "-._~!$&'()*+,;=:@/%{}"

    // MARK: Web pages

    /// An `https` address with a domain name: no other scheme, no raw IP address, no user name or password, and
    /// inside the organisation's allowed web domains (`allowed`) when it set any.
    private static func web(_ raw: String, _ allowed: [String]?, _ values: [String: String]?) throws -> MsgSafeAction.Target {
        let unsafe = MsgSkipReason.actionUnsafe
        guard !raw.isEmpty, raw.utf8.count <= maxLength, placeholdersAreKnown(raw) else { throw unsafe }
        let filled = try fill(raw, values: values, encode: true)
        guard let parts = components(filled), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), isDomainName(host), parts.user == nil, parts.password == nil,
              let url = parts.url else { throw unsafe }
        if let allowed = allowed, !hostAllowed(host, allowed) { throw unsafe }
        return MsgSafeAction.Target(.web, url: url)
    }

    /// Strict parsing: the address must survive being taken apart and put together again, with nothing a browser
    /// might read differently (spaces, control characters, backslashes).
    private static func components(_ text: String) -> URLComponents? {
        var plain = ""
        for scalar in text.unicodeScalars {
            if scalar.value <= 0x20 || scalar.value == 0x7F || scalar == "\\" { return nil }
            if scalar.value > 0x7E {
                // Letters outside ASCII are percent-encoded (a host written that way then fails the name check)
                plain += String(scalar).addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
            } else {
                plain.unicodeScalars.append(scalar)
            }
        }
        guard let parts = URLComponents(string: plain), parts.url != nil else { return nil }
        return parts
    }

    static func hostAllowed(_ host: String, _ domains: [String]) -> Bool {
        var name = host
        if name.hasSuffix(".") { name.removeLast() }
        for domain in domains where name == domain || name.hasSuffix("." + domain) { return true }
        return false
    }

    /// A real domain name: at least two labels of letters, digits and hyphens (none starting or ending with a
    /// hyphen, none longer than 63, 253 characters in all), the last one starting with a letter, as every top-level
    /// domain does. That leaves out every spelling of a raw IP address (dotted, IPv6, a single number, octal or
    /// hexadecimal parts: each ends in a part that starts with a digit) and single-label hosts.
    static func isDomainName(_ host: String) -> Bool {
        host.lowercased().range(of: #"\A(?=.{1,253}\.?\z)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?\.?\z"#,
                                options: .regularExpression) != nil
    }

    // MARK: Placeholders

    /// Every `{...}` in `text` is one of the fixed placeholders, and no brace is left open.
    static func placeholdersAreKnown(_ text: String) -> Bool {
        var name: String?
        for character in text {
            if character == "{" {
                if name != nil { return false }
                name = ""
            } else if character == "}" {
                guard let token = name, MsgWords.has(token, in: placeholderWords) else { return false }
                name = nil
            } else if name != nil {
                name?.append(character)
            }
        }
        return name == nil
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Replaces each of the fixed placeholders in `text` with its value; anything else in braces stays as written.
    /// With `encode` (an address, a custom action's value) the value is percent-encoded down to plain letters and
    /// digits, so it is always one piece of the address and nothing else. `values` nil: nobody's values yet (an
    /// address is only being looked at), and a stand-in fills each placeholder. Throws ``MsgNoValue`` for a
    /// placeholder that has no value: a message with one isn't shown.
    static func fill(_ text: String, values: [String: String]?, encode: Bool) throws -> String {
        guard text.contains("{") else { return text }
        var out = "", name: String?
        for character in text {
            if character == "}", let token = name {
                name = nil
                if MsgWords.has(token, in: placeholderWords) {
                    guard let value = values == nil ? "0" : values?[token], !value.isEmpty else { throw MsgNoValue() }
                    out += encode ? value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" : value
                } else {
                    out += "{" + token + "}"
                }
            } else if name != nil {
                name?.append(character)
            } else if character == "{" {
                name = ""
            } else {
                out.append(character)
            }
        }
        // A brace left open stays as written
        if let rest = name { out += "{" + rest }
        return out
    }

    // MARK: The values that fill placeholders

    /// "of" between the two numbers of a progress, in the other languages the SDK has words of its own in: a
    /// language, then its word.
    private static let progressWords = "fr sur ha cikin ig n'ime yo nínú pcm for"

    /// What fills a message's placeholders. For each: this person's value (the one of the link that opened the
    /// app, `link`, before the manifest's, `own`; each already through ``accepted(_:)``), else the message's own
    /// signed words for it (`fallbacks`, `{placeholder: {language: words}}`, in `language`, else in `other`).
    ///
    /// `{goal_progress}` is never taken from outside. The phone makes it from its own numbers: how many of the
    /// message's goals (`goals`) this person has reached (`done`), as "2 of 3" in the words and the numbers of
    /// `language`. A message that names no goal has only its signed words for it. A placeholder left without a
    /// value keeps its message from showing.
    static func values(_ own: [String: String]?, link: [String: String]? = nil, fallbacks: Any?, language: String, other: String,
                       goals: [String], done: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for name in placeholders {
            let words = (fallbacks as? [String: Any])?.at(name) as? [String: Any]
            var text = ""
            for code in [language, other] where text.isEmpty { text = words?.at(code) as? String ?? "" }
            if name != "goal_progress" { text = link?[name] ?? own?[name] ?? text }
            out[name] = text
        }
        if !goals.isEmpty {
            var reached = 0
            for key in goals where done.has(key) { reached += 1 }
            var word = "of"
            if let at = MsgWords.index(of: MsgLanguages.base(language), in: progressWords), at % 2 == 0 { word = MsgWords.word(at + 1, in: progressWords) }
            out["goal_progress"] = String(format: "%ld " + word + " %ld", locale: Locale(identifier: language), reached, goals.count)
        }
        return out
    }

    /// The values Clikgate sent for this person, less every one that doesn't have its placeholder's shape.
    ///
    /// The values are per person, so no signature covers them, and whoever sends them could try to write text into
    /// a signed message with one. So a value is only ever what its placeholder is for (``fits(_:_:)``); one that
    /// isn't is dropped, and the message's own signed words stand in for it. Off the main thread.
    static func accepted(_ any: Any?) -> [String: String] {
        let sent = MsgManifest.strings(any)
        var out: [String: String] = [:]
        for name in placeholders {
            if let value = sent[name], fits(name, value) { out[name] = value }
        }
        return out
    }

    /// True when `value` has the shape of the placeholder `name` (a character is a code point, a space is U+0020, a
    /// digit is 0 to 9):
    /// - `first_name_of_referrer`: 1 to 40 characters, each a letter, a mark on a letter, a space, `-`, `'` or `’`,
    ///   at least one of them a letter;
    /// - `campaign_name`, `partner_display_name`: 1 to 60 characters, each a letter, a mark, a digit, a space or
    ///   one of `- ' ’ . , & ( ) / + ! % #`; at least one letter or digit, fewer than seven digits, no `www.` in
    ///   any letter case, and no `.` with two letters straight after it (how every web address ends; initials and
    ///   numbers, "G.U.O. Motors" and "2.5%", aren't that);
    /// - `reward_amount`: 1 to 24 characters, each a digit, `.`, `,`, a space, a no-break space, a letter or a
    ///   currency sign; at least one digit, at most four letters and currency signs, no `.` with two letters
    ///   straight after it.
    ///
    /// So a value can't carry a line break, an `@`, a `:`, a web address or a phone number into a signed text.
    /// Each shape is one pattern; its first part settles the length and the characters, so a long value is turned
    /// away at once, before the parts that look through the whole of it.
    static func fits(_ name: String, _ value: String) -> Bool {
        guard let which = MsgWords.index(of: name, in: placeholderWords), which < 4 else { return false }
        var shape = #"(?i)\A(?=[\p{L}\p{M}0-9 '’.,&()/+!%#-]{1,60}\z)(?=.*[\p{L}0-9])(?!.*www\.)(?!.*\.\p{L}{2})(?!(?:.*[0-9]){7})"#
        if which == 0 { shape = #"\A(?=[\p{L}\p{M} '’-]{1,40}\z).*\p{L}"# }
        if which == 3 { shape = #"\A(?=[\p{L}\p{Sc}0-9., \u00A0\u202F]{1,24}\z)(?=.*[0-9])(?!.*\.\p{L}{2})(?!(?:.*[\p{L}\p{Sc}]){5})"# }
        return value.range(of: shape, options: .regularExpression) != nil
    }
}

/// A placeholder a message uses has no value and no signed words to fall back on: the message isn't shown (and
/// nothing is reported: it is how a message for people with a referrer stays away from people without one).
struct MsgNoValue: Error {}
