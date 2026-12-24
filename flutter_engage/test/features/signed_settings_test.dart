import 'dart:convert';

import 'package:clikgate_engage/src/features/contracts.dart';
import 'package:clikgate_engage/src/features/manifest.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/trust/bytes.dart';
import 'package:clikgate_engage/src/trust/document.dart';
import 'package:clikgate_engage/src/trust/hash.dart';
import 'package:clikgate_engage/src/trust/keys.dart';
import 'package:clikgate_engage/src/trust/seal.dart';
import 'package:flutter_test/flutter_test.dart';

import '../trust/signer.dart';
import '../trust/support.dart';

/// The state a phone keeps, as the vectors write it, to the text the package stores.
String? stateText(Map<String, Object?> state) {
  final revoked = (state['revoked_key_ids'] as List<Object?>?) ?? const [];
  final versions = state['versions'] as Map<String, Object?>;
  if (revoked.isEmpty && versions.isEmpty) return null;
  return jsonEncode({for (final id in revoked) '#$id': 0, ...versions});
}

/// What the state remembers of versions: of messages and, under `~settings`, of the signed settings.
Map<String, int> versionsOf(String? text) => {
      for (final entry in SigningState.decode(text).entries.entries)
        if (!entry.key.startsWith('#')) entry.key: entry.value,
    };

String? heldText(Object? held) => held == null ? null : jsonEncode(held);

/// A manifest with the unsigned settings as the vectors write them, and the signed ones as they are carried.
Map<String, Object?> manifestOf(Map<String, Object?> unsigned, [Object? signed]) => {
      'schema_version': 1,
      'active': true,
      'settings': {
        if (unsigned['limits'] != null) 'limits': unsigned['limits'],
        'quiet': {'screens': unsigned['quiet_screens'], 'words': unsigned['quiet_words']},
        if (unsigned['web_domains'] != null) 'action_policy': {'allowed_web_domains': unsigned['web_domains']},
      },
      if (signed != null) 'signed_settings': signed,
      'messages': <Object?>[],
    };

/// What the manifest reader makes of [manifest] on a phone that holds [state] and [held].
ManifestRead readOf(Map<String, Object?> manifest,
        {required List<Object?> keys, String mode = 'live', required int now, String? state, String? held}) =>
    readManifest(ManifestJob(
      body: utf8Bytes(jsonEncode(manifest)),
      keys: keys.cast<String>(),
      mode: mode,
      platform: 'android',
      identifier: 'com.payease.app',
      nowSeconds: now,
      state: state,
      held: held,
    ))!;

/// The web domains a button may open under the settings in force; null for no list.
Object? webOf(Catalog catalog) => (catalog.settings['action_policy'] as Map<Object?, Object?>?)?['allowed_web_domains'];

/// The signed delivery settings and the withdrawal notices, held to the shared vectors every implementation runs.
void main() {
  final settings = vectors('settings');
  final withdrawals = vectors('withdrawals');
  final three = [
    for (final name in ['ed25519 live key 1', 'ed25519 backup key 1', 'ed25519 test key 1']) TestKey.vector(name).text(),
  ];

  tearDown(MsgClock.reset);

  SealAnswer check({
    required List<Object?> keys,
    String mode = 'live',
    required int now,
    String? state,
    String? held,
    Object? signedSettings,
    Object? withdrawn,
    Object? revocations,
    Object? messages,
    String? previewId,
    Map<Object?, Object?>? known,
  }) =>
      checkManifest(SealRequest(
        keys: keys,
        mode: mode,
        platform: 'android',
        identifier: 'com.payease.app',
        nowSeconds: now,
        state: state,
        held: held,
        signedSettings: signedSettings,
        withdrawals: withdrawn,
        revocations: revocations,
        messages: messages ?? const <Object?>[],
        previewId: previewId,
        known: known,
      ));

  test('every group of the two files is run here', () {
    expect(settings.keys.toSet(),
        {'description', 'now', 'documents', 'invalid_documents', 'signing_input', 'example', 'cases', 'message_limits'});
    expect(withdrawals.keys.toSet(), {'description', 'now', 'notices', 'signing_input', 'example', 'accept', 'after'});
    expect(vectors('manifests').keys.toSet(), {'description', 'manifests'});
  });

  group('settings.json', () {
    test('every settings document reads, and comes back as it was signed', () {
      final documents = listOf(settings['documents']);
      expect(documents.length, greaterThanOrEqualTo(12));
      for (final d in documents) {
        final text = d['text'] as String;
        expect(Bytes.hex(Sha256.of(utf8.encode(text))), d['sha256'], reason: d['name'] as String);
        final read = Documents.settings(text);
        expect(read, isNotNull, reason: d['name'] as String);
        expect(canonical(read), text, reason: d['name'] as String);
      }
    });

    test('nothing else reads as a settings document', () {
      final documents = listOf(settings['invalid_documents']);
      expect(documents.length, greaterThanOrEqualTo(54));
      for (final d in documents) {
        expect(Documents.settings(d['text'] as String), isNull, reason: d['name'] as String);
      }
    });

    test('settings are signed for their own purpose', () {
      final input = settings['signing_input'] as Map<String, Object?>;
      final digest = Bytes.hex(Sha256.of(utf8.encode(input['text'] as String)));
      expect(utf8.decode(SigningKeys.signingInput(input['purpose'] as String, input['key_id'] as String, digest)), input['input']);
      final example = settings['example'] as Map<String, Object?>;
      final answer = check(keys: three, now: settings['now'] as int, signedSettings: example);
      expect(answer.settingsProblem, isNull);
      expect(jsonDecode(answer.held!), example);
      expect(answer.settingsEnd, greaterThan(settings['now'] as int));
    });

    test('only the signed text and the two names of each signature are stored', () {
      final example = settings['example'] as Map<String, Object?>;
      final carried = {
        ...example,
        'extra': '/' * 4096,
        'signatures': [
          for (final s in listOf(example['signatures'])) {...s, 'note': 'x' * 4096, 'more': [1, 2]},
          7,
          {'kid': 7, 'sig': 'x'},
        ],
      };
      final answer = check(keys: three, now: settings['now'] as int, signedSettings: carried);
      expect(answer.settingsProblem, isNull);
      expect(jsonDecode(answer.held!), {'signed': example['signed'], 'signatures': example['signatures']});
    });

    test('signed settings too large to store count while they are sent and are not held', () {
      final example = settings['example'] as Map<String, Object?>;
      final carried = {
        'signed': example['signed'],
        'signatures': [
          ...listOf(example['signatures']).take(1),
          for (var i = 0; i < 7; i++) {'kid': 'nobody-$i', 'sig': 'A' * 20000},
        ],
      };
      final answer = check(keys: three, now: settings['now'] as int, signedSettings: carried);
      expect(answer.settingsProblem, isNull);
      expect(answer.settings, isNotNull);
      expect(answer.held, isNull);
      // The phone has now seen signed settings: with none sent and none held it is at the floor, not unsigned
      final later = check(keys: three, now: settings['now'] as int, state: answer.state);
      expect(later.floor, isTrue);
      expect(later.settings, isNull);
    });

    test('a settings text nobody signed is not read, held or used', () {
      final example = settings['example'] as Map<String, Object?>;
      for (final signatures in [
        const <Object?>[],
        [
          {'kid': 'nobody', 'sig': 'AAAA'},
        ],
      ]) {
        final answer = check(keys: three, now: settings['now'] as int, signedSettings: {'signed': example['signed'], 'signatures': signatures});
        expect(answer.settingsProblem, isNotNull);
        expect(answer.settings, isNull);
        expect(answer.held, isNull);
        expect(answer.floor, isFalse);
      }
    });

    test('every case: what is taken in, what the phone then holds, and the settings in force', () {
      final cases = listOf(settings['cases']);
      expect(cases.length, greaterThanOrEqualTo(38));
      for (final c in cases) {
        final name = c['name'] as String;
        final app = c['app'] as Map<String, Object?>;
        final before = c['state'] as Map<String, Object?>;
        final now = c['now'] as int;
        final unsigned = c['unsigned'] as Map<String, Object?>;
        final read = readOf(
          manifestOf(unsigned, c['signed_settings']),
          keys: app['signing_keys'] as List<Object?>,
          mode: app['mode'] as String,
          now: now,
          state: stateText(before),
          held: heldText(before['held']),
        );
        final result = c['result'] as Map<String, Object?>?;
        if (result == null || result['ok'] == true) {
          expect(read.settingsProblem, isNull, reason: name);
        } else {
          expect(read.settingsProblem, result['failure'], reason: name);
          expect(read.held, isNull, reason: name);
        }
        final after = c['state_after'] as Map<String, Object?>;
        expect(versionsOf(read.state ?? stateText(before)), after['versions'], reason: name);
        final held = read.held ?? heldText(before['held']);
        expect(held == null ? null : jsonDecode(held), after['held'], reason: name);
        // Nothing to store when nothing changed
        expect(read.held == null, jsonEncode(before['held']) == jsonEncode(after['held']), reason: name);

        final force = c['in_force'] as Map<String, Object?>;
        MsgClock.wallMs = () => now * 1000;
        final catalog = Catalog(read.json);
        expect(read.json['signed_settings'] != null, force['source'] == 'signed', reason: name);
        final limits = force['limits'] as Map<String, Object?>;
        expect(
          [catalog.perDay, catalog.perWeek, catalog.perSession],
          [limits['per_day'], limits['per_week'], limits['overlays_per_session']],
          reason: name,
        );
        expect(webOf(catalog), force['web_domains'], reason: name);
        // The built-in quiet words, the organisation's own, and its quiet screens: only the ones in force count
        expect(catalog.quiet('TheLoginPage'), force['quiet_defaults'], reason: name);
        final screens = force['quiet_screens'] as List<Object?>;
        final words = force['quiet_words'] as List<Object?>;
        for (final screen in ['checkout', 'transfer', 'home']) {
          expect(catalog.quiet(screen), screens.contains(screen), reason: '$name: $screen');
        }
        for (final word in ['promo', 'cvv']) {
          expect(catalog.quiet('the_${word}_page'), words.contains(word), reason: '$name: $word');
        }
      }
    });
  });

  group('withdrawals.json', () {
    test('a notice reads only in its one form', () {
      final notices = listOf(withdrawals['notices']);
      expect(notices.length, greaterThanOrEqualTo(20));
      for (final n in notices) {
        expect(Documents.withdrawal(n['text'] as String) != null, n['problem'] == null, reason: n['name'] as String);
      }
      final input = withdrawals['signing_input'] as Map<String, Object?>;
      final digest = Bytes.hex(Sha256.of(utf8.encode(input['text'] as String)));
      expect(utf8.decode(SigningKeys.signingInput(input['purpose'] as String, input['key_id'] as String, digest)), input['input']);
    });

    test('a notice counts only from a key the app trusts for its mode, for this purpose and this mode', () {
      final cases = listOf(withdrawals['accept']);
      expect(cases.length, greaterThanOrEqualTo(28));
      for (final c in cases) {
        final name = c['name'] as String;
        final app = c['app'] as Map<String, Object?>;
        final before = stateText(c['state'] as Map<String, Object?>);
        final answer = check(
          keys: app['signing_keys'] as List<Object?>,
          mode: app['mode'] as String,
          now: withdrawals['now'] as int,
          state: before,
          withdrawn: [c['notice']],
        );
        expect(versionsOf(answer.state ?? before), c['versions_after'], reason: name);
        if (c['withdrawn'] == null) expect(answer.state, isNull, reason: name);
      }
    });

    test('after a withdrawal: older versions are refused in every variant, a newer one and a preview are not', () {
      final cases = listOf(withdrawals['after']);
      expect(cases.length, greaterThanOrEqualTo(6));
      final now = withdrawals['now'] as int;
      final taken = check(keys: three, now: now, withdrawn: [withdrawals['example']]);
      expect(taken.state, isNotNull);
      for (final c in cases) {
        final name = c['name'] as String;
        final answer = check(
          keys: three,
          now: (c['now'] ?? now) as int,
          state: taken.state,
          messages: [c['entry']],
          previewId: c['preview_id'] as String?,
        );
        final result = c['result'] as Map<String, Object?>;
        if (result['ok'] == true) {
          expect(answer.refused, isEmpty, reason: name);
          expect(answer.accepted.single.keyId, result['key_id'], reason: name);
        } else {
          expect(answer.accepted, isEmpty, reason: name);
          expect(answer.refused.single.detail, result['failure'], reason: name);
        }
      }
    });
  });

  test('verification.json, then manifests.json: one phone takes them in order, closed and opened again between them', () {
    final manifests = [...listOf(vectors('verification')['manifests']), ...listOf(vectors('manifests')['manifests'])];
    expect(manifests.length, greaterThanOrEqualTo(17));
    String? stored;
    String? held;
    for (final m in manifests) {
      final name = m['name'] as String;
      final manifest = m['manifest'] as Map<String, Object?>;
      final answer = check(
        keys: three,
        now: m['now'] as int,
        state: stored,
        held: held,
        revocations: manifest['revocations'],
        withdrawn: manifest['withdrawals'],
        signedSettings: manifest['signed_settings'],
        messages: manifest['messages'],
      );
      stored = answer.state ?? stored;
      held = answer.held ?? held;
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
      final after = m['state_after'] as Map<String, Object?>;
      expect(versionsOf(stored), after['versions'], reason: name);
      expect(
        [for (final id in after['revoked_key_ids'] as List<Object?>) SigningState.decode(stored).isRevoked(id)],
        everyElement(isTrue),
        reason: name,
      );
      expect(held == null ? null : jsonDecode(held), after['signed_settings'], reason: name);
    }
  });

  group('what the phone holds', () {
    final live = TestKey.vector('ed25519 live key 1');
    final backup = TestKey.vector('ed25519 backup key 1');
    const now = 1796083260;

    Map<String, Object?> signedSettings(int version, {int? end, List<TestKey>? signers, Object? domains}) {
      final text = canonical({
        'v': 1,
        'type': 'inapp_settings',
        'org': 'org_01JE0000000000000000000000',
        'mode': 'live',
        'version': version,
        'not_after': end ?? now + 3600,
        'settings': {
          'limits': {'per_day': 2, 'per_week': 5, 'overlays_per_session': 1},
          'quiet': {'defaults': false, 'screens': <Object?>[], 'words': <Object?>[]},
          'web_domains': domains,
        },
      });
      return {
        'signed': text,
        'signatures': [for (final key in signers ?? [live]) key.sign(text, purpose: 'inapp-settings')],
      };
    }

    test('the settings held are checked every time: a key revoked since ends them, also for a stored copy checked before', () {
      final first = check(keys: three, now: now, signedSettings: signedSettings(3));
      expect(first.settingsEnd, now + 3600);
      expect(first.floor, isTrue);
      final again = check(keys: three, now: now, state: first.state, held: first.held);
      expect(again.settingsEnd, now + 3600);
      expect(again.held, isNull, reason: 'what is held stays');
      // A revocation of the key that signed them
      final notice = canonical({
        'v': 1,
        'type': 'revocation',
        'org': 'org_01JE0000000000000000000000',
        'revoked_kid': live.keyId,
        'issued_at': now,
      });
      final revoked = check(
        keys: three,
        now: now,
        state: first.state,
        held: first.held,
        revocations: [
          {'signed': notice, 'signatures': [backup.sign(notice, purpose: 'revocation')]},
        ],
      );
      expect(revoked.settingsEnd, 0);
      expect(revoked.floor, isTrue);
      // And at every launch after it, with or without the notice. A stored manifest that is read back names the
      // key that signed each of its texts when they were checked: that shortens nothing for a revoked key
      final text = (jsonDecode(first.held!) as Map<String, Object?>)['signed'] as String;
      final known = {Bytes.hex(Sha256.of(utf8.encode(text))): live.keyId};
      for (final carried in [null, signedSettings(3)]) {
        final later = check(keys: three, now: now, state: revoked.state, held: first.held, known: known, signedSettings: carried);
        expect(later.settingsEnd, 0);
        expect(later.settingsProblem, carried == null ? isNull : 'key_revoked');
        expect(later.floor, isTrue);
        expect(later.settings, isNotNull, reason: 'their web domains still narrow');
      }
    });

    test('the settings held end by the phone\'s own date, and the floor follows at once', () {
      final unsigned = {
        'limits': {'per_day': 50, 'per_week': 200, 'overlays_per_session': 5},
        'quiet_screens': <Object?>[],
        'quiet_words': <Object?>[],
        'web_domains': ['payease.com', 'other.example'],
      };
      final read = readOf(manifestOf(unsigned, signedSettings(3, domains: ['payease.com'])), keys: three, now: now);
      final catalog = Catalog(read.json);
      MsgClock.wallMs = () => (now + 3599) * 1000 + 999;
      expect([catalog.perDay, catalog.perWeek, catalog.perSession], [2, 5, 1]);
      expect(catalog.quiet('login'), isFalse, reason: 'the signed settings turned the built-in words off');
      expect(webOf(catalog), ['payease.com']);
      MsgClock.wallMs = () => (now + 3600) * 1000;
      expect([catalog.perDay, catalog.perWeek, catalog.perSession], [1, 3, 1]);
      expect(catalog.quiet('login'), isTrue);
      expect(webOf(catalog), ['payease.com'], reason: 'the unsigned list, only where the last signed one allowed it');
    });

    test('a stored copy that can\'t be read is none: the floor stays', () {
      final first = check(keys: three, now: now, signedSettings: signedSettings(3));
      for (final damaged in ['', '{', '[]', '{"signed":1}', '{"signed":"{}","signatures":[]}']) {
        final answer = check(keys: three, now: now, state: first.state, held: damaged);
        expect(answer.settingsEnd, 0, reason: damaged);
        expect(answer.settings, isNull, reason: damaged);
        expect(answer.floor, isTrue, reason: damaged);
        expect(answer.accepted, isEmpty);
      }
    });

    test('the version of the settings is never let go, however many messages are seen', () {
      final state = SigningState()..saw(SigningState.settings, 4);
      for (var i = 0; i < SigningState.maxVersions + 10; i++) {
        state.saw('iam_$i', 1);
      }
      expect(state.entries.length, SigningState.maxVersions);
      expect(state.newest(SigningState.settings), 4);
      expect(state.newest('iam_0'), 0);
    });

    test('unsigned settings on a phone that never held signed ones: capped, and the built-in quiet words stay', () {
      MsgClock.wallMs = () => now * 1000;
      final read = readOf(
        manifestOf({
          'limits': {'per_day': 51, 'per_week': 2, 'overlays_per_session': 6},
          'quiet_screens': ['cart'],
          'quiet_words': ['secret'],
          'web_domains': null,
        }),
        keys: three,
        now: now,
      );
      final catalog = Catalog(read.json);
      expect([catalog.perDay, catalog.perWeek, catalog.perSession], [50, 2, 5]);
      expect(catalog.quiet('cart'), isTrue);
      expect(catalog.quiet('MySecretPage'), isTrue);
      expect(catalog.quiet('PaymentPage'), isTrue, reason: 'the organisation\'s words are added, they replace nothing');
      expect(catalog.quiet('home'), isFalse);
      expect(webOf(catalog), isNull);
    });

    test('what a manifest itself says of signed settings counts for nothing', () {
      MsgClock.wallMs = () => now * 1000;
      // A manifest that writes what only the phone's own check may write
      final forged = manifestOf({
        'limits': {'per_day': 9, 'per_week': 9, 'overlays_per_session': 1},
        'quiet_screens': <Object?>[],
        'quiet_words': <Object?>[],
        'web_domains': ['payease.com'],
      }, {
        'settings': {
          'limits': {'per_day': 50},
          'quiet': {'words': <Object?>[]},
          'action_policy': {'allowed_web_domains': null},
        },
        'until': now + 3600,
      });
      final read = readOf(forged, keys: three, now: now);
      expect(read.settingsProblem, 'malformed');
      expect(read.json['signed_settings'], isNull);
      final catalog = Catalog(read.json);
      expect(catalog.perDay, 9);
      expect(catalog.quiet('login'), isTrue);
      expect(webOf(catalog), ['payease.com']);
      // An action policy that isn't what it should be allows no web page; none at all leaves the phone's own checks
      for (final (policy, web) in [('everything', <Object?>[]), ({'allowed_web_domains': 'all'}, <Object?>[]), (null, null)]) {
        final odd = readOf({
          'schema_version': 1,
          'active': true,
          'settings': {'action_policy': policy},
          'messages': <Object?>[],
        }, keys: three, now: now);
        expect(webOf(Catalog(odd.json)), web, reason: '$policy');
      }
    });
  });
}
