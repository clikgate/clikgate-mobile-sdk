import Foundation

/// A button's or tap's action as the layout description gives it. Not checked yet: it can't be run in this form.
struct MsgActionSpec: Sendable {
    enum Value: Sendable, Equatable {
        case string(String)
        case number(Double)
        case bool(Bool)
    }

    var type: String
    var path: String?
    var fallbackPath: String?
    var fallbackURL: String?
    var linkId: String?
    var url: String?
    var openIn: String?
    var messageId: String?
    var programId: String?
    var key: String?
    var values: [String: Value] = [:]

    /// The fields each action type may carry. Anything else is refused.
    private static let fields: [String: Set<String>] = [
        "deep_link": ["type", "path", "fallback"],
        "clikgate_link": ["type", "link_id"],
        "web": ["type", "url", "open_in", "add_utm"],
        "message": ["type", "message_id"],
        "referral_invite": ["type", "program_id"],
        "custom": ["type", "key", "values"],
        "close": ["type"],
    ]

    /// Reads an action object. Unknown types and unknown fields are refused.
    static func parse(_ any: Any?) throws -> MsgActionSpec {
        guard let object = any as? [String: Any] else { throw MsgSkipReason.unknownAction }
        let json = MsgJSON(object)
        guard let type = try json.string("type"), let allowed = fields[type] else { throw MsgSkipReason.unknownAction }
        try json.allow(only: allowed, else: .unknownAction)
        var spec = MsgActionSpec(type: type)
        spec.path = try json.string("path")
        if let fallback = try json.dictionary("fallback") {
            try fallback.allow(only: ["path", "url"], else: .unknownAction)
            spec.fallbackPath = try fallback.string("path")
            spec.fallbackURL = try fallback.string("url")
        }
        spec.linkId = try json.string("link_id")
        spec.url = try json.string("url")
        spec.openIn = try json.string("open_in")
        _ = try json.bool("add_utm")   // applied by the server; only its type is checked here
        spec.messageId = try json.string("message_id")
        spec.programId = try json.string("program_id")
        spec.key = try json.string("key")
        if let values = try json.dictionary("values") {
            for (name, raw) in values.object {
                if let text = raw as? String {
                    spec.values[name] = .string(text)
                } else if let number = raw as? NSNumber {
                    spec.values[name] = MsgJSON.isBool(number) ? .bool(number.boolValue) : .number(number.doubleValue)
                } else {
                    throw MsgSkipReason.actionUnsafe
                }
            }
        }
        return spec
    }
}

/// Where a Clikgate link leads, as the manifest resolved it for this app (the tap is the message's, never a
/// separate link click).
struct MsgLinkTarget: Sendable {
    var path: String?
    var data: [String: String] = [:]
    var webURL: String?
    var isActive = true
}

/// What this app and organisation allow. Built from the app's own Info.plist and the verified manifest.
struct MsgActionPolicy: Sendable {
    /// The app's own URL schemes, lowercased.
    var appSchemes: Set<String> = []
    /// The organisation's own link domains, lowercased.
    var linkHosts: Set<String> = []
    /// When set, web buttons may only open these domains and their subdomains.
    var allowedWebDomains: Set<String>?
    /// The custom action keys the app registered; nil while that isn't known.
    var customKeys: Set<String>?
    /// The Clikgate links the manifest resolved, by link id.
    var links: [String: MsgLinkTarget] = [:]
    /// The messages in the manifest (a follow-on must be one of them).
    var messageIds: Set<String> = []
}

/// An action that passed the safety check. Only ``MsgActionSafety`` can make one, and the code that opens links,
/// pages and share sheets accepts nothing else: there is no way to run an unchecked action.
struct MsgSafeAction: Sendable {
    enum Target: Sendable, Equatable {
        /// A page in the app, by path. Handed to the app's own link handling.
        case appPath(String, data: [String: String])
        /// A full link on the app's own scheme or on one of the organisation's link domains.
        case appURL(URL)
        /// An `https` page, in the in-app browser or the phone's browser.
        case web(URL, inApp: Bool)
        case message(id: String)
        case referralInvite(programId: String?)
        case custom(key: String, values: [String: MsgActionSpec.Value])
        case close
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
    static let placeholders: Set<String> = [
        "first_name_of_referrer", "campaign_name", "partner_display_name", "reward_amount", "goal_progress",
    ]
    static let maxLength = 2_000

    /// Checks `spec` and, when it passes, returns the only form an action can be run in. `values` fills the
    /// placeholders (percent-encoded, so a value can never add a path, a query or a host); the result is checked
    /// again after filling.
    static func check(_ spec: MsgActionSpec, policy: MsgActionPolicy, values: [String: String] = [:]) throws -> MsgSafeAction {
        try MsgFault.hit(.actionCheck)
        switch spec.type {
        case "deep_link":
            guard let path = spec.path else { throw MsgSkipReason.actionUnsafe }
            let target = try appTarget(path, policy: policy, values: values)
            var fallback: MsgSafeAction.Target?
            if let other = spec.fallbackPath {
                guard spec.fallbackURL == nil else { throw MsgSkipReason.actionUnsafe }
                fallback = try appTarget(other, policy: policy, values: values)
            } else if let page = spec.fallbackURL {
                fallback = .web(try webURL(page, policy: policy, values: values), inApp: true)
            }
            return MsgSafeAction(target, fallback: fallback, type: spec.type)
        case "clikgate_link":
            guard let id = spec.linkId, MsgPattern.isId(id, prefix: "lnk_") else { throw MsgSkipReason.actionUnsafe }
            guard let link = policy.links[id], link.isActive else { throw MsgSkipReason.actionUnavailable }
            if let path = link.path {
                guard isAppPath(path) else { throw MsgSkipReason.actionUnsafe }
                return MsgSafeAction(.appPath(path, data: link.data), type: spec.type, linkId: id)
            }
            guard let page = link.webURL else { throw MsgSkipReason.actionUnavailable }
            // The link's own destination: an https page, but not limited to the allowed web domains
            var open = policy
            open.allowedWebDomains = nil
            return MsgSafeAction(.web(try webURL(page, policy: open, values: [:]), inApp: true), type: spec.type, linkId: id)
        case "web":
            guard let page = spec.url else { throw MsgSkipReason.actionUnsafe }
            let inApp: Bool
            switch spec.openIn {
            case nil, "in_app": inApp = true
            case "browser": inApp = false
            default: throw MsgSkipReason.actionUnsafe
            }
            return MsgSafeAction(.web(try webURL(page, policy: policy, values: values), inApp: inApp), type: spec.type)
        case "message":
            guard let id = spec.messageId, MsgPattern.isId(id, prefix: "iam_") else { throw MsgSkipReason.actionUnsafe }
            guard policy.messageIds.contains(id) else { throw MsgSkipReason.actionUnavailable }
            return MsgSafeAction(.message(id: id), type: spec.type)
        case "referral_invite":
            if let program = spec.programId, !MsgPattern.isProgramId(program) { throw MsgSkipReason.actionUnsafe }
            return MsgSafeAction(.referralInvite(programId: spec.programId), type: spec.type)
        case "custom":
            guard let key = spec.key, MsgPattern.isKey(key), spec.values.count <= 10 else { throw MsgSkipReason.actionUnsafe }
            if let known = policy.customKeys, !known.contains(key) { throw MsgSkipReason.actionUnavailable }
            var filled: [String: MsgActionSpec.Value] = [:]
            for (name, value) in spec.values {
                guard MsgPattern.isKey(name) else { throw MsgSkipReason.actionUnsafe }
                if case .string(let text) = value {
                    guard text.count <= 200, placeholdersAreKnown(text) else { throw MsgSkipReason.actionUnsafe }
                    filled[name] = .string(fill(text, values: values, encode: false))
                } else {
                    filled[name] = value
                }
            }
            return MsgSafeAction(.custom(key: key, values: filled), type: spec.type)
        case "close":
            return MsgSafeAction(.close, type: spec.type)
        default:
            throw MsgSkipReason.unknownAction
        }
    }

    // MARK: App pages

    /// A deep link: an app path, a link on the app's own scheme, or `https` on one of the organisation's domains.
    private static func appTarget(_ raw: String, policy: MsgActionPolicy, values: [String: String]) throws -> MsgSafeAction.Target {
        guard !raw.isEmpty, raw.utf8.count <= maxLength, placeholdersAreKnown(raw) else { throw MsgSkipReason.actionUnsafe }
        if raw.hasPrefix("/") {
            let filled = fill(raw, values: values, encode: true)
            guard isAppPath(raw), isAppPath(filled) else { throw MsgSkipReason.actionUnsafe }
            return .appPath(filled, data: [:])
        }
        let filled = fill(raw, values: values, encode: true)
        guard let parts = components(filled), let scheme = parts.scheme?.lowercased() else { throw MsgSkipReason.actionUnsafe }
        if scheme == "https" {
            guard let host = parts.host?.lowercased(), isDomainName(host), parts.user == nil, parts.password == nil,
                  hostAllowed(host, policy.linkHosts), let url = parts.url else { throw MsgSkipReason.actionUnsafe }
            return .appURL(url)
        }
        guard policy.appSchemes.contains(scheme), parts.user == nil, parts.password == nil, let url = parts.url else {
            throw MsgSkipReason.actionUnsafe
        }
        return .appURL(url)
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
            guard MsgPattern.isAlphanumeric(c) || pathPunctuation.contains(c) else { return false }
        }
        return true
    }

    private static let pathPunctuation = Set("-._~!$&'()*+,;=:@/%{}".utf8)

    // MARK: Web pages

    /// An `https` address with a domain name: no other scheme, no raw IP address, no user name or password, and
    /// inside the organisation's allowed web domains when it set any.
    private static func webURL(_ raw: String, policy: MsgActionPolicy, values: [String: String]) throws -> URL {
        guard !raw.isEmpty, raw.utf8.count <= maxLength, placeholdersAreKnown(raw) else { throw MsgSkipReason.actionUnsafe }
        let filled = fill(raw, values: values, encode: true)
        guard let parts = components(filled), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), isDomainName(host), parts.user == nil, parts.password == nil,
              let url = parts.url else { throw MsgSkipReason.actionUnsafe }
        if let allowed = policy.allowedWebDomains, !hostAllowed(host, allowed) { throw MsgSkipReason.actionUnsafe }
        return url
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

    static func hostAllowed(_ host: String, _ domains: Set<String>) -> Bool {
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        return domains.contains { name == $0 || name.hasSuffix("." + $0) }
    }

    /// A real domain name: letters, digits and hyphens in at least two labels, the last one not a number. That
    /// leaves out every spelling of a raw IP address (dotted, IPv6, a single number, octal or hexadecimal parts)
    /// and single-label hosts.
    static func isDomainName(_ host: String) -> Bool {
        var name = host.lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        guard !name.isEmpty, name.utf8.count <= 253, !isRawIP(name) else { return false }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            let bytes = Array(label.utf8)
            guard (1...63).contains(bytes.count), bytes.first != UInt8(ascii: "-"), bytes.last != UInt8(ascii: "-"),
                  bytes.allSatisfy({ MsgPattern.isLower($0) || MsgPattern.isDigit($0) || $0 == UInt8(ascii: "-") })
            else { return false }
        }
        guard let last = labels.last else { return false }
        return !last.utf8.allSatisfy(MsgPattern.isDigit)
    }

    /// Any way of writing a raw IP address: IPv6, dotted decimal, and the short, decimal, octal and hexadecimal
    /// forms browsers accept (`2130706433`, `0x7f.1`, `0177.0.0.1`).
    static func isRawIP(_ host: String) -> Bool {
        var name = host.lowercased()
        if name.hasPrefix("["), name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
        if name.hasSuffix(".") { name.removeLast() }
        if name.contains(":") { return true }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return false }
        return parts.allSatisfy { part in
            let bytes = Array(part.utf8)
            if bytes.isEmpty { return false }
            if bytes.count > 2, bytes[0] == UInt8(ascii: "0"), bytes[1] == UInt8(ascii: "x") {
                return bytes.dropFirst(2).allSatisfy { MsgPattern.isDigit($0) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0) }
            }
            return bytes.allSatisfy(MsgPattern.isDigit)
        }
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
                guard let token = name, placeholders.contains(token) else { return false }
                name = nil
            } else if name != nil {
                name?.append(character)
            }
        }
        return name == nil
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Replaces each placeholder with its value (nothing when there is none). With `encode`, the value is
    /// percent-encoded down to plain letters and digits, so it stays one piece of the address.
    static func fill(_ text: String, values: [String: String], encode: Bool) -> String {
        guard text.contains("{") else { return text }
        var out = "", name: String?
        for character in text {
            if character == "{" {
                name = ""
            } else if character == "}", let token = name {
                let value = values[token] ?? ""
                out += encode ? (value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "") : value
                name = nil
            } else if name != nil {
                name?.append(character)
            } else {
                out.append(character)
            }
        }
        return out
    }
}
