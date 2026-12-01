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

/// Asks for the manifest, checks it and keeps the last good one.
///
/// - **Small and cached.** The last manifest's ETag goes in `If-None-Match`; an unchanged manifest answers 304
///   and nothing else is downloaded.
/// - **Signed.** The body is checked against `Clikgate-Signature` before it is read. On Clikgate's own API only
///   the keys pinned in the SDK are trusted; a key id the SDK doesn't know asks the keys endpoint (at most once an
///   hour), whose answer counts only when a key the phone already trusts signed it. A manifest that fails is
///   dropped and the last good one stays in use.
/// - **Offline.** The last good manifest is kept on disk (per key mode) with its signature and checked again when
///   it is read back, so stored messages show offline within their schedule.
/// - **Languages in headers.** `Clikgate-App-Language`, `Clikgate-App-Languages` and `Clikgate-Phone-Language`;
///   never in the address, which reaches logs next to the installation id.
///
/// Every call runs on the work queue; `onManifest` is called there with each manifest read (from disk or the
/// network).
final class MsgManifestLoader: @unchecked Sendable {
    static let keysEverySeconds = 3_600.0
    /// How often the signed key list is asked for while manifests verify.
    static let keyListEverySeconds = 86_400.0

    private let server: MsgServer
    private let queue: MsgWorkQueue
    private let gate: MsgGate
    private let guardian: MsgGuard
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var keys: MsgManifestKeys
    private var keysFetchedAt: Date?
    /// When the key list was last asked for (kept with the manifest, so it is once a day across launches).
    private var keyListAskedAt: Date?
    private var etag: String?
    private var lastBody: Data?
    private var lastHeader: String?
    /// The host the kept manifest came from (what decides which keys count for it).
    private var lastHost: String?
    private var file: URL?
    private var inFlight = false
    private var generation = 0
    private(set) var lastCheck: Date?
    var onManifest: (@Sendable (MsgManifest) -> Void)?

    init(server: MsgServer, queue: MsgWorkQueue, gate: MsgGate, guardian: MsgGuard, keys: MsgManifestKeys = MsgManifestKeys(),
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.server = server
        self.queue = queue
        self.gate = gate
        self.guardian = guardian
        self.keys = keys
        self.now = now
    }

    var currentETag: String? {
        lock.lock(); defer { lock.unlock() }
        return etag
    }

    // MARK: Disk

    /// Reads the manifest kept for this key mode and hands it on when its signature still holds. Work queue.
    func restore(from url: URL) {
        lock.lock()
        file = url
        lock.unlock()
        let r = MsgReader(lenient: true), saved = MsgFile.read(url) as? [String: Any]
        guard let text = r.string(saved, "body"), let body = Data(base64Encoded: text), let header = r.string(saved, "signature") else { return }
        // A manifest kept from another API address is checked with the keys that address listed; one from
        // Clikgate's own API (or from nobody knows where) only with keys that are trusted
        let host = r.string(saved, "host")
        let own = MsgManifestKeys.isOwnAPI(host: host)
        lock.lock()
        keys.addFetched(MsgManifest.strings(saved?.at("keys")))
        keys.fetchedMade = r.number(saved, "keys_made") ?? 0
        if !own {
            keys.addFetched(MsgManifest.strings(saved?.at("listed")), trusted: false)
            keys.listedMade = r.number(saved, "listed_made") ?? 0
        }
        if let asked = r.number(saved, "keys_asked") { keyListAskedAt = Date(timeIntervalSince1970: asked) }
        let ring = keys
        lock.unlock()
        guard case .success = MsgManifestSignature.verify(body: body, header: header, keys: ring, ownAPI: own) else { return }
        lock.lock()
        etag = r.string(saved, "etag")
        lastBody = body
        lastHeader = header
        lastHost = host
        lock.unlock()
        read(body)
    }

    private func persist() {
        lock.lock()
        let target = file, body = lastBody, header = lastHeader, tag = etag, host = lastHost
        let fetched = keys.fetched, listed = keys.listed
        let made = keys.fetchedMade, listedMade = keys.listedMade, asked = keyListAskedAt?.timeIntervalSince1970 ?? 0
        lock.unlock()
        guard let target = target, let body = body, let header = header else { return }
        // Keys are kept in standard base64; base64URL reads both
        let saved: [String: Any] = ["etag": tag ?? NSNull(), "signature": header, "body": body.base64EncodedString(), "keys": fetched,
                                    "listed": listed, "host": host ?? NSNull(), "keys_made": made, "listed_made": listedMade,
                                    "keys_asked": asked]
        MsgFile.write(saved, to: target)
    }

    /// Forgets the kept manifest (Clear cache in Test mode). Work queue.
    func forget() {
        lock.lock()
        etag = nil
        lastBody = nil
        lastHeader = nil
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
            if let version = facts.appVersion { query["app_version"] = String(version.prefix(50)) }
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
        lastCheck = now()
        switch response.status {
        case 304:
            MsgDebugLog.note(nil, "manifest: no change")
            refreshKeys(host: response.host)   // the manifest held (and checked) still stands
        case 200:
            accept(response.body, header: response.headers["clikgate-signature"], etag: response.headers["etag"], host: response.host,
                   retried: false)
        default:
            if response.status == 401 || response.status == 403, let code = response.errorCode { server.report(serverError: code) }
            MsgDebugLog.note(nil, "manifest: answer \(response.status), the last one stays")
        }
    }

    private func accept(_ body: Data, header: String?, etag tag: String?, host: String?, retried: Bool) {
        lock.lock()
        let ring = keys
        lock.unlock()
        switch MsgManifestSignature.verify(body: body, header: header, keys: ring, ownAPI: MsgManifestKeys.isOwnAPI(host: host)) {
        case .success:
            lock.lock()
            etag = tag
            lastBody = body
            lastHeader = header
            lastHost = host
            lock.unlock()
            persist()
            read(body)
            refreshKeys(host: host)
        case .failure(.unknownKey(let id)):
            guard !retried else { return refuse("unknown signing key") }
            lock.lock()
            var recent = false
            if let fetched = keysFetchedAt { recent = now().timeIntervalSince(fetched) < Self.keysEverySeconds }
            if !recent {
                keysFetchedAt = now()
                keyListAskedAt = keysFetchedAt
            }
            lock.unlock()
            guard !recent else { return refuse("unknown signing key") }
            server.get("v1/sdk/inapp/keys") { [self] answer in
                queue.async { [self] in
                    if let answer = answer, answer.isSuccess {
                        // On Clikgate's own API the answer counts only when a key already trusted signed it
                        lock.lock()
                        keys.accept(answer: answer.body, signature: answer.headers["clikgate-signature"],
                                    ownAPI: MsgManifestKeys.isOwnAPI(host: host) || MsgManifestKeys.isOwnAPI(host: answer.host))
                        lock.unlock()
                    }
                    MsgDebugLog.note(nil, "manifest: asked for signing keys for \(id.prefix(40))")
                    accept(body, header: header, etag: tag, host: host, retried: true)
                }
            }
        case .failure:
            refuse("signature doesn't match")
        }
    }

    /// Once a day while manifests verify (a new one, or "no change"): the server's signed key list. A key it
    /// announces as the next one is trusted from then on, so a change of signing key reaches this phone without
    /// a new version of the app; asking only once a manifest names an unknown key would be too late, because the
    /// list is by then signed with that key.
    private func refreshKeys(host: String?) {
        let current = now()
        lock.lock()
        var due = true
        if let asked = keyListAskedAt { due = current.timeIntervalSince(asked) >= Self.keyListEverySeconds || asked > current }
        if due { keyListAskedAt = current }
        lock.unlock()
        guard due, gate.mayUseNetwork else { return }
        persist()
        server.get("v1/sdk/inapp/keys") { [self] answer in
            queue.async { [self] in
                guard let answer = answer, answer.isSuccess else { return }
                lock.lock()
                keys.accept(answer: answer.body, signature: answer.headers["clikgate-signature"],
                            ownAPI: MsgManifestKeys.isOwnAPI(host: host) || MsgManifestKeys.isOwnAPI(host: answer.host))
                lock.unlock()
                persist()
            }
        }
    }

    private func refuse(_ why: String) {
        MsgDebugLog.note(nil, "manifest dropped: \(why); the last one stays")
    }

    private func read(_ body: Data) {
        let manifest: MsgManifest
        do {
            manifest = try MsgManifest.parse(body)
        } catch {
            return refuse("unreadable")
        }
        for (ref, reason) in manifest.skipped { guardian.failed(reason, message: ref, site: .parse) }
        gate.setRemote(manifest.remoteState)
        onManifest?(manifest)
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
