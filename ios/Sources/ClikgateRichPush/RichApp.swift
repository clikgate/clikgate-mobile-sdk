import Foundation
import UIKit
@preconcurrency import UserNotifications
#if !CLIKGATE_POD_SINGLE_MODULE
@_spi(ClikgateEngage) import Clikgate
@_spi(ClikgateRichPush) import ClikgateRichPushService
#endif

/// The app's side of rich pushes. Its files are the ones the notification extensions use (the App Group's
/// `Clikgate/rich` folder): `config.json` (written here), `shown/` (what the service extension drew), `events/`
/// (what waits to be told to Clikgate), `taps/` (the slide the expanded view was tapped on). The folder, the calls
/// and the checks are the service extension's own code (`ClikgateRichPushService`), used here too. Everything but
/// a tap's own work runs on one queue, one thing at a time.
final class RichApp: @unchecked Sendable {
    /// Everything outside, replaceable in tests.
    struct Host: @unchecked Sendable {
        var root: (String?) -> URL?
        /// Calls back with the request context, or with the code of why the SDK may not call Clikgate now.
        var context: (@escaping @Sendable (ClikgateRequestContext?, String?) -> Void) -> Void
        /// Calls back once the first install is done (or the core's wait for it ended).
        var installed: (@escaping @Sendable () -> Void) -> Void
        var loader: RichLoader
        var now: @Sendable () -> Date
        /// The app's extensions: each one's Info.plist.
        var plugins: () -> [[String: Any]]
        var appId: () -> String
        var languages: () -> [String]
        /// The notifications on the phone: their identifiers and what they carry (waited for).
        var delivered: () -> [(String, [AnyHashable: Any])]
        var remove: ([String]) -> Void
        /// Takes back notifications that wait for their time (a "Remind me later").
        var removePending: ([String]) -> Void
        var add: (UNNotificationRequest) -> Void
        var register: ([UNNotificationCategory]) -> Void
        var open: @MainActor (URL) -> Void
        var observe: (@escaping @Sendable () -> Void) -> Void
        var report: AddOnReport.Host
    }

    static let live = RichApp(host: .live)
    static let categories = ["cg_rp_big_image", "cg_rp_countdown", "cg_rp_progress", "cg_rp_carousel"]
    /// A round of calls a minute at most, however often the app comes to the front.
    static let minGap = 60.0

    let queue = DispatchQueue(label: "com.clikgate.richpush")
    private let lock = NSLock()
    private let host: Host
    private var root: URL?
    private var keys: [String] = []
    private var started = false
    private var last = 0.0
    private var handler: (@MainActor (ClikgateRichPushAction) -> Bool)?

    init(host: Host) {
        self.host = host
    }

    func setHandler(_ handler: @escaping @MainActor (ClikgateRichPushAction) -> Bool) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    func install(keys: [String], group: String?) -> Bool {
        guard let root = host.root(group) else { return false }
        lock.lock()
        self.root = root
        self.keys = keys
        let first = !started
        started = true
        lock.unlock()
        guard first else { return true }
        // The categories the pushes come with: each tells the app when its notification is swiped away
        host.register(Self.categories.map { UNNotificationCategory(identifier: $0, actions: [], intentIdentifiers: [], options: [.customDismissAction]) })
        let work: @Sendable () -> Void = { [self] in refresh() }
        host.observe(work)
        work()
        return true
    }

    /// What this build can draw: nothing without the service extension; the carousel only with the content
    /// extension too. An extension counts when it names the same App Group.
    func capabilities() -> [String] {
        var service = false, content = false
        for info in host.plugins() where info[RichStore.groupKey] != nil {
            let ext = J.o(info, "NSExtension"), point = J.s(ext, "NSExtensionPointIdentifier")
            if point == "com.apple.usernotifications.service" { service = true }
            let named = J.o(ext, "NSExtensionAttributes")?["UNNotificationExtensionCategory"]
            if point == "com.apple.usernotifications.content-extension",
               (named as? [String])?.contains(Self.categories[3]) == true || named as? String == Self.categories[3] { content = true }
        }
        guard service else { return [] }
        return ["big_image", "countdown", "progress", "buttons", "cleanup"] + (content ? ["carousel"] : [])
    }

    private var store: RichStore? {
        lock.lock(); defer { lock.unlock() }
        return root.map(RichStore.init(root:))
    }

    // MARK: Each time the app opens

    /// Leaves the extensions what they need, reports the add-on when that is due, applies the clean-ups Clikgate
    /// has for this installation, sends what waits and fetches the designs the phone doesn't hold. Nothing when
    /// the SDK may not call Clikgate.
    func refresh(afterInstall: Bool = false) {
        host.context { [self] ctx, code in
            queue.async { self.round(ctx, code, afterInstall) }
        }
    }

    private func round(_ ctx: ClikgateRequestContext?, _ code: String?, _ afterInstall: Bool) {
        guard let store = store else { return }
        let file = store.file("", "config.json")
        guard let ctx = ctx else {
            // The SDK may not call Clikgate (opted out, consent asked for again, switched off, its key refused):
            // the extensions are left nothing to ask Clikgate with, and draw nothing. Not when it only isn't ready
            // yet, or couldn't tell
            let waiting = [ClikgateError.installPending, ClikgateError.notConfigured, ClikgateError.installInProgress,
                           ClikgateError.timeout, ClikgateError.networkError]
            if let code = code, !waiting.contains(code) { try? FileManager.default.removeItem(at: file) }
            // Before the first install: once more after it
            if !afterInstall, code == ClikgateError.installPending { host.installed { [self] in refresh(afterInstall: true) } }
            return
        }
        lock.lock()
        let keys = self.keys
        lock.unlock()
        var json: [String: Any] = ["key": ctx.sdkKey, "base": ctx.apiBaseUrl.absoluteString, "sv": ctx.sdkVersion,
                                   "inst": ctx.installationId, "app": host.appId(), "keys": keys, "lang": host.languages()]
        json["nv"] = ctx.nativeSdkVersion
        if (store.read(file) as NSDictionary?) != json as NSDictionary { store.write(json, file) }
        guard let config = RichConfig(json) else { return }
        let now = host.now()
        AddOnReport(addon: "rich_push", version: ClikgateRichPush.version, file: store.file("", "addon.json"), store: store, host: host.report)
            .reportIfDue(capabilities(), config, host.loader)
        // (After a call that failed nothing more is asked in this round, and the next one waits longer than the minute)
        guard abs(now.timeIntervalSince1970 - last) >= Self.minGap, cleanUps(store, config, now) else { return }
        last = now.timeIntervalSince1970
        if RichEvents.send(store, host.loader, now: now) { warm(store, config, now) }
    }

    /// `GET /v1/sdk/rich-push/designs`: the app's live designs. The ones the phone doesn't hold yet are fetched,
    /// checked as a push's design is, and kept, so a push is drawn without a call. Not in Low Data Mode.
    private func warm(_ store: RichStore, _ config: RichConfig, _ now: Date) {
        let file = store.file("", "designs.json"), note = store.read(file)
        // One design is asked for again each hour at most, kept or not: its answer carries the keys the
        // organisation revoked, which a phone that holds every design would never hear of. The list is asked for
        // whole then, not "if it changed"
        var again = abs(now.timeIntervalSince1970 - (J.d(note, "at") ?? 0)) >= 3_600
        let asked = again
        var request = config.request("v1/sdk/rich-push/designs")
        if !again { request?.setValue(J.s(note, "etag"), forHTTPHeaderField: "If-None-Match") }
        let answer = host.loader.call(request, max: 65_536, store, now: now)
        guard let data = answer.data, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        var live: [String] = []
        for one in J.l(json, "designs").prefix(20) {
            guard let id = J.s(one, "id"), RichStore.safe(id), let version = J.i(one, "version") else { continue }
            var variants: [String?] = ((one["variants"] as? [String]) ?? []).filter { RichStore.safe($0) }.prefix(5).map { $0 }
            if variants.isEmpty { variants = [nil] }
            for variant in variants {
                let kept = store.design(id, version, variant)
                live.append(kept.lastPathComponent)
                if !again, FileManager.default.fileExists(atPath: kept.path) { continue }
                var push: [String: Any] = ["m": id, "v": version]
                push["a"] = variant
                do {
                    try ClikgateRichPushService.design(push, config, store, host.loader, nil, now, saving: true, again: again)
                    again = false
                } catch let failure as RichFailure where failure.reason == "design_unavailable" {
                    // No answer: the list is asked for again the next time, and nothing more now
                    return
                } catch {
                    // One that doesn't pass its check isn't kept (and not asked for again until the list changes)
                }
            }
        }
        // A design Clikgate no longer lists (ended, withdrawn) isn't kept: a push that names it asks Clikgate
        for kept in store.files(store.file("designs", "")) where !live.contains(kept.lastPathComponent) {
            try? FileManager.default.removeItem(at: kept)
        }
        var next: [String: Any] = ["at": asked ? now.timeIntervalSince1970 : (J.d(note, "at") ?? 0)]
        next["etag"] = answer.etag
        store.write(next, file)
    }

    // MARK: Clean-ups

    /// `GET /v1/sdk/rich-push/cleanups`: the clean-ups of the last seven days for this installation, each applied
    /// once to a notification that is still on the phone. An unchanged list (`304`) costs nothing more. False
    /// when the call failed.
    private func cleanUps(_ store: RichStore, _ config: RichConfig, _ now: Date) -> Bool {
        let file = store.file("", "cleanups.json")
        var request = config.request("v1/sdk/rich-push/cleanups")
        request?.setValue(J.s(store.read(file), "etag"), forHTTPHeaderField: "If-None-Match")
        let answer = host.loader.call(request, max: 65_536, store, now: now)
        guard answer.status != 0 else { return false }
        guard let data = answer.data, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return true }
        for one in J.l(json, "cleanups").prefix(100) {
            guard let group = J.s(one, "g"), RichStore.safe(group) else { continue }
            apply(group, done: J.s(one, "c") == "done", store)
        }
        if let etag = answer.etag { store.write(["etag": etag], file) }
        return true
    }

    /// Takes the notification of `group` down, or sets it to its signed "done" words. Only a notification that is
    /// on the phone and that the service extension drew is touched, and only once.
    func apply(_ group: String, done: Bool, _ store: RichStore) {
        // A "Remind me later" that waits for its time is taken back too: the person did what it would ask for
        host.removePending([group])
        let file = store.shown(group)
        var shown: [String] = []
        for (id, info) in host.delivered() where J.s(RichPush.read(info), "g") == group { shown.append(id) }
        guard let model = store.read(file) else {
            // Not drawn by the add-on (a plain push): "take it down" still does
            if !done, !shown.isEmpty { host.remove(shown) }
            return
        }
        try? FileManager.default.removeItem(at: file)
        guard !shown.isEmpty else { return }
        host.remove(shown)
        if done, let title = J.s(model, "dt") {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = J.s(model, "db") ?? ""
            content.threadIdentifier = group
            host.add(UNNotificationRequest(identifier: group, content: content, trigger: nil))
        }
        let reason = done ? "done" : "dismiss"
        store.addEvent("rich_push_cleaned", model, once: reason, extra: ["reason": reason], now: host.now())
    }

    /// A background push that says "take it down" (`cg.t` is `rpc`, `cg.c` is `dismiss`).
    func cleanUp(_ userInfo: [AnyHashable: Any], _ completion: @escaping @Sendable () -> Void) -> Bool {
        guard let push = RichPush.read(userInfo), J.s(push, "t") == "rpc", let group = J.s(push, "g") else { return false }
        guard let store = store, J.s(push, "c") == "dismiss" else {
            completion()
            return true
        }
        queue.async { [self] in
            apply(group, done: false, store)
            // The system is answered as soon as the notification is down; telling Clikgate follows
            DispatchQueue.main.async(execute: completion)
            RichEvents.send(store, host.loader, now: host.now())
        }
        return true
    }

    // MARK: Taps

    @MainActor
    func handle(_ content: UNNotificationContent, action: String) -> Bool {
        // (Without the App Group nothing is known of the notification: the app handles the tap as its own)
        guard let push = RichPush.read(content.userInfo), J.s(push, "t") == "rp", let store = store else { return false }
        let group = J.s(push, "g") ?? "", now = host.now()
        // What was drawn for this very push: a record of an earlier one of its group isn't this notification's
        var model = store.read(store.shown(group))
        if J.s(model, "d") != J.s(push, "d") { model = nil }
        // What the events name: the design as it was drawn, else as the push names it (a plain fallback)
        let ids = model ?? push
        var run: [String: Any]?
        var button: [String: Any]?
        if action == UNNotificationDismissActionIdentifier {
            store.addEvent("rich_push_dismissed", ids, once: "", now: now)
        } else if action == UNNotificationDefaultActionIdentifier {
            // A tap on a slide of the expanded view (noted by it a moment ago), else on the notification itself
            let tapFile = store.file("taps", group + ".json"), tap = store.read(tapFile)
            try? FileManager.default.removeItem(at: tapFile)
            var extra: [String: Any] = [:]
            run = J.o(model, "x")
            if let slide = J.s(tap, "s"), let at = J.d(tap, "at"), abs(now.timeIntervalSince1970 - at) < 60,
               let found = J.l(model, "s").first(where: { J.s($0, "i") == slide }) {
                extra["slide_id"] = slide
                run = J.o(found, "x") ?? run
            }
            // A push shown plain: its own link, for the app's handler alone (a page of the app, or an address)
            if model == nil, let link = J.s(push, "l") { run = ["k": "deep_link", link.hasPrefix("/") ? "p" : "u": link] }
            store.addEvent("rich_push_opened", ids, once: String(Int(now.timeIntervalSince1970)), extra: extra, now: now)
        } else if action.hasPrefix("cg."), let found = J.l(model, "a").first(where: { J.s($0, "i") == String(action.dropFirst(3)) }) {
            button = found
            var extra: [String: Any] = ["button_id": found["i"] ?? ""]
            extra["answer"] = found["w"]
            store.addEvent("rich_push_button", ids, once: String(action.dropFirst(3)), extra: extra, now: now)
            run = J.o(found, "x")
            if J.s(found, "k") == "remind_later", let hours = J.i(found, "h"), let model = model {
                remind(content, model, hours: hours, store, now)
            }
        } else {
            return true
        }
        perform(run, button)
        queue.async { [self] in RichEvents.send(store, host.loader, now: host.now()) }
        return true
    }

    /// "Remind me later": the same notification again after `hours`, made on the phone (no network, no new push).
    /// Not when that moment is past the push's own end, the design's signed end or a countdown's end; a clean-up
    /// that comes first takes it back.
    func remind(_ content: UNNotificationContent, _ model: [String: Any], hours: Int, _ store: RichStore, _ now: Date) {
        guard hours >= 1, let again = content.mutableCopy() as? UNMutableNotificationContent, let group = J.s(model, "g") else { return }
        let fire = now.timeIntervalSince1970 + Double(hours) * 3_600, countdown = J.i(model, "k") == 1
        for key in ["xe", "na", "e"] where key != "e" || countdown {
            if let end = J.d(model, key), fire >= end { return }
        }
        // (A countdown said when it ends as of the day it came, "Today at 18:00": not said again on another day)
        if countdown { again.subtitle = "" }
        again.attachments = []
        if let first = J.l(model, "img").first, let attachment = ClikgateRichPushService.attachment(first, store) {
            again.attachments = [attachment]
        }
        host.add(UNNotificationRequest(identifier: group, content: again,
                                       trigger: UNTimeIntervalNotificationTrigger(timeInterval: Double(hours) * 3_600, repeats: false)))
    }

    @MainActor
    private func perform(_ action: [String: Any]?, _ button: [String: Any]?) {
        let kind = ClikgateRichPushAction.Kind(rawValue: J.s(action, "k") ?? "") ?? .close
        guard action != nil || button != nil else { return }
        var data: [String: String] = [:]
        for (name, value) in J.o(action, "q") ?? [:] { data[name] = (value as? String) ?? (value as? NSNumber)?.stringValue }
        let url = J.s(action, "u").flatMap(URL.init(string:))
        let made = ClikgateRichPushAction(kind: kind, path: J.s(action, "p"), data: data, url: url,
                                          messageId: J.s(action, "m"), key: J.s(action, "n"),
                                          buttonId: J.s(button, "i"), answer: J.s(button, "w"))
        lock.lock()
        let handler = self.handler
        lock.unlock()
        if handler?(made) != true, kind == .web, let url = url, url.scheme == "https" { host.open(url) }
    }
}

extension RichApp.Host {
    static let live = RichApp.Host(
        root: { RichStore(group: $0)?.root },
        context: { done in
            Task {
                do {
                    done(try await Clikgate.shared.requestContext(wait: true), nil)
                } catch {
                    done(nil, (error as? ClikgateError)?.code)
                }
            }
        },
        installed: { done in
            Task {
                _ = try? await Clikgate.shared.attribution()
                done()
            }
        },
        loader: .shared,
        now: { Date() },
        plugins: {
            var out: [[String: Any]] = []
            guard let dir = Bundle.main.builtInPlugInsURL else { return out }
            for bundle in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                if let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any] { out.append(info) }
            }
            return out
        },
        appId: { Bundle.main.bundleIdentifier ?? "" },
        // The app's language first (what it is shown in), then the person's own
        languages: { Array((Bundle.main.preferredLocalizations.filter { $0 != "Base" } + Locale.preferredLanguages).prefix(6)) },
        delivered: {
            let wait = DispatchSemaphore(value: 0)
            let found = Found()
            UNUserNotificationCenter.current().getDeliveredNotifications { all in
                found.all = all.map { ($0.request.identifier, $0.request.content.userInfo) }
                wait.signal()
            }
            // (The system answers at once; never waited for without an end)
            _ = wait.wait(timeout: .now() + 5)
            return found.all
        },
        remove: { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: $0) },
        removePending: { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: $0) },
        add: { UNUserNotificationCenter.current().add($0, withCompletionHandler: nil) },
        register: { ours in
            let center = UNUserNotificationCenter.current()
            center.getNotificationCategories { all in
                // The app's own categories stay; one of ours that is there already (with its buttons) stays as it is
                var kept = all
                for category in ours where !all.contains(where: { $0.identifier == category.identifier }) { kept.insert(category) }
                if kept.count != all.count { center.setNotificationCategories(kept) }
            }
        },
        open: { UIApplication.shared.open($0, options: [:], completionHandler: nil) },
        observe: { run in
            _ = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in run() }
        },
        report: .live
    )
}

/// What the system answered, carried back to the queue that waits for it.
private final class Found: @unchecked Sendable {
    var all: [(String, [AnyHashable: Any])] = []
}
