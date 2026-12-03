import 'dart:math';

import 'package:clikgate_engage/src/trust/canonical.dart';
import 'package:clikgate_engage/src/trust/document.dart';
import 'package:flutter_test/flutter_test.dart';

import 'signer.dart';

bool _id(Object? value) => value is String && RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(value);

bool _whole(Object? value, int least, int most) => value is int && value >= least && value <= most;

Map<Object?, Object?>? _object(String text) {
  try {
    final value = readCanonical(text);
    return value is Map<Object?, Object?> ? value : null;
  } on FormatException {
    return null;
  }
}

/// A message document read key by key, as the published format lists them. The package says the shape of
/// everything but the message as one pattern over the text; this is the plain way, to hold it against.
bool messageBySteps(String text) {
  final d = _object(text);
  if (d == null || d['v'] != 1 || d['type'] != 'inapp_message') return false;
  const keys = ['apps', 'message', 'message_id', 'mode', 'not_after', 'not_before', 'org', 'preview', 'type', 'v', 'variant', 'version'];
  if (d.length != keys.length || !keys.every(d.containsKey)) return false;
  if (!_id(d['org']) || (d['mode'] != 'live' && d['mode'] != 'test')) return false;
  final apps = d['apps'];
  if (apps != 'all') {
    if (apps is! List<Object?> || apps.isEmpty || apps.length > 50) return false;
    for (final app in apps) {
      if (app is! Map<Object?, Object?> || app.length != 3 || !_id(app['id'])) return false;
      if (app['platform'] != 'android' && app['platform'] != 'ios') return false;
      final identifier = app['identifier'];
      if (identifier is! String || !RegExp(r'^[A-Za-z0-9._-]{1,255}$').hasMatch(identifier)) return false;
    }
  }
  if (!_id(d['message_id']) || !_whole(d['version'], 1, Documents.maxVersion)) return false;
  final variant = d['variant'];
  if (variant != null && (variant is! String || !RegExp(r'^[a-z0-9_]{1,20}$').hasMatch(variant))) return false;
  final preview = d['preview'];
  if (preview != false) {
    if (preview is! Map<Object?, Object?> || preview.length != 1) return false;
    final device = preview['device'];
    if (device is! String || !RegExp(r'^[A-Za-z0-9_-]{16,64}$').hasMatch(device)) return false;
  }
  final start = d['not_before'];
  final end = d['not_after'];
  if (start != null && !_whole(start, 0, Documents.maxTime)) return false;
  if (end != null && !_whole(end, 0, Documents.maxTime)) return false;
  if (start != null && end != null && (start as int) >= (end as int)) return false;
  // A preview is shown at once and always ends
  if (preview != false && (start != null || end == null)) return false;
  final message = d['message'];
  return message is Map<Object?, Object?> && _whole(message['schema_version'], 1, Documents.maxVersion);
}

/// The key a revocation notice names, read the same plain way; null when the text isn't a notice.
String? noticeBySteps(String text) {
  final d = _object(text);
  if (d == null || d['v'] != 1 || d['type'] != 'revocation' || d.length != 5) return null;
  final key = d['revoked_kid'];
  if (!_id(d['org']) || key is! String || !RegExp(r'^[a-z2-7]{16}$').hasMatch(key)) return null;
  return _whole(d['issued_at'], 0, Documents.maxTime) ? key : null;
}

void main() {
  final random = Random(20261201);
  T pick<T>(List<T> from) => from[random.nextInt(from.length)];
  Object? id() => pick(<Object?>['iam_01JE0000000000000000000010', 'a', 'A-b_9', 'x' * 64, 'x' * 65, '', 'a b', 'a.b', 5, null, true]);
  Object? time() => pick(<Object?>[null, null, 0, 1, 100, 1796083200, 1796085060, 253402300799, 253402300800, -1, 1.5, '100', true, 999999999999]);
  Object? app() {
    final made = <String, Object?>{
      'id': pick(<Object?>['app_1', 'a', '', 'a b', 5]),
      'platform': pick(<Object?>['android', 'ios', 'ios', 'web', 'Android', '', null]),
      'identifier': pick(<Object?>['com.payease.app', 'a.b', 'a', 'A-b_c.d', 'a b', '', 'x' * 255, 'x' * 256, 5]),
    };
    if (random.nextInt(20) == 0) made['extra'] = 1;
    if (random.nextInt(20) == 0) made.remove(pick(['id', 'platform', 'identifier']));
    return made;
  }

  const phone = 'pvd_01JE0000000000000000000060';
  // Every key of a document with a value that may be right or wrong for it
  Map<String, Object?> anything() => {
        'v': pick(<Object?>[1, 1, 1, 1, 2, '1', 1.5, null, true, 0]),
        'type': pick(<Object?>['inapp_message', 'inapp_message', 'inapp_message', 'revocation', 'setup_check', '', 5]),
        'org': random.nextInt(5) > 0 ? 'org_01JE0000000000000000000000' : id(),
        'mode': pick(<Object?>['live', 'live', 'test', 'test', 'Live', 'preview', '', null]),
        'apps': pick(<Object?>[
          'all', 'all', 'any', '', null, <Object?>[], [app()], [app(), app()],
          [for (var i = 0; i < 50; i++) {'id': 'a', 'platform': 'ios', 'identifier': 'a.b'}],
          [for (var i = 0; i < 51; i++) {'id': 'a', 'platform': 'ios', 'identifier': 'a.b'}],
          {'id': 'a'}, ['all'],
        ]),
        'message_id': random.nextInt(5) > 0 ? 'iam_01JE0000000000000000000010' : id(),
        'version': pick(<Object?>[1, 1, 2, 7, 2147483647, 2147483648, 0, -1, 1.5, '1', true, null]),
        'variant': pick(<Object?>[null, null, 'a', 'b_2', 'B', '', 'x' * 20, 'x' * 21, 'a-b', 5, false]),
        'preview': pick(<Object?>[
          false, false, false, true, null, 'false', <String, Object?>{}, {'device': phone}, {'device': phone}, {'device': 'x' * 16}, {'device': 'x' * 15},
          {'device': 'x' * 64}, {'device': 'x' * 65}, {'device': 'pvd 01JE000000000000000000'}, {'device': 5}, {'device': phone, 'all': true}, {'phone': phone}, [phone],
        ]),
        'not_before': time(),
        'not_after': time(),
        'message': pick(<Object?>[
          {'schema_version': 1},
          {'schema_version': 1, 'content': {'a': [1, 2.5, 'x', null, {'b': true}]}, 'translations': {'en': {'t': 'Hi "you" \\ \n'}}},
          // Words of the document's own, inside the message
          {'schema_version': 1, 'note': ',"message_id":"iam_x","mode":"live"', 'also': {'message_id': 'x', 'message': 1}},
          {'schema_version': 1, 'message_id': 'iam_inner', 'message': {'message_id': 'deeper', 'mode': 'live'}},
          {'schema_version': 0}, {'schema_version': 2147483647}, {'schema_version': 2147483648}, {'schema_version': '1'}, {'schema_version': 1.5},
          <String, Object?>{}, <Object?>[], null, 'x', 5,
        ]),
      };
  Map<String, Object?> good() => {
        'v': 1,
        'type': 'inapp_message',
        'org': 'org_01JE0000000000000000000000',
        'mode': pick(['live', 'test']),
        'apps': pick(<Object?>['all', [{'id': 'app_1', 'platform': 'ios', 'identifier': 'com.payease.app'}]]),
        'message_id': 'iam_01JE0000000000000000000010',
        'version': 1 + random.nextInt(5),
        'variant': pick(<Object?>[null, 'b']),
        'preview': false,
        'not_before': pick(<Object?>[null, 1796083200]),
        'not_after': pick(<Object?>[null, 1796085060]),
        'message': {'schema_version': 1, 'content': <String, Object?>{}},
      };

  test('a message document is one exactly when the published table says so, for many made-up documents', () {
    var documents = 0;
    for (var i = 0; i < 60000; i++) {
      final d = i.isEven ? anything() : good();
      if (i.isOdd) {
        // A good document with one or two of its keys changed, and sometimes made a preview
        final other = anything();
        for (var n = 1 + random.nextInt(2); n > 0; n--) {
          final key = pick(d.keys.toList());
          d[key] = other[key];
        }
        if (random.nextInt(3) == 0) {
          d['preview'] = {'device': pick([phone, 'x' * 16])};
          if (random.nextInt(3) > 0) d['not_before'] = null;
          if (random.nextInt(3) > 0) d['not_after'] = 1796085060;
        }
      }
      if (random.nextInt(16) == 0) d.remove(pick(d.keys.toList()));
      if (random.nextInt(16) == 0) d[pick(['audience', 'a', 'zz', 'messages', 'message_ids', 'preview_', 'Apps'])] = pick(<Object?>[1, null, <String, Object?>{}, 'x']);
      final text = canonical(d);
      final expected = messageBySteps(text);
      if (expected) documents++;
      final read = Documents.message(text);
      if ((read != null) != expected) fail('should ${expected ? '' : 'not '}be a message document: $text');
      // What comes back is the text itself, read
      if (read != null) expect(canonical(read), text);
    }
    expect(documents, inInclusiveRange(4000, 30000));
  });

  test('a good document with one character changed is seldom a document, and never against the table', () {
    var changed = 0;
    for (var i = 0; i < 20000; i++) {
      final text = canonical(good());
      final at = random.nextInt(text.length);
      final piece = pick(['{', '}', '[', ']', ',', ':', '"', ' ', '0', '1', '9', '.', '-', 'a', 'A', '_', 'null', 'false', ',"x":1', ',"message":{}', ',"message_id":"x"', r'\']);
      final other = switch (random.nextInt(3)) {
        0 => text.substring(0, at) + piece + text.substring(at),
        1 => text.substring(0, at) + text.substring(at + 1),
        _ => text.substring(0, at) + piece + text.substring(at + 1),
      };
      final expected = messageBySteps(other);
      if (expected && other != text) changed++;
      if ((Documents.message(other) != null) != expected) fail('should ${expected ? '' : 'not '}be a message document: $other');
    }
    // Some changes leave a document (another digit of a time, another letter of an ID)
    expect(changed, inInclusiveRange(100, 15000));
  });

  test('a revocation notice is one exactly when the published table says so, for many made-up notices', () {
    var notices = 0;
    for (var i = 0; i < 40000; i++) {
      final d = <String, Object?>{
        'v': pick(<Object?>[1, 1, 1, 1, 2, '1']),
        'type': pick(<Object?>['revocation', 'revocation', 'revocation', 'inapp_message']),
        'org': random.nextInt(5) > 0 ? 'org_01JE0000000000000000000000' : id(),
        'revoked_kid': pick(<Object?>['njqwrd5z7c3fhqdz', 'njqwrd5z7c3fhqdz', 'j4ifijqjvixs2b3h', 'NJQWRD5Z7C3FHQDZ', 'njqwrd5z7c3fhqd', 'njqwrd5z7c3fhqdz2', 'njqwrd5z7c3fhqd1', '', 5, null]),
        'issued_at': time(),
      };
      if (random.nextInt(20) == 0) d.remove(pick(d.keys.toList()));
      if (random.nextInt(20) == 0) d['extra'] = 1;
      var text = canonical(d);
      if (random.nextInt(8) == 0) {
        final at = random.nextInt(text.length);
        text = text.substring(0, at) + pick([' ', '0', 'a', '"', ',', '}']) + text.substring(at + random.nextInt(2));
      }
      final expected = noticeBySteps(text);
      if (expected != null) notices++;
      if (Documents.revokedKeyId(text) != expected) fail('should ${expected == null ? 'not ' : ''}be a notice: $text');
    }
    expect(notices, inInclusiveRange(1000, 30000));
  });
}
