// This add-on is released with exactly one version of clikgate_engage (pubspec.yaml) and draws with Engage's own
// signature check, layout reader and limits, so it uses Engage's implementation directly.
// ignore_for_file: implementation_imports
import 'dart:convert';
import 'dart:typed_data';

import 'package:clikgate_engage/src/layout/blocks.dart' show MessageBlocks;
import 'package:clikgate_engage/src/layout/model.dart' show ParsedMessage;
import 'package:clikgate_engage/src/layout/parser.dart' show LayoutParser;
import 'package:clikgate_engage/src/safety/reasons.dart' show Refused, SkipReason;
import 'package:clikgate_engage/src/trust/seal.dart' show Sealed, SealRequest, checkManifest;

import 'anchors.dart' show anchorNamePattern;

/// The three guidance formats, as messages name them.
const List<String> guidanceFormats = ['tooltip', 'spotlight', 'coach_marks'];

/// Where a bubble goes beside its anchor.
enum Placement { auto, above, below, start, end }

/// One bubble: the anchor it points at and its content, read exactly as a dialog's.
class GuidanceStep {
  const GuidanceStep(this.id, this.anchor, this.placement, this.layout);

  /// The coach mark's step id; null for a tooltip and a spotlight.
  final String? id;
  final String anchor;
  final Placement placement;
  final ParsedMessage layout;
}

/// A tooltip, a spotlight or coach marks, read from its signed text.
class GuidanceLayout {
  const GuidanceLayout(this.format, this.steps,
      {this.autoDismissSeconds, this.controls = const {}, this.controlsLayout, this.counter = true});

  final String format;
  final List<GuidanceStep> steps;

  /// A tooltip that closes by itself after this many seconds (3 to 30); null: it stays.
  final int? autoDismissSeconds;

  /// Coach marks: the text ids of the `next`, `back`, `skip` and `done` controls.
  final Map<String, String> controls;

  /// Coach marks: the four control texts as one layout of text blocks (never drawn), so Engage picks their words
  /// in the person's language and cleans them exactly as it does a bubble's.
  final ParsedMessage? controlsLayout;

  /// Coach marks: "2 / 3" is shown.
  final bool counter;

  bool get spotlight => format != 'tooltip';
}

/// One accepted message of the guidance manifest.
class GuidanceRead {
  const GuidanceRead(this.sealed, this.delivery, this.layout, this.problem);

  final Sealed sealed;

  /// The manifest's entry around the signed text (`priority`, `limits`, `device_conditions`, ...).
  final Map<Object?, Object?> delivery;
  final GuidanceLayout? layout;
  final SkipReason? problem;
}

/// The guidance manifest, checked: the messages that passed, and the ids of the ones that didn't.
class GuidanceManifest {
  GuidanceManifest(this.json, this.refreshSeconds);

  /// The manifest without its message lists.
  final Map<Object?, Object?> json;
  final int refreshSeconds;
  final List<GuidanceRead> messages = [];
  final List<(String, int, String)> refused = [];

  /// What the check learned for good (newer versions, withdrawals, revoked keys), to be stored before anything in
  /// [messages] is used; null when nothing new was learned.
  String? state;
}

/// What the check of one guidance manifest is given. Everything but [body] comes from the app and from what Engage
/// keeps on the phone, never from the network.
class GuidanceJob {
  const GuidanceJob({
    required this.body,
    required this.keys,
    required this.mode,
    required this.platform,
    required this.identifier,
    required this.nowSeconds,
    this.state,
    this.held,
    this.blocks,
  });

  final Uint8List body;
  final List<String> keys;
  final String mode;
  final String platform;
  final String identifier;
  final int nowSeconds;

  /// Engage's signing state (revoked keys, newest versions seen), read and never written here.
  final String? state;
  final String? held;
  final MessageBlocks? blocks;
}

/// The most a guidance manifest may be, and the most messages it may hold (as an in-app manifest).
const int maxGuidanceBytes = 2 << 20;
const int maxGuidanceMessages = 200;

final RegExp _messageId = RegExp(r'^iam_[0-9A-Za-z]{26}$');
final RegExp _stepId = RegExp(r'^[A-Za-z0-9_-]{1,40}$');

/// Checks [job]'s manifest with Engage's own verifier (signing design in full, version memory included) and reads
/// every accepted guidance layout. Null when nothing of it may be used. Runs in a background isolate.
GuidanceManifest? readGuidance(GuidanceJob job) {
  MessageBlocks.installed = job.blocks;
  if (job.body.length > maxGuidanceBytes) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(job.body));
  } catch (_) {
    return null;
  }
  if (decoded is! Map<Object?, Object?> || decoded['schema_version'] != 1) return null;
  final listed = decoded['messages'];
  final messages = listed is List<Object?> ? listed : const <Object?>[];
  if (messages.length > maxGuidanceMessages) return null;
  final answer = checkManifest(SealRequest(
    keys: job.keys,
    mode: job.mode,
    platform: job.platform,
    identifier: job.identifier,
    nowSeconds: job.nowSeconds,
    state: job.state,
    held: job.held,
    revocations: decoded['revocations'],
    withdrawals: decoded['withdrawals'],
    signedSettings: decoded['signed_settings'],
    messages: messages,
  ));
  final refresh = decoded['refresh_seconds'];
  final read = GuidanceManifest({
    for (final entry in decoded.entries)
      if (entry.key != 'messages' && entry.key != 'revocations' && entry.key != 'withdrawals') entry.key: entry.value,
  }, refresh is int ? refresh.clamp(60, 86400) : 300)
    ..state = answer.state;
  for (final refusal in answer.refused) {
    final id = refusal.id;
    final version = refusal.version;
    if (id is String && _messageId.hasMatch(id)) {
      read.refused.add((id, version is int && version >= 1 ? version : 1, refusal.detail));
    }
  }
  for (final sealed in answer.accepted) {
    final entry = messages[sealed.index] as Map<Object?, Object?>;
    final message = sealed.message;
    GuidanceLayout? layout;
    SkipReason? problem;
    try {
      layout = parseGuidance(message['format'], message['content']);
    } on Refused catch (refusal) {
      problem = refusal.reason;
    } catch (_) {
      problem = SkipReason.invalidLayout;
    }
    read.messages.add(GuidanceRead(
      sealed,
      {
        for (final item in entry.entries)
          if (item.key != 'signed' && item.key != 'signatures') item.key: item.value,
      },
      layout,
      problem,
    ));
  }
  return read;
}

Never _bad() => throw const Refused(SkipReason.invalidLayout);

Map<String, Object?> _map(Object? value) {
  if (value is! Map) _bad();
  final out = <String, Object?>{};
  for (final MapEntry(:key, :value) in value.entries) {
    if (key is! String) _bad();
    out[key] = value;
  }
  return out;
}

const List<String> _single = [
  'schema_version', 'design_mode', 'root', 'dark', 'dismiss', 'text_overflow', 'anchor', 'auto_dismiss_seconds', //
];
const List<String> _coach = ['schema_version', 'design_mode', 'dismiss', 'text_overflow', 'steps', 'controls'];
const List<String> _stepKeys = ['id', 'anchor', 'root', 'dark', 'design_mode'];
const List<String> _controlKeys = ['next', 'back', 'skip', 'done'];

void _only(Map<String, Object?> json, List<String> allowed) {
  for (final key in json.keys) {
    if (!allowed.contains(key)) throw const Refused(SkipReason.unknownField);
  }
}

/// A guidance layout. Each bubble's blocks are read by Engage's layout reader exactly as a dialog's, with the same
/// limits, styles, actions and dark designs; what only guidance has (the anchor, the steps, the controls) is
/// checked here. Throws [Refused] for anything this package won't draw.
GuidanceLayout parseGuidance(Object? format, Object? content) {
  if (format is! String || !guidanceFormats.contains(format)) _bad();
  final json = _map(content);
  final coach = format == 'coach_marks';
  _only(json, coach ? _coach : _single);
  final dismiss = json['dismiss'];
  if (dismiss != null) {
    final flags = _map(dismiss);
    _only(flags, const ['close_button', 'tap_outside', 'swipe']);
    if (flags.values.any((flag) => flag is! bool)) _bad();
    // A spotlight and coach marks always have a way out the person can see
    if (format != 'tooltip' && flags['close_button'] == false) _bad();
  }
  ParsedMessage bubble(Map<String, Object?> from, Object? mode) => LayoutParser.parse('dialog', {
        'schema_version': json['schema_version'],
        if (mode != null) 'design_mode': mode,
        'root': from['root'],
        if (from['dark'] != null) 'dark': from['dark'],
        if (dismiss != null) 'dismiss': dismiss,
        if (json['text_overflow'] != null) 'text_overflow': json['text_overflow'],
      });
  if (!coach) {
    final (anchor, placement) = _anchor(json['anchor']);
    final seconds = json['auto_dismiss_seconds'];
    if (seconds != null && (format != 'tooltip' || seconds is! int || seconds < 3 || seconds > 30)) _bad();
    return GuidanceLayout(format, [GuidanceStep(null, anchor, placement, bubble(json, json['design_mode']))],
        autoDismissSeconds: seconds as int?);
  }
  final steps = json['steps'];
  if (steps is! List<Object?>) _bad();
  if (steps.length < 2 || steps.length > 5) throw const Refused(SkipReason.limitExceeded);
  final read = <GuidanceStep>[];
  for (final item in steps) {
    final step = _map(item);
    _only(step, _stepKeys);
    final id = step['id'];
    if (id is! String || !_stepId.hasMatch(id) || read.any((other) => other.id == id)) _bad();
    final (anchor, placement) = _anchor(step['anchor']);
    read.add(GuidanceStep(id, anchor, placement, bubble(step, step['design_mode'] ?? json['design_mode'])));
  }
  final controls = _map(json['controls']);
  _only(controls, [..._controlKeys, 'counter']);
  final counter = controls['counter'] ?? true;
  if (counter is! bool) _bad();
  final ids = {
    for (final name in _controlKeys)
      name: switch (controls[name]) { final String id => id, _ => _bad() },
  };
  final words = LayoutParser.parse('dialog', {
    'schema_version': json['schema_version'],
    'root': {
      'id': 'controls',
      'type': 'container',
      'children': [
        for (final MapEntry(:key, :value) in ids.entries) {'id': 'control_$key', 'type': 'text', 'text': value},
      ],
    },
  });
  return GuidanceLayout(format, read, controls: ids, controlsLayout: words, counter: counter);
}

(String, Placement) _anchor(Object? value) {
  final anchor = _map(value);
  _only(anchor, const ['name', 'placement']);
  final name = anchor['name'];
  if (name is! String || !anchorNamePattern.hasMatch(name)) _bad();
  final placement = anchor['placement'] ?? 'auto';
  for (final one in Placement.values) {
    if (one.name == placement) return (name, one);
  }
  _bad();
}
