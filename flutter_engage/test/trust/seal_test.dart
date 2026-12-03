import 'dart:convert';

import 'package:clikgate_engage/src/trust/document.dart';
import 'package:clikgate_engage/src/trust/keys.dart';
import 'package:clikgate_engage/src/trust/seal.dart';
import 'package:flutter_test/flutter_test.dart';

import 'signer.dart';
import 'support.dart';

const int now = 1796083260;

String messageId(int n) => 'iam_01JE00000000000000000${n.toString().padLeft(5, '0')}';

void main() {
  final live = TestKey.vector('ed25519 live key 1');
  final backup = TestKey.vector('ed25519 backup key 1');
  final testKey = TestKey.vector('ed25519 test key 1');
  final stranger = TestKey.ed25519(KeyRole.live, unhex('11' * 32));

  SealAnswer check(
    Object? messages, {
    List<Object?>? keys,
    String mode = 'live',
    String platform = 'android',
    String identifier = 'com.payease.app',
    int at = now,
    String? state,
    Object? revocations,
    String? previewId,
    bool paired = false,
    List<Object?> asked = const [],
    Map<Object?, Object?>? known,
  }) =>
      checkManifest(SealRequest(
        keys: keys ?? [live.text(), backup.text(), testKey.text()],
        mode: mode,
        platform: platform,
        identifier: identifier,
        nowSeconds: at,
        state: state,
        revocations: revocations,
        messages: messages,
        previewId: previewId,
        paired: paired,
        asked: asked,
        known: known,
      ));

  /// Why the one message of a manifest was refused, or null when it was accepted.
  String? detail(SealAnswer answer) => answer.refused.isEmpty ? null : answer.refused.single.detail;

  group('signatures that do not hold', () {
    /// A message whose [count] signatures name the live key and are the live key's signatures of other texts.
    Map<String, Object?> forged(int n, int count) => {
          ...entry(document(id: messageId(n)), const []),
          'signatures': [for (var i = 0; i < count; i++) live.sign('another text $n $i')],
        };

    test('are worked through for at most 24 of a manifest: after that not even a good one is looked at', () {
      final good = entry(document(id: messageId(900)), [live]);
      final within = check([forged(1, 8), forged(2, 8), forged(3, 7), good]);
      expect(within.refused.map((r) => [r.index, r.detail]), [[0, 'bad_signature'], [1, 'bad_signature'], [2, 'bad_signature']]);
      expect(within.accepted.single.id, messageId(900));
      expect(within.accepted.single.index, 3);

      final over = check([forged(1, 8), forged(2, 8), forged(3, 8), good]);
      expect(over.accepted, isEmpty);
      expect(over.refused.map((r) => r.detail), ['bad_signature', 'bad_signature', 'bad_signature', 'bad_signature']);
      // Nothing of it was remembered either
      expect(over.state, isNull);
      // The next manifest starts again
      expect(check([good]).accepted.single.id, messageId(900));
    });

    test('count only when they name a built-in key that signs for this mode and are written as signatures', () {
      final good = entry(document(id: messageId(900)), [live]);
      final noise = <Map<String, Object?>>[
        for (var n = 0; n < 40; n++)
          {
            ...entry(document(id: messageId(n)), const []),
            'signatures': [
              stranger.sign('x'),
              testKey.sign('x'),
              {'kid': live.keyId, 'sig': 'A' * 85},
              {'kid': live.keyId, 'sig': '${'A' * 85}='},
              {'kid': live.keyId, 'sig': 5},
              {'kid': live.keyId},
              'not a signature',
              null,
            ],
          },
      ];
      final answer = check([...noise, good]);
      expect(answer.accepted.single.index, 40);
      expect(answer.refused.length, 40);
      // A built-in key that signs for this mode was named, and nothing it signed was there
      expect(answer.refused.map((r) => r.detail).toSet(), {'bad_signature'});
    });

    test('say why, by the best of the keys they name', () {
      final doc = document(id: messageId(1));
      Map<String, Object?> signedBy(List<Map<String, Object?>> signatures) => {...entry(doc, const []), 'signatures': signatures};
      final text = canonical(doc);
      expect(detail(check([signedBy([])])), 'unknown_key');
      expect(detail(check([signedBy([stranger.sign(text)])])), 'unknown_key');
      expect(detail(check([signedBy([stranger.sign(text), testKey.sign(text)])])), 'wrong_mode');
      final revoked = jsonEncode({'#${live.keyId}': 0});
      expect(detail(check([signedBy([testKey.sign(text), live.sign(text)])], state: revoked)), 'key_revoked');
      expect(detail(check([signedBy([live.sign(text), backup.sign('x'), testKey.sign(text)])], state: revoked)), 'bad_signature');
      expect(detail(check([signedBy([live.sign(text), backup.sign(text)])], state: revoked)), isNull);
      // The signature of the right text under another key's name
      expect(detail(check([signedBy([{'kid': live.keyId, 'sig': backup.sign(text)['sig']}])])), 'bad_signature');
      expect(detail(check([{...entry(doc, [live]), 'signatures': 'x'}])), 'malformed');
      expect(detail(check([{...entry(doc, [live]), 'signatures': null}])), 'malformed');
    });
  });

  group('what this phone checked and stored before', () {
    final first = entry(document(id: messageId(1), version: 3), [live]);
    final second = entry(document(id: messageId(2), mode: 'live', notAfter: now + 60), [backup]);
    Map<String, Object?> unsigned(Map<String, Object?> e, [String? kid]) => {
          ...e,
          'signatures': [
            {'kid': kid ?? ((e['signatures'] as List<Object?>).single as Map<String, Object?>)['kid'], 'sig': 'A' * 86},
          ],
        };

    test('is not put through the slow part of the check twice', () {
      final fresh = check([first, second]);
      expect(fresh.accepted.map((m) => m.keyId), [live.keyId, backup.keyId]);
      final known = {for (final m in fresh.accepted) m.digest: m.keyId};
      expect(known.keys.every((digest) => RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)), isTrue);
      // The stored copy, read back in a later launch: without the record its signatures don't hold
      expect(check([unsigned(first), unsigned(second)], state: fresh.state).refused.map((r) => r.detail), ['bad_signature', 'bad_signature']);
      final again = check([unsigned(first), unsigned(second)], state: fresh.state, known: known);
      expect(again.refused, isEmpty);
      expect(again.accepted.map((m) => [m.id, m.version, m.keyId, m.digest]), fresh.accepted.map((m) => [m.id, m.version, m.keyId, m.digest]));
      expect(again.state, isNull);
    });

    test('is only those very bytes, under that very key, while the key may still sign', () {
      final fresh = check([first]);
      final known = {fresh.accepted.single.digest: live.keyId};
      // Another text
      final changed = entry(document(id: messageId(1), version: 4), const []);
      expect(detail(check([unsigned({...changed, 'signatures': first['signatures']})], known: known)), 'bad_signature');
      // Another key than the one that was checked, built in or not
      expect(detail(check([unsigned(first, backup.keyId)], known: known)), 'bad_signature');
      expect(detail(check([unsigned(first, stranger.keyId)], known: known)), 'unknown_key');
      // The key was revoked since, or isn't built in any more, or the app is of the other mode
      expect(detail(check([unsigned(first)], known: known, state: jsonEncode({'#${live.keyId}': 0}))), 'key_revoked');
      expect(detail(check([unsigned(first)], known: known, keys: [backup.text()])), 'unknown_key');
      expect(detail(check([unsigned(first)], known: known, keys: [live.text(KeyRole.test)])), 'wrong_mode');
      // Everything after the signature is still checked
      expect(detail(check([unsigned(first)], known: known, identifier: 'com.other.app')), isNull, reason: 'a message for every app');
      final forOne = entry(document(id: messageId(5), apps: [{'id': 'app_1', 'platform': 'android', 'identifier': 'com.payease.app'}], notAfter: now + 10), [live]);
      final record = {check([forOne]).accepted.single.digest: live.keyId};
      expect(detail(check([unsigned(forOne)], known: record)), isNull);
      expect(detail(check([unsigned(forOne)], known: record, identifier: 'com.other.app')), 'wrong_app');
      expect(detail(check([unsigned(forOne)], known: record, at: now + 10)), 'expired');
      expect(detail(check([unsigned(forOne)], known: record, state: jsonEncode({messageId(5): 2}))), 'older_version');
    });
  });

  group('what the phone remembers', () {
    test('is one small text: revoked keys, and the newest version of each message', () {
      final state = SigningState.decode(null);
      expect(state.entries, isEmpty);
      expect(state.changed, isFalse);
      state
        ..saw('iam_a', 3)
        ..revoke('njqwrd5z7c3fhqdz')
        ..saw('iam_b', 1);
      expect(state.changed, isTrue);
      expect(state.encode(), '{"iam_a":3,"#njqwrd5z7c3fhqdz":0,"iam_b":1}');
      final back = SigningState.decode(state.encode());
      expect(back.changed, isFalse);
      expect([back.newest('iam_a'), back.newest('iam_b'), back.newest('iam_c')], [3, 1, 0]);
      expect([back.isRevoked('njqwrd5z7c3fhqdz'), back.isRevoked('j4ifijqjvixs2b3h'), back.isRevoked(null), back.isRevoked(5)], [true, false, false, false]);
    });

    test('never goes back: a version is never lowered and a revoked key never comes back', () {
      final state = SigningState.decode('{"iam_a":7,"#njqwrd5z7c3fhqdz":0}');
      state.saw('iam_a', 3);
      expect(state.newest('iam_a'), 7);
      expect(state.changed, isFalse);
      state.revoke('njqwrd5z7c3fhqdz');
      expect(state.changed, isFalse);
      state.saw('iam_a', 7);
      expect(state.changed, isFalse);
      state.saw('iam_a', 8);
      expect([state.newest('iam_a'), state.changed], [8, true]);
    });

    test('keeps 10,000 entries: every revoked key, and the versions of the messages seen last', () {
      final state = SigningState.decode(null)..revoke('njqwrd5z7c3fhqdz');
      for (var n = 0; n < SigningState.maxVersions - 1; n++) {
        state.saw(messageId(n), n + 1);
      }
      expect(state.entries.length, SigningState.maxVersions);
      // Seen again: now the one seen last
      state.saw(messageId(0), 1);
      state.revoke('j4ifijqjvixs2b3h');
      state.saw(messageId(20000), 5);
      state.saw(messageId(20001), 5);
      expect(state.entries.length, SigningState.maxVersions);
      // The ones seen longest ago went, never a revoked key
      expect([state.newest(messageId(1)), state.newest(messageId(2)), state.newest(messageId(3)), state.newest(messageId(4))], [0, 0, 0, 5]);
      expect([state.newest(messageId(0)), state.newest(messageId(20000)), state.newest(messageId(20001))], [1, 5, 5]);
      expect([state.isRevoked('njqwrd5z7c3fhqdz'), state.isRevoked('j4ifijqjvixs2b3h')], [true, true]);
      final back = SigningState.decode(state.encode());
      expect(back.entries, state.entries);
      expect(back.entries.keys.toList(), state.entries.keys.toList(), reason: 'the order is kept: it says which was seen longest ago');
      // A store that holds nothing but revoked keys lets none of them go, and still takes a message in
      final keysOnly = SigningState.decode(jsonEncode({for (var n = 0; n < SigningState.maxVersions + 5; n++) '#key$n': 0}));
      keysOnly.saw(messageId(1), 1);
      expect(keysOnly.entries.length, SigningState.maxVersions + 5);
      expect(keysOnly.isRevoked('key0'), isTrue);
    });

    test('is empty when the stored text is damaged, and holds nothing that is not a version', () {
      for (final text in ['', '{', '[]', 'null', '5', '"x"', '{"iam_a":3', 'not json']) {
        expect(SigningState.decode(text).entries, isEmpty, reason: text);
      }
      expect(SigningState.decode('{"iam_a":3,"iam_b":-1,"iam_c":"4","iam_d":null,"iam_e":1.5,"iam_f":[1],"#k":0}').entries, {'iam_a': 3, '#k': 0});
    });

    test('is handed back only when it changed, and before anything new may be used', () {
      final one = entry(document(id: messageId(1), version: 2), [live]);
      final fresh = check([one]);
      expect(fresh.state, jsonEncode({messageId(1): 2}));
      expect(check([one], state: fresh.state).state, isNull);
      // An older signed version is refused from then on, and a newer one is remembered
      expect(detail(check([entry(document(id: messageId(1), version: 1), [live])], state: fresh.state)), 'older_version');
      expect(check([entry(document(id: messageId(1), version: 3), [live])], state: fresh.state).state, jsonEncode({messageId(1): 3}));
      // A message that was refused is never remembered
      expect(check([entry(document(id: messageId(2), version: 9), [stranger])]).state, isNull);
      expect(check([entry(document(id: messageId(2), version: 9, notAfter: now), [live])]).state, isNull);
    });
  });

  group('a message for some apps', () {
    Map<String, Object?> app(String identifier, [String platform = 'android']) => {'id': 'app_1', 'identifier': identifier, 'platform': platform};
    Map<String, Object?> forApps(List<Map<String, Object?>> apps, {Map<String, Object?>? message}) =>
        entry(document(id: messageId(1), apps: apps, message: message), [live]);

    test('is for this app only when its own entry is in the signed list, to the letter', () {
      final listed = forApps([app('com.other.app'), app('com.payease.app', 'ios'), app('com.payease.app')]);
      expect(detail(check([listed])), isNull);
      expect(detail(check([listed], platform: 'ios')), isNull);
      expect(detail(check([listed], identifier: 'com.other.app')), isNull);
      expect(detail(check([listed], identifier: 'com.other.app', platform: 'ios')), 'wrong_app');
      for (final identifier in ['com.payease.ap', 'com.payease.app2', 'xcom.payease.app', 'om.payease.app', 'com.payease', 'COM.PAYEASE.APP', 'com-payease-app', '', 'app']) {
        expect(detail(check([listed], identifier: identifier)), 'wrong_app', reason: identifier);
      }
      for (final other in ['com.payease.app2', 'xcom.payease.app', 'com.payease.app.beta', 'Com.payease.app']) {
        expect(detail(check([forApps([app(other)])])), 'wrong_app', reason: other);
      }
      expect(detail(check([forApps([app('com.payease.app', 'ios')])])), 'wrong_app');
    });

    test('is never for an app whose own name would read as the ends of two entries', () {
      final two = forApps([app('a', 'ios'), app('c')]);
      expect(detail(check([two], identifier: 'a', platform: 'ios')), isNull);
      expect(detail(check([two], identifier: 'c')), isNull);
      // Neither of the two: a name no system gives an app, made to match where one entry ends and the next begins
      expect(detail(check([two], identifier: 'a","platform":"ios"},{"id":"app_1","identifier":"c')), 'wrong_app');
      expect(detail(check([two], identifier: 'a', platform: 'ios"},{"id":"app_1","identifier":"c","platform":"android')), 'wrong_app');
      expect(detail(check([two], identifier: 'c"')), 'wrong_app');
    });

    test('is not for an app that is only named inside the message itself', () {
      // The same words as an entry of the list, further on in the signed text
      final inside = forApps([app('com.other.app')], message: {
        'schema_version': 1,
        'content': {'identifier': 'com.payease.app', 'platform': 'android', 'a': 1},
        'note': ',"identifier":"com.payease.app","platform":"android"}',
      });
      expect((inside['signed'] as String).contains(',"identifier":"com.payease.app","platform":"android"}'), isTrue);
      expect(detail(check([inside])), 'wrong_app');
      expect(detail(check([inside], identifier: 'com.other.app')), isNull);
    });
  });

  group('outside its signed window', () {
    final ended = document(id: messageId(1), mode: 'test', notBefore: now - 200, notAfter: now - 100);
    final early = document(id: messageId(2), mode: 'test', notBefore: now + 100, notAfter: now + 200);

    test('a message is shown only by a paired test phone that was asked to show that very message now', () {
      final asked = check([entry(ended, [testKey]), entry(early, [testKey])], mode: 'test', paired: true, asked: [messageId(1), messageId(2)]);
      expect(asked.refused, isEmpty);
      expect(asked.accepted.map((m) => [m.showNow, m.mayShow(now)]), [[true, true], [true, true]]);
      // Paired, but asked for another message: the window holds
      final other = check([entry(ended, [testKey]), entry(early, [testKey])], mode: 'test', paired: true, asked: [messageId(2)]);
      expect(other.refused.single.detail, 'expired');
      expect(other.accepted.single.id, messageId(2));
      // Asked, but not paired; or nothing asked
      expect(detail(check([entry(ended, [testKey])], mode: 'test', asked: [messageId(1)])), 'expired');
      expect(detail(check([entry(ended, [testKey])], mode: 'test', paired: true)), 'expired');
      final waiting = check([entry(early, [testKey])], mode: 'test', paired: true).accepted.single;
      expect([waiting.showNow, waiting.mayShow(now), waiting.mayShow(now + 100), waiting.mayShow(now + 199), waiting.mayShow(now + 200)], [false, false, true, true, false]);
    });

    test('nothing is ever shown in the store app, paired and asked or not', () {
      final liveEnded = document(id: messageId(1), notBefore: now - 200, notAfter: now - 100);
      final liveEarly = document(id: messageId(2), notBefore: now + 100, notAfter: now + 200);
      final answer = check([entry(liveEnded, [live]), entry(liveEarly, [live])], paired: true, asked: [messageId(1), messageId(2)]);
      expect(answer.refused.single.detail, 'expired');
      expect([answer.accepted.single.showNow, answer.accepted.single.mayShow(now)], [false, false]);
    });

    test('a message with no start and no end may always show, and its end is the first moment it may not', () {
      final open = check([entry(document(id: messageId(3)), [live])]).accepted.single;
      expect([open.notBefore, open.notAfter, open.mayShow(0), open.mayShow(Documents.maxTime)], [null, null, true, true]);
      final doc = document(id: messageId(4), notBefore: now, notAfter: now + 10);
      expect(detail(check([entry(doc, [live])], at: now + 9)), isNull);
      expect(detail(check([entry(doc, [live])], at: now + 10)), 'expired');
      final sealed = check([entry(doc, [live])], at: now - 5).accepted.single;
      expect([sealed.mayShow(now - 1), sealed.mayShow(now), sealed.mayShow(now + 9), sealed.mayShow(now + 10)], [false, true, true, false]);
    });
  });

  group('a preview', () {
    const phone = 'pv_0123456789abcdef';
    Map<String, Object?> preview(TestKey key, {String mode = 'live', int version = 1, int? notBefore, int end = now + 1800, Object? device = phone}) =>
        entry(document(id: messageId(1), mode: mode, version: version, preview: {'device': device}, notBefore: notBefore, notAfter: end), [key]);

    test('is shown only on the one phone it was signed for, in the store app and in a test build alike', () {
      for (final (mode, key) in [('live', live), ('test', testKey)]) {
        final shown = check([preview(key, mode: mode)], mode: mode, previewId: phone);
        expect(shown.refused, isEmpty, reason: mode);
        expect([shown.accepted.single.preview, shown.accepted.single.showNow, shown.accepted.single.mayShow(now)], [true, false, true]);
        expect(detail(check([preview(key, mode: mode)], mode: mode)), 'wrong_device', reason: 'a phone that was never paired');
        expect(detail(check([preview(key, mode: mode)], mode: mode, previewId: 'pv_fedcba9876543210')), 'wrong_device');
        expect(detail(check([preview(key, mode: mode)], mode: mode, previewId: phone.toUpperCase())), 'wrong_device');
        expect(detail(check([preview(key, mode: mode)], mode: mode, previewId: '${phone}0')), 'wrong_device');
        // Being a paired test phone, or being asked to show it, changes nothing
        expect(detail(check([preview(key, mode: mode)], mode: mode, paired: true, asked: [messageId(1)])), 'wrong_device');
      }
    });

    test('is shown at once and ends when its window ends, even where a test phone was asked to show it now', () {
      expect(detail(check([preview(testKey, mode: 'test', end: now)], mode: 'test', previewId: phone, paired: true, asked: [messageId(1)])), 'expired');
      expect(detail(check([preview(live, end: now)], previewId: phone)), 'expired');
      final shown = check([preview(testKey, mode: 'test', end: now + 60)], mode: 'test', previewId: phone, paired: true, asked: [messageId(1)]).accepted.single;
      expect([shown.showNow, shown.notBefore, shown.mayShow(now), shown.mayShow(now + 59), shown.mayShow(now + 60)], [false, null, true, true, false]);
    });

    test('is never remembered and never held to the versions that were', () {
      final remembered = jsonEncode({messageId(1): 9});
      final shown = check([preview(live, version: 2)], previewId: phone, state: remembered);
      expect(shown.accepted.single.version, 2);
      expect(shown.state, isNull);
      expect(check([preview(live, version: 50)], previewId: phone, state: remembered).state, isNull);
      // The published message of the same ID is still held to them
      expect(detail(check([entry(document(id: messageId(1), version: 2), [live])], state: remembered)), 'older_version');
    });

    test('is a document only when it names a phone, has no start and has an end', () {
      for (final device in <Object?>[null, '', 'short', 'x' * 65, 'pv 0123456789abcdef', 5, true]) {
        expect(detail(check([preview(live, device: device)], previewId: phone)), 'malformed', reason: '$device');
      }
      for (final value in <Object?>[true, null, 'yes', <String, Object?>{}, {'device': phone, 'more': 1}, {'phone': phone}, [phone]]) {
        final doc = document(id: messageId(1), preview: value, notAfter: now + 60);
        expect(detail(check([entry(doc, [live])], previewId: phone)), 'malformed', reason: '$value');
      }
      final endless = document(id: messageId(1), preview: {'device': phone});
      expect(detail(check([entry(endless, [live])], previewId: phone)), 'malformed');
      expect(detail(check([preview(live, notBefore: now - 60)], previewId: phone)), 'malformed');
      expect(detail(check([preview(live, notBefore: now + 60)], previewId: phone)), 'malformed');
      final startOnly = document(id: messageId(1), preview: {'device': phone}, notBefore: now - 60);
      expect(detail(check([entry(startOnly, [live])], previewId: phone)), 'malformed');
      // The same window is fine for a message that is not a preview
      expect(detail(check([entry(document(id: messageId(1), notBefore: now - 60, notAfter: now + 1800), [live])])), isNull);
    });
  });

  group('the signed text', () {
    test('is at most 1,048,576 bytes: a document of exactly that size is checked, one byte more is not', () {
      Map<String, Object?> ofSize(int bytes) {
        Map<String, Object?> withNote(int length) => document(id: messageId(1), message: {'schema_version': 1, 'note': 'a' * length});
        final empty = utf8.encode(canonical(withNote(0))).length;
        final made = entry(withNote(bytes - empty), [live]);
        expect(utf8.encode(made['signed'] as String).length, bytes);
        return made;
      }

      expect(detail(check([ofSize(1048576)])), isNull);
      expect(detail(check([ofSize(1048577)])), 'malformed');
      // Counted in bytes, not in characters
      final wide = document(id: messageId(1), message: {'schema_version': 1, 'note': '\u{20a6}' * 349600});
      expect(canonical(wide).length, lessThan(1048576));
      expect(utf8.encode(canonical(wide)).length, greaterThan(1048576));
      expect(detail(check([entry(wide, [live])])), 'malformed');
    });

    test('is the whole message: what the manifest lists it under must say what was signed', () {
      final doc = document(id: messageId(1), version: 4, variant: 'b');
      final good = entry(doc, [live]);
      expect(detail(check([good])), isNull);
      for (final change in <Map<String, Object?>>[
        {'id': messageId(2)},
        {'id': null},
        {'id': 5},
        {'version': 5},
        {'version': '4'},
        {'version': 4.5},
        {'version': null},
        {'variant': 'a'},
        {'variant': null},
        {'variant': ''},
        {'signed': null},
        {'signed': 5},
        {'signed': [good['signed']]},
        {'signed': utf8.encode(good['signed'] as String)},
      ]) {
        expect(detail(check([{...good, ...change}])), 'malformed', reason: '$change');
      }
      // What isn't signed doesn't matter to this check: the delivery fields ride along
      expect(detail(check([{...good, 'priority': 5, 'limits': {'per_day': 1}}])), isNull);
      // An entry that isn't an object at all
      final odd = check([null, 'x', 5, [good], good]);
      expect(odd.refused.map((r) => [r.index, r.id, r.version, r.detail]), [[0, null, null, 'malformed'], [1, null, null, 'malformed'], [2, null, null, 'malformed'], [3, null, null, 'malformed']]);
      expect(odd.accepted.single.index, 4);
    });

    test('comes back as the document that was signed, and nothing in it is taken from the manifest', () {
      final doc = document(id: messageId(1), version: 4, variant: 'b', notBefore: now - 5, notAfter: now + 5);
      final sealed = check([{...entry(doc, [live]), 'not_after': now + 99999, 'preview': true}]).accepted.single;
      expect(canonical(sealed.document), canonical(doc));
      expect([sealed.id, sealed.version, sealed.variant, sealed.preview, sealed.notBefore, sealed.notAfter], [messageId(1), 4, 'b', false, now - 5, now + 5]);
      expect(sealed.message, doc['message']);
      expect(sealed.keyId, live.keyId);
    });
  });

  group('whatever a manifest holds', () {
    test('the check never throws, and nothing is used of what it can not go through', () {
      final good = entry(document(id: messageId(1)), [live]);
      for (final messages in <Object?>[null, 'x', 5, <String, Object?>{}, {'0': good}]) {
        final answer = check(messages);
        expect([answer.accepted, answer.refused, answer.state], [isEmpty, isEmpty, null], reason: '$messages');
      }
      for (final revocations in <Object?>[null, 'x', 5, <String, Object?>{}, [null, 'x', 5, <String, Object?>{}, {'signed': 5}, {'signed': 'x' * 5000, 'signatures': <Object?>[]}]]) {
        final answer = check([good], revocations: revocations);
        expect(answer.accepted.single.id, messageId(1), reason: '$revocations');
        expect(answer.state, jsonEncode({messageId(1): 1}));
      }
      // A state that can't be read is an empty one
      expect(check([good], state: '{not json').accepted.single.id, messageId(1));
    });

    test('the keys the app was given are told apart: which were read, which were not, whether any signs for this mode', () {
      final answer = check(const <Object?>[], keys: [live.text(), 'cgpk_live_nonsense', backup.text(), 5, null, testKey.text(), live.text()]);
      expect(answer.keyIds, [live.keyId, backup.keyId, testKey.keyId]);
      expect(answer.usable, isTrue);
      expect(answer.keyProblems, isNotEmpty);
      // Codes only: nothing of a key is ever in them
      for (final problem in answer.keyProblems) {
        expect(RegExp(r'^[a-z_]{3,40}$').hasMatch(problem), isTrue, reason: problem);
      }
      final testOnly = check(const <Object?>[], keys: [testKey.text()]);
      expect([testOnly.keyIds, testOnly.usable], [[testKey.keyId], false]);
      expect(check(const <Object?>[], keys: [testKey.text()], mode: 'test').usable, isTrue);
      final none = check([entry(document(id: messageId(1)), [live])], keys: const []);
      expect([none.keyIds, none.usable, none.refused.single.detail], [isEmpty, false, 'unknown_key']);
    });

    test('at most 256 revocation notices are taken in', () {
      Map<String, Object?> notice(TestKey signer, String revoked) {
        final signed = canonical({'v': 1, 'type': 'revocation', 'org': 'org_01JE0000000000000000000000', 'revoked_kid': revoked, 'issued_at': now});
        return {'signed': signed, 'signatures': [signer.sign(signed, purpose: 'revocation')]};
      }

      final real = notice(backup, live.keyId);
      expect(SigningState.decode(check(const <Object?>[], revocations: [real]).state).isRevoked(live.keyId), isTrue);
      final padding = [for (var i = 0; i < 256; i++) <String, Object?>{}];
      expect(check(const <Object?>[], revocations: [...padding, real]).state, isNull);
      expect(SigningState.decode(check(const <Object?>[], revocations: [...padding.take(255), real]).state).isRevoked(live.keyId), isTrue);
      // Only a backup key revokes, and only a main key of this app
      expect(check(const <Object?>[], revocations: [notice(live, live.keyId), notice(testKey, live.keyId), notice(stranger, live.keyId)]).state, isNull);
      expect(check(const <Object?>[], revocations: [notice(backup, backup.keyId), notice(backup, testKey.keyId), notice(backup, stranger.keyId)]).state, isNull);
      // A notice signed as a message is no notice
      final asMessage = canonical({'v': 1, 'type': 'revocation', 'org': 'org_01JE0000000000000000000000', 'revoked_kid': live.keyId, 'issued_at': now});
      expect(check(const <Object?>[], revocations: [{'signed': asMessage, 'signatures': [backup.sign(asMessage)]}]).state, isNull);
    });
  });
}
