import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';

import '../assets/http.dart';
import '../gate/compatibility.dart';
import '../gate/gate.dart';
import '../host/overlay.dart' show MessagesHost;
import '../public/setup.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart' show GuardSite;
import '../safety/guard.dart';
import '../safety/log.dart';
import '../trust/actions.dart';
import '../trust/bytes.dart';
import '../trust/hash.dart';
import '../trust/keys.dart';
import 'contracts.dart';

/// What the app reports about itself to Clikgate (its theme, places, screens, custom actions, paths, languages,
/// the versions of the add-on and of the Clikgate SDK, and the IDs of the signing keys built into it), and
/// "Check my setup".
///
/// Everything in the report is the app's own words for its own things: names of screens, places, actions and
/// paths, language codes, colours. Never anything about the person and never what is on a screen. The report
/// holds exactly the fields Clikgate takes, each within its limits: Clikgate refuses a report with anything
/// else.
class SetupFeature implements SetupPart {
  /// [facts] gives what the other parts know, under the report's own names: `theme` (with `colors` only for
  /// the colours the app gave), `places` (`[{key, screen}]` or a map of place to screen), `screens`,
  /// `custom_actions`, `paths`,
  /// `languages`, `language` and `app_version`. [messages] gives the messages this phone has, for the check of
  /// their buttons.
  SetupFeature(this.runtime, {required this.facts, this.messages});

  final MessagesRuntime runtime;
  final Map<String, Object?> Function() facts;
  final Iterable<Entry> Function()? messages;

  /// The one line an app with referrals adds, said in the phone's log when "Check my setup" finds a message
  /// with a referral invite button and no way to carry it out.
  static const String referralLine = "a message has a referral invite button: add "
      "ClikgateMessages.onReferralInvite(shareReferralLink) with "
      "import 'package:clikgate_engage/referral_invite.dart' (it isn't shown in this app until then)";

  /// How long after a change the report goes: the changes of one start of the app go together.
  static const Duration pace = Duration(seconds: 5);

  static final RegExp _version = RegExp(r'^[0-9]{1,6}(\.[0-9]{1,6}){0,3}([-+][0-9A-Za-z.-]{1,30})?$');
  static final RegExp _key = RegExp(r'^[a-z][a-z0-9_]{0,59}$');
  static final RegExp _language = RegExp(r'^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,2}$');
  static final RegExp _colour = RegExp(r'^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$');
  static final RegExp _keyId = RegExp(r'^[a-z2-7]{16}$');

  bool _due = false;

  /// The digest of the last report Clikgate took in this launch, and of the one on its way.
  String? _sent;
  String? _sending;
  List<String>? _keysFrom;
  List<TrustedKey> _keys = const [];

  @override
  void changed() {
    if (_due || !runtime.gate.isActive) return;
    _due = true;
    Guard.later(() {
      _due = false;
      unawaited(_send(null));
    }, pace);
  }

  @override
  Future<Map<String, bool>> check() async => await Guard.async(GuardSite.background, null, _check) ?? const {};

  /// `ClikgateMessages.checkSetup`: [part] once the add-on has woken, else what can be checked while it sleeps.
  /// Never throws.
  static Future<List<ClikgateSetupStep>> steps(MessagesRuntime runtime, SetupPart? part) async {
    final found = await Guard.async(GuardSite.callback, null, () => part?.check() ?? asleep(runtime));
    return [for (final step in (found ?? const <String, bool>{}).entries) ClikgateSetupStep(step.key, step.value)];
  }

  /// "Check my setup" while the add-on sleeps (nothing is published yet, it is switched off, or it didn't start):
  /// whether it could start, and what is checked without it. Empty outside a test build.
  static Future<Map<String, bool>> asleep(MessagesRuntime runtime) async {
    final ctx = await runtime.core.context();
    if (ctx == null || ctx.mode != 'test') return const {};
    return {
      'sdk_version': runtime.gate.offReason != OffReason.sdkVersion,
      'activated': runtime.gate.isActive,
      'overlay_host': _host() != null,
      'navigator_observer': runtime.routes.navigator != null,
    };
  }

  Future<Map<String, bool>> _check() async {
    final mode = runtime.gate.current;
    if (mode == null) return asleep(runtime);
    if (mode.mode != 'test') return const {};
    final f = facts();
    final custom = _strings(f['custom_actions'], 200, _key.hasMatch).toSet();
    final paths = _strings(f['paths'], 500, _path);
    var opens = runtime.opener.onPath != null;
    var registered = true;
    var invites = false;
    for (final entry in messages?.call() ?? const <Entry>[]) {
      for (final frame in entry.parsed.frames) {
        for (final action in [frame.tapAction, for (final block in frame.blocks) block.action]) {
          if (action == null) continue;
          final type = action['type'];
          if (type == 'custom' && !custom.contains(action['key'])) registered = false;
          if (type == 'referral_invite') invites = true;
          // A page this version of the app doesn't list opens the button's fallback: without one it opens nothing
          final link = type == 'clikgate_link' ? (entry.policy.links ?? const {})[action['link_id']] : null;
          final deep = link is Map<Object?, Object?> && link['web_url'] == null ? link['deep_link'] : null;
          final page = type == 'deep_link' && action['fallback'] == null
              ? action['path']
              : deep is Map<Object?, Object?>
                  ? deep['path']
                  : null;
          if (page is String && paths.isNotEmpty && !AppPaths.known(page, paths)) opens = false;
        }
      }
    }
    final host = _host();
    final locale = host?.findAncestorWidgetOfExactType<Localizations>()?.locale;
    final steps = {
      'sdk_version': true,
      'theme': _coloured(f['theme']),
      'overlay_host': host != null,
      'navigator_observer': runtime.routes.navigator != null,
      'places': _places(f['places']).isNotEmpty || runtime.places.isNotEmpty,
      'screens': _strings(f['screens'], 500, _screen).isNotEmpty,
      'paths': opens,
      'custom_actions': registered,
      'signing_keys': _trusted().any((key) => key.fits(mode.mode)),
      'languages': _strings(f['languages'], 100, _language.hasMatch, sorted: false).isNotEmpty,
      if (locale != null) 'language_switch': _same(locale.toLanguageTag(), f['language']),
      // Only when a message on this phone has a referral invite button: the app gave the way to the share sheet
      if (invites) 'referral_invite': f['referral_invite'] == true,
    };
    if (steps['referral_invite'] == false) MsgLog.w(referralLine);
    if (MsgLog.on) MsgLog.d('setup check: ${[for (final step in steps.entries) if (!step.value) step.key].join(',')} failed');
    unawaited(_send(steps));
    return steps;
  }

  /// The report as it is sent, without "Check my setup". [native] is the native Clikgate SDK's version under
  /// `clikgate_flutter`, as the SDK says it (`android/2.1.8`).
  Map<String, Object?> report({String? native}) {
    final f = facts();
    final sdk = _versionOf(runtime.core.sdkVersion);
    final under = _versionOf(native);
    final theme = _theme(f['theme']);
    final language = f['language'];
    final app = f['app_version'];
    return {
      'engage_version': Compatibility.engage,
      if (sdk != null) 'clikgate_sdk_version': sdk,
      if (under != null) 'clikgate_sdk_native_version': under,
      'requires_clikgate_sdk': Compatibility.sdkMin,
      if (theme != null) 'theme': theme,
      'places': _places(f['places']),
      'screens': _strings(f['screens'], 500, _screen),
      'custom_actions': _strings(f['custom_actions'], 200, _key.hasMatch),
      'paths': _strings(f['paths'], 500, _path),
      'languages': _strings(f['languages'], 100, _language.hasMatch, sorted: false),
      if (language is String && _language.hasMatch(language)) 'language': language,
      if (app is String && app.isNotEmpty && app.length <= 50) 'app_version': app,
      'signing_key_ids': [
        for (final key in _trusted())
          if (_keyId.hasMatch(key.keyId)) key.keyId,
      ].take(16).toList(),
      // The names of the app's own variables and what each holds: never a value
      if (_variables(f['variables']) case final List<Map<String, String>> variables when variables.isNotEmpty)
        'variables': variables,
    };
  }

  static final RegExp _variableName = RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,39}$');

  /// `[{name, description}]`: names that are short code names, each once, at most 200, descriptions at most 200
  /// characters.
  static List<Map<String, String>> _variables(Object? value) {
    final out = <Map<String, String>>[];
    final names = <String>{};
    if (value is! Iterable<Object?>) return out;
    for (final item in value) {
      if (item is! Map<Object?, Object?> || out.length >= 200) continue;
      final name = item['name'];
      final description = item['description'];
      if (name is! String || !_variableName.hasMatch(name) || !names.add(name)) continue;
      out.add({
        'name': name,
        if (description is String && description.isNotEmpty && description.length <= 200) 'description': description,
      });
    }
    return out;
  }

  /// Sends the report: one that Clikgate already took in this launch for this SDK key isn't sent again, unless
  /// it carries [check].
  Future<void> _send(Map<String, bool>? check) => Guard.async(GuardSite.background, null, () async {
        final mode = runtime.gate.current;
        final http = runtime.http;
        if (mode == null || http == null) return;
        final ctx = await runtime.core.context();
        final body = report(native: ctx?.nativeSdkVersion);
        final digest = Bytes.hex(Sha256.of(utf8.encode('${mode.mode}-${mode.keyFingerprint}\n${jsonEncode(body)}')));
        if (check == null && (digest == _sent || digest == _sending)) return;
        if (check == null) _sending = digest;
        if (check != null) body['setup_check'] = check;
        final answer = await http.call('POST', '${MessageHttp.prefix}report', body: utf8.encode(jsonEncode(body)), maxBytes: 4096);
        final taken = answer != null && answer.status >= 200 && answer.status < 300;
        if (check == null) {
          _sending = null;
          if (taken) _sent = digest;
        }
        if (MsgLog.on) MsgLog.d('setup report ${taken ? 'sent' : 'not sent'}');
      });

  /// The public keys built into the app, read once for each list the app gave.
  List<TrustedKey> _trusted() {
    final texts = runtime.signingKeys;
    if (!identical(texts, _keysFrom)) {
      _keys = SigningKeys.read(texts);
      _keysFrom = texts;
    }
    return _keys;
  }

  /// The `ClikgateMessagesHost` in the app, or null.
  static Element? _host() {
    Element? found;
    void visit(Element element) {
      if (found != null) return;
      if (element.widget is MessagesHost) {
        found = element;
      } else {
        element.visitChildren(visit);
      }
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    return found;
  }

  /// The language the app is in ([tag]) is the one messages use: the same language, and the same region when
  /// both name one.
  static bool _same(String tag, Object? language) {
    if (language is! String) return false;
    final a = tag.toLowerCase().split('-');
    final b = language.toLowerCase().replaceAll('_', '-').split('-');
    return a.first == b.first && (a.length == 1 || b.length == 1 || a.last == b.last);
  }

  /// The app gave at least one of its colours.
  static bool _coloured(Object? theme) {
    final colours = _theme(theme)?['colors'];
    return colours is Map<Object?, Object?> && colours.isNotEmpty;
  }

  static bool _screen(String name) => name.isNotEmpty && name.length <= 100;

  static bool _path(String path) => path.startsWith('/') && path.length <= 501;

  /// The version in [text], after the platform's name when it has one (`flutter/2.1.8`); null when it isn't one.
  static String? _versionOf(String? text) {
    final version = text?.substring(text.lastIndexOf('/') + 1);
    return version != null && version.length <= 40 && _version.hasMatch(version) ? version : null;
  }

  /// The texts in [value] that pass [ok], each once, at most [most] (in order, or sorted).
  static List<String> _strings(Object? value, int most, bool Function(String) ok, {bool sorted = true}) {
    final out = <String>{
      if (value is Iterable<Object?>)
        for (final item in value)
          if (item is String && ok(item)) item,
    }.toList();
    if (sorted) out.sort();
    return out.take(most).toList();
  }

  static List<Map<String, String>> _places(Object? value) {
    final out = <String, Object?>{};
    void add(Object? key, Object? screen) {
      if (key is String && _key.hasMatch(key)) out.putIfAbsent(key, () => screen);
    }

    if (value is Map<Object?, Object?>) value.forEach(add);
    if (value is Iterable<Object?>) {
      for (final place in value) {
        if (place is Map<Object?, Object?>) add(place['key'], place['screen']);
      }
    }
    final keys = out.keys.toList()..sort();
    return [
      for (final key in keys.take(200))
        {'key': key, if (out[key] case final String screen when _screen(screen)) 'screen': screen},
    ];
  }

  static Map<String, Object?>? _theme(Object? value) {
    if (value is! Map<Object?, Object?>) return null;
    final font = value['font_family'];
    final weights = value['weights'];
    final colours = value['colors'];
    final radius = value['corner_radius'];
    final mode = value['mode'];
    return {
      if (font is String && font.isNotEmpty && font.length <= 100) 'font_family': font,
      'system_font': value['system_font'] == true,
      'weights': ({
        if (weights is Iterable<Object?>)
          for (final weight in weights)
            if (weight is int && weight >= 100 && weight <= 900 && weight % 100 == 0) weight,
      }.toList()
            ..sort())
          .take(9)
          .toList(),
      'colors': {
        if (colours is Map<Object?, Object?>)
          for (final colour in colours.entries.take(20))
            if (colour.key case final String name when name.isNotEmpty && name.length <= 40)
              if (colour.value case final String hex when _colour.hasMatch(hex)) name: hex,
      },
      if (radius is num && radius >= 0 && radius <= 64) 'corner_radius': radius,
      if (mode == 'light' || mode == 'dark' || mode == 'system') 'mode': mode,
    };
  }
}
