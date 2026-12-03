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

/// Every group of every shared file but the tables: the least number of its cases the tests of this folder run
/// (each of them runs every case there is), or, in words, why a phone runs none of them.
const Map<String, Map<String, Object>> vectorGroups = {
  'keys': {'secret_scanning_pattern': 1, 'keys': 9, 'invalid_secret': 18, 'invalid_public': 10},
  'signatures': {
    'signing_inputs': 5,
    'signed': 18,
    'verify': 17,
    'raw_ed25519': 1,
    'raw_p256': 1,
    'ecdsa_der': 'how a signer rewrites the signature a key vault made: a phone is only given the finished signature',
    'low_s': 'the form a signer writes a signature in: a phone takes either form and writes none',
  },
  'canonical': {
    'valid': 16,
    'invalid': 44,
    'invalid_bytes': 4,
    'sizes': 2,
    'byte_sizes': 2,
    'numbers': 30,
    'writer_refuses': 'what a writer may not write: a phone only reads',
  },
  'documents': {
    'messages': 8,
    'invalid_messages': 41,
    'signed_previews': 3,
    'revocations': 5,
    'request_messages': 'a message as a signer is asked to sign it, a preview still without its end: a phone is only given the signed form',
    'setup_checks': 'the document a signer signs to check its own setup: it is never sent to a phone',
    'digests': 'the one hash an approval names for the documents of a request: nothing is approved on a phone',
  },
  'verification': {'cases': 66, 'manifests': 6, 'placeholder_values': 226, 'deep_links': 43},
  'revocations': {'notices': 17},
  'addresses': {
    'web': 53,
    'app_paths': 21,
    'app_links': 7,
    'domain_patterns': 'the domain patterns of a signer\'s settings: a phone opens what was signed and holds no such pattern',
    'domains': 'which hosts those domain patterns allow',
    'invalid_domain_patterns': 'domain patterns a signer\'s settings refuse',
    'path_patterns': 'the app path patterns of a signer\'s settings',
    'path_matches': 'which paths and parameters those path patterns allow',
    'invalid_path_patterns': 'path patterns a signer\'s settings refuse',
    'action_patterns': 'the custom actions a signer\'s settings list',
    'service_addresses': 'the addresses of a signer\'s own services',
    'shared_suffixes': 'the names anybody can get a host under, which a wildcard in a signer\'s settings may not cover',
    'clikgate_link_hosts': 'whether a signer takes a host for one that serves links: a phone opens a link only from the list signed with its message',
  },
  'corpus': {
    'values': 3307,
    'settings': 'the word lists the texts of the corpus are read with: a signer\'s',
    'texts': 'texts, with what a signer\'s rules find in each: a phone applies no rule to a text that is signed',
    'edges': 'one text at every edge of a signer\'s text rules',
  },
};

/// The tables of the shared `data.json` that a phone decides with (the package holds a copy of each, made by
/// `tool/gen_value_tables.dart` and held to the file by `placeholders_test.dart`). Every other table there is for
/// the rules a signer applies to a text or an address before it signs.
const List<String> phoneTables = [
  'unicode_version',
  'table_version',
  'skeleton',
  'inner_signs',
  'currency_signs',
  'currency_words',
  'currency_prefixes',
  'unsafe_schemes',
  'placeholders',
  'value_shapes',
  'value_years',
  'value_abbreviations',
  'value_marks',
  'value_max_marks',
  'value_letters',
  'value_secret_words',
  'value_request_words',
  'value_contact_words',
];

/// The `value_` tables of the shared `data.json` that are a signer's only, by exact name. `value_held_words` lists
/// words a signer refuses that the phones' tables don't hold yet: the signing SPEC (section 19) keeps it a signer's
/// until the phone tables next change, when it empties. Nothing else is excused.
const List<String> signerOnlyValueTables = ['value_held_words'];

/// The `value_` tables of [keys] that are neither a phone's (in [phoneTables]) nor named in [signerOnlyValueTables].
List<String> unclaimedValueTables(Iterable<String> keys) => [
      for (final name in keys)
        if (name.startsWith('value_') && !phoneTables.contains(name) && !signerOnlyValueTables.contains(name)) name,
    ];

void main() {
  final verification = vectors('verification');

  test('every group of the shared files is run by a test of this folder, or is not a phone\'s to run', () {
    for (final file in vectorGroups.entries) {
      final groups = vectors(file.key)..remove('description');
      // A group that is new in a file is neither: somebody has to say which
      expect(groups.keys.toSet(), file.value.keys.toSet(), reason: file.key);
      file.value.forEach((group, run) {
        final cases = groups[group];
        if (run is int) {
          expect(cases is List ? cases.length : 1, greaterThanOrEqualTo(run), reason: '${file.key} $group');
        } else {
          expect(run, isA<String>());
        }
      });
    }
    // The tables a phone decides with are all there, and no table that is named as one for filled-in values is
    // left out of the package
    final tables = vectors('data');
    expect(tables.keys, containsAll(phoneTables));
    expect(unclaimedValueTables(tables.keys), isEmpty);
    expect(
      tables.keys.where((name) => name.startsWith('value_')),
      unorderedEquals([...phoneTables.where((name) => name.startsWith('value_')), ...signerOnlyValueTables]),
    );
  });

  test('a value_ table of data.json is a phone\'s or named as a signer\'s only: any other new one fails', () {
    final keys = vectors('data').keys.toList();
    // A signer-only table is never also a phone's
    expect(signerOnlyValueTables.where(phoneTables.contains), isEmpty);
    // Any other new value_ table is reported, and the exception holds for its exact name only
    expect(unclaimedValueTables([...keys, 'value_new_words']), ['value_new_words']);
    expect(unclaimedValueTables([...keys, 'value_held_word', 'value_held_words_2']), ['value_held_word', 'value_held_words_2']);
    // A table of the phone's that is missing is caught by the check above, not excused here
    expect(unclaimedValueTables(['value_held_words', ...phoneTables]), isEmpty);
  });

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

    test('every preview is signed with the end its signer wrote into it, and a phone takes only what was signed', () {
      final previews = listOf(documents['signed_previews']);
      expect(previews.length, greaterThanOrEqualTo(3));
      for (final p in previews) {
        final asked = p['text'] as String;
        final signed = p['signed'] as String;
        final end = p['not_after'] as int;
        // What is signed is what was asked for with its end written in, and nothing else is changed
        final wanted = jsonDecode(asked) as Map<String, Object?>;
        expect(wanted['not_after'], isNull, reason: signed);
        expect(canonical({...wanted, 'not_after': end}), signed);
        // What was asked for is no document a phone takes: a preview that is signed has its end
        expect(Documents.message(asked), isNull, reason: asked);
        final d = Documents.message(signed);
        expect(d, isNotNull, reason: signed);
        expect(d!['not_after'], end);
        final mode = d['mode'] as String;
        final signer = TestKey.vector(mode == 'live' ? 'ed25519 live key 1' : 'ed25519 test key 1');
        final phone = (d['preview'] as Map<Object?, Object?>)['device'] as String;
        SealAnswer check(String text, int now, {String? previewId, bool paired = false}) => checkManifest(SealRequest(
              keys: [signer.text()],
              mode: mode,
              platform: 'ios',
              identifier: 'any.app',
              messages: [entry(jsonDecode(signed) as Map<String, Object?>, [signer], text: text)],
              nowSeconds: now,
              previewId: previewId,
              paired: paired,
              asked: paired ? [d['message_id']] : const <Object?>[],
            ));
        // Until its signed end the phone it names shows it, and remembers nothing of it
        if (end > 0) {
          final answer = check(signed, end - 1, previewId: phone);
          expect(answer.refused, isEmpty, reason: signed);
          final sealed = answer.accepted.single;
          expect([sealed.preview, sealed.notBefore, sealed.notAfter, sealed.mayShow(end - 1), sealed.mayShow(end)], [true, null, end, true, false]);
          expect(answer.state, isNull);
        }
        // From its signed end on, never: not even on a test phone that was asked to show it now
        for (final now in [end, end + 1, end + 1800]) {
          for (final paired in [false, true]) {
            final late = check(signed, now, previewId: phone, paired: paired);
            expect(late.accepted, isEmpty, reason: signed);
            expect(late.refused.single.detail, 'expired', reason: signed);
          }
        }
        // No other phone shows it, and no phone shows what was only asked for, however well that is signed
        for (final other in [null, '${phone}0', phone.toLowerCase()]) {
          expect(check(signed, end - 1, previewId: other).refused.single.detail, 'wrong_device', reason: signed);
        }
        expect(check(asked, end - 1, previewId: phone).refused.single.detail, 'malformed', reason: asked);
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
