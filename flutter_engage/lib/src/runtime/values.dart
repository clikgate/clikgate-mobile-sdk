import 'dart:async';

import '../safety/guard.dart';

/// The names in a message's words that the app itself gives values for, as the signed message lists them, each
/// with what stands in for a value the app doesn't give (a use in the words may carry its own:
/// `{{name|fallback}}`).
class LocalNames {
  const LocalNames(this.fallbacks, {this.limit = LocalValues.maxChars});

  /// Name to the fallback signed with the message (empty for none). Only these names are ever filled in.
  final Map<String, String> fallbacks;

  /// The most characters of a value that are shown (the organisation's setting, never more than
  /// [LocalValues.maxChars]).
  final int limit;
}

/// A message's words after the app's values went in. [fromApp] names the texts that hold one: a picture of the
/// message taken for somebody else covers those.
class LocalTexts {
  const LocalTexts(this.words, this.fromApp);

  final Map<String, String> words;
  final Set<String> fromApp;
}

/// The app's own function that gives values: asked with the names one message needs, it answers name to value.
typedef LocalValueSource = FutureOr<Map<Object?, Object?>?> Function(List<String> needed);

/// Values the app gives for a message, on the phone, just before the message is drawn.
///
/// - **Asked late and only when needed:** each time a message whose words hold one of its [LocalNames] is about
///   to be drawn, for the names that message uses and the app declared, and never otherwise.
/// - **Matched by name.** A name the app didn't declare, or the message doesn't list, is never filled in, whatever
///   the app's answer holds.
/// - **Never kept:** a value lives in the words of that one drawing. Nothing here has a field that holds one; it
///   is not stored, not remembered for the next drawing, not logged, and nothing here sends anything anywhere.
/// - **Plain text only:** a value goes into the words of a text and nowhere else. What a tap does, a link and a
///   picture's address are read from the signed layout, which this never touches. A value is cut to
///   [maxChars] characters at most, control characters and the marks that turn the direction of text are taken
///   out, and what was put in is never read again for names.
/// - **Never in the way:** an answer that takes longer than [wait], isn't text, or a function that throws gives
///   the fallback, and the message shows on time. The app's function is asked one question at a time: messages
///   got ready in the same moment wait for the one that is out and are then asked for together, each getting the
///   values for its own names. While the function is still running after its time ran out, it isn't asked again
///   and messages show their fallbacks.
abstract final class LocalValues {
  static const int maxChars = 60;
  static const Duration wait = Duration(milliseconds: 300);

  /// The names the app said it can give values for. Only these are ever asked for.
  static Set<String> declared = const {};

  /// The app's function; null until the app gives one.
  static LocalValueSource? source;

  /// A question is out: the app's function was asked and hasn't come back.
  static bool _busy = false;

  /// The question that is out ran out of time and the app's function hasn't come back: nothing waits for it.
  static bool _late = false;

  /// The messages that wait for the next question: the names they need, and where its answer goes.
  static Set<String> _names = {};
  static Completer<Map<Object?, Object?>?>? _next;

  /// The two marks that make what stands between them a piece of its own in a line of text.
  static final String _isolate = String.fromCharCode(0x2068);
  static final String _end = String.fromCharCode(0x2069);

  /// `{{ name }}` or `{{ name|fallback }}`: neither part holds a brace.
  static final RegExp _use = RegExp(r'\{\{\s*([^{}|]*?)\s*(?:\|([^{}]*))?\}\}');

  /// [texts] with every name of [local] filled in: by the app's value where it gives a usable one in time, else
  /// by a fallback. Null when the texts hold none of the names: the app is then not asked, and the texts are
  /// used as they are. Never throws.
  static Future<LocalTexts?> fill(Map<String, String> texts, LocalNames local) async {
    final used = <String>{};
    for (final words in texts.values) {
      if (!words.contains('{{')) continue;
      for (final match in _use.allMatches(words)) {
        final name = match[1]!;
        if (local.fallbacks.containsKey(name)) used.add(name);
      }
    }
    if (used.isEmpty) return null;
    final ask = [
      for (final name in used)
        if (declared.contains(name)) name,
    ];
    Map<Object?, Object?>? got;
    if (ask.isNotEmpty && source != null && !_late) {
      _names.addAll(ask);
      final next = _next ??= Completer<Map<Object?, Object?>?>();
      if (!_busy) _ask();
      got = await next.future;
    }
    return _put(texts, local, got, ask);
  }

  /// Asks the app once for everything that waits, and again when that question is over while anything waits.
  static void _ask() {
    final answer = _next;
    final app = source;
    if (answer == null) return;
    final names = List<String>.unmodifiable(_names);
    _next = null;
    _names = {};
    if (app == null) return answer.complete(null);
    _busy = true;
    final late = Guard.always(() {
      // Still at it: what waits behind it shows without it, as does whatever comes until it is back
      _late = true;
      answer.complete(null);
      _next?.complete(null);
      _next = null;
      _names = {};
    }, wait);
    // The app's own code: whatever it does, the message doesn't wait past its time and nothing of it is kept
    unawaited(Guard.quiet<Map<Object?, Object?>?>(() => app(names)).then((value) {
      late.cancel();
      _busy = _late = false;
      if (!answer.isCompleted) answer.complete(value);
      _ask();
    }));
  }

  static LocalTexts _put(Map<String, String> texts, LocalNames local, Map<Object?, Object?>? got, List<String> asked) {
    final limit = local.limit < 1 ? 1 : (local.limit > maxChars ? maxChars : local.limit);
    final out = <String, String>{};
    final fromApp = <String>{};
    for (final entry in texts.entries) {
      final words = entry.value;
      if (!words.contains('{{')) {
        out[entry.key] = words;
        continue;
      }
      // One pass, left to right: what goes in is never read again
      out[entry.key] = words.replaceAllMapped(_use, (match) {
        final name = match[1]!;
        final signed = local.fallbacks[name];
        // Not one of this message's names: left as it is written
        if (signed == null) return match[0]!;
        Object? given;
        try {
          // The map is the app's own: one that fails when it is read is a value the app doesn't give
          if (got != null && asked.contains(name)) given = got[name];
        } catch (_) {}
        final value = clean(given, limit);
        if (value == null) return match[2] ?? signed;
        fromApp.add(entry.key);
        // A piece of its own: a value in another script can't change the order of the words around it
        return '$_isolate$value$_end';
      });
    }
    return LocalTexts(out, fromApp);
  }

  /// [value] as plain text of at most [limit] characters, or null when it isn't text or nothing of it is left.
  /// Taken out: control characters (line breaks and tabs among them), the marks that turn the direction of text,
  /// line and paragraph separators, and halves of a character.
  static String? clean(Object? value, int limit) {
    if (value is! String) return null;
    final out = StringBuffer();
    var kept = 0;
    for (final point in value.runes) {
      if (kept >= limit) break;
      if (point < 0x20 ||
          (point >= 0x7F && point <= 0x9F) ||
          (point >= 0xD800 && point <= 0xDFFF) ||
          point == 0x061C ||
          point == 0x200E ||
          point == 0x200F ||
          (point >= 0x2028 && point <= 0x202E) ||
          (point >= 0x2066 && point <= 0x2069) ||
          point == 0xFEFF) {
        continue;
      }
      out.writeCharCode(point);
      kept++;
    }
    final text = out.toString().trim();
    return text.isEmpty ? null : text;
  }

  /// Tests only: as at launch.
  static void reset() {
    declared = const {};
    source = null;
    _busy = _late = false;
    _names = {};
    _next = null;
  }
}
