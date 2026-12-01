import 'dart:convert';

import 'package:clikgate_engage/src/trust/document.dart';
import 'package:clikgate_engage/src/trust/seal.dart';
import 'package:flutter_test/flutter_test.dart';

import 'signer.dart';
import 'support.dart';

/// The state a phone keeps, as the vectors write it, to the text the package stores.
String? stateText(Map<String, Object?> state) {
  final revoked = state['revoked_key_ids'] as List<Object?>;
  final versions = state['versions'] as Map<String, Object?>;
  if (revoked.isEmpty && versions.isEmpty) return null;
  return jsonEncode({for (final id in revoked) '#$id': 0, ...versions});
}

void expectState(String? text, Map<String, Object?> expected, String reason) {
  final state = SigningState.decode(text);
  final versions = expected['versions'] as Map<String, Object?>;
  final revoked = (expected['revoked_key_ids'] as List<Object?>).cast<String>();
  expect(state.entries, {for (final id in revoked) '#$id': 0, ...versions}, reason: reason);
  for (final id in revoked) {
    expect(state.isRevoked(id), isTrue, reason: reason);
  }
  versions.forEach((id, version) => expect(state.newest(id), version, reason: reason));
}

void main() {
  final verification = vectors('verification');

  test('verification.json: every case, with the state the phone holds afterwards', () {
    final cases = listOf(verification['cases']);
    expect(cases.length, greaterThanOrEqualTo(60));
    for (final c in cases) {
      final name = c['name'] as String;
      final app = c['app'] as Map<String, Object?>;
      final entry = c['entry'] as Map<String, Object?>;
      final before = stateText(c['state'] as Map<String, Object?>);
      final now = c['now'] as int;
      final answer = checkManifest(SealRequest(
        keys: app['signing_keys'] as List<Object?>,
        mode: app['mode'] as String,
        platform: app['platform'] as String,
        identifier: app['identifier'] as String,
        state: before,
        messages: [entry],
        nowSeconds: now,
        // In the vectors "paired" says the message was asked for by a paired test phone
        paired: c['paired'] == true,
        asked: c['paired'] == true ? [entry['id']] : const <Object?>[],
        previewId: c['preview_id'] as String?,
      ));
      final expected = c['result'] as Map<String, Object?>;
      if (expected['ok'] == true) {
        expect(answer.refused, isEmpty, reason: name);
        final sealed = answer.accepted.single;
        expect(sealed.keyId, expected['key_id'], reason: name);
        expect(sealed.index, 0);
        expect(sealed.id, entry['id']);
        expect(sealed.version, entry['version']);
        expect(sealed.variant, entry['variant']);
        // Not before its start by the phone's own clock, except what a paired test phone was asked to show now
        expect(sealed.mayShow(now), c['may_show'], reason: name);
        // What comes back is the signed document itself
        expect(canonical(sealed.document), entry['signed'], reason: name);
        expect(sealed.message, same(sealed.document['message']));
      } else {
        expect(answer.accepted, isEmpty, reason: name);
        expect(answer.refused.single.detail, expected['failure'], reason: name);
        expect(answer.refused.single.index, 0);
        expect(c['may_show'], isFalse, reason: name);
      }
      expectState(answer.state ?? before, c['state_after'] as Map<String, Object?>, name);
      // Nothing to store when nothing changed
      final unchanged = jsonEncode(c['state']) == jsonEncode(c['state_after']);
      expect(answer.state == null, unchanged, reason: name);
    }
  });

  test('verification.json: one phone takes the manifests in order, closed and opened again between them', () {
    final manifests = listOf(verification['manifests']);
    expect(manifests.length, greaterThanOrEqualTo(5));
    final keys = [
      for (final name in ['ed25519 live key 1', 'ed25519 backup key 1', 'ed25519 test key 1']) TestKey.vector(name).text(),
    ];
    String? stored;
    for (final m in manifests) {
      final name = m['name'] as String;
      final manifest = m['manifest'] as Map<String, Object?>;
      // A new launch: everything the phone knows is what it stored
      final answer = checkManifest(SealRequest(
        keys: keys,
        mode: 'live',
        platform: 'android',
        identifier: 'com.payease.app',
        state: stored,
        revocations: manifest['revocations'],
        messages: manifest['messages'],
        nowSeconds: m['now'] as int,
      ));
      stored = answer.state ?? stored;
      final results = listOf(m['results']);
      expect(answer.accepted.length + answer.refused.length, results.length, reason: name);
      for (var i = 0; i < results.length; i++) {
        final expected = results[i];
        if (expected['ok'] == true) {
          expect(answer.accepted.singleWhere((a) => a.index == i).keyId, expected['key_id'], reason: '$name $i');
        } else {
          expect(answer.refused.singleWhere((r) => r.index == i).detail, expected['failure'], reason: '$name $i');
        }
      }
      expectState(stored, m['state_after'] as Map<String, Object?>, name);
    }
  });

  test('revocations.json: a notice counts only from a built-in backup key about a built-in main key', () {
    final notices = listOf(vectors('revocations')['notices']);
    expect(notices.length, greaterThanOrEqualTo(11));
    for (final n in notices) {
      final name = n['name'] as String;
      for (final mode in ['live', 'test']) {
        final answer = checkManifest(SealRequest(
          keys: n['signing_keys'] as List<Object?>,
          mode: mode,
          platform: 'ios',
          identifier: 'com.payease.app',
          revocations: [n['notice']],
          messages: const <Object?>[],
          nowSeconds: 1796083260,
        ));
        final revoked = SigningState.decode(answer.state).entries.keys;
        final expected = n['revoked_key_id'];
        expect(revoked, expected == null ? isEmpty : ['#$expected'], reason: '$name ($mode)');
        expect(answer.state == null, expected == null, reason: name);
      }
    }
  });

  group('documents.json', () {
    final documents = vectors('documents');

    test('every message document reads, and is accepted by an app it is for', () {
      final messages = listOf(documents['messages']);
      expect(messages.length, greaterThanOrEqualTo(7));
      for (final m in messages) {
        final name = m['name'] as String;
        final text = m['text'] as String;
        expect(canonical(m['document']), text, reason: name);
        final read = Documents.message(text);
        expect(read, isNotNull, reason: name);
        expect(canonical(read), text, reason: name);
        final d = m['document'] as Map<String, Object?>;
        final mode = d['mode'] as String;
        final signer = TestKey.vector(mode == 'live' ? 'ed25519 live key 1' : 'ed25519 test key 1');
        final apps = d['apps'];
        final app = apps is List ? apps.first as Map<String, Object?> : {'platform': 'ios', 'identifier': 'any.app'};
        final preview = d['preview'];
        final start = d['not_before'] as int?;
        final end = d['not_after'] as int?;
        // A moment inside its window
        final now = end != null ? end - 1 : (start ?? 1796083260);
        final answer = checkManifest(SealRequest(
          keys: [signer.text()],
          mode: mode,
          platform: app['platform'] as String,
          identifier: app['identifier'] as String,
          messages: [entry(d, [signer], text: text)],
          nowSeconds: now,
          previewId: preview is Map ? preview['device'] as String : null,
        ));
        expect(answer.refused, isEmpty, reason: name);
        final sealed = answer.accepted.single;
        expect(sealed.preview, preview != false, reason: name);
        expect(sealed.mayShow(now), isTrue, reason: name);
        expect(sealed.notAfter, end);
        expect(sealed.notBefore, start);
        // A preview is never remembered; a published message is
        expect(answer.state == null, preview != false, reason: name);
      }
    });

    test('every text that is not a message document is refused as malformed, however well it is signed', () {
      final invalid = listOf(documents['invalid_messages']);
      expect(invalid.length, greaterThanOrEqualTo(30));
      final live = TestKey.vector('ed25519 live key 1');
      final testKey = TestKey.vector('ed25519 test key 1');
      for (final m in invalid) {
        final name = m['name'] as String;
        final text = m['text'] as String;
        expect(Documents.message(text), isNull, reason: name);
        // What the manifest lists it under is taken from the text where the text says it, so only the document
        // itself can be what is wrong
        Object? id;
        Object? version;
        Object? variant;
        try {
          final loose = jsonDecode(text);
          if (loose is Map<String, Object?>) {
            id = loose['message_id'];
            version = loose['version'];
            variant = loose['variant'];
          }
        } on FormatException {
          // Not JSON at all
        }
        for (final mode in ['live', 'test']) {
          final answer = checkManifest(SealRequest(
            keys: [live.text(), testKey.text()],
            mode: mode,
            platform: 'android',
            identifier: 'com.payease.app',
            messages: [
              {'id': id, 'version': version, 'variant': variant, 'signed': text, 'signatures': [live.sign(text), testKey.sign(text)]},
            ],
            nowSeconds: 1796083260,
            paired: true,
            asked: [id],
            previewId: 'pvd_01JE0000000000000000000060',
          ));
          expect(answer.accepted, isEmpty, reason: '$name ($mode)');
          expect(answer.refused.single.detail, 'malformed', reason: '$name ($mode)');
          expect(answer.state, isNull, reason: name);
        }
      }
    });

    test('every revocation text reads as a notice exactly when the vectors say it is one', () {
      final notices = listOf(documents['revocations']);
      expect(notices.length, greaterThanOrEqualTo(5));
      for (final n in notices) {
        expect(Documents.revokedKeyId(n['text'] as String) != null, n['problem'] == null, reason: n['name'] as String);
      }
    });
  });
}
