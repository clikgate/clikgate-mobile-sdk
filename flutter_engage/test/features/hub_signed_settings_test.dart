import 'dart:convert';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/features/contracts.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hub_kit.dart';

/// The organisation's signed settings and its withdrawal notices, from the network to the screen and the disk.
void main() {
  const page = [ClikgatePlace('home_top'), Text('the app')];
  const org = 'org_01JE0000000000000000000000';

  int nowSeconds() => MsgClock.wallMs() ~/ 1000;

  Future<HubKit> shown(WidgetTester tester, {required HubKit again, bool online = true}) async {
    again.server.online = online;
    await again.launch();
    await tester.pumpWidget(again.app(page));
    await again.settle(const Duration(seconds: 2));
    return again;
  }

  Catalog catalog(HubKit kit) => kit.features.manifest.catalog!;
  Object? webOf(Catalog held) => (held.settings['action_policy'] as Map<Object?, Object?>?)?['allowed_web_domains'];

  /// Settings signed by [signer] (the live key) as the organisation's signing service does it: two a day, five a
  /// week, one pop-up in a session, the built-in quiet words off, `checkout` quiet.
  Map<String, Object?> signedSettings(HubKit kit, int version, {required int end, TestKey? signer, String purpose = 'inapp-settings'}) {
    final text = canonical({
      'v': 1,
      'type': 'inapp_settings',
      'org': org,
      'mode': 'live',
      'version': version,
      'not_after': end,
      'settings': {
        'limits': {'per_day': 2, 'per_week': 5, 'overlays_per_session': 1},
        'quiet': {'defaults': false, 'screens': ['checkout'], 'words': <Object?>[]},
        'web_domains': ['payease.com'],
      },
    });
    return {'signed': text, 'signatures': [(signer ?? kit.server.live).sign(text, purpose: purpose)]};
  }

  /// A withdrawal notice for message [n] up to [through], signed by [signer] (the live key).
  Map<String, Object?> withdrawal(HubKit kit, int n, int through, {TestKey? signer, String purpose = 'withdrawal'}) {
    final text = canonical({
      'v': 1,
      'type': 'withdrawal',
      'org': org,
      'mode': 'live',
      'message_id': messageId(n),
      'through_version': through,
      'issued_at': nowSeconds(),
    });
    return {'signed': text, 'signatures': [(signer ?? kit.server.live).sign(text, purpose: purpose)]};
  }

  String? heldFile(HubKit kit) {
    final paths = kit.files.files.keys.where((path) => path.endsWith('/settings-live.json')).toList();
    expect(paths.length, lessThanOrEqualTo(1));
    return paths.isEmpty ? null : utf8.decode(kit.files.files[paths.single]!);
  }

  group('signed settings', () {
    testWidgets('without any: the unsigned ones, capped, and the built-in quiet words always on', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.manifest['settings'] = {
        'limits': {'per_day': 80, 'per_week': 500, 'overlays_per_session': 10},
        'quiet': {'screens': ['cart'], 'words': ['secret']},
      };
      await shown(tester, again: kit);
      final held = catalog(kit);
      expect([held.perDay, held.perWeek, held.perSession], [50, 200, 5]);
      expect(held.quiet('cart'), isTrue);
      expect(held.quiet('MySecretPage'), isTrue);
      expect(held.quiet('LoginPage'), isTrue, reason: 'unsigned words are added to the built-in ones');
      expect(heldFile(kit), isNull);
      await kit.end();
    });

    testWidgets('are used whole, kept beside the signing state, and still in force at the next launch offline', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await kit.launch();
      final carried = signedSettings(kit, 3, end: nowSeconds() + 3600);
      kit.server.manifest['signed_settings'] = carried;
      kit.server.manifest['settings'] = {
        'limits': {'per_day': 50, 'per_week': 200, 'overlays_per_session': 5},
        'quiet': {'screens': ['home'], 'words': ['promo']},
        'action_policy': {'allowed_web_domains': ['payease.com', 'other.example']},
      };
      kit.server.revise();
      await tester.pumpWidget(kit.app(page));
      await kit.refresh();
      await kit.settle(const Duration(seconds: 2));
      void inForce() {
        final held = catalog(kit);
        expect([held.perDay, held.perWeek, held.perSession], [2, 5, 1]);
        expect(held.quiet('checkout'), isTrue);
        expect(held.quiet('home'), isFalse, reason: 'nothing unsigned is added to signed settings');
        expect(held.quiet('the promo page'), isFalse);
        expect(held.quiet('LoginPage'), isFalse, reason: 'the signed settings turned the built-in words off');
        expect(webOf(held), ['payease.com']);
      }

      inForce();
      expect(jsonDecode(heldFile(kit)!), carried);
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.end();
      await shown(tester, again: kit, online: false);
      inForce();
      await kit.end();
      // "Clear cache" leaves them, and a manifest that brings none later doesn't bring the unsigned ones back
      kit.server.manifest.remove('signed_settings');
      kit.server.revise();
      await shown(tester, again: kit);
      ClikgateMessages.clearCache();
      await kit.settle(const Duration(seconds: 2));
      inForce();
      expect(jsonDecode(heldFile(kit)!), carried);
      await kit.end();
    });

    testWidgets('older ones, ones for another purpose and a stranger\'s change nothing', (tester) async {
      final kit = HubKit.make(tester);
      await kit.launch();
      final end = nowSeconds() + 3600;
      final carried = signedSettings(kit, 3, end: end);
      kit.server.manifest['signed_settings'] = carried;
      kit.server.revise();
      await tester.pumpWidget(kit.app(page));
      await kit.refresh();
      expect(jsonDecode(heldFile(kit)!), carried);
      for (final other in [
        signedSettings(kit, 2, end: end + 60),
        signedSettings(kit, 4, end: end + 60, purpose: 'inapp-message'),
        signedSettings(kit, 4, end: end + 60, signer: kit.server.stranger),
        signedSettings(kit, 4, end: end + 60, signer: kit.server.test),
      ]) {
        kit.server.manifest['signed_settings'] = other;
        kit.server.revise();
        await kit.refresh();
        expect(jsonDecode(heldFile(kit)!), carried);
        expect(catalog(kit).perDay, 2);
      }
      // A newer version takes their place
      final newer = signedSettings(kit, 4, end: end + 60);
      kit.server.manifest['signed_settings'] = newer;
      kit.server.revise();
      await kit.refresh();
      expect(jsonDecode(heldFile(kit)!), newer);
      await kit.end();
    });

    testWidgets('once they end the lowest limits and the built-in quiet words count, whatever the manifest says',
        (tester) async {
      final kit = HubKit.make(tester);
      await kit.launch();
      kit.server.manifest['signed_settings'] = signedSettings(kit, 3, end: nowSeconds() + 600);
      kit.server.manifest['settings'] = {
        'limits': {'per_day': 50, 'per_week': 200, 'overlays_per_session': 5},
        'action_policy': {'allowed_web_domains': ['payease.com', 'other.example']},
      };
      kit.server.revise();
      await tester.pumpWidget(kit.app(page));
      await kit.refresh();
      expect(catalog(kit).perDay, 2);
      await kit.settle(const Duration(minutes: 11));
      void floor() {
        final held = catalog(kit);
        expect([held.perDay, held.perWeek, held.perSession], [1, 3, 1]);
        expect(held.quiet('LoginPage'), isTrue);
        expect(webOf(held), ['payease.com'], reason: 'the unsigned list only narrows the last signed one');
      }

      floor();
      // The same at the next launch, also when the manifest then brings no signed settings at all
      await kit.end();
      kit.server.manifest.remove('signed_settings');
      kit.server.revise();
      await shown(tester, again: kit);
      floor();
      await kit.end();
    });

    testWidgets('a revocation of the key that signed them ends them at once, and at every launch after it', (tester) async {
      final kit = HubKit.make(tester);
      await kit.launch();
      kit.server.manifest['signed_settings'] = signedSettings(kit, 3, end: nowSeconds() + 86400);
      kit.server.revise();
      await tester.pumpWidget(kit.app(page));
      await kit.refresh();
      expect(catalog(kit).perDay, 2);
      final notice = canonical({'v': 1, 'type': 'revocation', 'org': org, 'revoked_kid': kit.server.live.keyId, 'issued_at': nowSeconds()});
      kit.server.manifest['revocations'] = [
        {'signed': notice, 'signatures': [kit.server.backup.sign(notice, purpose: 'revocation')]},
      ];
      kit.server.revise();
      await kit.refresh();
      expect([catalog(kit).perDay, catalog(kit).perWeek, catalog(kit).perSession], [1, 3, 1]);
      expect(catalog(kit).quiet('LoginPage'), isTrue);
      await kit.end();
      // The stored copy was checked with that key before: it still counts for nothing
      await shown(tester, again: kit, online: false);
      expect(catalog(kit).perDay, 1);
      expect(catalog(kit).quiet('LoginPage'), isTrue);
      await kit.end();
    });
  });

  group('a withdrawal notice', () {
    testWidgets('takes a message away for good: also when the notice is left out later, offline and after "Clear cache"',
        (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, version: 2));
      await shown(tester, again: kit);
      expect(find.byType(MessageSurface), findsOneWidget);
      kit.server.manifest['withdrawals'] = [withdrawal(kit, 1, 2)];
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 8));
      expect(find.byType(MessageSurface), findsNothing);
      expect(kit.server.eventsOf('inapp_render_skipped', ['reason', 'detail']), contains('${messageId(1)} signature_invalid older_version'));
      // The notice is no longer sent, and the message is listed again
      kit.server.manifest.remove('withdrawals');
      kit.server.revise();
      await kit.refresh();
      expect(find.byType(MessageSurface), findsNothing);
      ClikgateMessages.clearCache();
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
      await shown(tester, again: kit, online: false);
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
      // Published again, as a version signed after the withdrawal: it is shown like any other
      kit.server.messages.clear();
      kit.server.publish(messageDoc(1, version: 3));
      await shown(tester, again: kit);
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.end();
    });

    testWidgets('counts only when the organisation signed it for this purpose', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, version: 2));
      await kit.launch();
      kit.server.manifest['withdrawals'] = [
        withdrawal(kit, 1, 2, signer: kit.server.stranger),
        withdrawal(kit, 1, 2, signer: kit.server.test),
        withdrawal(kit, 1, 2, purpose: 'inapp-message'),
        withdrawal(kit, 1, 2, purpose: 'revocation'),
        {'signed': 'not a notice', 'signatures': <Object?>[]},
        'nothing',
        // One for an older version takes nothing away from the one that is shown
        withdrawal(kit, 1, 1),
      ];
      kit.server.revise();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.end();
    });
  });
}
