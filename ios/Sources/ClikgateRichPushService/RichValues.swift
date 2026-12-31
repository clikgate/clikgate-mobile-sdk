import Foundation

/// The parts of a design the signature can't cover, or that lead somewhere: the values that came with the push,
/// the pictures, and what a tap opens.
enum RichValues {
    /// The pattern of an amount, with `~` in the two places a currency may stand, and the currencies: the same
    /// tables in-app messages decide with (a test holds the two together).
    static let amount =
        "\\A(?=[0-9A-Za-z., \u{A0}\u{202F}\u{20A6}$\u{A3}\u{20AC}\u{A5}\u{20B5}\u{20B9}\u{20B1}\u{A2}]{1,24}\\z)(?!(?:[0-9]{7}|[0-9]{1,3}([. \u{A0}\u{202F}])[0-9]{3}\\1[0-9]{3})[0-9., \u{A0}\u{202F}]*\\z)(?i)(?:~[ \u{A0}\u{202F}]?|(?:n)(?=[0-9]))?(?:0|[1-9][0-9]{0,8}|[1-9][0-9]{0,2}([,. \u{A0}\u{202F}])[0-9]{3}(?:\\2[0-9]{3})?)(?:(?!\\2)[.,][0-9]{1,2})?(?:[ \u{A0}\u{202F}]?~)?\\z"
    static let money =
        "(?:[\u{20A6}$\u{A3}\u{20AC}\u{A5}\u{20B5}\u{20B9}\u{20B1}\u{A2}]|ngn|naira|kobo|usd|eur|gbp|ghs|ghc|kes|ksh|zar|ugx|ush|tzs|tsh|rwf|xof|xaf|cfa|fcfa|egp|mad|etb|zmw|bwp|mwk|aoa|cdf|mzn|sll|gmd|lrd|nad|dzd|tnd|sdg|inr|aed|cad|aud|cny|jpy|dollar|dollars|euro|euros|pound|pounds|cedi|cedis|shilling|shillings|rand|franc|francs)"

    /// An amount: one number with a currency before it, after it or both, and nothing else. So a value can't carry
    /// a sentence, an address or a phone number into the organisation's signed text.
    static func isAmount(_ value: String) -> Bool {
        value.range(of: amount.replacingOccurrences(of: "~", with: money), options: .regularExpression) != nil
    }

    /// `text` with its placeholders filled in. An amount (`{reward_amount}`) is the push's value when it has an
    /// amount's exact shape. Every other placeholder, and an amount that doesn't fit, gets the words the design
    /// signed for it (in the first of `languages` that has them): the notification extension doesn't carry the
    /// tables a name is checked with, so it never lets a name's value in. A placeholder with neither: the design
    /// isn't drawn. `encode`: the value goes into an address, as one component.
    @inline(never)
    static func fill(_ text: String, _ values: [String: Any], _ fallbacks: [String: Any]?, _ languages: [String],
                     encode: Bool = false) throws -> String {
        guard text.contains("{") else { return text }
        var out = text
        for name in RichDesign.placeholders where out.contains("{" + name + "}") {
            var found: String?
            if name == "reward_amount", let value = J.s(values, name), isAmount(value) { found = value }
            if found == nil, let signed = J.o(fallbacks, name) {
                for language in languages where found == nil { found = J.s(signed, language) }
            }
            guard var value = found else { throw RichFailure.value }
            if encode {
                var allowed = CharacterSet.alphanumerics
                allowed.insert(charactersIn: "-._~")
                value = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
            }
            out = out.replacingOccurrences(of: "{" + name + "}", with: value)
        }
        return out
    }

    /// An action of the signed design in the short form the app's side runs: a page of the app (`deep_link`: `p` the
    /// path, `q` its values), a web page (`web`: `u`, https only), an in-app message or story (`message`: `m`), the
    /// app's own action (`custom`: `n` and `q`) or nothing but closing (`close`). A Clikgate link opens what the
    /// design signed for it in `links`. Anything else can't be drawn. `values`, `fallbacks`, `languages`: what its
    /// placeholders are filled with (``fill(_:_:_:_:encode:)``, as one component of an address).
    @inline(never)
    static func action(_ json: [String: Any], _ links: [String: Any]?, _ values: [String: Any], _ fallbacks: [String: Any]?,
                       _ languages: [String]) throws -> [String: Any] {
        func fill(_ text: String) throws -> String { try RichValues.fill(text, values, fallbacks, languages, encode: true) }
        func page(_ path: Any?, _ data: Any?) throws -> [String: Any] {
            guard let path = path as? String, path.hasPrefix("/"), !path.hasPrefix("//") else { throw RichFailure.render }
            var values: [String: String] = [:]
            for (name, value) in (data as? [String: Any]) ?? [:] { values[name] = value as? String }
            return ["k": "deep_link", "p": try fill(path), "q": values]
        }
        func web(_ address: Any?) throws -> [String: Any] {
            guard let text = address as? String, let url = URL(string: try fill(text)), url.scheme?.lowercased() == "https",
                  url.host?.isEmpty == false, url.user == nil else { throw RichFailure.render }
            return ["k": "web", "u": url.absoluteString]
        }
        switch J.s(json, "type") {
        case "deep_link":
            return try page(json["path"], nil)
        case "web":
            return try web(json["url"])
        case "clikgate_link":
            guard let id = J.s(json, "link_id"), let link = J.o(links, id) else { throw RichFailure.render }
            if let deep = J.o(link, "deep_link") { return try page(deep["path"], deep["data"]) }
            return try web(link["web_url"])
        case "message":
            guard let id = J.s(json, "message_id"), RichStore.safe(id) else { throw RichFailure.render }
            return ["k": "message", "m": id]
        case "custom":
            guard let key = J.s(json, "key"), RichStore.safe(key) else { throw RichFailure.render }
            var values: [String: Any] = [:]
            for (name, value) in (J.o(json, "values")) ?? [:] where value is String || value is NSNumber { values[name] = value }
            return ["k": "custom", "n": key, "q": values]
        case "close":
            return ["k": "close"]
        default:
            throw RichFailure.render
        }
    }

    /// The picture `id` as the design signed it: its checksum (`h`), its exact size in bytes (`n`) and its file
    /// extension (`x`). The largest listed form within `max` bytes is taken.
    static func asset(_ assets: [String: Any]?, _ id: String, max: Int) throws -> [String: Any] {
        let variants = (J.o(assets, id)?["variants"] as? [String: Any]) ?? [:]
        var best: [String: Any]?
        for name in variants.keys.sorted() {
            guard let one = J.o(variants, name), let sha = J.s(one, "sha256"), sha.utf8.count == 64, RichStore.safe(sha),
                  let bytes = J.i(one, "bytes"), bytes > 0, bytes <= max,
                  let ext = RichLoader.types[(J.s(one, "content_type")) ?? ""] else { continue }
            if bytes >= ((J.i(best, "n")) ?? 0) { best = ["h": sha, "n": bytes, "x": ext] }
        }
        guard let found = best else { throw RichFailure.asset }
        return found
    }
}
