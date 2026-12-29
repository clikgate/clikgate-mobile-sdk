import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show PlatformDispatcher;

import '../assets/gate.dart';
import '../assets/http.dart';
import '../gate/gate.dart';
import '../layout/blocks.dart';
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
    this.held,
    this.previewId,
    this.paired = false,
    this.known,
    this.blocks,
  });

  final Uint8List body;
  final List<String> keys;
  final String mode;
  final String platform;
  final String identifier;
  final int nowSeconds;

  /// The stored signing state of this mode, as text.
  final String? state;

  /// The organisation's signed settings this phone took in last, as it stored them.
  final String? held;

  /// This phone's own preview ID while it is a preview phone.
  final String? previewId;
  final bool paired;

  /// Null for a manifest that just came from the network. For one the phone reads back from its own storage:
  /// which key signed each signed text when it was checked before it was stored.
  final Map<Object?, Object?>? known;

  /// The blocks add-on, when the app uses it: the layouts are read in an isolate of their own, which has to be
  /// told.
  final MessageBlocks? blocks;
}

/// One message whose signature check passed, with its layout read strictly.
class ReadMessage {
  ReadMessage(this.sealed, this.delivery, this.parsed, this.problem, [this.story]);

  /// A story's own layout (its label, picture and parts), read from the same signed text; null for any other
  /// message. [parsed] then holds every part's frame, so everything that looks at a message's blocks (its
  /// actions, pictures and words) looks at the whole story.
  final ParsedStory? story;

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

  /// The manifest without its messages and notices. Its `settings` are the unsigned ones as far as they count on
  /// this phone, and its `signed_settings` what the signature check found of the organisation's signed ones
  /// ([Catalog.settings]), never what the manifest carried.
  final Map<Object?, Object?> json;
  final List<ReadMessage> messages = [];

  /// The messages that failed the signature check: the id, version and variant each was listed under (only in
  /// the forms a report may carry) and the check that failed.
  final List<(String, int, String?, String)> refused = [];

  /// The signing state to store, or null when nothing changed. **It must be on the disk before any message
  /// this phone hasn't seen before is used.**
  String? state;

  /// The signed settings to store in place of the ones held, after [state]; null when the ones held stay. And
  /// why the ones this manifest brought weren't taken in, if they weren't.
  String? held;
  String? settingsProblem;

  /// The SHA-256 of each accepted signed text to the ID of the key that signed it.
  final Map<String, String> signedBy = {};

  /// True when one of the app's keys signs for this mode.
  bool usable = false;

  /// The manifest as it is stored when it holds values for this person alone (a first name can be among them):
  /// without them. They are used from memory and never written to the phone. Null: it is stored as it came.
  Uint8List? stored;

  /// How many of the accepted messages are previews signed for this phone.
  int previews = 0;

  bool get active => json['active'] == true;
}

final RegExp _messageId = RegExp(r'^iam_[0-9A-Za-z]{26}$');

/// The format of a story: its parts are full-screen layouts, so it has no format of its own among the others.
const String storyFormat = 'story';

/// Every part of [story] as one full-screen layout of one frame a part: what the action check, the pictures and
/// the words of a message look at.
ParsedMessage storyLayout(ParsedStory story) => ParsedMessage(
      MessageFormat.fullScreen,
      [
        for (final part in story.parts) ...part.message.frames,
      ],
      const Dismiss(true, false, true),
      false,
      null,
      version: Limits.tapsSchemaVersion,
    );

final RegExp _variantName = RegExp(r'^([a-z]|control)$');

/// The organisation's settings as the rest of the add-on reads them, from the unsigned ones a manifest [carried]
/// and what the signature check found.
///
/// - [signed]: the signed settings this phone holds, whole. Nothing unsigned replaces or widens them, and only
///   they can turn the built-in quiet words off.
/// - Otherwise the unsigned ones, with the built-in quiet words always on and the organisation's own added. On
///   a phone that has once held signed settings the limits are the lowest there are (none given), and a web
///   page opens only on a domain the last signed list this phone holds allowed too.
Map<Object?, Object?> _inForce(Object? carried, SealAnswer answer, bool signed) {
  final given = Entry.map(carried) ?? const <Object?, Object?>{};
  final held = answer.settings;
  final from = signed ? held! : given;
  final quiet = Entry.map(from['quiet']);
  var web = from['web_domains'];
  if (!signed) {
    // `{"allowed_web_domains": [...] | null}`. No `action_policy` at all: the phone's own checks alone. One
    // that is there but isn't what it should be allows no web page
    final policy = given['action_policy'];
    if (policy != null) {
      web = policy is Map<Object?, Object?> ? policy['allowed_web_domains'] : const <Object?>[];
      if (web != null && web is! List<Object?>) web = const <Object?>[];
    }
    final last = held?['web_domains'];
    if (last is List<Object?>) web = web is List<Object?> ? web.where(last.contains).toList() : last;
  }
  return {
    ...given,
    'limits': signed || !answer.floor ? from['limits'] : null,
    'quiet': {
      'screens': quiet?['screens'],
      'words': [
        if (!signed || quiet?['defaults'] != false) ...Catalog.defaultQuiet,
        ...Entry.strings(quiet?['words']),
      ],
    },
    'action_policy': {'allowed_web_domains': web},
  };
}

/// Reads one manifest: its revocation notices first, then its withdrawal notices and the organisation's signed
/// settings, then each message's signature, then the layout of every message that passed, strictly. Everything in and out is plain data. Null for bytes that aren't a manifest
/// this package reads. Never throws.
ManifestRead? readManifest(ManifestJob job) {
  MessageBlocks.installed = job.blocks;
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
    withdrawals: decoded['withdrawals'],
    signedSettings: decoded['signed_settings'],
    held: job.held,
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
      if (entry.key != 'messages' && entry.key != 'revocations' && entry.key != 'withdrawals') entry.key: entry.value,
    'settings': _inForce(decoded['settings'], answer, false),
    'signed_settings': answer.settingsEnd > 0
        ? {'settings': _inForce(decoded['settings'], answer, true), 'until': answer.settingsEnd}
        : null,
  })
    ..state = answer.state
    ..held = answer.held
    ..settingsProblem = answer.settingsProblem
    ..usable = answer.usable;
  final own = decoded['values'];
  if (own is Map<Object?, Object?> && own.isNotEmpty) {
    read.stored = utf8.encode(jsonEncode({
      for (final entry in decoded.entries)
        if (entry.key != 'values') entry.key: entry.value,
    }));
  }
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
    ParsedStory? story;
    SkipReason? problem;
    try {
      final version = message['schema_version'];
      if (version != null && version != Limits.schemaVersion && version != Limits.tapsSchemaVersion && version != Limits.newestSchemaVersion) {
        throw const Refused(SkipReason.schemaVersionUnsupported);
      }
      final format = message['format'];
      if (format == storyFormat) {
        // Read here, from the text whose signature was just checked: the parts, the label, the buttons and the
        // dates are one signed document, and nothing of a story is used unless all of it passed
        story = LayoutParser.parseStory(message['content']);
        parsed = storyLayout(story);
      } else {
        parsed = LayoutParser.parse(format is String ? format : '', message['content']);
      }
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
      story,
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
///   version of a message, a message withdrawn, a newer version of the signed settings) is written before any
///   message this phone hasn't seen before is used. When it can't be
///   written, only what the phone had seen before is used, so nothing the organisation withdrew stays either.
/// - **Kept per SDK key and mode,** beside the bytes as they came, with the key that signed each signed text.
///   Read back, those bytes skip the slow part of the check; the key, the mode, the app, the revocations, the
///   end date and the version are looked at every time.
/// - **The organisation's signed settings are kept beside the signing state,** as they came, and checked with
///   every manifest and at every launch: once their key is revoked or their end has come they count no longer,
///   and a phone that has held signed settings never goes back to trusting unsigned ones ([Catalog]).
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
  static const int _maxSchemes = 50;
  static const String bodyFile = 'manifest.json';
  static const String metaFile = 'manifest.meta';
  static const String checkedFile = 'manifest.checked';

  static final RegExp _scheme = RegExp(r'^([A-Za-z][A-Za-z0-9+.-]{0,63}):');

  /// The messages this phone holds; null until a manifest was accepted.
  Catalog? catalog;

  /// When the manifest was last asked for, in milliseconds since 1970.
  int lastFetchMs = 0;

  /// The last time it was asked for, the server answered (the manifest, or "nothing new"). When it was asked for
  /// is up to the version check: there is no timer here.
  bool ok = false;

  /// The last time it was asked for, what the server holds was taken in: it said "nothing new", or its manifest
  /// was read and accepted. An answer that couldn't be read is not: it is asked for again after the waits of a
  /// failure, without waiting for the next change.
  bool taken = false;

  /// False when none of the app's keys can sign for this mode: no call is made then (nothing could ever show).
  /// From the keys' names until a manifest was read, then from the signing check.
  bool usable = true;

  /// Failures in a row, and when the last one was (on [MsgClock.raw]). Only a manifest taken in resets them.
  int _fails = 0;
  int _failedAt = 0;

  /// The manifest may be asked for again after a failure: 60, 120, 240, 480, then 900 seconds after it.
  bool get due => _fails == 0 || MsgClock.raw() - _failedAt >= (60 << (_fails - 1)).clamp(60, 900) * 1000000;

  ActiveMode? _mode;
  ManifestRead? _read;
  String? _etag;

  /// The optional blocks the answer [_etag] names was asked with ('' for none): an answer for other blocks is never
  /// taken as "nothing new".
  String _etagBlocks = '';

  /// The optional blocks the request on its way was made with; null while none is.
  String? _asking;

  /// The signing state as it is on the disk; null when there is none. And the signed settings held.
  String? _state;
  String? _held;
  int _generation = 0;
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
    _state = _held = null;
    ok = taken = false;
    _fails = 0;
    usable = runtime.keysFit(mode.mode);
    return _serial(() async {
      final files = runtime.files;
      final folder = mode.modeFolder;
      final state = await files.readText(mode.signingFile);
      // Without what this phone must never forget (which keys were revoked, the newest version of each
      // message), nothing it stored is read back. A state that can't be read is not an empty one: it is none,
      // and nothing shows until a manifest from the network, with its notices, has been checked anew
      if (state == null || !SigningState.readable(state)) return _forget(folder);
      _state = state;
      _held = await files.readText(mode.settingsFile, 2 * maxBytes);
      final body = await files.read('$folder/$bodyFile', maxBytes);
      final meta = _object(await files.readText('$folder/$metaFile', 4096));
      if (body == null || meta == null) return;
      final checked = _object(await files.readText('$folder/$checkedFile'));
      final read = await _job(mode, body, checked ?? const <Object?, Object?>{});
      if (mode != _mode) return;
      if (read == null) return _forget(folder);
      usable = read.usable;
      // A file an older version stored with values for this person in it is written again at once without them
      final etag = meta['etag'];
      final blocks = meta['blocks'];
      if (read.stored != null) await _store(folder, read, body, null, blocks is String ? blocks : '');
      if (mode != _mode) return;
      if (!read.active || await _accept(mode, read, fresh: false)) {
        _etag = etag is String && etag.isNotEmpty && read.stored == null ? etag : null;
        _etagBlocks = blocks is String ? blocks : '';
      }
    });
  }

  /// The add-on sleeps: nothing more is asked for, and what was on its way is dropped.
  void stop() {
    _generation++;
    _mode = null;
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

  /// This phone is no preview phone any more: the previews it held are dropped.
  void unpaired() {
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

  /// What the app can draw has changed: messages taken in that were asked for without it are asked for again.
  /// Before any were taken in there is nothing to do (the next request says what the app draws).
  void again() {
    final names = MessageBlocks.installed?.names ?? '';
    final asking = _asking;
    // A request on its way without them is followed by one with them
    if (asking != null ? asking != names : catalog != null && _etagBlocks != names) unawaited(fetch());
  }

  /// Asks for the manifest. Each message in the answer is checked before anything of it is used.
  Future<void> fetch() => _serial(() async {
        final mode = _mode;
        final http = runtime.http;
        // At its hourly cap: not asked, and not a failure (the wait after one is not set again)
        if (mode == null || http == null || !usable || !runtime.calls.take('${MessageHttp.prefix}manifest', false)) return;
        lastFetchMs = MsgClock.wallMs();
        final (app, all, phone) = languages();
        final headers = <String, String>{
          'Clikgate-App-Language': app,
          'Clikgate-Phone-Language': phone,
          'Clikgate-App-Languages': (all.isEmpty ? [app] : all).take(maxLanguages).join(','),
        };
        final blocks = MessageBlocks.installed;
        final asked = blocks?.names ?? '';
        final etag = _etag;
        if (catalog != null && etag != null && _etagBlocks == asked) headers['If-None-Match'] = etag;
        // The newest layout this package reads: taps on any block, stories and the app's own values come with
        // version 2 (without it Clikgate sends version-1 copies, and no story), the optional blocks with 3; and
        // the optional blocks the app can draw, from what is in use now: none without the blocks add-on, and then
        // no message that holds one is sent
        headers['Clikgate-Layout-Schema'] = '${Limits.newestSchemaVersion}';
        if (blocks != null) headers['Clikgate-Layout-Blocks'] = asked;
        final version = appVersion();
        final HttpAnswer? answer;
        _asking = asked;
        try {
          answer = await http.call(
            'GET',
            '${MessageHttp.prefix}manifest',
            query: {
              if (version != null && version.isNotEmpty)
                'app_version': version.length > 50 ? version.substring(0, 50) : version,
            },
            headers: headers,
            maxBytes: maxBytes,
          );
        } finally {
          _asking = null;
        }
        if (mode != _mode) return;
        ok = answer != null && (answer.status == 200 || answer.status == 304);
        taken = answer?.status == 304;
        if (taken) {
          _fails = 0;
        } else if (!ok) {
          _failed();
        }
        // Whatever the server said (nothing new, or nothing at all): the clock may have ended something
        _answered();
        // Nothing new: the manifest this phone holds still stands (its messages were checked when it came)
        if (answer == null || answer.status != 200) return;
        // A manifest that came counts as a success only once it is taken in. Every other way out of here, one that
        // can't be read and a throw in storing or accepting it included, is a failure and waits like one; a job
        // that finds the add-on asleep or on another key since leaves the new state alone
        var done = false;
        try {
          final read = await _job(mode, answer.body, null);
          if (mode != _mode || read == null) return;
          usable = read.usable;
          runtime.gate.manifestSays(read.active, Entry.text(read.json['reason']));
          // It said messages aren't available here: the add-on sleeps
          if (runtime.gate.current == null || mode != _mode) return;
          final folder = mode.modeFolder;
          await _store(folder, read, answer.body, answer.etag, asked);
          if (mode != _mode) return;
          if (!read.active || await _accept(mode, read, fresh: true)) {
            _etag = answer.etag;
            _etagBlocks = asked;
            taken = true;
            _fails = 0;
            done = true;
          }
        } finally {
          if (!done && mode == _mode) _failed();
        }
      });

  void _failed() {
    if (_fails < 5) _fails++;
    _failedAt = MsgClock.raw();
  }

  /// Writes the manifest to the phone. What it holds for this person alone is left out, and with it the tag
  /// that would have the next launch told "nothing new": that launch asks for the manifest whole, and the
  /// values come with it.
  Future<void> _store(String folder, ManifestRead read, Uint8List body, String? etag, [String blocks = '']) async {
    final files = runtime.files;
    final own = read.stored;
    await files.write('$folder/$bodyFile', own ?? body);
    await files.writeText('$folder/$metaFile', jsonEncode({'etag': own == null ? etag ?? '' : '', 'blocks': blocks}));
  }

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
      held: _held,
      previewId: gate.previewId,
      paired: gate.isPaired,
      known: known,
      blocks: MessageBlocks.installed,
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
    // The signed settings are kept only with the version they are remembered under
    final held = read.held;
    if (held != null && seenBefore == null && await files.writeText(mode.settingsFile, held)) _held = held;
    if (MsgLog.on && read.settingsProblem != null) MsgLog.d('signed settings not taken in (${read.settingsProblem})');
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
    final settings = Catalog(read.json).settings;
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
    if (fresh && read.previews > 0) runtime.gate.previewTaken();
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
      final problem = item.problem ?? SkipReason.invalidLayout;
      // A block this app doesn't draw is named
      Safety.onFailure(ref, problem, true, problem == SkipReason.blockNotDrawn ? MessageBlocks.missing(message['content']) : null);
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
      story: item.story,
      delivery: item.delivery,
      notBeforeMs: (sealed.notBefore ?? 0) * 1000,
      notAfterMs: (sealed.notAfter ?? 0) * 1000,
      stamp: sealed.digest,
      policy: policy,
      needs: needs,
    );
  }

  /// What [entry]'s buttons may open as things are now: the organisation's settings in force, the message's own
  /// signed links, the schemes this app owns and the actions it has registered by now.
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

  /// The policy of a message under the [settings] in force ([Catalog.settings]). Their `action_policy` is
  /// `{"allowed_web_domains": [...] | null}`: null is no list, the phone's own checks alone.
  static ActionPolicy _policy(Map<Object?, Object?> message, Map<Object?, Object?> settings, List<String> schemes,
      List<String> ids, List<String> customKeys, bool canInvite) {
    final web = Entry.map(settings['action_policy'])?['allowed_web_domains'];
    return ActionPolicy(
      appSchemes: schemes,
      webDomains: web is List<Object?> ? web : null,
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
