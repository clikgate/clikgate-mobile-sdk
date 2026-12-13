import 'dart:async';
import 'dart:ui' show Locale;

import 'package:flutter/widgets.dart' show WidgetsFlutterBinding;

import '../layout/model.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/log.dart';
import '../trust/placeholders.dart';
import 'contracts.dart';

/*
 * Languages and the words of a message.
 *
 * Clikgate follows the app's language, not the phone's. Codes are BCP-47 (`en-NG`, `pcm`, `yo`, `ha`, `ig`, `fr`).
 * The version of a message a person sees is the first that exists of: the exact code, the base language, the
 * message's own fallback (its default language), the organisation's default language. A message set to "don't
 * show to people whose language isn't translated" is left out instead of falling back, and Nigerian Pidgin never
 * falls back to English unless the message says so.
 *
 * The words come from the message's signed `translations` and `placeholder_fallbacks` only, and from the app's
 * own texts where the signed layout names one of its keys. Placeholders are filled in one pass from the start
 * of a text: a value Clikgate sent is used only in the shape its placeholder allows, and is put in as a piece
 * of its own (between U+2068 and U+2069) so it can't change the order of the signed words around it; else the
 * signed fallback text for the language shown, else the one for the message's default language. A placeholder
 * with neither keeps the message off the screen.
 *
 * No log line names a language: the log may sit beside an installation's id.
 */

/// The words the add-on itself puts into a progress ("2 of 3"), by base language; English for every other.
const Map<String, String> _of = {'fr': 'sur', 'ha': 'cikin', 'ig': "n'ime", 'yo': 'nínú', 'pcm': 'for'};

const String _isolate = '\u2068';
const String _isolateEnd = '\u2069';

class TextsFeature implements TextsPart {
  /// [phoneLocales] gives the phone's languages, most preferred first; the platform's by default.
  TextsFeature({List<Locale> Function()? phoneLocales}) : _phoneLocales = phoneLocales ?? _platform {
    _readPhone();
  }

  final List<Locale> Function() _phoneLocales;
  List<String> _languages = const [];

  /// The language the app said it is in; null while it said none.
  String? _said;
  List<String> _phone = const ['en'];
  void Function()? _onChanged;
  String? Function(String key)? _resolve;

  /// The zone the app gave its texts from: what its code throws goes back there.
  Zone _resolveZone = Zone.root;

  static List<Locale> _platform() => WidgetsFlutterBinding.ensureInitialized().platformDispatcher.locales;

  @override
  List<String> get languages => List.unmodifiable(_languages);

  /// The language the app said; else the first of the phone's languages that the app has (as the framework
  /// picks the app's language); else the app's first language; else the phone's.
  @override
  String get language {
    final said = _said;
    if (said != null) return said;
    if (_languages.isEmpty) return _phone.first;
    for (final code in _phone) {
      final found = _languages.contains(code) ? code : _sameBase(code, _languages);
      if (found != null) return found;
    }
    return _languages.first;
  }

  @override
  String get phoneLanguage => _phone.first;

  @override
  set onChanged(void Function()? listener) => _onChanged = listener;

  @override
  set resolver(String? Function(String key)? resolve) {
    _resolve = resolve;
    _resolveZone = Zone.current;
  }

  @override
  void configure({List<Locale>? languages, Locale? language}) {
    Guard.call(GuardSite.callback, null, () {
      final before = '${this.language}|$_languages';
      if (languages != null) {
        final codes = <String>[];
        for (final locale in languages.take(200)) {
          final code = normalize(_tag(locale));
          if (code != null && !codes.contains(code)) codes.add(code);
        }
        _languages = codes;
      }
      if (language != null) _said = normalize(_tag(language)) ?? _said;
      if ('${this.language}|$_languages' != before) _tell();
    });
  }

  @override
  void setLanguage(Locale language) {
    Guard.call(GuardSite.callback, null, () {
      final code = normalize(_tag(language));
      if (code == null) return;
      final before = this.language;
      _said = code;
      if (code != before) _tell();
    });
  }

  /// The phone's languages changed (the app heard `didChangeLocales`): read again. The language in use follows
  /// the phone's only while the app hasn't said its own; [onChanged] is told when it changes. True when the
  /// phone's language changed.
  bool localesChanged() => Guard.run(GuardSite.callback, null, false, () {
        final before = language;
        final phone = phoneLanguage;
        _readPhone();
        if (language != before) _tell();
        return phoneLanguage != phone;
      });

  @override
  Map<String, Object?> report() => {'languages': languages, 'language': language};

  @override
  TextChoice? choose(Entry entry, Catalog catalog, Map<Object?, Object?> values, Set<String> goalsDone) =>
      Guard.run<TextChoice?>(GuardSite.background, null, null, () {
        final message = entry.message;
        final translations = Entry.map(message['translations']) ?? const {};
        final picked = pick(
          language,
          [
            for (final key in translations.keys)
              if (key is String && translations[key] is Map<Object?, Object?>) key,
          ],
          messageDefault: Entry.text(message['default_language']),
          orgDefault: catalog.defaultLanguage,
          hide: message['language_fallback'] == 'hide',
          pidginToEnglish: message['pcm_falls_back_to_english'] == true,
        );
        if (picked == null) {
          if (MsgLog.on) MsgLog.d('${entry.id}: not shown: no version in a language this person gets');
          return null;
        }
        return _words(entry, picked.$1, picked.$2, values, goalsDone);
      });

  TextChoice? _words(Entry entry, String language, bool fallback, Map<Object?, Object?> values, Set<String> goals) {
    final message = entry.message;
    final words = Entry.map(Entry.map(message['translations'])?[language]) ?? const {};
    final fallbacks = Entry.map(message['placeholder_fallbacks']) ?? const {};
    final defaultLanguage = message['default_language'];

    // What each placeholder is filled with: the value as it may be used (null: none), and the signed fallback
    String? progress;
    var counted = false;
    String? accepted(String name) {
      if (name != 'goal_progress') {
        final value = values[name];
        return Placeholders.accept(name, value) ? value as String : null;
      }
      if (!counted) {
        counted = true;
        progress = goalProgress(entry, goals, language);
      }
      return progress;
    }

    String? signed(String name) {
      final own = Entry.map(fallbacks[name]);
      final text = own?[language];
      if (text is String) return text;
      if (defaultLanguage is! String) return null;
      final other = own?[defaultLanguage];
      return other is String ? other : null;
    }

    String? inText(String name) {
      final value = accepted(name);
      return value != null ? '$_isolate$value$_isolateEnd' : signed(name);
    }

    // From layout version 2 Clikgate's values may be written `{{name}}` or `{{name|fallback}}`: the value, else
    // that use's fallback, else the one the message's `variables` lists, else its signed fallback text. The
    // app's own names in double braces are left as they are written: the app's values go in just before the
    // message is drawn, on the phone
    String? twice(String name, String? use) {
      final value = accepted(name);
      return value != null ? '$_isolate$value$_isolateEnd' : use ?? entry.variableFallback(name) ?? signed(name);
    }

    final both = entry.parsed.version >= Limits.newestSchemaVersion ? twice : null;
    final texts = <String, String>{};
    final resolve = _resolve;
    bool typed(String? id) {
      if (id == null || texts.containsKey(id)) return true;
      final typed = words[id];
      if (typed is! String) return true;
      final filled = fill(typed, inText, twice: both);
      if (filled == null) return false;
      texts[id] = filled;
      return true;
    }

    // A story's label, for its circle and its header
    if (!typed(entry.story?.labelId)) return _none(entry);
    for (final frame in entry.parsed.frames) {
      // What a screen reader calls a tap on the whole message
      if (!typed(frame.tapLabelId)) return _none(entry);
      for (final block in frame.blocks) {
        for (final id in [block.textId, block.altId, block.labelId, block.tapLabelId]) {
          if (id == null || texts.containsKey(id)) continue;
          // One of the app's own texts, only where the signed layout names its key; the typed text otherwise
          final key = id == block.textId ? block.translationKey : null;
          final own = key == null || resolve == null ? null : _own(resolve, key, _resolveZone);
          if (own != null) {
            texts[id] = own;
            continue;
          }
          if (!typed(id)) return _none(entry);
        }
      }
    }

    // The values that addresses and what an action hands the app are filled with
    final used = <String>{};
    final links = Entry.map(message['links']);
    for (final frame in entry.parsed.frames) {
      _named(frame.tapAction, used, links, 0);
      for (final block in frame.blocks) {
        _named(block.action, used, links, 0);
      }
    }
    final filled = <String, String>{};
    for (final name in used) {
      final value = accepted(name) ?? signed(name);
      if (value == null) return _none(entry);
      filled[name] = value;
    }

    return TextChoice(
      language: language,
      texts: texts,
      usedFallback: fallback,
      rtl: rtlLanguage(language),
      images: _images(entry, language),
      values: filled,
    );
  }

  static TextChoice? _none(Entry entry) {
    if (MsgLog.on) MsgLog.d('${entry.id}: not shown: a placeholder has neither a usable value nor a fallback');
    return null;
  }

  /// The app's own text for [key]; null when it has none. What the app's code throws is the app's: here it
  /// means there is no text (the message's own words are used), and the error is handed to the error handler
  /// of the zone the app gave its texts from, never swallowed.
  static String? _own(String? Function(String key) resolve, String key, Zone zone) {
    try {
      final text = resolve(key);
      return text != null && text.isNotEmpty ? text : null;
    } catch (error, stack) {
      zone.handleUncaughtError(error, stack);
      return null;
    }
  }

  /// The images of [entry] that differ in [language]: block id to asset id, for image blocks and image fills of
  /// the layout whose asset is one of the message's own.
  static Map<String, String> _images(Entry entry, String language) {
    final overrides = Entry.map(Entry.map(entry.message['image_overrides'])?[language]);
    final assets = Entry.map(entry.message['assets']);
    if (overrides == null || assets == null) return const {};
    final out = <String, String>{};
    for (final frame in entry.parsed.frames) {
      for (final block in frame.blocks) {
        if (block.kind != BlockKind.image && block.style.backgroundImage == null) continue;
        final asset = overrides[block.id];
        if (asset is String && assets.containsKey(asset)) out[block.id] = asset;
      }
    }
    return out;
  }

  /// Adds to [out] the placeholders named anywhere in [node] (an action as written), and in the signed link a
  /// Clikgate link action opens.
  static void _named(Object? node, Set<String> out, Map<Object?, Object?>? links, int depth) {
    if (depth > 8) return;
    if (node is String) {
      for (final match in Placeholders.curly.allMatches(node)) {
        final name = match[1]!;
        if (Placeholders.names.contains(name)) out.add(name);
      }
    } else if (node is Map<Object?, Object?>) {
      for (final value in node.values) {
        _named(value, out, links, depth + 1);
      }
      final link = node['link_id'];
      if (node['type'] == 'clikgate_link' && link is String) _named(links?[link], out, links, depth + 1);
    } else if (node is List<Object?>) {
      for (final value in node) {
        _named(value, out, links, depth + 1);
      }
    }
  }

  /// Reads the phone's languages. A platform that can't say keeps what was read before.
  void _readPhone() {
    final codes = <String>[];
    try {
      for (final locale in _phoneLocales().take(20)) {
        final code = normalize(_tag(locale));
        if (code != null && !codes.contains(code)) codes.add(code);
      }
    } catch (_) {
      return;
    }
    _phone = codes.isEmpty ? const ['en'] : codes;
  }

  void _tell() {
    final listener = _onChanged;
    if (listener != null) Guard.call(GuardSite.callback, null, listener);
  }

  // ------------------------------------------------------------------------------------------------ rules

  /// [text] with each of the five placeholders replaced by what [fillWith] gives for its name, in one pass from
  /// the start (what is put in is never looked at again); anything else between braces stays as it is. Null
  /// when [fillWith] has nothing for one of them.
  ///
  /// With [twice] (layout version 2), a use written in double braces, `{{name}}` or `{{name|fallback}}`, is read
  /// whole first: one of the five is replaced by what [twice] gives for its name and that use's own fallback, and
  /// any other name (one of the app's own) is left exactly as it is written, so no single-brace reading ever
  /// looks inside it.
  static String? fill(String text, String? Function(String name) fillWith,
      {String? Function(String name, String? use)? twice}) {
    if (!text.contains('{')) return text;
    var missing = false;
    final out = text.replaceAllMapped(twice == null ? Placeholders.curly : _both, (match) {
      final single = twice == null ? match[1] : match[3];
      if (single == null) {
        // `{{name}}` or `{{name|fallback}}`
        final name = match[1]!;
        if (!Placeholders.names.contains(name)) return match[0]!;
        final value = twice!(name, match[2]);
        if (value == null) missing = true;
        return value ?? '';
      }
      if (!Placeholders.names.contains(single)) return match[0]!;
      final value = fillWith(single);
      if (value == null) missing = true;
      return value ?? '';
    });
    return missing ? null : out;
  }

  /// A use in double braces (its name and its own fallback, neither holding a brace), else one in single braces.
  static final RegExp _both = RegExp(r'\{\{\s*([^{}|]*?)\s*(?:\|([^{}]*))?\}\}|\{([^{}]*)\}');

  /// `{goal_progress}`, counted on the phone and never taken from outside: how many of the message's goals this
  /// person reached, of how many, as "2 of 3" in [language]. The goals are those of the message's progress
  /// blocks; else those its slides wait for and the one that brings it up. Null when it names no goal.
  static String? goalProgress(Entry entry, Set<String> done, String language) {
    final goals = <String>{};
    for (final frame in entry.parsed.frames) {
      for (final block in frame.blocks) {
        goals.addAll(block.goalKeys);
      }
    }
    if (goals.isEmpty) {
      for (final frame in entry.parsed.frames) {
        final goal = frame.hideWhenGoal;
        if (goal != null) goals.add(goal);
      }
      final trigger = Entry.text(entry.trigger?['goal_key']);
      if (trigger != null) goals.add(trigger);
    }
    if (goals.isEmpty) return null;
    return '${goals.where(done.contains).length} ${_of[base(language)] ?? 'of'} ${goals.length}';
  }

  /// The key of [available] to show for an app in [app], and whether it is a fallback (the person sees another
  /// language than the app's); null: the message isn't shown.
  static (String, bool)? pick(String app, Iterable<String> available,
      {String? messageDefault, String? orgDefault, bool hide = false, bool pidginToEnglish = false}) {
    final keys = available.toList()..sort();
    final index = <String, String>{};
    for (final key in keys) {
      index.putIfAbsent((normalize(key) ?? key).toLowerCase(), () => key);
    }
    final wanted = normalize(app) ?? app;
    final wantedBase = base(wanted);
    final found = index[wanted.toLowerCase()] ?? index[wantedBase] ?? _sameBase(wanted, keys);
    if (found != null) return (found, false);
    if (hide) return null;
    for (final fallback in [messageDefault, orgDefault]) {
      if (fallback == null) continue;
      if (wantedBase == 'pcm' && !pidginToEnglish && base(fallback) == 'en') continue;
      final key = index[(normalize(fallback) ?? fallback).toLowerCase()] ?? index[base(fallback)];
      if (key != null) return (key, true);
    }
    return null;
  }

  /// The first of [codes] with the base language of [code].
  static String? _sameBase(String code, List<String> codes) {
    final wanted = base(code);
    for (final other in codes) {
      if (base(other) == wanted) return other;
    }
    return null;
  }

  static final RegExp _code = RegExp(r'^[A-Za-z]{2,3}(-[A-Za-z0-9]{1,8})*$');

  /// `en_ng` to `en-NG`, `zh-hant-tw` to `zh-Hant-TW`; null unless it is a language code.
  static String? normalize(String? code) {
    final text = code?.trim().replaceAll('_', '-');
    if (text == null || text.length > 35 || !_code.hasMatch(text)) return null;
    final parts = text.split('-');
    if (parts.first.toLowerCase() == 'und') return null;
    return [
      parts.first.toLowerCase(),
      for (final part in parts.skip(1))
        part.length == 2 && !part.contains(RegExp('[0-9]'))
            ? part.toUpperCase()
            : part.length == 4
                ? part[0].toUpperCase() + part.substring(1).toLowerCase()
                : part.toLowerCase(),
    ].join('-');
  }

  /// The language of [code] without its region or script: `en` of `en-NG`.
  static String base(String code) => code.replaceAll('_', '-').split('-').first.toLowerCase();

  /// True for a language written from the right.
  static bool rtlLanguage(String code) => Languages.rightToLeft(code);

  static String _tag(Locale locale) => locale.toLanguageTag();
}
