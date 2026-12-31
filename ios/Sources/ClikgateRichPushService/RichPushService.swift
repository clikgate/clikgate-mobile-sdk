import Foundation
import UIKit
@preconcurrency import UserNotifications

/// Draws the rich pushes a business designs in Clikgate: a big image, a countdown, a progress bar or a carousel,
/// with buttons. Add a Notification Service Extension target to the app and make its principal class a subclass:
///
///     import ClikgateRichPushService
///     class NotificationService: ClikgateRichPushService {}
///
/// or, in an extension that already has its own `didReceive`, call ``prepare(_:completion:)``.
///
/// For a rich push it fetches the design (a few kilobytes, kept for the next push), checks that the organisation
/// signed it with a key built into this app, and only then draws it. Whatever goes wrong (no network, a signature
/// that doesn't hold, a design for another app, a picture that doesn't match its checksum, the system's time
/// running out), the push is shown as the plain title and text it came with: the person always sees something.
/// A flow push with an image gets its image as before; every other push is shown exactly as it came.
///
/// It needs the App Group the app shares with its extensions (`ClikgateAppGroup` in each Info.plist): the app's
/// `ClikgateRichPush` module leaves the SDK key and the organisation's public keys there. Pictures are never
/// downloaded in Low Data Mode. It keeps what it drew for the expanded view and the buttons, and small records of
/// "shown" for Clikgate (IDs and times, nothing about the person).
open class ClikgateRichPushService: UNNotificationServiceExtension, @unchecked Sendable {
    private let lock = NSLock()
    private var job: ClikgateRichPushJob?
    /// Everything outside (tests use their own).
    var host = RichHost.live

    open override func didReceive(_ request: UNNotificationRequest,
                                  withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        let made = ClikgateRichPushJob(request, host, contentHandler)
        lock.lock()
        job = made
        lock.unlock()
        made.start()
    }

    /// The system's time for the extension runs out: the push is shown as it came, and the downloads stop.
    open override func serviceExtensionTimeWillExpire() {
        lock.lock()
        let job = self.job
        lock.unlock()
        job?.expire()
    }

    /// For an extension with its own `didReceive`: calls `completion` once with what to show for `request` (the
    /// drawn design, or the push as it came), off the main thread. Keep what it returns and call its
    /// ``ClikgateRichPushJob/expire()`` from `serviceExtensionTimeWillExpire()`.
    @discardableResult
    public static func prepare(_ request: UNNotificationRequest, completion: @escaping (UNNotificationContent) -> Void) -> ClikgateRichPushJob {
        let made = ClikgateRichPushJob(request, .live, completion)
        made.start()
        return made
    }

    // MARK: The work

    /// What to show for `request`, and what to keep once the system has taken it (`kept`: the record of what was
    /// drawn and its "shown"; nil for a push shown as it came).
    static func prepare(_ request: UNNotificationRequest, host: RichHost, tasks: RichTasks) -> (content: UNNotificationContent, kept: (() -> Void)?) {
        let now = host.now()
        guard let push = RichPush.read(request.content.userInfo) else { return (image(request, host, tasks), nil) }
        guard let store = host.store(), let config = RichConfig(store.config),
              let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return (request.content, nil) }
        let file = store.shown((J.s(push, "g")) ?? "")
        // A clean-up that isn't the "done" state shows nothing of ours
        if J.s(push, "t") == "rpc" {
            // The signed "done" words of the design this phone drew, in place of the notification: no picture, no
            // buttons. A phone that drew none shows the clean-up as it came
            guard J.s(push, "c") == "done", let kept = store.read(file), let title = J.s(kept, "dt") else { return (request.content, nil) }
            content.title = title
            content.body = (J.s(kept, "db")) ?? ""
            content.categoryIdentifier = ""
            return (content, {
                try? FileManager.default.removeItem(at: file)
                store.addEvent("rich_push_cleaned", kept, once: "done", extra: ["reason": "done"], now: now)
            })
        }
        do {
            var model = try RichDesign.model(try design(push, config, store, host.loader, tasks, now), push: push,
                                             languages: config.languages, now: now)
            if let end = J.i(push, "e"), now.timeIntervalSince1970 >= Double(end) { throw RichFailure.expired }
            for picture in J.l(model, "img") { try fetch(picture, config, store, host, tasks) }
            try compose(content, &model, store, host, now)
            let drawn = model
            // Kept only once the system has it: a design that came too late was never shown
            return (content, {
                store.write(drawn, file, keep: RichStore.maxShown)
                store.addEvent("rich_push_shown", push, once: "", now: now)
            })
        } catch {
            fallback(push, store, tasks.isStopped ? RichFailure.timeout.reason : ((error as? RichFailure)?.reason ?? "other"), now)
            return (request.content, nil)
        }
    }

    /// The push is shown as it came: Clikgate is told why, and what an earlier push of its group drew is forgotten
    /// (the plain notification that replaced it is no drawn design).
    static func fallback(_ push: [String: Any], _ store: RichStore, _ reason: String, _ now: Date) {
        try? FileManager.default.removeItem(at: store.shown((J.s(push, "g")) ?? ""))
        store.addEvent("rich_push_fallback", push, once: "", extra: ["reason": reason], now: now)
    }

    /// The design the push names, checked: from what was kept, else from Clikgate (and kept for the next push).
    /// What was kept more than five minutes ago is asked about first ("has it changed?", by its `ETag`), so a
    /// design that ended and the organisation's revoked keys reach the phone; with no answer, what is kept holds.
    /// `saving`: not asked for in Low Data Mode (a design fetched ahead of its push). `again`: asked for even when
    /// it is kept (its answer carries the organisation's revoked keys, which the phone must hear of).
    @_spi(ClikgateRichPush) @discardableResult
    public static func design(_ push: [String: Any], _ config: RichConfig, _ store: RichStore, _ loader: RichLoader, _ tasks: RichTasks?,
                              _ now: Date, saving: Bool = false, again: Bool = false) throws -> [String: Any] {
        guard let id = J.s(push, "m"), let version = J.i(push, "v") else { throw RichFailure.unavailable }
        let variant = J.s(push, "a"), file = store.design(id, version, variant)
        let mark = store.file("etags", file.lastPathComponent)
        var held: [String: Any]?
        if !again, let kept = try? Data(contentsOf: file) {
            do {
                let message = try RichDesign.check(kept, push: push, config: config, store: store, now: now)
                if now.timeIntervalSince(RichStore.date(file)) < 300 { return message }
                held = message
            } catch let failure as RichFailure where failure.reason == RichFailure.expired.reason {
                throw failure
            } catch {
                // What was kept doesn't pass (a key was revoked since, the file is damaged): asked for again
                try? FileManager.default.removeItem(at: file)
            }
        }
        var query = [URLQueryItem(name: "v", value: String(version))]
        if let variant = variant { query.append(URLQueryItem(name: "a", value: variant)) }
        guard var request = config.request("v1/sdk/rich-push/designs/" + id, query: query) else { throw RichFailure.unavailable }
        if saving { request.allowsConstrainedNetworkAccess = false }
        if held != nil { request.setValue(J.s(store.read(mark), "e"), forHTTPHeaderField: "If-None-Match") }
        // (Within the waits the app and the extension share: after a refusal or a failure, nothing is asked for a while)
        let got = loader.call(request, max: RichSigning.maxBytes * 2, store, now: now, holder: tasks)
        // Ended or not for this app: what was kept of it goes
        if got.status == 404 || got.status == 410 {
            try? FileManager.default.removeItem(at: file)
        } else if let held = held, got.status != 200 {
            // Unchanged, or no answer: what is kept holds
            return held
        }
        guard got.status == 200, let answer = got.data else { throw RichFailure.unavailable }
        let message = try RichDesign.check(answer, push: push, config: config, store: store, now: now)
        store.write(answer, file, keep: RichStore.maxDesigns)
        if let etag = got.etag { store.write(["e": etag], mark, keep: RichStore.maxDesigns) }
        return message
    }

    /// A picture of the design, kept under its checksum: used only when its bytes are exactly what the design signed.
    static func fetch(_ picture: [String: Any], _ config: RichConfig, _ store: RichStore, _ host: RichHost, _ tasks: RichTasks) throws {
        guard let sha = J.s(picture, "h"), let bytes = J.i(picture, "n") else { throw RichFailure.asset }
        let file = store.asset(sha)
        if let kept = try? Data(contentsOf: file), kept.count == bytes, RichSigning.hex(RichSigning.sha256(kept)) == sha { return }
        guard let request = config.request("v1/sdk/rich-push/assets/" + sha),
              let data = host.loader.fetch(request, max: bytes, image: true, holder: tasks).data, data.count == bytes,
              RichSigning.hex(RichSigning.sha256(data)) == sha, store.write(data, file, keep: 60) else { throw RichFailure.asset }
    }

    /// Puts the design into the notification: its words, its picture, and its buttons.
    static func compose(_ content: UNMutableNotificationContent, _ model: inout [String: Any], _ store: RichStore,
                        _ host: RichHost, _ now: Date) throws {
        content.title = (J.s(model, "t")) ?? content.title
        content.body = (J.s(model, "b")) ?? ""
        let template = (J.i(model, "k")) ?? 0
        if template == 1, let end = J.d(model, "e") {
            if end > now.timeIntervalSince1970 {
                // A push can't count down by itself: it says when, in the phone's own words ("Today at 18:00")
                content.subtitle = host.time(Date(timeIntervalSince1970: end))
            } else if let over = J.s(model, "eo"), !over.isEmpty {
                content.body = over
            }
        }
        if template == 2 { content.subtitle = (J.s(model, "pl")) ?? "" }
        var attachment: UNNotificationAttachment?
        if let first = J.l(model, "img").first {
            // A design's picture that can't be put on the notification: the push is shown plain, and says so
            guard let made = Self.attachment(first, store) else { throw RichFailure.asset }
            attachment = made
        } else if template == 2, let progress = J.d(model, "p"), let bar = bar(progress) {
            // No picture: the bar itself is the picture of the expanded notification (no thumbnail: too small to read)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            if (try? bar.write(to: file)) != nil {
                attachment = try? UNNotificationAttachment(identifier: "clikgate-bar", url: file,
                                                           options: [UNNotificationAttachmentOptionsThumbnailHiddenKey: true])
            }
        }
        if let attachment = attachment { content.attachments = [attachment] }
        // Buttons. With the app's content extension, the notification keeps its category and the expanded view sets
        // them; without, a category of their own is registered for exactly these buttons
        let buttons = J.l(model, "a")
        guard !buttons.isEmpty, !host.hasContentExtension(content.categoryIdentifier) else { return }
        var name = ""
        var actions: [UNNotificationAction] = []
        for button in buttons {
            guard let id = J.s(button, "i"), let title = J.s(button, "t") else { continue }
            let open = J.s(button, "k") == "open"
            name += id + "\n" + title + "\n" + (open ? "1" : "0") + "\n"
            actions.append(UNNotificationAction(identifier: actionPrefix + id, title: title, options: open ? [.foreground] : []))
        }
        let category = categoryPrefix + "b_" + RichSigning.hex(RichSigning.sha256(J.bytes(name)).prefix(8))
        var used = [category]
        for file in store.files(store.file("shown", "")) {
            if let other = store.read(file)?["cat"] as? String { used.append(other) }
        }
        host.register(UNNotificationCategory(identifier: category, actions: actions, intentIdentifiers: [], options: [.customDismissAction]), used)
        content.categoryIdentifier = category
        model["cat"] = category
    }

    /// The picture `picture` (as the design's record names it) as a notification's attachment, or nil. iOS attaches
    /// JPEG, PNG and GIF files; a picture of another kind (the dashboard keeps photos as WebP) is written out as a
    /// PNG first, which needs iOS 14.
    @_spi(ClikgateRichPush) public static func attachment(_ picture: [String: Any], _ store: RichStore) -> UNNotificationAttachment? {
        guard let sha = J.s(picture, "h"), var ext = J.s(picture, "x") else { return nil }
        // (An attachment's file is taken by the system: a copy, with the ending its type needs)
        let name = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var copy = name.appendingPathExtension(ext)
        if ext == "jpg" || ext == "png" || ext == "gif" {
            guard (try? FileManager.default.copyItem(at: store.asset(sha), to: copy)) != nil else { return nil }
        } else {
            ext = "png"
            copy = name.appendingPathExtension(ext)
            guard let data = try? Data(contentsOf: store.asset(sha)), let png = UIImage(data: data)?.pngData(),
                  (try? png.write(to: copy)) != nil else { return nil }
        }
        if let made = try? UNNotificationAttachment(identifier: "clikgate-image", url: copy) { return made }
        try? FileManager.default.removeItem(at: copy)
        return nil
    }

    /// What a rich push's categories and a button's action identifier start with.
    public static let categoryPrefix = "cg_rp_", actionPrefix = "cg."

    /// A progress bar as a picture (PNG, see-through around the bar, so it sits on light and dark alike).
    static func bar(_ progress: Double) -> Data? {
        let size = CGSize(width: 600, height: 120), track = CGRect(x: 24, y: 48, width: 552, height: 24)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
            UIColor(white: 0.5, alpha: 0.35).setFill()
            UIBezierPath(roundedRect: track, cornerRadius: 12).fill()
            guard progress > 0 else { return }
            var filled = track
            filled.size.width = max(24, track.width * CGFloat(min(1, progress)))
            // (A blue that stands out on white and on black: 4.6 to 1 and 4.5 to 1)
            UIColor(red: 0.10, green: 0.50, blue: 0.96, alpha: 1).setFill()
            UIBezierPath(roundedRect: filled, cornerRadius: 12).fill()
        }
    }

    // MARK: A flow push with an image

    /// The https image of a push Clikgate sent for a flow: `cg.i` (sent through APNs), or `fcm_options.image`
    /// (sent through Firebase, which marks it with `cg_t`). Nil for any other push.
    public static func imageURL(_ userInfo: [AnyHashable: Any]) -> URL? {
        let cg = userInfo["cg"] as? [AnyHashable: Any]
        let image: Any?
        if (cg?["t"] as? String) == "fp" {
            image = cg?["i"]
        } else if (userInfo["cg_t"] as? String) == "fp" {
            image = (userInfo["fcm_options"] as? [AnyHashable: Any])?["image"]
        } else {
            return nil
        }
        guard let s = image as? String, let url = URL(string: s), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    /// The push with its image attached (at most 5 MB, never in Low Data Mode), or as it came.
    static func image(_ request: UNNotificationRequest, _ host: RichHost, _ tasks: RichTasks) -> UNNotificationContent {
        guard let url = imageURL(request.content.userInfo),
              let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return request.content }
        let got = host.loader.fetch(URLRequest(url: url), max: 5_000_000, image: true, redirects: true, holder: tasks)
        guard let data = got.data, let ext = got.ext else { return request.content }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        guard (try? data.write(to: file)) != nil else { return request.content }
        if let attachment = try? UNNotificationAttachment(identifier: "clikgate-image", url: file) {
            content.attachments = [attachment]
        } else {
            try? FileManager.default.removeItem(at: file)
        }
        return content
    }
}

/// Everything outside the extension's own code, replaceable in tests.
struct RichHost: @unchecked Sendable {
    var store: () -> RichStore?
    var loader: RichLoader
    var now: () -> Date
    /// A moment as the phone says it ("Today at 18:00").
    var time: (Date) -> String
    /// True when the app has a Notification Content Extension for `category`.
    var hasContentExtension: (String) -> Bool
    /// Registers a category of buttons, keeping the app's own categories and those of ours still `used`.
    var register: (UNNotificationCategory, [String]) -> Void

    static let live = RichHost(
        store: { RichStore() },
        loader: .shared,
        now: { Date() },
        time: {
            let f = DateFormatter()
            f.dateStyle = .medium
            f.timeStyle = .short
            f.doesRelativeDateFormatting = true
            return f.string(from: $0)
        },
        hasContentExtension: { RichHost.contentExtension(for: $0, plugins: Bundle.main.bundleURL.deletingLastPathComponent()) },
        register: { category, used in
            let center = UNUserNotificationCenter.current(), wait = DispatchSemaphore(value: 0)
            center.getNotificationCategories { all in
                let prefix = ClikgateRichPushService.categoryPrefix + "b_"
                var kept: Set<UNNotificationCategory> = [category]
                for one in all where one.identifier != category.identifier && (!one.identifier.hasPrefix(prefix) || used.contains(one.identifier)) {
                    kept.insert(one)
                }
                center.setNotificationCategories(kept)
                // (Read back, so the system has them before the notification is handed over)
                center.getNotificationCategories { _ in wait.signal() }
            }
            _ = wait.wait(timeout: .now() + 2)
        }
    )

    /// Looks through the app's extensions (`plugins`: the folder this one is in) for a content extension whose
    /// Info.plist names `category`.
    static func contentExtension(for category: String, plugins: URL) -> Bool {
        guard !category.isEmpty else { return false }
        for bundle in (try? FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil)) ?? [] {
            guard bundle.pathExtension == "appex",
                  let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any],
                  let ext = J.o(info, "NSExtension"),
                  J.s(ext, "NSExtensionPointIdentifier") == "com.apple.usernotifications.content-extension" else { continue }
            let named = J.o(ext, "NSExtensionAttributes")?["UNNotificationExtensionCategory"]
            if named as? String == category || (named as? [String])?.contains(category) == true { return true }
        }
        return false
    }
}

/// Tells Clikgate what was kept for it (`POST /v1/sdk/rich-push/events`): one call, at most 100 events, each sent
/// until Clikgate has it (an event's ID makes a repeat count once). Events older than seven days are let go.
@_spi(ClikgateRichPush) public enum RichEvents {
    /// False when the call failed (what waits is left for the next time, which is later after each failure).
    @discardableResult
    public static func send(_ store: RichStore, _ loader: RichLoader, now: Date = Date()) -> Bool {
        guard let config = RichConfig(store.config) else { return true }
        var events: [[String: Any]] = [], files: [URL] = []
        for file in store.files(store.file("events", "")).prefix(RichStore.maxEvents) {
            guard now.timeIntervalSince(RichStore.date(file)) < RichStore.keptSeconds, let event = store.read(file) else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            events.append(event)
            files.append(file)
        }
        guard !events.isEmpty, var request = config.request("v1/sdk/rich-push/events", method: "POST") else { return true }
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["events": events])
        let status = loader.call(request, max: 4_096, store, now: now).status
        // (An answer that says these can't be taken, any `4xx` but "try later", isn't asked again either)
        guard status == 200 || status / 100 == 4, status != 408 else { return status != 0 }
        for file in files { try? FileManager.default.removeItem(at: file) }
        return true
    }
}

/// One push being made ready. Hands what to show to the system exactly once: the drawn design when it is ready in
/// time, else the push as it came.
public final class ClikgateRichPushJob: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((UNNotificationContent) -> Void)?
    private let request: UNNotificationRequest
    private let host: RichHost
    private let tasks = RichTasks()

    init(_ request: UNNotificationRequest, _ host: RichHost, _ handler: @escaping (UNNotificationContent) -> Void) {
        self.request = request
        self.host = host
        self.handler = handler
    }

    /// One push after the other: two that arrive together never ask for the same design or send the same events twice.
    static let queue = DispatchQueue(label: "com.clikgate.richpush")

    func start() {
        Self.queue.async { [self] in
            let made = ClikgateRichPushService.prepare(request, host: host, tasks: tasks)
            // What was drawn is kept, and counted as shown, only when the system took it
            if deliver(made.content) { made.kept?() }
            // What waits to be told to Clikgate goes now when it can; else the app sends it
            if !tasks.isStopped, let store = host.store() { RichEvents.send(store, host.loader, now: host.now()) }
        }
    }

    /// The system's time for the extension runs out (`serviceExtensionTimeWillExpire()`): the downloads stop and
    /// the push is shown as it came, unless it was shown already.
    public func expire() {
        tasks.stop()
        guard deliver(request.content), let push = RichPush.read(request.content.userInfo), J.s(push, "t") == "rp",
              let store = host.store() else { return }
        ClikgateRichPushService.fallback(push, store, RichFailure.timeout.reason, host.now())
    }

    /// Hands the content to the system once (the work and the system's deadline can race). False: it was shown already.
    @discardableResult
    func deliver(_ content: UNNotificationContent) -> Bool {
        lock.lock()
        let handler = self.handler
        self.handler = nil
        lock.unlock()
        guard let handler = handler else {
            // (What was attached after the push was shown isn't kept)
            for attachment in content.attachments { try? FileManager.default.removeItem(at: attachment.url) }
            return false
        }
        handler(content)
        return true
    }
}
