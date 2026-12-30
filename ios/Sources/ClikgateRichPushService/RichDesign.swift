import Foundation

/// Why a rich push was shown as its plain title and text instead (the fixed words Clikgate is told).
struct RichFailure: Error {
    let reason: String
    static let unavailable = RichFailure(reason: "design_unavailable"), signature = RichFailure(reason: "signature_invalid")
    static let wrongApp = RichFailure(reason: "wrong_app"), expired = RichFailure(reason: "expired")
    static let asset = RichFailure(reason: "asset_failed"), value = RichFailure(reason: "value_invalid")
    static let render = RichFailure(reason: "render_failed"), timeout = RichFailure(reason: "timeout")
}

/// What the app wrote for its extensions (``RichStore/config``).
struct RichConfig {
    let sdkKey: String, sdkVersion: String, installation: String, app: String
    let native: String?
    let base: URL
    let keys: [RichKey]
    let languages: [String]

    init?(_ json: [String: Any]?) {
        guard let json = json, let key = json["key"] as? String, !key.isEmpty, let version = json["sv"] as? String,
              let installation = json["inst"] as? String, let app = json["app"] as? String,
              let text = json["base"] as? String, let base = URL(string: text), base.scheme == "https" else { return nil }
        sdkKey = key
        sdkVersion = version
        self.installation = installation
        self.app = app
        self.base = base
        native = json["nv"] as? String
        keys = RichSigning.keys((json["keys"] as? [String]) ?? [])
        languages = (json["lang"] as? [String]) ?? []
    }

    /// A test key's app shows Test designs, signed by a test key; any other Live ones.
    var isTest: Bool { sdkKey.hasPrefix("cg_sdk_test_") }

    /// A call to the SDK API: the SDK key, the SDK's version and the installation; nothing about the person.
    func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET") -> URLRequest? {
        guard var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false) else { return nil }
        if !query.isEmpty { parts.queryItems = query }
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(sdkKey, forHTTPHeaderField: "Clikgate-SDK-Key")
        request.setValue(sdkVersion, forHTTPHeaderField: "Clikgate-SDK-Version")
        request.setValue(native, forHTTPHeaderField: "Clikgate-SDK-Native-Version")
        request.setValue(installation, forHTTPHeaderField: "Clikgate-Installation-Id")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
}

/// The Clikgate keys of a push, read from either form: the `cg` object (sent through APNs) or the flat `cg_…`
/// texts (sent through Firebase).
enum RichPush {
    /// The keys of a rich push (`t` is `rp`) or of its clean-up (`rpc`), each of its kind; nil for any other push.
    static func read(_ userInfo: [AnyHashable: Any]) -> [String: Any]? {
        let cg = userInfo["cg"] as? [AnyHashable: Any]
        func raw(_ key: String) -> Any? { cg?[key] ?? userInfo["cg_" + key] }
        func int(_ key: String) -> Int? {
            if let text = raw(key) as? String { return Int(text) }
            guard let number = raw(key) as? NSNumber, number.doubleValue == number.doubleValue.rounded(),
                  abs(number.doubleValue) < 1e15 else { return nil }
            return number.intValue
        }
        guard let type = raw("t") as? String, type == "rp" || type == "rpc",
              let design = raw("m") as? String, id(design, "rpd_"), let version = int("v"), version >= 1, version <= 2_147_483_647,
              let group = raw("g") as? String, id(group, "rpg_") else { return nil }
        var out: [String: Any] = ["t": type, "m": design, "v": version, "g": group]
        if let delivery = raw("d") as? String, id(delivery, "pdl_") || id(delivery, "srq_") { out["d"] = delivery }
        if let variant = raw("a") as? String {
            guard RichStore.safe(variant), variant.utf8.count <= 20 else { return nil }
            out["a"] = variant
        }
        if let end = int("e") { out["e"] = end }
        if let action = raw("c") as? String { out["c"] = action }
        // The values: an object of at most 512 bytes as it is written; anything else counts as no values
        var values = raw("x") as? [String: Any]
        if let text = raw("x") as? String, text.utf8.count <= 512 {
            values = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        } else if let object = values, ((try? JSONSerialization.data(withJSONObject: object))?.count ?? 513) > 512 {
            values = nil
        }
        out["x"] = values ?? [:]
        return out
    }

    /// An ID as Clikgate makes them: the prefix and 26 capitals and digits.
    static func id(_ text: String, _ prefix: String) -> Bool {
        text.hasPrefix(prefix) && text.utf8.count == prefix.utf8.count + 26 && RichStore.safe(text)
    }
}

/// A design, from the answer Clikgate gave to what the notification shows. Everything drawn comes from the text the
/// organisation signed; the values that came with the push are let in only where the design names them, and only
/// in their exact shapes.
enum RichDesign {
    static let templates = ["big_image", "countdown", "progress", "carousel"]
    static let placeholders = ["reward_amount", "first_name_of_referrer", "campaign_name", "partner_display_name", "goal_progress"]

    /// The signed `message` of `answer` (what `GET /v1/sdk/rich-push/designs/{id}` gave), once it passed the check:
    /// a signature by a key of the app that isn't revoked and fits the key mode; the document's exact shape; this
    /// mode; this app; the design, version and variant the push names; a push design, not an in-app message; and
    /// not past its end. Revocation notices that came with it are taken in first, for good.
    static func check(_ answer: Data, push: [String: Any], config: RichConfig, store: RichStore, now: Date) throws -> [String: Any] {
        guard let entry = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any] else { throw RichFailure.signature }
        let test = config.isTest
        if !test {
            // Only a backup key revokes, and only a main key of the app can be revoked
            let backups = config.keys.filter { $0.role == 1 }
            for raw in ((entry["revocations"] as? [Any]) ?? []).prefix(RichSigning.maxKeys * 2) {
                guard let notice = RichSigning.verified(raw as? [String: Any], keys: backups, purpose: "revocation"),
                      notice.count == 5, (notice["v"] as? NSNumber)?.intValue == 1, notice["type"] as? String == "revocation",
                      notice["org"] is String, notice["issued_at"] is NSNumber, let revoked = notice["revoked_kid"] as? String,
                      config.keys.contains(where: { $0.id == revoked && $0.role == 0 }) else { continue }
                store.revoke(revoked)
            }
        }
        let keys = config.keys.filter { ($0.role == 2) == test && !store.isRevoked($0.id) }
        guard let signed = RichSigning.verified(entry, keys: keys, purpose: "inapp-message"),
              signed.count == 12, (signed["v"] as? NSNumber)?.intValue == 1, signed["type"] as? String == "inapp_message",
              signed["org"] is String, signed["mode"] as? String == (test ? "test" : "live"),
              let preview = signed["preview"] as? NSNumber, CFGetTypeID(preview) == CFBooleanGetTypeID(), !preview.boolValue,
              signed["not_before"] != nil, let end = signed["not_after"],
              let message = signed["message"] as? [String: Any], message["format"] as? String == "rich_push",
              signed["message_id"] as? String == push["m"] as? String,
              (signed["version"] as? NSNumber)?.doubleValue == (push["v"] as? Int).map(Double.init),
              signed["variant"] as? String == push["a"] as? String, signed["variant"] != nil else { throw RichFailure.signature }
        // For this app: every app of the organisation, or a list that has this one
        if signed["apps"] as? String != "all" {
            guard let apps = signed["apps"] as? [Any], apps.contains(where: {
                let app = $0 as? [String: Any]
                return app?["platform"] as? String == "ios" && app?["identifier"] as? String == config.app
            }) else { throw RichFailure.wrongApp }
        }
        if !(end is NSNull) {
            guard let last = (end as? NSNumber)?.doubleValue else { throw RichFailure.signature }
            if now.timeIntervalSince1970 >= last { throw RichFailure.expired }
        }
        return message
    }

    /// What the notification shows and does, as the service extension keeps it for the expanded view, the buttons
    /// and the clean-up (the keys are listed in the guide for maintainers: `k` the template's number, `t` and `b`
    /// the title and text, and so on). Throws when the design can't be drawn as it is meant.
    static func model(_ message: [String: Any], push: [String: Any], languages: [String], now: Date) throws -> [String: Any] {
        guard let content = message["content"] as? [String: Any],
              let template = templates.firstIndex(of: (message["template"] as? String) ?? "") else { throw RichFailure.render }
        let all = (message["translations"] as? [String: Any]) ?? [:]
        let fallback = message["default_language"] as? String
        let language = pick(languages, Array(all.keys)) ?? fallback ?? ""
        let own = (all[language] as? [String: Any]) ?? [:], other = fallback.flatMap { all[$0] as? [String: Any] } ?? [:]
        let fallbacks = message["placeholder_fallbacks"] as? [String: Any], values = (push["x"] as? [String: Any]) ?? [:]
        let links = message["links"] as? [String: Any]
        func fill(_ text: String, encode: Bool = false) throws -> String {
            try RichValues.fill(text, values, fallbacks, [language, fallback ?? ""], encode: encode)
        }
        // The words of a text ID in the person's language, else in the design's own; nil when the design has none
        func text(_ object: [String: Any]?, _ key: String) throws -> String? {
            guard let id = object?[key] as? String, let words = (own[id] ?? other[id]) as? String, !words.isEmpty else { return nil }
            return try fill(words)
        }
        func action(_ any: Any?) throws -> [String: Any]? {
            guard let json = any as? [String: Any] else { return nil }
            return try RichValues.action(json, links) { try fill($0, encode: true) }
        }
        // A number the design fixes, or takes from the push's values within `range`
        func number(_ key: String, _ range: ClosedRange<Double>) throws -> Double? {
            guard let source = content[key] as? [String: Any] else { return nil }
            var found = (source["fixed"] as? NSNumber)?.doubleValue
            if let name = source["value"] as? String { found = (values[name] as? NSNumber)?.doubleValue ?? (values[name] as? String).flatMap(Double.init) }
            guard let value = found, value == value.rounded(), range.contains(value) else { throw RichFailure.value }
            return value
        }
        guard let title = try text(content, "title") else { throw RichFailure.render }
        var model: [String: Any] = ["k": template, "t": title, "b": try text(content, "body") ?? "", "at": now.timeIntervalSince1970]
        for key in ["m", "v", "a", "d", "g"] { model[key] = push[key] }
        var pictures: [[String: Any]] = []
        func picture(_ id: Any?) throws {
            guard let id = id as? String else { return }
            pictures.append(try RichValues.asset(message["assets"] as? [String: Any], id, max: template == 3 ? 150_000 : 300_000))
        }
        if template == 3 {
            var slides: [[String: Any]] = []
            guard let listed = content["slides"] as? [Any], (2...5).contains(listed.count) else { throw RichFailure.render }
            for raw in listed {
                guard let slide = raw as? [String: Any], let id = slide["id"] as? String, slide["image"] is String else { throw RichFailure.render }
                try picture(slide["image"])
                var one: [String: Any] = ["i": id, "t": try text(slide, "title") ?? ""]
                one["x"] = try action(slide["action"])
                slides.append(one)
            }
            model["s"] = slides
        } else {
            try picture(content["image"])
            if template == 0, pictures.isEmpty { throw RichFailure.render }
        }
        model["img"] = pictures
        if template == 1 {
            let seconds = now.timeIntervalSince1970
            guard let end = try number("ends_at", (seconds - 86_400 + 1)...(seconds + 366 * 86_400 - 1)) else { throw RichFailure.value }
            model["e"] = end
            model["eo"] = try text(content, "ended") ?? ""
        }
        if template == 2 {
            guard let progress = try number("progress", 0...100) else { throw RichFailure.value }
            model["p"] = progress / 100
            model["pl"] = try text(content, "progress_label") ?? ""
        }
        model["x"] = try action(content["tap_action"])
        var buttons: [[String: Any]] = []
        for raw in ((content["buttons"] as? [Any]) ?? []).prefix(3) {
            guard let button = raw as? [String: Any], let id = button["id"] as? String, RichStore.safe(id),
                  let words = try text(button, "text"), let kind = button["kind"] as? String,
                  ["open", "remind_later", "answer"].contains(kind) else { throw RichFailure.render }
            var one: [String: Any] = ["i": id, "t": words, "k": kind]
            one["x"] = try action(button["action"])
            if kind == "remind_later" {
                guard let hours = (button["remind_after_hours"] as? NSNumber)?.intValue, (1...72).contains(hours) else { throw RichFailure.render }
                one["h"] = hours
            }
            if kind == "answer" {
                guard let answer = button["answer"] as? String, RichStore.safe(answer), answer.utf8.count <= 20,
                      answer == answer.lowercased() else { throw RichFailure.render }
                one["w"] = answer
            }
            buttons.append(one)
        }
        model["a"] = buttons
        let done = (content["states"] as? [String: Any])?["done"] as? [String: Any]
        model["dt"] = try text(done, "title")
        model["db"] = try text(done, "body")
        model["cl"] = (content["cleanup"] as? [String: Any])?["on_done"] as? String
        return model
    }

    /// The language to draw in: the first of the app's languages the design has, by its whole code and then by its
    /// language alone (`en-NG` is served by `en`, and `en` by `en-NG`); nil when it has none of them.
    static func pick(_ wanted: [String], _ offered: [String]) -> String? {
        func base(_ code: String) -> String { code.lowercased().components(separatedBy: CharacterSet(charactersIn: "-_"))[0] }
        for code in wanted {
            if let exact = offered.first(where: { $0.lowercased() == code.lowercased() }) { return exact }
            if let near = offered.sorted().first(where: { base($0) == base(code) }) { return near }
        }
        return nil
    }
}
