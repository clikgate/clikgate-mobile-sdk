import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show PlatformDispatcher;

import '../assets/gate.dart';
import '../assets/http.dart';
import '../gate/gate.dart';
import '../layout/model.dart';
import '../layout/parser.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/log.dart';
import '../safety/reasons.dart';
import '../safety/work.dart';
import '../trust/actions.dart';
import '../trust/seal.dart';
import 'contracts.dart';

/// What reading one manifest takes: the manifest's bytes, and what the app is and trusts (none of it from the
/// network). Plain data, so the reading is done in a background isolate.
class ManifestJob {
  const ManifestJob({
    required this.body,
    required this.keys,
    required this.mode,
    required this.platform,
    required this.identifier,
    required this.nowSeconds,
    this.state,
    this.previewId,
    this.paired = false,
    this.known,
  });

  final Uint8List body;
  final List<String> keys;
  final String mode;
  final String platform;
  final String identifier;
  final int nowSeconds;

  /// The stored signing state of this mode, as text.
  final String? state;

  /// This phone's own preview ID while it is a preview phone.
  final String? previewId;
  final bool paired;

  /// Null for a manifest that just came from the network. For one the phone reads back from its own storage:
  /// which key signed each signed text when it was checked before it was stored.
  final Map<Object?, Object?>? known;
}

/// One message whose signature check passed, with its layout read strictly.
class ReadMessage {
  ReadMessage(this.sealed, this.delivery, this.parsed, this.problem);

  final Sealed sealed;

  /// The manifest's entry around the signed text, without the signed text itself.
  final Map<Object?, Object?> delivery;

  /// The layout; null when it can't be used, and [problem] says why.
  final ParsedMessage? parsed;
  final SkipReason? problem;
}

/// A manifest as it was read: nothing in it has been shown or stored yet.
class ManifestRead {
  ManifestRead(this.json);

  /// The manifest without its messages and notices.
  final Map<Object?, Object?> json;
  final List<ReadMessage> messages = [];

  /// The messages that failed the signature check: the id, version and variant each was listed under (only in
  /// the forms a report may carry) and the check that failed.
  final List<(String, int, String?, String)> refused = [];

  /// The signing state to store, or null when nothing changed. **It must be on the disk before any message
  /// this phone hasn't seen before is used.**
  String? state;

  /// The SHA-256 of each accepted signed text to the ID of the key that signed it.
  final Map<String, String> signedBy = {};

  /// True when one of the app's keys signs for this mode.
  bool usable = false;

  /// How many of the accepted messages are previews signed for this phone.
  int previews = 0;

  bool get active => json['active'] == true;
}

final RegExp _messageId = RegExp(r'^iam_[0-9A-Za-z]{26}$');
final RegExp _variantName = RegExp(r'^([a-z]|control)$');

/// Reads one manifest: its revocation notices first, then each message's signature, then the layout of every
/// message that passed, strictly. Everything in and out is plain data. Null for bytes that aren't a manifest
/// this package reads. Never throws.
ManifestRead? readManifest(ManifestJob job) {
  // Larger than a manifest is, whether it just came or was read back: nothing of it is used
  if (job.body.length > ManifestClient.maxBytes) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(job.body));
  } catch (_) {
    return null;
  }
  if (decoded is! Map<Object?, Object?> || decoded['schema_version'] != 1) return null;
  final listed = decoded['messages'];
  final messages = listed is List<Object?> ? listed : const <Object?>[];
  // More messages than a manifest holds: it is refused whole, never cut (which ones would be left out is
  // not the phone's to decide)
  if (messages.length > ManifestClient.maxMessages) return null;
  final showNow = decoded['show_now'];
  final asked = showNow is Map<Object?, Object?> ? showNow['message_id'] : null;
  final answer = checkManifest(SealRequest(
    keys: job.keys,
    mode: job.mode,
    platform: job.platform,
    identifier: job.identifier,
    nowSeconds: job.nowSeconds,
    state: job.state,
    revocations: decoded['revocations'],
    messages: messages,
    previewId: job.previewId,
    paired: job.paired,
    // What the dashboard asked this phone to show now counts on a paired test phone only, and only in a
    // manifest that just came: one read back from storage keeps every message to its signed time
    asked: job.known == null && job.mode == 'test' && job.paired && asked is String ? [asked] : const [],
    known: job.known,
  ));
  final read = ManifestRead({
    for (final entry in decoded.entries)
      if (entry.key != 'messages' && entry.key != 'revocations') entry.key: entry.value,
  })
    ..state = answer.state
    ..usable = answer.usable;
  for (final refusal in answer.refused) {
    // What the list says of a refused message is not to be trusted: only what a report may carry
    final id = refusal.id;
    if (id is! String || !_messageId.hasMatch(id)) continue;
    final version = refusal.version;
    final entry = messages[refusal.index];
    final variant = entry is Map<Object?, Object?> ? entry['variant'] : null;
    read.refused.add((
      id,
      version is int && version >= 1 ? version : 1,
      variant is String && _variantName.hasMatch(variant) ? variant : null,
      refusal.detail,
    ));
  }
  for (final sealed in answer.accepted) {
    final entry = messages[sealed.index] as Map<Object?, Object?>;
    final message = sealed.message;
    ParsedMessage? parsed;
    SkipReason? problem;
    try {
      final version = message['schema_version'];
      if (version != null && version != Limits.schemaVersion) throw const Refused(SkipReason.schemaVersionUnsupported);
      final format = message['format'];
      parsed = LayoutParser.parse(format is String ? format : '', message['content']);
    } on Refused catch (refusal) {
      problem = refusal.reason;
    } catch (_) {
      problem = SkipReason.invalidLayout;
    }
    read.messages.add(ReadMessage(
      sealed,
      {
        for (final item in entry.entries)
          if (item.key != 'signed' && item.key != 'signatures') item.key: item.value,
      },
      parsed,
      problem,
    ));
    read.signedBy[sealed.digest] = sealed.keyId;
    if (sealed.preview) read.previews++;
  }
  return read;
}

/// The manifest: asked for, checked, kept, and read back.
///
/// The manifest itself carries no signature and is trusted for nothing a message says or does. It may stop
/// messages, and it lists them; each one is used only when the organisation's own signature on it verifies with
/// a key built into the app, for this app, this mode and (a preview) this very phone. The check, and the strict
/// reading of every layout, run in a background isolate.
///
/// - **The signing state goes to the disk first.** What the check learned for good (a revoked key, a newer
///   version of a message) is written before any message this phone hasn't seen before is used. When it can't be
///   written, only what the phone had seen before is used, so nothing the organisation withdrew stays either.
/// - **Kept per SDK key and mode,** beside the bytes as they came, with the key that signed each signed text.
///   Read back, those bytes skip the slow part of the check; the key, the mode, the app, the revocations, the
///   end date and the version are looked at every time.
/// - **Nothing is read back without the signing state.** A phone whose signing state is missing or can't be
///   read (a file cut off half way) has forgotten which keys were revoked: it drops what it stored and shows
///   nothing until the network's answer, which brings the notices again, has been checked anew.
/// - **Too large or too many is refused whole.** A manifest over [maxBytes] or with more than [maxMessages]
///   messages is not used at all, whether it just came or was read back.
class ManifestClient {
  ManifestClient(
    this.runtime, {
    required this.languages,
    required this.appVersion,
    required this.customKeys,
    required this.canInvite,
    required this.onCatalog,
    this.onAnswer,
  });

  final MessagesRuntime runtime;

  /// The language the app is in, the languages it has, and the phone's own language.
  final (String, List<String>, String) Function() languages;
  final String? Function() appVersion;

  /// The custom actions the app has registered now, and whether it gave the way to the referral share sheet.
  final List<String> Function() customKeys;
  final bool Function() canInvite;

  /// Told when the messages this phone holds have changed. [fresh]: they came from the network just now.
  final void Function(Catalog catalog, {required bool fresh}) onCatalog;

  /// Told after every answer of the server, "nothing new" and no answer included.
  final void Function()? onAnswer;

  /// The largest manifest taken (200 messages fit in far less), and the most messages read from one.
  static const int maxBytes = 1 << 20;
  static const int maxMessages = 200;

  /// The most languages the server takes in a header.
  static const int maxLanguages = 100;
  static const int retryMs = 60 * 1000;
  static const int defaultRefreshMs = 300 * 1000;

  /// After a pairing: how long the first preview is watched for, and how often.
  static const int previewWatchMs = 10 * 60 * 1000;
  static const int previewStepMs = 5 * 1000;

  /// How often a preview phone asks for its manifest while the app is in front, for [pairedPaceMs] after it was
  /// paired or a preview last arrived; after that, at the manifest's usual pace.
  static const int pairedStepMs = 30 * 1000;
  static const int pairedPaceMs = 30 * 60 * 1000;
  static const int _maxSchemes = 50;
  static const String bodyFile = 'manifest.json';
  static const String metaFile = 'manifest.meta';
  static const String checkedFile = 'manifest.checked';

  static final RegExp _scheme = RegExp(r'^([A-Za-z][A-Za-z0-9+.-]{0,63}):');

  /// The messages this phone holds; null until a manifest was accepted.
  Catalog? catalog;

  /// When the manifest was last asked for, in milliseconds since 1970.
  int lastFetchMs = 0;

  ActiveMode? _mode;
  ManifestRead? _read;
  String? _etag;

  /// The signing state as it is on the disk; null when there is none.
  String? _state;
  int _generation = 0;
  int _previewWatchUntil = 0;
  int _pairedPaceUntil = 0;
  Timer? _timer;
  Future<void> _queue = Future<void>.value();
  final Map<String, bool> _owns = {};

  /// One thing at a time, in the order asked: reading back, asking, accepting. A job asked for before the
  /// add-on slept or changed its key is dropped.
  Future<void> _serial(Future<void> Function() job) {
    final generation = _generation;
    final done = _queue.then((_) => Guard.async(GuardSite.background, null, () async {
          if (generation == _generation) await job();
        }));
    _queue = done.then((_) {}, onError: (Object _) {});
    return _queue;
  }

  /// The add-on woke with [mode]: what this phone kept for that key and mode is read back.
  Future<void> open(ActiveMode mode) {
    _generation++;
    _mode = mode;
    catalog = null;
    _read = null;
    _etag = null;
    _state = null;
    return _serial(() async {
      final files = runtime.files;
      final folder = mode.modeFolder;
      final state = await files.readText(mode.signingFile);
      // Without what this phone must never forget (which keys were revoked, the newest version of each
      // message), nothing it stored is read back. A state that can't be read is not an empty one: it is none,
      // and nothing shows until a manifest from the network, with its notices, has been checked anew
      if (state == null || !SigningState.readable(state)) return _forget(folder);
      _state = state;
      final body = await files.read('$folder/$bodyFile', maxBytes);
      final meta = _object(await files.readText('$folder/$metaFile', 4096));
      if (body == null || meta == null) return;
      final checked = _object(await files.readText('$folder/$checkedFile'));
      final read = await _job(mode, body, checked ?? const <Object?, Object?>{});
      if (mode != _mode) return;
      if (read == null) return _forget(folder);
      final etag = meta['etag'];
      if (!read.active || await _accept(mode, read, fresh: false)) {
        _etag = etag is String && etag.isNotEmpty ? etag : null;
      }
    });
  }

  /// The add-on sleeps: nothing more is asked for, and what was on its way is dropped.
  void stop() {
    _generation++;
    _mode = null;
    _timer?.cancel();
    _timer = null;
  }

  /// "Clear cache": the stored manifest goes, and the messages are asked for anew.
  Future<void> clear() {
    final mode = _mode;
    if (mode == null) return Future<void>.value();
    catalog = null;
    _read = null;
    _etag = null;
    unawaited(_serial(() => _forget(mode.modeFolder)));
    return fetch();
  }

  Future<void> _forget(String folder) async {
    final files = runtime.files;
    await files.remove('$folder/$bodyFile');
    await files.remove('$folder/$metaFile');
    await files.remove('$folder/$checkedFile');
  }

  /// This phone was just paired: its first preview comes once the phone has been confirmed in the dashboard and
  /// the draft signed for it, which takes from a few seconds to a few minutes. Until it is there, and for
  /// [previewWatchMs] at most, the manifest is asked for every few seconds while the app is in front.
  void paired() {
    final now = MsgClock.wallMs();
    _previewWatchUntil = now + previewWatchMs;
    _pairedPaceUntil = now + pairedPaceMs;
    if (_mode != null) _arm(previewStepMs);
  }

  /// This phone is no preview phone any more: the previews it held are dropped, and the manifest is asked for
  /// at its usual pace.
  void unpaired() {
    _previewWatchUntil = 0;
    _pairedPaceUntil = 0;
    final held = catalog;
    final read = _read;
    if (held == null || read == null || !held.entries.any((entry) => entry.preview)) return;
    final next = Catalog(read.json, entries: [
      for (final entry in held.entries)
        if (!entry.preview) entry,
    ]);
    catalog = next;
    onCatalog(next, fresh: false);
  }

  /// How long until the manifest is asked for again. A preview phone asks every few seconds while it waits for
  /// its first preview after a pairing, and more often for a while after it was paired or a preview arrived (the
  /// next one is sent from the dashboard and should be there in moments); then at the usual pace.
  int pace() {
    final usual = catalog?.refreshMs ?? defaultRefreshMs;
    if (!runtime.gate.isPaired) return usual;
    final now = MsgClock.wallMs();
    if (now < _previewWatchUntil) return previewStepMs;
    if (now >= _pairedPaceUntil) return usual;
    return usual < pairedStepMs ? usual : pairedStepMs;
  }

  /// The app came to the front: asked again when the last time is a minute ago or more, else at its pace.
  void resume() {
    if (_mode == null) return;
    if (MsgClock.wallMs() - lastFetchMs > retryMs) {
      unawaited(fetch());
    } else {
      _arm(pace());
    }
  }

  /// The app left the front: nothing is asked for until it is back.
  void pause() {
    _timer?.cancel();
    _timer = null;
  }

  void _arm(int delayMs) {
    _timer?.cancel();
    _timer = Guard.later(() {
      _timer = null;
      // Not while the app is away: it asks again when it is back in front
      if (runtime.ambient.inFront) {
        unawaited(fetch());
      } else {
        lastFetchMs = 0;
      }
    }, Duration(milliseconds: delayMs));
  }

  /// Asks for the manifest. Each message in the answer is checked before anything of it is used.
  Future<void> fetch() => _serial(() async {
        final mode = _mode;
        final http = runtime.http;
        if (mode == null || http == null) return;
        lastFetchMs = MsgClock.wallMs();
        final (app, all, phone) = languages();
        final headers = <String, String>{
          'Clikgate-App-Language': app,
          'Clikgate-Phone-Language': phone,
          'Clikgate-App-Languages': (all.isEmpty ? [app] : all).take(maxLanguages).join(','),
        };
        final etag = _etag;
        if (catalog != null && etag != null) headers['If-None-Match'] = etag;
        final version = appVersion();
        final answer = await http.call(
          'GET',
          '${MessageHttp.prefix}manifest',
          query: {
            if (version != null && version.isNotEmpty)
              'app_version': version.length > 50 ? version.substring(0, 50) : version,
          },
          headers: headers,
          maxBytes: maxBytes,
        );
        if (mode != _mode) return;
        _arm(answer == null ? retryMs : pace());
        // Whatever the server said (nothing new, or nothing at all): the clock may have ended something
        _answered();
        // Nothing new: the manifest this phone holds still stands (its messages were checked when it came)
        if (answer == null || answer.status != 200) return;
        final read = await _job(mode, answer.body, null);
        if (read == null || mode != _mode) return;
        runtime.gate.manifestSays(read.active, Entry.text(read.json['reason']));
        // It said messages aren't available here: the add-on sleeps
        if (runtime.gate.current == null || mode != _mode) return;
        final files = runtime.files;
        final folder = mode.modeFolder;
        await files.write('$folder/$bodyFile', answer.body);
        await files.writeText('$folder/$metaFile', jsonEncode({'etag': answer.etag ?? ''}));
        if (mode != _mode) return;
        if (!read.active || await _accept(mode, read, fresh: true)) _etag = answer.etag;
        _arm(pace());
      });

  void _answered() {
    final listener = onAnswer;
    if (listener != null) Guard.call(GuardSite.callback, null, listener);
  }

  Future<ManifestRead?> _job(ActiveMode mode, Uint8List body, Map<Object?, Object?>? known) async {
    final gate = runtime.gate;
    final job = ManifestJob(
      body: body,
      keys: List<String>.of(runtime.signingKeys),
      mode: mode.mode,
      platform: mode.facts.platform,
      identifier: mode.facts.identifier,
      nowSeconds: MsgClock.wallMs() ~/ 1000,
      state: _state,
      previewId: gate.previewId,
      paired: gate.isPaired,
      known: known,
    );
    try {
      return await Work.run(readManifest, job);
    } catch (error) {
      // It ran out of time or the isolate ended: nothing of this manifest is used
      MsgLog.failure('manifest', SkipReason.internalError.code, error);
      return null;
    }
  }

  /// Takes a manifest in: the signing state to the disk first, then every message that passed, with what this
  /// app can open and the image files this phone needs. False when nothing of it could be used.
  Future<bool> _accept(ActiveMode mode, ManifestRead read, {required bool fresh}) async {
    final files = runtime.files;
    SigningState? seenBefore;
    final state = read.state;
    if (state != null) {
      if (await files.writeText(mode.signingFile, state)) {
        _state = state;
      } else {
        // The newest versions couldn't be kept: nothing this phone hadn't seen before is used. What it had
        // seen stays, and what the organisation withdrew goes
        seenBefore = SigningState.decode(_state);
        if (MsgLog.on) MsgLog.d('the signing state could not be saved: new messages wait');
      }
    } else if (_state == null) {
      // So that what is stored now can be read back: a phone without this file reads nothing back
      if (await files.writeText(mode.signingFile, '{}')) _state = '{}';
    }
    if (mode != _mode) return false;
    final before = seenBefore;
    bool usable(Sealed sealed) => before == null || sealed.preview || before.newest(sealed.id) >= sealed.version;

    for (final (id, version, variant, detail) in read.refused) {
      if (MsgLog.on) MsgLog.d('$id: signature check failed ($detail)');
      // A message that ran out while it was stored on the phone simply goes; everything else is reported
      if (!fresh && detail == 'expired') continue;
      Safety.note(MessageRef(id, version, variant: variant), SkipReason.signatureInvalid, detail);
    }

    final schemes = await _ownSchemes(read);
    if (mode != _mode) return false;
    final settings = Entry.map(read.json['settings']) ?? const <Object?, Object?>{};
    final ids = [
      for (final item in read.messages)
        if (item.problem == null && usable(item.sealed)) item.sealed.id,
    ];
    final views = PlatformDispatcher.instance.views;
    final ratio = views.isEmpty ? 1.0 : views.first.devicePixelRatio;
    final keys = customKeys();
    final entries = <Entry>[];
    for (final item in read.messages) {
      if (!usable(item.sealed)) continue;
      final entry = _entry(
          item, _policy(item.sealed.message, settings, schemes, ids, keys, canInvite()), ratio, mode.facts.lowMemory);
      if (entry != null) entries.add(entry);
    }
    if (fresh) await files.writeText('${mode.modeFolder}/$checkedFile', jsonEncode(read.signedBy));
    if (mode != _mode) return false;
    // "Show now" is the dashboard's word of this moment: a stored copy read back at a later launch doesn't say it
    if (!fresh) read.json.remove('show_now');
    final next = Catalog(read.json, entries: entries);
    catalog = next;
    _read = read;
    // A preview signed for this phone arrived: it is in use as a preview phone, and what it waited for is here
    if (fresh && read.previews > 0) {
      runtime.gate.previewTaken();
      _previewWatchUntil = 0;
      _pairedPaceUntil = MsgClock.wallMs() + pairedPaceMs;
    }
    onCatalog(next, fresh: fresh);
    return true;
  }

  /// One accepted message as the rest of the add-on uses it; null (and reported) when its layout, one of its
  /// actions or one of its images can't be used.
  Entry? _entry(ReadMessage item, ActionPolicy policy, double ratio, bool lowMemory) {
    final sealed = item.sealed;
    final message = sealed.message;
    final parsed = item.parsed;
    final ref = MessageRef(
      sealed.id,
      sealed.version,
      variant: sealed.variant,
      placeKey: parsed == null || parsed.format.overlay ? null : Entry.text(message['place_key']),
      preview: sealed.preview,
    );
    if (parsed == null) {
      Safety.refuse(ref, item.problem ?? SkipReason.invalidLayout);
      return null;
    }
    final needs = <String, AssetNeed>{};
    final reason = Guard.run<SkipReason?>(GuardSite.actionCheck, null, SkipReason.internalError, () {
      try {
        for (final frame in parsed.frames) {
          for (final action in [frame.tapAction, for (final block in frame.blocks) block.action]) {
            if (action == null) continue;
            try {
              SafeAction.vet(action, policy);
            } on Refused catch (refusal) {
              // Only this app version can't open it now (an action it registers later): checked again when
              // the message is about to be drawn
              if (refusal.reason != SkipReason.actionUnavailable) rethrow;
            }
          }
        }
        // Sizes and checksums of the pictures come from the signed message, and from nowhere else
        final assets = message['assets'];
        if (assets is Map<Object?, Object?>) {
          for (final id in assets.keys.take(64)) {
            if (id is! String) continue;
            final need = AssetNeed.from(assets, id, ratio, lowMemory: lowMemory);
            if (need == null) continue;
            if (need.tooLarge) return SkipReason.imageTooLarge;
            needs[id] = need;
          }
        }
        return null;
      } on Refused catch (refusal) {
        return refusal.reason;
      }
    });
    if (reason != null) {
      Safety.refuse(ref, reason);
      return null;
    }
    return Entry(
      ref: ref,
      message: message,
      parsed: parsed,
      delivery: item.delivery,
      notBeforeMs: (sealed.notBefore ?? 0) * 1000,
      notAfterMs: (sealed.notAfter ?? 0) * 1000,
      stamp: sealed.digest,
      policy: policy,
      needs: needs,
    );
  }

  /// What [entry]'s buttons may open as things are now: the organisation's settings, the message's own signed
  /// links, the schemes this app owns and the actions it has registered by now.
  ActionPolicy policyOf(Entry entry) {
    final held = catalog;
    return _policy(
      entry.message,
      held?.settings ?? const <Object?, Object?>{},
      [
        for (final scheme in _owns.entries)
          if (scheme.value) scheme.key,
      ],
      [for (final other in held?.entries ?? const <Entry>[]) other.id],
      customKeys(),
      canInvite(),
    );
  }

  /// The policy of a manifest. Its `settings.action_policy` is `{"allowed_web_domains": [...] | null}`. No
  /// `action_policy` at all: the phone's own checks alone. One that is there but isn't what it should be allows
  /// no web page.
  static ActionPolicy _policy(Map<Object?, Object?> message, Map<Object?, Object?> settings, List<String> schemes,
      List<String> ids, List<String> customKeys, bool canInvite) {
    List<Object?>? web;
    final policy = settings['action_policy'];
    if (policy != null) {
      final domains = policy is Map<Object?, Object?> ? policy['allowed_web_domains'] : const <Object?>[];
      if (domains != null) web = domains is List<Object?> ? domains : const <Object?>[];
    }
    return ActionPolicy(
      appSchemes: schemes,
      webDomains: web,
      customKeys: customKeys,
      messageIds: ids,
      links: Entry.map(message['links']),
      canInvite: canInvite,
    );
  }

  /// The link schemes named in the messages that this app itself owns, as the phone says: each scheme is
  /// asked about once a launch.
  Future<List<String>> _ownSchemes(ManifestRead read) async {
    final named = <String>{};
    for (final item in read.messages) {
      final parsed = item.parsed;
      if (parsed == null) continue;
      for (final frame in parsed.frames) {
        _schemesOf(frame.tapAction, named, 0);
        for (final block in frame.blocks) {
          _schemesOf(block.action, named, 0);
        }
      }
      final links = Entry.map(item.sealed.message['links']);
      for (final link in links?.values.take(64) ?? const <Object?>[]) {
        _schemeOf(Entry.map(Entry.map(link)?['deep_link'])?['path'], named);
      }
    }
    for (final scheme in named) {
      if (_owns.containsKey(scheme) || _owns.length >= _maxSchemes) continue;
      _owns[scheme] = await runtime.host.ownsScheme(scheme);
    }
    return [
      for (final scheme in _owns.entries)
        if (scheme.value) scheme.key,
    ];
  }

  static void _schemesOf(Object? action, Set<String> out, int depth) {
    if (action is! Map<Object?, Object?> || depth > 3) return;
    _schemeOf(action['path'], out);
    _schemesOf(action['fallback'], out, depth + 1);
  }

  static void _schemeOf(Object? path, Set<String> out) {
    if (path is! String) return;
    final scheme = _scheme.firstMatch(path)?.group(1)?.toLowerCase();
    if (scheme != null && scheme != 'https' && scheme != 'http') out.add(scheme);
  }

  static Map<Object?, Object?>? _object(String? text) {
    if (text == null) return null;
    try {
      final value = jsonDecode(text);
      return value is Map<Object?, Object?> ? value : null;
    } catch (_) {
      return null;
    }
  }
}
