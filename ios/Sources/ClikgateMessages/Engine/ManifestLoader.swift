import Foundation

/// What the app tells the manifest call about itself.
final class MsgAppFacts: @unchecked Sendable {
    let appVersion: String?
    let language: String
    let languages: [String]
    let phoneLanguage: String

    init(appVersion: String?, language: String, languages: [String], phoneLanguage: String) {
        self.appVersion = appVersion
        self.language = language
        self.languages = languages
        self.phoneLanguage = phoneLanguage
    }
}

/// Asks for the manifest, reads it and keeps the last good one.
///
/// - **Small and cached.** The last manifest's ETag goes in `If-None-Match`; an unchanged manifest answers 304
///   and nothing else is downloaded.
/// - **Trusted for nothing a message says.** The manifest has no signature of its own. Each message in it carries
///   the organisation's own signature, checked with the keys built into the app (``MsgSigning``); a message that
///   fails is left out and reported, and the others are used. The manifest can list, order or withhold signed
///   messages, never change one.
/// - **Offline.** The last good manifest is kept on disk (per key mode) as it was received, and every message in
///   it is checked again when it is read back, so stored messages show offline within their signed time.
/// - **Languages in headers.** `Clikgate-App-Language`, `Clikgate-App-Languages` and `Clikgate-Phone-Language`;
///   never in the address, which reaches logs next to the installation id.
///
/// Every call runs on the work queue; `onManifest` is called there with each manifest read (from disk or the
/// network).
final class MsgManifestLoader: @unchecked Sendable {
    private let server: MsgServer
    private let queue: MsgWorkQueue
    private let gate: MsgGate
    private let guardian: MsgGuard
    private let signing: MsgSigning
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var etag: String?
    private var file: URL?
    private var inFlight = false
    private var generation = 0
    private var checked: Date?
    /// When Clikgate last answered the manifest call (written on the work queue, read on the main thread).
    var lastCheck: Date? {
        lock.lock(); defer { lock.unlock() }
        return checked
    }
    var onManifest: (@Sendable (MsgManifest) -> Void)?

    init(server: MsgServer, queue: MsgWorkQueue, gate: MsgGate, guardian: MsgGuard, signing: MsgSigning,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.server = server
        self.queue = queue
        self.gate = gate
        self.guardian = guardian
        self.signing = signing
        self.now = now
    }

    var currentETag: String? {
        lock.lock(); defer { lock.unlock() }
        return etag
    }

    // MARK: Disk

    /// Reads the manifest kept for this key mode and hands it on, each message checked again. Work queue.
    func restore(from url: URL) {
        lock.lock()
        file = url
        lock.unlock()
        let saved = MsgFile.read(url) as? [String: Any]
        // (While what the phone remembered is lost, the manifest is asked for again whole, not "if it changed")
        guard let text = saved?.at("body") as? String, let body = Data(base64Encoded: text), read(body, stored: true), !signing.isDamaged else { return }
        lock.lock()
        etag = saved?.at("etag") as? String
        lock.unlock()
    }

    /// Reads the kept manifest once more and hands it on (the app registered an action that a message was
    /// waiting for). Work queue.
    func reread() {
        lock.lock()
        let kept = file
        lock.unlock()
        if let kept = kept { restore(from: kept) }
    }

    /// Forgets the kept manifest (Clear cache in Test mode). Work queue.
    func forget() {
        lock.lock()
        etag = nil
        let target = file
        lock.unlock()
        if let target = target { try? FileManager.default.removeItem(at: target) }
    }

    // MARK: Network

    /// Asks for the manifest now (unless a request is already on its way). Nothing while the module may not use
    /// the network.
    func fetch(_ facts: MsgAppFacts) {
        queue.async { [self] in
            guard gate.mayUseNetwork else { return }
            lock.lock()
            guard !inFlight else { lock.unlock(); return }
            inFlight = true
            let tag = etag
            lock.unlock()
            var headers = ["Clikgate-App-Language": facts.language, "Clikgate-Phone-Language": facts.phoneLanguage,
                           "Accept": "application/json"]
            if !facts.languages.isEmpty { headers["Clikgate-App-Languages"] = facts.languages.prefix(100).joined(separator: ",") }
            if let tag = tag { headers["If-None-Match"] = tag }
            var query: [String: String] = [:]
            if let version = facts.appVersion { query["app_version"] = version.cut(50) }
            server.get("v1/sdk/inapp/manifest", query: query, headers: headers) { [self] response in
                queue.async { [self] in
                    received(response)
                    lock.lock()
                    inFlight = false
                    lock.unlock()
                }
            }
        }
    }

    private func received(_ response: MsgHTTPResponse?) {
        guard let response = response else { return MsgDebugLog.note(nil, "manifest: offline, the last one stays") }
        lock.lock()
        checked = now()
        lock.unlock()
        switch response.status {
        case 304:
            // Nothing new to read. What the signing check noted since the last manifest (a pairing) is written
            _ = signing.save()
            MsgDebugLog.note(nil, "manifest: no change")
        case 200:
            guard read(response.body, stored: false) else { return }
            let tag = response.etag
            lock.lock()
            etag = tag
            let target = file
            lock.unlock()
            let kept: [String: Any] = ["etag": tag ?? NSNull(), "body": response.body.base64EncodedString()]
            MsgFile.write(kept, to: target)
        default:
            if response.status == 401 || response.status == 403, let code = response.errorCode { server.report(serverError: code) }
            MsgDebugLog.note(nil, "manifest: answer \(response.status), the last one stays")
        }
    }

    /// Reads a manifest and hands it on. False when it can't be read (the last one stays), or when what the check
    /// must remember (a revoked key, the newest version of a message) couldn't be written: its off switches and
    /// settings are used then, its messages are not, and it isn't kept. The manifest that was kept before is
    /// deleted then (which needs no room on the disk): the next launch, which will not remember either, shows
    /// nothing old, and asks for the manifest whole.
    private func read(_ body: Data, stored: Bool) -> Bool {
        guard let manifest = try? MsgManifest.parse(body, signing: signing, now: now(), stored: stored) else {
            MsgDebugLog.note(nil, "manifest dropped: it can't be read; the last one stays")
            return false
        }
        let written = signing.save()
        if !written {
            manifest.entries = MsgEntries()
            forget()
        }
        for (ref, reason) in manifest.skipped { guardian.failed(reason, message: ref, site: .parse) }
        gate.setRemote(manifest.remoteState)
        onManifest?(manifest)
        return written
    }

    // MARK: Refreshing

    /// Asks again every `seconds` while running (the app in the foreground). Calling again restarts the count.
    func keepRefreshing(every seconds: Int, facts: @escaping @Sendable () -> MsgAppFacts) {
        lock.lock()
        generation += 1
        let mine = generation
        lock.unlock()
        let wait = Double(max(30, seconds))
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let current = self.generation == mine
            self.lock.unlock()
            guard current else { return }
            self.fetch(facts())
            self.keepRefreshing(every: seconds, facts: facts)
        }
    }

    /// Stops the regular checks (the app went to the background).
    func stopRefreshing() {
        lock.lock()
        generation += 1
        lock.unlock()
    }
}
