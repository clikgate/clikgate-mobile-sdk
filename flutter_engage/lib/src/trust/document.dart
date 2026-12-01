import 'canonical.dart';

/// The two documents an organisation signs, in exactly their published shape. Anything else, however close, is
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

  /// The key ID a revocation notice names, when [text] is a notice: exactly its five keys, in their canonical
  /// form. Null otherwise.
  static String? revokedKeyId(String text) {
    final match = _revocation.firstMatch(text);
    return match != null && int.parse(match[1]!) <= maxTime ? match[2] : null;
  }
}
