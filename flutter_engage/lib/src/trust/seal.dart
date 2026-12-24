import 'dart:convert';

import 'bytes.dart';
import 'document.dart';
import 'hash.dart';
import 'keys.dart';

/// What the phone remembers about signatures for good, for one mode (Live and Test are kept apart): which of the
/// organisation's main keys were revoked, and the newest version it has seen of each message and of the signed
/// settings.
///
/// - **Revoked keys are never forgotten.** Nothing clears them: not "Clear cache", not a change of SDK key, not
///   an off switch.
/// - **Versions only go up.** Once a version of a message has been seen, an older signed version of it is
///   refused, so nobody can bring back what the organisation replaced. The messages seen last are remembered:
///   [maxVersions] entries in all, the revoked keys among them.
/// - **A withdrawn message stays withdrawn.** A withdrawal notice raises what is remembered for its message past
///   the versions it takes away, so they are refused as older ones from then on, with or without the notice.
/// - **The version of the signed settings** is kept under [settings], a name no message has, and is never let go.
///
/// It is kept as one small text ([encode], [decode]) that whoever owns the files writes whole, forces to the disk
/// and only then puts in place of the old one, outside any folder the system may empty.
class SigningState {
  /// The most entries kept. When there are more, the messages seen longest ago are let go; a revoked key never is.
  static const int maxVersions = 10000;

  /// What the version of the organisation's signed settings is remembered under.
  static const String settings = '~settings';

  /// Message ID to the newest version seen, the message seen longest ago first; and `#<key ID>` to 0 for each
  /// revoked key (a `#` can't be in an ID).
  final Map<String, int> entries = <String, int>{};

  /// True once something was noted that isn't in the text this state was read from.
  bool changed = false;

  /// The state a stored text holds. A text that is missing or can't be read gives an empty state.
  static SigningState decode(String? text) {
    final state = SigningState();
    try {
      final saved = jsonDecode(text ?? '{}') as Map<Object?, Object?>;
      for (final entry in saved.entries) {
        final value = entry.value;
        if (value is int && value >= 0) state.entries[entry.key as String] = value;
      }
    } catch (_) {
      // As if nothing had been stored
    }
    return state;
  }

  String encode() => jsonEncode(entries);

  /// True when [text] is a stored state as [encode] writes it. A text that isn't one (a file cut off half way)
  /// is no state at all, and whoever reads it must not go on as if nothing had ever been stored: what this
  /// phone kept is then not used until a manifest from the network, with its notices, has been checked anew.
  static bool readable(String text) {
    try {
      final saved = jsonDecode(text);
      return saved is Map<Object?, Object?> && saved.values.every((value) => value is int && value >= 0);
    } catch (_) {
      return false;
    }
  }

  bool isRevoked(Object? keyId) => entries.containsKey('#$keyId');

  /// The key [keyId] is revoked from now on, for good.
  void revoke(String keyId) {
    if (!isRevoked(keyId)) {
      entries['#$keyId'] = 0;
      changed = true;
    }
  }

  /// The newest version seen of the message [id]; 0 when it was never seen.
  int newest(String id) => entries[id] ?? 0;

  /// Notes [version] of the message [id] as seen, never lowering what is remembered.
  void saw(String id, int version) {
    final before = entries.remove(id) ?? 0;
    // Put back at the end: the messages seen longest ago are the first to go when the memory is full
    entries[id] = version > before ? version : before;
    if (version > before) changed = true;
    while (entries.length > maxVersions) {
      final oldest = entries.keys.firstWhere((name) => !name.startsWith('#') && name != settings, orElse: () => '');
      if (entries.remove(oldest) == null) break;
      changed = true;
    }
  }
}

/// What the check of one manifest is given: what the app is and trusts (none of it from the network), and the
/// manifest's own two lists.
class SealRequest {
  SealRequest({
    required this.keys,
    required this.mode,
    required this.platform,
    required this.identifier,
    required this.nowSeconds,
    this.state,
    this.revocations,
    this.withdrawals,
    this.signedSettings,
    this.held,
    this.messages,
    this.previewId,
    this.paired = false,
    this.asked = const [],
    this.known,
  });

  /// The key texts given at setup (`cgpk_…`).
  final List<Object?> keys;

  /// `live` or `test`, from the SDK key.
  final String mode;

  /// `android` or `ios`, and the app's own package name or bundle ID, both from the system.
  final String platform;
  final String identifier;

  /// The phone's clock, in seconds since 1970.
  final int nowSeconds;

  /// The stored text of [SigningState] for this mode, or null.
  final String? state;

  /// The manifest's `revocations`, `withdrawals`, `signed_settings` and `messages`, as they came.
  final Object? revocations;
  final Object? withdrawals;
  final Object? signedSettings;
  final Object? messages;

  /// The signed settings this phone took in last, as it stored them ([SealAnswer.held]), or null.
  final String? held;

  /// This phone's own preview ID, when it was paired as a preview phone; null when it never was.
  final String? previewId;

  /// A test phone paired with the dashboard, and the IDs of the messages the dashboard asked it to show now.
  final bool paired;
  final List<Object?> asked;

  /// Only when the phone reads its own stored copy of a manifest back: the SHA-256 (hexadecimal) of each signed
  /// text it checked and stored before, to the ID of the key that signed it, so those bytes aren't put through the
  /// slow part of the check twice. The key must still be built in, unrevoked and of the right mode.
  final Map<Object?, Object?>? known;
}

/// A message whose signature check passed. Everything the phone draws and does comes from [message].
class Sealed {
  Sealed._(this.id, this.version, this.keyId, this.digest, this.showNow, this.document);

  /// Where the message stood in the manifest's list.
  int index = 0;
  final String id;
  final int version;

  /// The key that signed it, and the SHA-256 of the signed text (see [SealRequest.known]).
  final String keyId;
  final String digest;

  /// A paired test phone was asked to show this very message now: it may show outside its signed window. Never
  /// true for a preview, and never in a Live app.
  final bool showNow;

  /// The signed document, exactly as it was signed.
  final Map<Object?, Object?> document;

  String? get variant => document['variant'] as String?;

  /// A draft shown on the one phone it was signed for. Never counted, never remembered.
  bool get preview => document['preview'] != false;

  /// The signed start and end, in seconds since 1970; null for none.
  int? get notBefore => document['not_before'] as int?;
  int? get notAfter => document['not_after'] as int?;

  /// Everything about the message: layout, texts, actions, images, links, schedule.
  Map<Object?, Object?> get message => document['message'] as Map<Object?, Object?>;

  /// Whether the message may be on screen at [nowSeconds], by the phone's own clock: not before its signed start
  /// and not at or after its signed end.
  bool mayShow(int nowSeconds) {
    final start = notBefore;
    final end = notAfter;
    return showNow || ((start == null || nowSeconds >= start) && (end == null || nowSeconds < end));
  }
}

/// A message that failed the check. Reported as `signature_invalid` with [detail].
class SealRefusal {
  SealRefusal._(this.index, this.id, this.version, this.detail);

  final int index;

  /// What the manifest listed it under, as it came (not checked).
  final Object? id;
  final Object? version;

  /// `malformed`, `unknown_key`, `key_revoked`, `wrong_mode`, `bad_signature`, `wrong_app`, `wrong_device`,
  /// `expired` or `older_version`.
  final String detail;
}

/// What the check of one manifest found.
class SealAnswer {
  final List<Sealed> accepted = [];
  final List<SealRefusal> refused = [];

  /// The text of [SigningState] to store, or null when nothing changed. **When it isn't null it must be on the
  /// disk before anything in [accepted] is used, and nothing new is used when it can't be written.**
  String? state;

  /// The signed settings to store in place of the ones held, or null when the ones held stay. Written after
  /// [state].
  String? held;

  /// Why the signed settings the manifest brought weren't taken in (the words of [SealRefusal.detail]); null when
  /// they were, or when it brought none.
  String? settingsProblem;

  /// The `settings` of the signed settings this phone holds, whether or not they still count; null for none.
  Map<Object?, Object?>? settings;

  /// When the settings held end, in seconds since 1970, while they pass every check (a key that isn't revoked,
  /// this mode, not older than what was seen, not ended); 0 when none do.
  int settingsEnd = 0;

  /// True once this phone has taken in signed settings: from then on unsigned ones are never trusted again.
  bool floor = false;

  /// Why a key text was left out: codes only, never a key.
  final List<String> keyProblems = [];

  /// The IDs of the keys the app trusts, as they were given, and whether any of them signs for this mode (without
  /// one, no message can ever be shown).
  final List<String> keyIds = [];
  bool usable = false;
}

/// The signature check of one manifest. Every message in it carries the signature of the organisation's own
/// signing service, and a message is used only when that signature verifies with one of the public keys built
/// into the app. The manifest itself is trusted for nothing: it can list, order or withhold signed messages,
/// never change one.
///
/// The revocation notices are taken in first, then the withdrawal notices (each raises the version remembered for
/// its message past the ones it takes away), then the organisation's signed settings: the ones the manifest
/// brought replace the ones held when they are signed for this purpose and mode, haven't ended and aren't older,
/// and the ones held are checked the same way every time. Then, for each message, in this order:
/// 1. the signed text is at most 1 MB;
/// 2. one of its signatures (at most 8 are looked at) was made by a built-in key that isn't revoked and fits the
///    app's mode, over the signing input for this exact text;
/// 3. the text is a message document in its canonical form: exactly its twelve keys, version 1;
/// 4. it is for this mode, and for this app (or for every app of the organisation);
/// 5. its ID, version and variant are the ones the manifest lists it under;
/// 6. a preview is only for the one phone it names;
/// 7. its signed end hasn't passed (only a paired test phone may show what the dashboard asked it to show now
///    outside its window, and never a preview);
/// 8. it isn't older than a version of the same message this phone has already seen.
///
/// Everything in and out is plain data, so it runs in the background isolate. Never throws.
SealAnswer checkManifest(SealRequest request) {
  final answer = SealAnswer();
  try {
    final check = _Check(request, SigningKeys.read(request.keys, refused: answer.keyProblems.add));
    for (final key in check.keys) {
      answer.keyIds.add(key.keyId);
      if (key.fits(request.mode)) answer.usable = true;
    }
    final notices = request.revocations;
    if (notices is List<Object?>) {
      for (var i = 0; i < notices.length && i < 256; i++) {
        check.notice(notices[i]);
      }
    }
    final withdrawn = request.withdrawals;
    if (withdrawn is List<Object?>) {
      for (var i = 0; i < withdrawn.length && i < 256; i++) {
        check.withdrawal(withdrawn[i]);
      }
    }
    check.settings(answer);
    final messages = request.messages;
    if (messages is List<Object?>) {
      for (var i = 0; i < messages.length; i++) {
        final entry = messages[i];
        final result = entry is Map<Object?, Object?> ? check.message(entry) : 'malformed';
        if (result is Sealed) {
          answer.accepted.add(result..index = i);
        } else {
          final listed = entry is Map<Object?, Object?> ? entry : const <Object?, Object?>{};
          answer.refused.add(SealRefusal._(i, listed['id'], listed['version'], result as String));
        }
      }
    }
    if (check.state.changed) answer.state = check.state.encode();
  } catch (_) {
    // Nothing of a manifest that can't be gone through is used
    answer.accepted.clear();
  }
  return answer;
}

class _Check {
  _Check(this.request, this.keys) : state = SigningState.decode(request.state);

  final SealRequest request;
  final List<TrustedKey> keys;
  final SigningState state;

  /// Signatures of this manifest that named a built-in key and didn't hold. Such a signature never comes from the
  /// organisation; once a manifest has brought [maxFailures] of them, the rest of its signatures aren't worked
  /// through, so whoever sends them can't keep the phone busy checking.
  int failures = 0;

  static const int maxFailures = 24;
  static const int maxBytes = 1048576;
  static const List<String> _why = ['unknown_key', 'wrong_mode', 'key_revoked', 'bad_signature'];

  /// The built-in key with the ID [keyId], if there is one.
  TrustedKey? _key(Object? keyId) {
    for (final key in keys) {
      if (key.keyId == keyId) return key;
    }
    return null;
  }

  /// A revocation notice counts only when a built-in backup key signed it and it names a built-in main key: then
  /// that key is revoked for good, and every signature naming it is ignored from now on. Anything else has no
  /// effect, so nobody but the organisation can issue one.
  void notice(Object? notice) {
    if (notice is! Map<Object?, Object?>) return;
    final signed = notice['signed'];
    if (signed is! String || signed.length > 4096) return;
    if (signer(Sha256.of(utf8.encode(signed)), notice['signatures'], 'revocation') is! TrustedKey) return;
    final named = Documents.revokedKeyId(signed);
    if (_key(named)?.role == KeyRole.live) state.revoke(named!);
  }

  /// The SHA-256 of the signed text [carried] holds; null when it holds none of at most 1 MB.
  List<int>? _digest(Object? carried) {
    final signed = carried is Map<Object?, Object?> ? carried['signed'] : null;
    // At most 1 MB of UTF-8: a text with more characters than that is over it already
    if (signed is! String || signed.length > maxBytes) return null;
    final bytes = utf8.encode(signed);
    return bytes.length > maxBytes ? null : Sha256.of(bytes);
  }

  /// A withdrawal notice counts only when a built-in key that isn't revoked and signs for this mode signed it
  /// for exactly this purpose, and it is a notice for this mode. Then every version of the message it names up
  /// to the one it names is older than what this phone has seen, for good. Anything else has no effect.
  void withdrawal(Object? notice) {
    final digest = _digest(notice);
    if (digest == null) return;
    final named = Documents.withdrawal((notice as Map<Object?, Object?>)['signed'] as String);
    if (named == null || named[3] != request.mode) return;
    final id = named[2]!;
    final next = int.parse(named[4]!) + 1;
    // One that takes nothing more away than this phone refuses already needs no look at its signature
    if (state.newest(id) < next && signer(digest, notice['signatures'], 'withdrawal') is TrustedKey) state.saw(id, next);
  }

  /// The most characters of signed settings this phone stores.
  static const maxHeld = 131072;

  /// The settings document the last text read by [_settings] holds; null when it holds none.
  Map<Object?, Object?>? _read;

  /// The settings document [carried] holds, or the word for the check that keeps it from counting now.
  /// A text nobody signed is read only when it is the copy this phone [stored] after checking it: that one's web
  /// domains go on narrowing after its key was revoked.
  Object _settings(Object? carried, [bool stored = false]) {
    _read = null;
    final digest = _digest(carried);
    if (digest == null) return 'malformed';
    final key = signer(digest, (carried as Map<Object?, Object?>)['signatures'], 'inapp-settings');
    // The signature first: a text that came in and nobody signed is never read
    if (key is! TrustedKey && !stored) return key;
    final d = _read = Documents.settings(carried['signed'] as String);
    if (key is! TrustedKey) return key;
    if (d == null) return 'malformed';
    if (d['mode'] != request.mode) return 'wrong_mode';
    if (request.nowSeconds >= (d['not_after'] as int)) return 'expired';
    if ((d['version'] as int) < state.newest(SigningState.settings)) return 'older_version';
    return d;
  }

  /// Takes in the signed settings the manifest brought, then says what the ones this phone holds are worth now.
  void settings(SealAnswer answer) {
    final held = request.held;
    final carried = request.signedSettings;
    var d = carried == null ? null : _settings(carried);
    if (d is Map<Object?, Object?>) {
      state.saw(SigningState.settings, d['version'] as int);
      carried as Map<Object?, Object?>;
      // Only what was checked is kept: the text and, of the eight signatures looked at, their two names each
      final kept = jsonEncode({
        'signed': carried['signed'],
        'signatures': [
          for (final s in (carried['signatures'] as List<Object?>).take(8))
            if (s is Map<Object?, Object?> && s['kid'] is String && s['sig'] is String) {'kid': s['kid'], 'sig': s['sig']},
        ],
      });
      // More than a settings document ever needs is not stored; these settings then count while they are sent
      if (kept != held && kept.length <= maxHeld) answer.held = kept;
    } else {
      answer.settingsProblem = d as String?;
      _read = null;
      // What is held is checked like what just came, every time: a key revoked since, or its end, and it counts
      // no longer. Its web domains still narrow what unsigned settings may open
      try {
        if (held != null) d = _settings(jsonDecode(held), true);
      } catch (_) {
        // What was stored can't be read: nothing is held
      }
    }
    answer.floor = state.newest(SigningState.settings) > 0;
    answer.settings = _read?['settings'] as Map<Object?, Object?>?;
    if (d is Map<Object?, Object?>) answer.settingsEnd = d['not_after'] as int;
  }

  /// One entry of the manifest: what the message is, or the word for the check that failed.
  Object message(Map<Object?, Object?> entry) {
    final signed = entry['signed'];
    final digest = _digest(entry);
    if (digest == null || signed is! String) return 'malformed';
    final key = signer(digest, entry['signatures'], 'inapp-message');
    if (key is! TrustedKey) return key;
    final d = Documents.message(signed);
    if (d == null) return 'malformed';
    if (d['mode'] != request.mode) return 'wrong_mode';
    if (d['apps'] != 'all') {
      // The list of apps is written one way only, so this app is in it exactly when its entry's ending is (what
      // the app says it is holds no quote, or it could be made to read as the ends of two entries)
      final own = '${request.identifier}","platform":"${request.platform}';
      final at = signed.indexOf(',"identifier":"$own"}');
      if (own.split('"').length != 5 || at < 0 || at > signed.indexOf(',"message":')) return 'wrong_app';
    }
    // What the manifest lists the message under is only an index: it must say what was signed
    final id = d['message_id'] as String;
    final version = d['version'] as int;
    if (entry['id'] != id || entry['version'] != version || entry['variant'] != d['variant']) return 'malformed';
    final preview = d['preview'];
    final ended = request.nowSeconds >= ((d['not_after'] ?? Documents.maxTime + 1) as int);
    var showNow = false;
    if (preview == false) {
      // Only what a paired test phone was asked to show now may be outside its window. In a Live app, nothing
      showNow = request.mode == 'test' && request.paired && request.asked.contains(id);
      if (ended && !showNow) return 'expired';
      if (version < state.newest(id)) return 'older_version';
      state.saw(id, version);
    } else {
      // A preview ends when its window ends, in a test build and in the store app alike, and is never remembered
      if (!previewAllowed(preview as Map<Object?, Object?>)) return 'wrong_device';
      if (ended) return 'expired';
    }
    return Sealed._(id, version, key.keyId, Bytes.hex(digest), showNow, d);
  }

  /// The one place that says whether a preview may be shown here. A preview is for one phone: only a phone that
  /// was paired as a preview phone shows one, and only the preview that carries this phone's own preview ID.
  bool previewAllowed(Map<Object?, Object?> preview) =>
      request.previewId != null && preview['device'] == request.previewId;

  /// The built-in key that signed the bytes with the SHA-256 [digest] for [purpose], among the first eight of
  /// [signatures]; or the word for why none did. A key is passed over when it isn't built in, is revoked, or
  /// isn't one that signs for this mode (for a revocation notice: isn't a backup key).
  Object signer(List<int> digest, Object? signatures, String purpose) {
    if (signatures is! List<Object?>) return 'malformed';
    final hex = Bytes.hex(digest);
    // No built-in key was named at all (0); else none of those named signs for this mode (1); else every one
    // that does was revoked (2); else a key that could have signed was named and its signature doesn't hold (3)
    var why = 0;
    for (var i = 0; i < signatures.length && i < 8; i++) {
      final item = signatures[i];
      if (item is! Map<Object?, Object?>) continue;
      final key = _key(item['kid']);
      if (key == null) continue;
      var rank = 1;
      if (state.isRevoked(key.keyId)) {
        rank = 2;
      } else if (purpose == 'revocation' ? key.role == KeyRole.backup : key.fits(request.mode)) {
        rank = 3;
        // These very bytes, checked with this key and stored by this phone before
        if (request.known?[hex] == key.keyId) return key;
        final sig = item['sig'];
        final raw = sig is String ? Bytes.signature(sig) : null;
        if (raw != null && failures < maxFailures) {
          if (key.verify(SigningKeys.signingInput(purpose, key.keyId, hex), raw)) return key;
          failures++;
        }
      }
      if (rank > why) why = rank;
    }
    return _why[why];
  }
}
