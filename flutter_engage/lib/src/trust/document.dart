import 'canonical.dart';

/// The documents an organisation signs, in exactly their published shape. Anything else, however close, is
/// not a document: a field too many, a number as text, a version this package doesn't know.
///
/// A canonical text has its keys in one order and no white space, so the shape of everything but the message
/// itself can be said as one pattern over the text.
abstract final class Documents {
  /// 9999-12-31T23:59:59Z
  static const int maxTime = 253402300799;
  static const int maxVersion = 2147483647;

  static const String _id = '[A-Za-z0-9_-]{1,64}';
  static const String _whole = '(?:0|[1-9][0-9]{0,11})';
  static const String _app = '\\{"id":"$_id","identifier":"[A-Za-z0-9._-]{1,255}","platform":"(?:android|ios)"\\}';

  /// A message document with its `message` taken out. A published message has a start or none and an end or
  /// none; a preview has no start, an end, and the one phone it is for.
  static final RegExp _message = RegExp(
    '^\\{"apps":(?:"all"|\\[$_app(?:,$_app){0,49}\\]),"message":,"message_id":"$_id","mode":"(?:live|test)",'
    '(?:"not_after":(?:null|$_whole),"not_before":(?:null|$_whole),"org":"$_id","preview":false'
    '|"not_after":$_whole,"not_before":null,"org":"$_id","preview":\\{"device":"[A-Za-z0-9_-]{16,64}"\\}),'
    '"type":"inapp_message","v":1,"variant":(?:null|"[a-z0-9_]{1,20}"),"version":$_whole\\}\$',
  );

  static final RegExp _revocation = RegExp(
    '^\\{"issued_at":($_whole),"org":"$_id","revoked_kid":"([a-z2-7]{16})","type":"revocation","v":1\\}\$',
  );

  static final RegExp _withdrawal = RegExp(
    '^\\{"issued_at":($_whole),"message_id":"($_id)","mode":"(live|test)","org":"$_id",'
    '"through_version":($_whole),"type":"withdrawal","v":1\\}\$',
  );

  /// A list of at most [most] of [item].
  static String _list(String item, int most) => '\\[(?:$item(?:,$item){0,${most - 1}})?\\]';

  // A screen name or a quiet word as a canonical text writes it: no control character, and a quote or a
  // backslash behind a backslash. Counted in characters, not in the two halves some are stored as
  static const String _plain = r'[^"\\\x00-\x1f\x7f';
  static const String _escaped = r'\\["\\]';
  static const String _label = '[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?';

  /// The organisation's signed settings. The limits: 1 to 5 pop-ups in a session, 1 to 50 messages a day, 1 to
  /// 200 a week. At most 200 quiet screens of 1 to 100 characters, at most 50 quiet words of 1 to 40 characters
  /// without a capital letter, and no list of web domains or at most 200 host names.
  static final RegExp _settings = RegExp(
    '^\\{"mode":"(?:live|test)","not_after":$_whole,"org":"$_id","settings":\\{"limits":\\{'
    '"overlays_per_session":[1-5],"per_day":(?:50|[1-4][0-9]|[1-9]),"per_week":(?:200|1[0-9]{2}|[1-9][0-9]?)\\},'
    '"quiet":\\{"defaults":(?:true|false),"screens":${_list('"(?:$_plain]|$_escaped){1,100}"', 200)},'
    '"words":${_list('"(?:${_plain}A-Z]|$_escaped){1,40}"', 50)}\\},'
    '"web_domains":(?:null|${_list('"(?=[^"]{1,253}")(?:$_label\\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?"', 200)})\\},'
    '"type":"inapp_settings","v":1,"version":$_whole\\}\$',
    unicode: true,
  );

  static bool _within(Object? value, int least, int most) => value is int && value >= least && value <= most;

  /// A message document: exactly its twelve keys, each of its kind and within its limits. `message` is an object
  /// with a whole `schema_version`; what else it holds is the layout's to read. Null when [text] isn't one.
  ///
  /// `preview` is `false` for a published message. For a preview of a draft it names the one phone the preview
  /// is for (`{"device": <that phone's preview ID>}`); such a document is shown at once and for a short time: it
  /// has no start, and it always has an end.
  static Map<Object?, Object?>? message(String text) {
    // The message stands between the second key and the third: what is left when it is taken out must be the
    // shape above, and the whole text must be canonical with exactly twelve keys, so that nothing else is there
    final from = text.indexOf(',"message":') + 11;
    final to = text.lastIndexOf(',"message_id":"');
    if (from < 11 || to < from || !_message.hasMatch(text.substring(0, from) + text.substring(to))) return null;
    try {
      final d = readCanonical(text);
      if (d is! Map<Object?, Object?> || d.length != 12) return null;
      final start = d['not_before'];
      final end = d['not_after'];
      final message = d['message'];
      if (_within(d['version'], 1, maxVersion) &&
          (start == null || _within(start, 0, maxTime)) &&
          (end == null || _within(end, 0, maxTime)) &&
          // A window ends after it starts
          (start == null || end == null || (start as int) < (end as int)) &&
          message is Map<Object?, Object?> &&
          _within(message['schema_version'], 1, maxVersion)) {
        return d;
      }
    } on FormatException {
      // Not canonical: not a document
    }
    return null;
  }

  /// The organisation's signed settings: exactly their seven keys in their canonical form, with `settings`
  /// holding exactly its limits, its quiet screens and words, and its web domains or none. Signed settings
  /// always end. Null when [text] isn't such a document.
  static Map<Object?, Object?>? settings(String text) {
    try {
      if (_settings.hasMatch(text)) {
        final d = readCanonical(text) as Map<Object?, Object?>;
        // One more than a version is still a version
        if (_within(d['version'], 1, maxVersion - 1) && _within(d['not_after'], 0, maxTime)) return d;
      }
    } on FormatException {
      // Not canonical: not a document
    }
    return null;
  }

  /// A withdrawal notice: exactly its seven keys, in their canonical form. The match holds the message it names
  /// (2), the mode it is for (3) and the last version it takes away (4). Null when [text] isn't a notice.
  static RegExpMatch? withdrawal(String text) {
    final match = _withdrawal.firstMatch(text);
    return match != null && int.parse(match[1]!) <= maxTime && _within(int.parse(match[4]!), 1, maxVersion - 1)
        ? match
        : null;
  }

  /// The key ID a revocation notice names, when [text] is a notice: exactly its five keys, in their canonical
  /// form. Null otherwise.
  static String? revokedKeyId(String text) {
    final match = _revocation.firstMatch(text);
    return match != null && int.parse(match[1]!) <= maxTime ? match[2] : null;
  }
}
