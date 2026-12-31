import Foundation
import UserNotifications

/// What the expanded view draws: what the app's Notification Service Extension (`ClikgateRichPushService`) kept
/// for this notification after it checked the design's signature.
///
/// The content extension checks no signature itself and downloads nothing. It reads the record from the App Group
/// the app shares with its extensions, where only the app's own code can write: so whoever can send the app a push
/// still can't make this view draw a design the organisation didn't sign. A notification without a record is drawn
/// as the plain title and text it has.
struct RichModel {
    struct Slide {
        var id = "", title = ""
    }

    struct Button {
        var id = "", title = ""
        var foreground = false
    }

    /// 0 big image, 1 countdown, 2 progress, 3 carousel.
    var template = 0
    var group = ""
    var title = "", text = ""
    /// A countdown's end, and what shows once it is over.
    var endsAt: Date?
    var over = ""
    /// 0 to 1; nil: no bar.
    var progress: Double?
    var progressLabel = ""
    var slides: [Slide] = []
    var buttons: [Button] = []
    /// The pictures, in order (files the service extension checked against the design's checksums).
    var pictures: [URL] = []

    /// The Info.plist key (app and extensions) that names the app group.
    static let groupKey = "ClikgateAppGroup"

    /// The folder the app and its extensions share, or nil without an app group.
    static func root(_ bundle: Bundle = .main) -> URL? {
        guard let group = bundle.object(forInfoDictionaryKey: groupKey) as? String, !group.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("Clikgate/rich", isDirectory: true)
    }

    /// The clean-up group of a rich push (`cg.g`, or `cg_g` sent through Firebase): the notification's name.
    static func group(_ userInfo: [AnyHashable: Any]) -> String? {
        let cg = userInfo["cg"] as? [AnyHashable: Any]
        guard let group = (cg?["g"] ?? userInfo["cg_g"]) as? String, group.hasPrefix("pug_"), group.utf8.count == 30,
              group.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 95 }) else { return nil }
        return group
    }

    /// The record kept for the notification `content` is, or nil when there is none: none was drawn for this very
    /// push (the record of an earlier push of its group isn't this notification's).
    init?(_ content: UNNotificationContent, root: URL?) {
        let cg = content.userInfo["cg"] as? [AnyHashable: Any]
        guard let root = root, let group = Self.group(content.userInfo),
              let data = try? Data(contentsOf: root.appendingPathComponent("shown/" + group + ".json")),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              json["d"] as? String == (cg?["d"] ?? content.userInfo["cg_d"]) as? String else { return nil }
        self.init(json, root: root)
        self.group = group
    }

    init(_ json: [String: Any], root: URL) {
        template = min(3, max(0, (json["k"] as? Int) ?? 0))
        title = (json["t"] as? String) ?? ""
        text = (json["b"] as? String) ?? ""
        if let seconds = (json["e"] as? NSNumber)?.doubleValue, seconds > 0 { endsAt = Date(timeIntervalSince1970: seconds) }
        over = (json["eo"] as? String) ?? ""
        if let value = (json["p"] as? NSNumber)?.doubleValue { progress = min(1, max(0, value)) }
        progressLabel = (json["pl"] as? String) ?? ""
        for raw in ((json["img"] as? [Any]) ?? []).prefix(5) {
            guard let sha = (raw as? [String: Any])?["h"] as? String, sha.utf8.count == 64,
                  sha.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }) else { continue }
            pictures.append(root.appendingPathComponent("assets/" + sha))
        }
        for raw in ((json["s"] as? [Any]) ?? []).prefix(5) {
            guard let object = raw as? [String: Any] else { continue }
            slides.append(Slide(id: (object["i"] as? String) ?? "", title: (object["t"] as? String) ?? ""))
        }
        for raw in ((json["a"] as? [Any]) ?? []).prefix(4) {
            guard let object = raw as? [String: Any], let id = object["i"] as? String, !id.isEmpty,
                  let title = object["t"] as? String, !title.isEmpty else { continue }
            buttons.append(Button(id: id, title: title, foreground: object["k"] as? String == "open"))
        }
    }

    /// Notes which slide was tapped, for the app: it opens what the design says the slide opens and tells Clikgate.
    static func noteTap(slide: String, group: String, root: URL?, now: Date = Date()) {
        guard let root = root, let data = try? JSONSerialization.data(withJSONObject: ["s": slide, "at": now.timeIntervalSince1970]) else { return }
        let dir = root.appendingPathComponent("taps", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dir.appendingPathComponent(group + ".json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// The time left until `endsAt` at `now`, as a clock shows it: `1d 02:14:09`, `02:14:09`, `14:09`. Nil once over.
    func timeLeft(_ now: Date) -> String? {
        guard let end = endsAt else { return nil }
        let left = Int(end.timeIntervalSince(now).rounded(.up))
        guard left > 0 else { return nil }
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        let days = left / 86_400, hours = left % 86_400 / 3_600, clock = two(left % 3_600 / 60) + ":" + two(left % 60)
        return (days > 0 ? "\(days)d " : "") + (days > 0 || hours > 0 ? two(hours) + ":" : "") + clock
    }
}
