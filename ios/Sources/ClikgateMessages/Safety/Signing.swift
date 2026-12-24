import CryptoKit
import Foundation

/// One of the organisation's own public keys, as the app carries it: `cgpk_<role>_<body>`.
///
/// The body is lowercase base32 without padding of an algorithm byte (1: Ed25519, 2: ECDSA P-256), the key (32
/// bytes, or X and Y of 32 bytes each) and four bytes of checksum over the prefix, the algorithm and the key, so a
/// test key can't be relabelled live by hand. The key's id is worked out from the key itself; nobody assigns it.
final class MsgSigningKey: @unchecked Sendable {
    /// The roles, in the order of their numbers: live and backup keys sign Live messages, a test key Test ones.
    static let roles = "live backup test"

    let role: Int
    let id: String
    /// What the key's id is kept under once the key is revoked (`#` and the id: no message's id can be that).
    let mark: String
    private let isP256: Bool
    private let bytes: Data

    /// Nil unless `text` is a public key in exactly the published form (for P-256, also a point on the curve).
    init?(_ text: String) {
        let parts = text.components(separatedBy: "_")
        guard parts.count == 3, parts[0] == "cgpk", let role = MsgWords.index(of: parts[1], in: Self.roles),
              let body = MsgSigning.base32(parts[2]), body.count == 37 || body.count == 69,
              var checked = ("cgpk_" + parts[1] + "_").data(using: .utf8) else { return nil }
        let end = body.count - 4, named = body.subdata(in: 0..<end)
        checked.append(named)
        isP256 = end == 65
        // Ed25519: the 32 bytes. P-256: X and Y behind the byte that says "a whole point", the form whose reader
        // refuses a point that isn't on the curve
        var key = named
        if isP256 { key[0] = 4 } else { key = body.subdata(in: 1..<end) }
        bytes = key
        self.role = role
        id = MsgSigning.base32(MsgDigest.sha256(named))
        mark = "#" + id
        guard body[0] == (isP256 ? 2 : 1), MsgDigest.sha256(checked).subdata(in: 0..<4) == body.subdata(in: end..<end + 4),
              !isP256 || (try? P256.Signing.PublicKey(x963Representation: bytes)) != nil else { return nil }
    }

    /// True when `signature` (64 bytes) is this key's signature of a document with `digest` for `purpose`. A key
    /// never signs a document itself: it signs four short lines that name the purpose, the key and the digest.
    func verifies(_ signature: Data, purpose: String, digest: String) -> Bool {
        guard let input = ["clikgate-signature-v1", purpose, id, digest, ""].joined(separator: "\n").data(using: .utf8) else { return false }
        if isP256 {
            // R and S, over the SHA-256 of the input; a high S counts as much as a low one
            guard let key = try? P256.Signing.PublicKey(x963Representation: bytes),
                  let made = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
            return key.isValidSignature(made, for: input)
        }
        return (try? Curve25519.Signing.PublicKey(rawRepresentation: bytes))?.isValidSignature(signature, for: input) == true
    }
}

/// The check every message passes before it can show: it carries the organisation's own signature, made on the
/// organisation's own servers with a key whose public half is built into this app.
///
/// There is no key of Clikgate's to trust, and nothing beside the signed text can change a message. What is checked,
/// in this order: the signature (by a key of this app that isn't revoked and fits the key mode); that the signed
/// text is a message for this mode and this app, the one its entry names; when it is a preview, that it names this
/// very phone; that it isn't past its end; and that it isn't an older version than one this phone has seen. A
/// revocation notice counts only when one of the app's backup keys signed it, and the key it names is then refused
/// for good.
///
/// Two more things carry the organisation's signature and are checked the same way: a withdrawal notice, which
/// takes a message away for good up to the version it names, and the organisation's settings, which decide the
/// limits (a day, a week, pop-ups in a session) and whether the built-in quiet words apply.
///
/// What is kept: the revoked keys (never cleared) and the newest version seen of each message (a withdrawal
/// raises it), in a file of the key mode outside the cache the system may empty. Nothing the module does deletes
/// it. The phone's pairing with the dashboard is kept in the same file, for the SDK key it was made with, and so
/// are the signed settings the phone holds (their signed text and their signatures), with their version.
final class MsgSigning: @unchecked Sendable {
    /// Why a signature didn't hold, in the order of the numbers ``check(_:showNow:now:stored:notice:)`` answers with.
    static let details = "malformed unknown_key key_revoked wrong_mode bad_signature wrong_app expired older_version wrong_device"
    static let maxKeys = 8
    static let maxBytes = 1_048_576
    /// The newest version of at least this many messages is remembered. Past that, the message with the lowest id
    /// is let go for each new one: ids are made in the order of time, so that is the message that was made first
    /// (not the one whose version was seen longest ago).
    static let maxVersions = 10_000
    /// How long a phone stays paired with the dashboard after it was paired or last took a preview: 90 days.
    static let pairingSeconds = 7_776_000.0
    /// The last moment a document can name (the end of the year 9999).
    private static let lastSecond = 253_402_300_799.0
    /// A signature that names one of the app's keys and doesn't hold never comes from the organisation. Once one
    /// manifest has brought this many, the rest of its signatures aren't worked through, so whoever sends them
    /// can't keep the phone busy checking.
    static let maxFailures = 24

    private let lock = NSLock()
    private let identifier: String
    private let isAndroid: Bool
    private var keys = ContiguousArray<MsgSigningKey>()
    private var isTest = false
    /// The phone's own preview ID while the dashboard is paired with it (the phone made it itself when it was
    /// paired: Clikgate learns it and never chooses it); nil while it isn't.
    private var previewId: String?
    /// What the preview ID is kept under in the mode's file: `#` and the SDK key's mode and fingerprint, so a
    /// pairing is only ever its own key's (no key's id and no message's id is that). Until when the pairing lasts
    /// (seconds) is kept under the same with `+` after it.
    private var pairKey = "#"
    private var pairedUntil = 0.0
    private var file: URL?
    /// What is remembered for good, as it is written: `true` under `#` and the id of each revoked key, the
    /// newest version seen under each message's id, and the phone's preview ID while it is paired.
    private var kept: [String: Any] = [:]
    private var changed = false
    /// The mode's file is there but couldn't be read: what the phone remembered (the revoked keys, the newest
    /// versions) is lost. 1: nothing this phone kept is shown; 2: a manifest from the network is being checked, and
    /// once what it brought is written the phone remembers again.
    private var damaged = 0
    /// How many signatures by keys of the app didn't hold since the last manifest was finished (``save()``).
    private var failures = 0
    /// The key whose signature the last check accepted (the shared test vectors name it).
    private(set) var lastKeyId: String?
    /// What the version of the signed settings is remembered under, and the settings themselves as the phone holds
    /// them (no message's id can be that).
    static let settingsId = "~settings"
    static let settingsKept = "~signed"
    /// Whether this phone had accepted signed settings before the last check: one that has never goes back to
    /// trusting unsigned limits.
    private(set) var settingsSeen = false

    /// `identifier`: the app's bundle identifier, as the system gives it. `isAndroid`: the app counts as an
    /// Android app (the shared test vectors are checked as one too).
    init(identifier: String = Bundle.main.bundleIdentifier ?? "", isAndroid: Bool = false) {
        self.identifier = identifier
        self.isAndroid = isAndroid
    }

    // MARK: Setup

    /// The organisation's public keys built into the app, at most eight, each once. One that can't be read is
    /// left out.
    func setKeys(_ texts: [String]) {
        var taken = ContiguousArray<MsgSigningKey>()
        for text in texts where taken.count < Self.maxKeys {
            guard let key = MsgSigningKey(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                MsgDebugLog.note(nil, "a signing key that can't be read was left out")
                continue
            }
            var isNew = true
            for other in taken where other.id == key.id { isNew = false }
            if isNew { taken.append(key) }
        }
        lock.lock()
        keys = taken
        lock.unlock()
    }

    /// True once the app has a key, and, once the key mode is known, a key of that mode (live or backup for Live,
    /// test for Test): without one no message can be trusted, and the module stays off.
    var hasKeys: Bool {
        lock.lock(); defer { lock.unlock() }
        for key in keys where file == nil || (key.role == 2) == isTest { return true }
        return false
    }

    /// The ids of the keys the app trusts (for "Check my setup").
    var keyIds: [String] {
        lock.lock(); defer { lock.unlock() }
        var ids: [String] = []
        for key in keys { ids.append(key.id) }
        return ids
    }

    /// The key mode and where this mode's revoked keys and newest versions are kept, with the phone's pairing
    /// for this SDK key (`key`: the mode and a fingerprint of the SDK key): a phone that was paired in an earlier
    /// launch is a preview phone still, with the preview ID it made then, while the pairing lasts (one that
    /// would last longer than a pairing can doesn't count: the phone's clock was set back). Off the main thread.
    func use(file: URL, test: Bool, key: String = "", now: Date = Date()) {
        let saved = MsgFile.read(file) as? [String: Any]
        let lost = saved == nil && FileManager.default.fileExists(atPath: file.path)
        lock.lock()
        self.file = file
        isTest = test
        kept = saved ?? [:]
        // (A file that was lost is written again with the next manifest)
        changed = lost
        damaged = lost ? 1 : 0
        pairKey = "#" + key
        let id = kept[pairKey] as? String, until = (kept[pairKey + "+"] as? NSNumber)?.doubleValue ?? 0
        let left = until - now.timeIntervalSince1970
        if previewId != nil {
            // Paired before the file was read: kept in it from now on
            keepPairing()
        } else if left > 0, left <= Self.pairingSeconds, Self.isPreviewId(id) {
            previewId = id
            pairedUntil = until
        }
        lock.unlock()
    }

    /// The dashboard was paired with this phone, a test build or the store's app (`id`: the phone's own preview
    /// ID, made on the phone for this pairing). Only a paired phone is shown a preview (one signed for its ID),
    /// sends its picture of one, or is asked to show a message now. The phone stays a preview phone, with this
    /// ID, for ``pairingSeconds`` after it was paired or last took a preview, or until it is paired again: the
    /// pairing is written with the next ``save()``.
    func setPaired(_ value: Bool, id: String = "", now: Date = Date()) {
        lock.lock()
        previewId = value ? id : nil
        pairedUntil = now.timeIntervalSince1970 + Self.pairingSeconds
        keepPairing()
        lock.unlock()
    }

    /// Notes the pairing, and until when it lasts, for the mode's file. With the lock held.
    private func keepPairing() {
        kept[pairKey] = previewId
        kept[pairKey + "+"] = pairedUntil
        // (What an earlier build kept beside the pairing, a choice that no longer exists: taken out, never read)
        kept[pairKey + "v"] = nil
        changed = true
    }

    /// The phone's preview ID while it is paired.
    var pairedId: String? {
        lock.lock(); defer { lock.unlock() }
        return previewId
    }

    /// True while the click `click` of a pairing link has had no answer on this phone, in this launch or an
    /// earlier one (false as well before the mode's file was read: what it says of the click isn't known yet).
    /// `take`: it has its answer now, which is remembered for good (written with the next ``save()``).
    func isOpen(_ click: String, take: Bool = false) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return (take || file != nil) && note("#" + click, keep: take)
    }

    /// True when `key` isn't remembered. `keep`: it is from now on, for good (written with the next ``save()``).
    /// With the lock held.
    private func note(_ key: String, keep: Bool = true) -> Bool {
        if kept[key] != nil { return false }
        if keep {
            kept[key] = true
            changed = true
        }
        return true
    }

    /// True while what this phone remembered is lost (its file was damaged) and no manifest from the network has
    /// been checked since: the manifest it kept is asked for again whole, and nothing of it is shown meanwhile.
    var isDamaged: Bool {
        lock.lock(); defer { lock.unlock() }
        return damaged != 0
    }

    /// What this phone is to the dashboard. 0: not paired. 1: paired, with a live key (the store's app). 2: paired,
    /// with a test key.
    var pairing: Int {
        lock.lock(); defer { lock.unlock() }
        return previewId == nil || pairedUntil <= Date().timeIntervalSince1970 ? 0 : (isTest ? 2 : 1)
    }

    /// A phone the dashboard is paired with, whatever its key.
    var isPaired: Bool { pairing > 0 }

    /// A test phone the dashboard is paired with: the Test mode tools ("Show now" of any Test message, starting
    /// the limits again) are for it alone.
    var isPairedTest: Bool { pairing > 1 }

    // MARK: The check

    /// Checks one message of a manifest (`entry`: what the manifest lists it as, with its signed text and its
    /// signatures). Answers the signed text, read: everything about the message comes from it, and it is shown
    /// only from its `not_before` and before its `not_after`. One message is handed on without the two: the
    /// published Test message that `showNow` names, on a paired test phone, which may be shown outside the time
    /// it was signed for (nothing else ever is, and a preview never). Or nil, and why: a number in ``details``,
    /// or -1 for a message to let go without a word (one whose end passed while it was kept, a preview kept from
    /// an earlier pairing). `stored`: the manifest is one this phone kept, read back.
    ///
    /// `notice` 1: `entry` is a revocation notice of a manifest, taken in before its messages are read. A notice
    /// counts only when one of the app's backup keys signed it and it names one of the app's main keys: that key is
    /// then refused for good. Anything else has no effect, so nobody but the organisation can issue one. (The
    /// answer is always nil; its number is -2 when the notice revoked a key that wasn't revoked before.)
    ///
    /// `notice` 2: `entry` is a withdrawal notice, taken in after the revocations. One that a key of the phone's
    /// mode signed, for this mode, takes a message away up to the version it names: the phone remembers the version
    /// after it, so every version up to it is refused as older, for good, also when it is offered again without
    /// the notice. Anything else has no effect. (The answer is always nil.)
    ///
    /// `notice` 3: `entry` is the organisation's signed settings, taken in after the withdrawals (nil: the ones this
    /// phone holds). They count
    /// when a key of the phone's mode signed them, for this mode, they haven't ended, and they aren't an older
    /// version than the phone has seen: the answer is then the signed text, read, and (unless `stored`) the
    /// phone holds them from now on: their signed text and its signatures, nothing else that arrived.
    func check(_ entry: [String: Any]?, showNow: String?, now: Date, stored: Bool = false, notice: Int = 0)
        -> (signed: [String: Any]?, failure: Int) {
        lock.lock(); defer { lock.unlock() }
        settingsSeen = kept[Self.settingsId] != nil
        let entry = entry ?? (notice > 2 ? kept[Self.settingsKept] as? [String: Any] : nil)
        // What this phone remembered is lost: nothing it kept is shown (a revoked key or a newer version may be
        // forgotten) until a manifest from the network has been checked and what it brought is written
        if damaged != 0 {
            if !stored { damaged = 2 } else if notice == 0 { return (nil, -1) }
        }
        // 1. One of its signatures (the first eight) is by a key of this app that isn't revoked, is of the right
        //    kind (a backup key for a notice; else a key of the phone's mode) and verifies
        var named = 0, gone = 0, tried = 0, seen = 0, code = 0
        var found: [String: Any]?
        let listed = MsgReader(lenient: true)
        if let bytes = listed.string(entry, "signed")?.data(using: .utf8), bytes.count <= Self.maxBytes,
           let signatures = listed.list(entry, "signatures") {
            let digest = MsgDigest.sha256Hex(bytes)
            for raw in signatures where seen < Self.maxKeys && found == nil {
                seen += 1
                let signature = raw as? [String: Any], id = listed.string(signature, "kid")
                for key in keys where key.id == id {
                    named += 1
                    if kept[key.mark] != nil {
                        gone += 1
                    } else if notice == 1 ? key.role == 1 : (key.role == 2) == isTest {
                        tried += 1
                        guard failures < Self.maxFailures else { continue }
                        if let made = Self.signature(listed.string(signature, "sig")),
                           key.verifies(made, purpose: MsgWords.word(notice, in: "inapp-message revocation withdrawal inapp-settings"), digest: digest) {
                            found = MsgFile.object(bytes) ?? [:]
                            lastKeyId = id
                        } else {
                            failures += 1
                        }
                    }
                }
            }
            // Why none counted: no key of this app was named; one that could have signed it was tried, and its
            // signature doesn't hold; a revoked key was named; else only keys of the other mode were
            code = named == 0 ? 1 : (tried > 0 ? 4 : (gone > 0 ? 2 : 3))
        }
        guard var object = found else { return (nil, code) }

        // 2. What was signed, read: exactly a message's twelve keys (a revocation's five; a withdrawal's or the
        //    settings' seven,
        //    none of them null), each of its kind
        let r = MsgReader()
        if notice < 2 { r.only(object, notice > 0 ? "issued_at org revoked_kid type v" : "apps message message_id mode not_after not_before org preview type v variant version") }
        // (The settings have no id: their version is remembered under a name that no id can be)
        let id = r.string(object, notice == 1 ? "revoked_kid" : "message_id") ?? Self.settingsId
        let version = r.number(object, notice == 2 ? "through_version" : "version") ?? 0
        let variant = r.string(object, "variant"), mode = r.string(object, "mode")
        let end = r.number(object, "not_after"), start = r.number(object, notice > 0 ? "issued_at" : "not_before")
        code = 0
        // Times are whole seconds, the start before the end
        guard object.count == (notice > 1 ? 7 : (notice > 0 ? 5 : 12)), r.int(object, "v") == 1,
              MsgWords.index(of: r.string(object, "type") ?? "", in: "inapp_message revocation withdrawal inapp_settings") == notice,
              Self.isId(r.string(object, "org")), notice > 2 || Self.isId(id), Self.isMoment(start), Self.isMoment(end), !r.isBroken else { return (nil, code) }
        if notice == 1 {
            // The key it names is one of the app's main keys: revoked from now on, and for good
            for key in keys where key.id == id && key.role == 0 && start != nil {
                if note(key.mark) { code = -2 }
            }
            return (nil, code)
        }
        // A version is a whole number that can be remembered (and after a withdrawal's, the next one can be)
        let seconds = now.timeIntervalSince1970, fits = mode == (isTest ? "test" : "live"), known = (kept[id] as? NSNumber)?.doubleValue ?? 0
        guard version >= 1, version + (notice > 1 ? 1 : 0) <= 2_147_483_647, version == version.rounded() else { return (nil, code) }
        // What is remembered for `id` once this check is over
        var newest = known
        if notice > 2 {
            // The settings: of this mode, not ended, not older than the ones seen, and in their shape: three limits
            // in their ranges, the switch of the built-in quiet words, and the lists (no web domains is `null`)
            let body = r.object(object, "settings"), limits = r.object(body, "limits"), quiet = r.object(body, "quiet")
            r.only(body, "limits quiet web_domains")
            _ = r.list(body, "web_domains")
            let day = r.int(limits, "per_day") ?? 0, week = r.int(limits, "per_week") ?? 0, session = r.int(limits, "overlays_per_session") ?? 0
            guard fits, seconds < end ?? 0, version >= known,
                  body?.count == 3, limits?.count == 3, quiet?.count == 3, day >= 1, day <= 50, week >= 1, week <= 200, session >= 1, session <= 5,
                  r.bool(quiet, "defaults") != nil, r.list(quiet, "screens") != nil, r.list(quiet, "words") != nil, !r.isBroken else { return (nil, 6) }
            // Held in place of the ones before (written with the next ``save()``): the signed text (the one a key of
            // the app signed, so only as long as the organisation's signer made it) and its first eight signatures
            // that have a signature's shape, each as its two texts. Nothing else that arrived with them is kept
            if !stored, let text = listed.string(entry, "signed") {
                var signatures: [Any] = []
                for raw in listed.list(entry, "signatures") ?? [] where signatures.count < Self.maxKeys {
                    let signature = raw as? [String: Any]
                    if let id = listed.string(signature, "kid"), let made = listed.string(signature, "sig"), Self.isId(id), Self.signature(made) != nil {
                        signatures.append(["kid": id, "sig": made])
                    }
                }
                kept[Self.settingsKept] = ["signed": text, "signatures": signatures]
                changed = true
            }
            newest = version
            code = 9
        } else if notice > 1 {
            // A withdrawal, of this mode: every version up to the one it names is older than what is remembered
            // from now on
            guard fits, start != nil else { return (nil, 3) }
            newest = version + 1
        } else {
            // The apps it is for: all of the organisation's, or a list that has this one
            let apps = object.at("apps") as? [Any]
            var mine = apps == nil
            for raw in apps ?? [] {
                let app = raw as? [String: Any]
                r.only(app, "id identifier platform")
                let name = r.string(app, "identifier") ?? "", platform = r.word(app, "platform", "ios android", else: .invalidLayout)
                if app?.count != 3 || !Self.isId(r.string(app, "id")) || !MsgPattern.matches(name, 1, 255, upper: true, extra: "._-") { r.fail(.invalidLayout) }
                if (platform == 1) == isAndroid, name == identifier { mine = true }
            }
            // `preview` is false, or names the one phone a preview is for (its preview ID: 16 to 64 letters, digits,
            // `_` and `-`) and nothing else. A preview has no start and always has an end
            // (The phone's own preview ID, while its pairing lasts)
            let own = pairedUntil > seconds ? previewId : nil
            let phone = listed.object(object, "preview"), device = listed.string(phone, "device")
            let preview = device != nil
            var shaped = false
            if let flag = object.at("preview") as? NSNumber { shaped = MsgJSON.isBool(flag) && !flag.boolValue }
            if phone?.count == 1, Self.isPreviewId(device), start == nil, end != nil { shaped = true }
            guard shaped, variant == nil || MsgPattern.matches(variant ?? "", 1, 20, extra: "_"),
                  mode == "test" || mode == "live", (start ?? -1) < (end ?? Self.lastSecond + 1),
                  object.at("apps") as? String == "all" || (1...50).contains(apps?.count ?? 0),
                  (r.int(r.object(object, "message"), "schema_version") ?? 0) >= 1, !r.isBroken else { return (nil, code) }
            // The one message that may be shown outside its window: a published Test message that a paired test phone
            // was asked to show now. A preview never is, and with a live key nothing is
            let asked = isTest && own != nil && !preview && id == showNow
            if !fits {
                code = 3
            } else if !mine {
                code = 5
            } else if id != r.string(entry, "id") || version != r.number(entry, "version") || variant != r.string(entry, "variant") || r.isBroken {
                // The signed text is the message its entry names
            } else if preview, device != own {
                // A preview is for one phone: the one whose own preview ID it names, letter for letter. On any other
                // phone, and on a phone that isn't paired, it is nothing (one kept from an earlier pairing is let go
                // quietly)
                code = stored ? -1 : 8
            } else if let end = end, seconds >= end, !asked {
                // At and after its signed end a message is never shown, and a preview never outlives its end
                code = stored ? -1 : 6
            } else if !preview, version < known {
                // No going back: an older version than one this phone has seen is refused
                code = 7
            } else {
                code = 9
                if asked {
                    // Not held to the time it was signed for: handed on without it
                    object["not_before"] = nil
                    object["not_after"] = nil
                }
                if preview {
                    // A preview is neither compared with what is remembered nor remembered itself. The phone is in
                    // use as a preview phone: its pairing lasts ninety days from now (noted once a day at most)
                    if !stored, pairedUntil - seconds < Self.pairingSeconds - 86_400 {
                        pairedUntil = seconds + Self.pairingSeconds
                        keepPairing()
                    }
                } else {
                    // A newer one is remembered (and written, see ``save()``) before the message can go any further
                    newest = version
                }
            }
        }
        if newest > known {
            if kept.count >= Self.maxVersions + Self.maxKeys {
                var oldest = "{"   // after every message id
                for (other, _) in kept where !other.hasPrefix("#") && other < oldest { oldest = other }
                kept[oldest] = nil
            }
            kept[id] = newest
            changed = true
        }
        return (code == 9 ? object : nil, code)
    }

    /// No time, or a whole second a document can name.
    private static func isMoment(_ time: Double?) -> Bool {
        guard let time = time else { return true }
        return time == time.rounded() && time >= 0 && time <= lastSecond
    }

    /// A preview ID: 16 to 64 letters, digits, `_` and `-`.
    static func isPreviewId(_ text: String?) -> Bool {
        MsgPattern.matches(text ?? "", 16, 64, upper: true, extra: "_-")
    }

    /// An id as documents write them: 1 to 64 letters, digits, `_` and `-`.
    private static func isId(_ text: String?) -> Bool {
        MsgPattern.matches(text ?? "", 1, 64, upper: true, extra: "_-")
    }

    /// A manifest has been read. Writes the revoked keys, the newest versions and the pairing when any changed: true when
    /// everything noted so far is on the disk. Work queue, before the messages of the manifest that changed them
    /// go any further, so a version that was shown is always a version that is remembered. (The count of
    /// signatures that didn't hold starts again for the next manifest.)
    func save() -> Bool {
        lock.lock()
        failures = 0
        // (While what the phone remembered is lost and no manifest from the network has been checked, nothing is
        // written: a file that can be read again would be taken for all the phone ever remembered)
        let body = kept, target = changed && damaged != 1 ? file : nil
        lock.unlock()
        guard let target = target else { return true }
        guard MsgFile.write(body, to: target) else { return false }
        // The file stays on this phone: it holds the phone's own preview ID, and a copy of it restored on another
        // phone would make one signed preview be for two phones
        try? (target as NSURL).setResourceValue(true, forKey: .isExcludedFromBackupKey)
        lock.lock()
        changed = false
        if damaged == 2 { damaged = 0 }
        lock.unlock()
        return true
    }

    // MARK: Private

    /// The 64 bytes of a signature: 86 characters of the URL-safe base64 alphabet, no padding, no stray bits.
    static func signature(_ text: String?) -> Data? {
        guard let text = text, MsgPattern.matches(text, 86, 86, upper: true, extra: "-_"),
              text.hasSuffix("A") || text.hasSuffix("Q") || text.hasSuffix("g") || text.hasSuffix("w") else { return nil }
        return Data(base64Encoded: text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "==")
    }

    /// Strict base32 (RFC 4648 alphabet, lowercase, no padding, unused bits zero), or nil.
    static func base32(_ text: String) -> Data? {
        var out = Data(count: text.utf8.count * 5 / 8)
        var buffer = 0, bits = 0, index = 0
        for c in text.utf8 {
            // a to z are 0 to 25, 2 to 7 are 26 to 31
            let value = Int(c) - (c >= 97 ? 97 : 24)
            guard c <= 122, value >= 0, value < 32, c >= 97 || value >= 26 else { return nil }
            buffer = buffer << 5 | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                out[index] = UInt8(buffer >> bits & 255)
                index += 1
                buffer &= 1 << bits - 1
            }
        }
        return buffer == 0 && bits < 5 ? out : nil
    }

    /// A key's id: the first ten bytes of `digest`, in base32 (sixteen characters).
    static func base32(_ digest: Data) -> String {
        var out = ""
        var buffer = 0, bits = 0
        for byte in 0..<10 {
            buffer = buffer << 8 | Int(digest[byte])
            bits += 8
            while bits >= 5 {
                bits -= 5
                let value = buffer >> bits & 31
                out.unicodeScalars.append(Unicode.Scalar(UInt8(value < 26 ? 97 + value : 24 + value)))
            }
        }
        return out
    }
}
