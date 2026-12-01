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
/// the moment of the tap. Accepted: pages of the app (an app path, the same page written as an `https` address,
/// or a link on one of the app's own schemes), `https` web pages, Clikgate links by id, follow-on messages, the
/// referral share sheet, custom actions the app registered, and close. Everything else is refused: other schemes
/// (`javascript:`, `data:`, `file:`, `http:`, other apps), raw IP addresses in any spelling, addresses with a
/// user name or password, and placeholders outside the fixed list.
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

    /// A deep link names a page of the app, in one of three forms told apart by how it starts: an app path
    /// (`/wallet/fund?amount=5000`); an app link in its web form (`https://app.example.com/wallet/fund`), which is
    /// the page that the path and the parameters after its host name; or a link on one of the app's own schemes.
    ///
    /// The phone opens the page by itself. It holds no list of hosts for this: the host of a web form is compared
    /// with nothing, no link is resolved, no browser is opened and nobody is asked where an address leads. Which
    /// hosts a deep link may have was the organisation's signer's to decide, when it signed; the phone opens
    /// exactly what was signed. The address is read as it is signed, with its placeholders in place; a value is
    /// then filled in percent-encoded, as one piece, which can't change what the address is.
    private static func appTarget(_ raw: String, policy: MsgActionPolicy, values: [String: String]?) throws -> MsgSafeAction.Target {
        let unsafe = MsgSkipReason.actionUnsafe
        var page = raw
        // An app link in its web form: what follows its host is the app path (`/` when nothing follows, and
        // before parameters that stand alone). One whose host isn't a host stays as it is, and is no page
        if raw.hasPrefix("https://") { page = raw.replacingOccurrences(of: webForm, with: "/", options: .regularExpression) }
        guard raw.utf8.count <= maxLength, placeholdersAreKnown(raw), readsAsPage(page) else { throw unsafe }
        let filled = try fill(page, values: values, encode: true)
        if page.hasPrefix("/") { return MsgSafeAction.Target(.appPath, filled) }
        // A link on a scheme: one that this app registered itself, and none of those that lead out of an app
        // whoever registered them. It is opened inside this app and nowhere else
        let scheme = page.components(separatedBy: ":")[0]
        guard policy.appSchemes.has(scheme), !MsgWords.has(scheme, in: MsgValueTables.unsafeSchemes), let url = URL(string: filled) else { throw unsafe }
        return MsgSafeAction.Target(.appURL, url: url)
    }

    /// `https://`, a host and where the host ends. A host is lowercase labels of letters, digits and inner
    /// hyphens joined by dots: at least two, the last one starting with a letter, 253 characters at most. So no
    /// IP address, no single word, no capital letter, no user name and no port.
    private static let webForm = #"\Ahttps://(?=[a-z0-9.-]{1,253}(?:[/?]|\z))(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?(?:/|(?=\?)|\z)"#

    /// A page of the app as an address names it, in this order: no parameter name twice; `/`, or a scheme (a
    /// letter and up to 31 of `a-z 0-9 + . -`) and `://` with something after it that isn't parameters; segments
    /// of `A-Z a-z 0-9 . _ ~ -` with `/` between them, none empty, none `.` or `..`; then, after `?`, parameters
    /// joined by `&`: a name of 1 to 100 of the same characters and, after `=`, a value of those and `+`, escapes
    /// and placeholders. An escape is `%` and two hex digits, and never stands for `&`, `=`, `#`, `?`, `/` or `%`
    /// (an app that decodes a value before it splits the address must not find a second parameter in it), nor
    /// for a control character.
    private static let page = #"\A(?!.*[?&]([^=&]+)(?:=[^&]*)?&(?:[^&]*&)*\1(?:[=&]|\z))(?:/|[a-z][a-z0-9+.-]{0,31}://(?=[^?]))"#
        + #"(?:(?!\.\.?(?:[/?]|\z))[A-Za-z0-9._~-]+(?:/(?=[^/?])|(?=\?|\z)))*"#
        + #"(?:\?(?:[A-Za-z0-9._~-]{1,100}(?:=(?:[A-Za-z0-9._~+-]|%(?!2[356Ff]|3[DdFf]|[01]|7[Ff])[0-9A-Fa-f]{2}|\{[a-z_]{1,40}\})*)?(?:&(?!\z)|\z))+)?\z"#

    /// True when `text` names a page of the app: an app path (it starts with `/`), or a link on a scheme. With
    /// its escapes decoded it is valid UTF-8.
    private static func readsAsPage(_ text: String) -> Bool {
        text.range(of: page, options: .regularExpression) != nil && text.removingPercentEncoding != nil
    }

    /// `/wallet/fund?amount=5000`: an app path, as ``page`` reads one.
    static func isAppPath(_ path: String) -> Bool {
        path.hasPrefix("/") && readsAsPage(path)
    }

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
            // The SDK's own word for "of" in the message's language, where it has one
            out["goal_progress"] = String(format: "%ld " + (MsgLanguages.word(3, in: language) ?? "of") + " %ld", locale: Locale(identifier: language),
                                          reached, goals.count)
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

    /// True when `value` has the shape of the placeholder `name`. The shapes are the same on every platform and
    /// are decided by the shared tables alone (``MsgValueTables``), never by the phone's own idea of a letter:
    ///
    /// - **A name** (`first_name_of_referrer`, `campaign_name`, `partner_display_name`): a few words of letters of
    ///   one script, each letter with at most a few marks, single spaces between the words, a little punctuation,
    ///   few digits or none. It can't end like a web address, and it can't hold a word nobody should be asked for
    ///   (a PIN, a one-time password, a card number), however that word is spelled: in capitals, with look-alike
    ///   letters or digits, with marks, spaced out or run together with another word.
    /// - **An amount** (`reward_amount`): one number with a currency before it, after it or both. No leading zero,
    ///   at most nine digits before the decimal mark, thousands in threes when it is grouped, at most two digits
    ///   after the mark. Letters only as a currency. Seven or more digits are an amount only next to a currency
    ///   or with commas between the thousands: a bare run of digits, or groups set apart by spaces or dots, is how
    ///   a phone number is written.
    ///
    /// So a value can't carry a sentence, a line break, an address, a phone number or a request for a secret into
    /// a signed text. `goal_progress` is made on the phone, and no other name is ever filled in. A long value is
    /// turned away as soon as it is too long, before anything looks through the whole of it.
    static func fits(_ name: String, _ value: String) -> Bool {
        if name == "reward_amount" { return isAmount(value) }
        guard let shape = MsgWords.index(of: name, in: MsgValueTables.names) else { return false }
        return isName(value, shape)
    }

    /// A name: letters of one script with their marks, spaces between words, and the punctuation its kind allows
    /// (`shape`: which name).
    private static func isName(_ value: String, _ shape: Int) -> Bool {
        let limits = MsgValueTables.limits, signs = MsgValueTables.punctuation, markTable = MsgValueTables.marks, many = MsgValueTables.many
        guard shape * 3 + 2 < limits.count else { return false }
        var script: UInt32 = 0xFF, letters = 0, digits = 0, words = 1, marks = 0, count = 0
        // What came before: 0 nothing, 1 a letter, 2 a mark, 3 a digit, 4 a space, 5 punctuation
        var previous = 0
        // The last four characters as an address would have them (marks left out, a letter as the first letter
        // it reads as), for the shapes of an address
        var window: UInt32 = 0
        // For the secret words: the value's words as they read, `|` before each (a word also ends where its case
        // changes)
        var read = "", fresh = true
        // The capitals the word ends with (ASCII letters only): how many, and the last one's reading, held back
        // until what follows it is known
        var capitals = 0, held: UInt8 = 0, wasSmall = false
        for scalar in value.unicodeScalars {
            let c = scalar.value
            count += 1
            if count > Int(limits[shape * 3]) { return false }
            // As an address would have the character: itself, or nothing an address is written with
            var kind = 1, plain = c < 128 ? UInt8(truncatingIfNeeded: c) : 0
            // Punctuation of this kind of name: the table's entries after `shape` zeros, up to the next
            var zeros = 0
            for sign in signs {
                if sign == 0 { zeros += 1 } else if zeros == shape, sign == c { kind = 5 }
            }
            if c == 32 {
                if previous == 0 || previous == 4 { return false }
                words += 1
                kind = 4
            } else if c >= 48, c <= 57 {
                digits += 1
                kind = 3
            } else if kind == 1 {
                // Not a space, a digit or punctuation: a mark on the letter before it, or a letter
                var at = 0
                while at + 2 < markTable.count {
                    if c >= markTable[at], c <= markTable[at + 1], markTable[at + 2] == 0xFF || markTable[at + 2] == script { kind = 2 }
                    at += 3
                }
                if kind == 2 {
                    // A mark stands on a letter, and a letter carries only a few
                    marks += 1
                    if previous != 1 && previous != 2 || marks > MsgValueTables.maxMarks { return false }
                    previous = 2
                    continue
                }
                // Every letter of a value is of one script: a look-alike from another script has no place in it
                let found = letter(c)
                guard found.script != 0xFF, script == 0xFF || found.script == script else { return false }
                script = found.script
                letters += 1
                marks = 0
                let isCapital = c >= 65 && c <= 90, isSmall = c >= 97 && c <= 122
                if isCapital, wasSmall {
                    // A capital after a small letter starts a word: "EnterPIN" is "enter", "pin"
                    fresh = true
                } else if isSmall, capitals >= 2 {
                    // After a run of capitals, the last one may end that word or start the next, so it stands
                    // alone: "PINcode" is "pi", "n", "code" (neighbours are also read together)
                    fresh = true
                    put(held, &read, &fresh)
                    held = 0
                    fresh = true
                }
                if held != 0 { put(held, &read, &fresh) }
                // What the letter is read as: itself, nothing Latin (`.`), or two letters
                var first = found.code, second: UInt8 = 0
                let pair = (Int(first) - 65) * 2
                if first < 97, first != 46, pair >= 0, pair + 1 < many.count {
                    first = many[pair]
                    second = many[pair + 1]
                }
                plain = first == 46 ? 120 : first
                held = isCapital ? look(first) : 0
                if !isCapital {
                    put(look(first), &read, &fresh)
                    if second != 0 { put(look(second), &read, &fresh) }
                }
                capitals = isCapital ? capitals + 1 : 0
                wasSmall = isSmall
            }
            if kind != 1 {
                // A space, a digit or punctuation: the capitals' run is over
                if held != 0 { put(held, &read, &fresh) }
                held = 0
                capitals = 0
                wasSmall = false
                if kind == 3 { put(look(plain), &read, &fresh) } else { fresh = true }
            }
            previous = kind
            // How a web address is written: "www."; a "." with two letters straight after it; a "." between a
            // letter and two characters that read as letters ("help.c0m", "help.1o")
            window = window << 8 | UInt32(plain)
            let one = UInt8(truncatingIfNeeded: window >> 8)
            if window == 0x7777_772E { return false }
            if window >> 16 & 0xFF == 46 {
                if isLetter(one, orDigit: false), isLetter(plain, orDigit: false) { return false }
                if isLetter(UInt8(truncatingIfNeeded: window >> 24), orDigit: false), isLetter(one, orDigit: true), isLetter(plain, orDigit: true) { return false }
            }
        }
        if held != 0 { put(held, &read, &fresh) }
        return previous != 4 && letters >= 1 && digits <= Int(limits[shape * 3 + 2]) && words <= Int(limits[shape * 3 + 1]) && !hasSecret(read)
    }

    /// One more letter of the words as they read, with `|` before the first of a word.
    @inline(never)
    private static func put(_ byte: UInt8, _ read: inout String, _ fresh: inout Bool) {
        if fresh { read.unicodeScalars.append("|") }
        read.unicodeScalars.append(Unicode.Scalar(byte))
        fresh = false
    }

    /// `byte` is a letter `a` to `z` (or, with `orDigit`, one of the digits that read as letters: `0 1 3 4 5 7`).
    private static func isLetter(_ byte: UInt8, orDigit: Bool) -> Bool {
        (byte >= 97 && byte <= 122) || (orDigit && byte >= 48 && byte <= 55 && byte != 50 && byte != 54)
    }

    /// The script of the letter `c` (0xFF when `c` isn't a letter a value may hold) and the byte it is read by
    /// (``MsgValueTables/read``).
    static func letter(_ c: UInt32) -> (script: UInt32, code: UInt8) {
        let table = MsgValueTables.letters, read = MsgValueTables.read, odd = MsgValueTables.odd
        var at = 0
        while at + 1 < table.count, c >= table[at] {
            let range = table[at + 1], place = Int(range >> 19) + Int(c - table[at])
            if c - table[at] <= range & 0x7FFF {
                var code: UInt8 = 46
                // (The readings are written as runs: how many letters, then what they read as)
                var left = range >> 19 != 0x7FF ? place : -1, run = 0
                while run + 1 < read.count, left >= 0 {
                    if left < Int(read[run]) { code = read[run + 1] }
                    left -= Int(read[run])
                    run += 2
                }
                var pair = 0
                while pair + 1 < odd.count {
                    if odd[pair] == c { code = UInt8(truncatingIfNeeded: odd[pair + 1]) }
                    pair += 2
                }
                return (range >> 15 & 15, code)
            }
            at += 2
        }
        return (0xFF, 46)
    }

    /// `c` as it reads: a look-alike (`0`, `1`, `l`) is the letter it looks like.
    private static func look(_ c: UInt8) -> UInt8 {
        let pairs = MsgValueTables.looks
        var at = 0
        while at + 1 < pairs.count {
            if pairs[at] == c { return pairs[at + 1] }
            at += 2
        }
        return c
    }

    /// True when the words of a value as they read (`read`, `|` before each) hold one of the built-in secret
    /// words: as a word of its own (also with `s` or `es` after it), joined with the word after it, spelled out
    /// letter by letter, or as the words of a secret of several words.
    @inline(never)
    private static func hasSecret(_ read: String) -> Bool {
        let words = read + "|"
        // After the words themselves (up to the `#`): every word joined with the next, between the words again;
        // and the words with every run of single letters joined
        let all = words + "#"
            + words.replacingOccurrences(of: #"\|(?=([^|]+)\|([^|]+)\|)"#, with: "|$1$2|", options: .regularExpression)
            + words.replacingOccurrences(of: #"(?<=\|[^|])\|(?=[^|]\|)"#, with: "", options: .regularExpression)
        return all.range(of: filled(MsgValueTables.secret, MsgValueTables.wordEnd), options: .regularExpression) != nil
    }

    /// An amount: a number, with a currency before it, after it or both (see ``fits(_:_:)``). One pattern, in this
    /// order: 1 to 24 characters, each a digit, an ASCII letter, a separator or a currency sign; not seven or more
    /// digits with no currency, bare or grouped by spaces or dots (a phone number); then, with A to Z read as a to
    /// z: before the number a sign or a currency word and at most one space, or a prefix letter straight before
    /// the digits ("N5,000"); the number, with no leading zero, at most nine digits, and thousands in threes
    /// behind one separator when it is grouped; a decimal mark that isn't that separator and one or two digits;
    /// and after it at most one space and a currency.
    private static func isAmount(_ value: String) -> Bool {
        value.range(of: filled(MsgValueTables.amount, MsgValueTables.money), options: .regularExpression) != nil
    }

    /// A pattern of the tables with `part` in each place it leaves open (`~`).
    @inline(never)
    private static func filled(_ pattern: String, _ part: String) -> String {
        pattern.replacingOccurrences(of: "~", with: part)
    }
}

/// A placeholder a message uses has no value and no signed words to fall back on: the message isn't shown (and
/// nothing is reported: it is how a message for people with a referrer stays away from people without one).
struct MsgNoValue: Error {}
