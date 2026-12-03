import 'dart:io';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/gate/gate.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hub_kit.dart';

/// The whole add-on, from the manifest to the screen and back to Clikgate: the parts on the core, wired.
void main() {
  const page = [ClikgatePlace('home_top'), Text('the app')];

  group('a message in a place', () {
    testWidgets('signed by the organisation is fetched, checked, shown, and its view reported once', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(spoken(tester), containsAll(<String>['Welcome', 'A short line of text.', 'Got it']));
      final asked = kit.server.calls('manifest').single;
      // The app said no language of its own: the phone's
      expect(asked.headers['Clikgate-App-Language'], 'en-US');
      expect(asked.headers['Clikgate-Engage-Version'], '3.0.0');
      expect(asked.headers.containsKey('If-None-Match'), isFalse);
      // The view goes out a moment later, with what it was shown in
      await kit.settle(const Duration(seconds: 4));
      expect(kit.server.eventsOf('inapp_view', ['place_key', 'language', 'preview']), ['${messageId(1)} home_top en false']);
      // Seen for longer, and drawn again: still one view
      await kit.settle(const Duration(seconds: 10));
      expect(kit.server.eventsOf('inapp_view'), hasLength(1));
      expectNothingEscaped(tester);
      await kit.end();
    });

    testWidgets('signed by anybody else is never shown, and the failed check is reported', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1), signers: [kit.server.stranger]);
      kit.server.publish(messageDoc(2, place: 'elsewhere'));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 8));
      expect(find.byType(MessageSurface), findsNothing);
      expect(tester.getSize(find.byType(ClikgatePlace, skipOffstage: false)).height, 0);
      expect(kit.server.eventsOf('inapp_render_skipped', ['reason', 'detail']), ['${messageId(1)} signature_invalid unknown_key']);
      await kit.end();
    });

    testWidgets('changed in the manifest after it was signed is refused, whatever the manifest says of it', (tester) async {
      final kit = HubKit.make(tester);
      final listed = kit.server.publish(messageDoc(1));
      listed['signed'] = (listed['signed'] as String).replaceFirst('Welcome', 'Send money to 0123456789');
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 8));
      expect(find.byType(MessageSurface), findsNothing);
      expect(kit.server.eventsOf('inapp_render_skipped', ['reason', 'detail']), ['${messageId(1)} signature_invalid bad_signature']);
      await kit.end();
    });

    testWidgets('is read back from the phone at the next launch, and not without the signing state', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.end();

      // The next launch, offline: what was stored is checked again and shown
      kit.server.online = false;
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.end();

      // The signing state is gone (this phone no longer knows which keys were revoked): nothing stored is used
      kit.files.files.removeWhere((path, _) => path.contains('signing-'));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsNothing);
      expect(kit.files.files.keys.where((path) => path.contains('manifest.')), isEmpty);
      await kit.end();

      // Online again, with nothing new on the server since: asked whole, shown again
      kit.server.online = true;
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.end();
    });
  });

  group('a pop-up message', () {
    testWidgets('comes up when the app opens, once a session, and its dismissal is reported', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, format: 'dialog'));
      await kit.launch();
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      await kit.settle(const Duration(seconds: 2));
      expect(kit.runtime.overlay.up?.session.ref.messageId, messageId(1));
      kit.runtime.overlay.dismiss('close');
      await kit.settle(const Duration(seconds: 6));
      expect(kit.runtime.overlay.up, isNull);
      expect(kit.server.eventsOf('inapp_view'), [messageId(1)]);
      expect(kit.server.eventsOf('inapp_dismiss'), [messageId(1)]);
      // Nothing brings it up again in this session
      await kit.refresh();
      await kit.settle(const Duration(seconds: 3));
      expect(kit.runtime.overlay.up, isNull);
      await kit.end();
    });
  });

  group('pairing by the dashboard\'s link', () {
    Future<HubKit> opened(WidgetTester tester, Map<String, String> link, {HubKit? again}) async {
      final kit = again ?? HubKit.make(tester);
      kit.core.link = link;
      // Nothing is published: the add-on sleeps
      await kit.launch(published: false);
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      await kit.settle(const Duration(seconds: 1));
      return kit;
    }

    testWidgets('asks first; "Pair" sends the click with a preview ID made on the phone, and the phone wakes', (tester) async {
      final kit = await opened(tester, {'cg_click_id': pairClick, 'cg_link_id': pairLink});
      expect(kit.runtime.gate.isActive, isFalse);
      final question = kit.runtime.overlay.asked.value;
      expect(question, isNotNull);
      expect(question!.title, 'Pair this phone to preview drafts?');
      expect(kit.server.besidesWakeCheck, isEmpty, reason: 'a link alone pairs nothing');
      kit.runtime.overlay.answer(true);
      await kit.settle(const Duration(seconds: 1));
      final sent = Server.bodyOf(kit.server.calls('pair-by-click').single);
      expect(sent['click_id'], pairClick);
      expect(sent['link_id'], pairLink);
      expect(sent['preview_id'], matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(sent['device_model'], 'Test Phone 1');
      expect(kit.runtime.gate.isPaired, isTrue);
      expect(kit.runtime.gate.previewId, sent['preview_id']);
      // Awake for previews, though nothing is published
      expect(kit.runtime.gate.isActive, isTrue);
      expect(kit.server.calls('manifest'), isNotEmpty);
      // The same click is never asked about again, in this launch or the next
      await kit.settle(const Duration(seconds: 30));
      expect(kit.runtime.overlay.asked.value, isNull);
      expect(kit.server.calls('pair-by-click'), hasLength(1));
      await kit.end();
      await opened(tester, {'cg_click_id': pairClick, 'cg_link_id': pairLink}, again: kit);
      await kit.settle(const Duration(seconds: 30));
      expect(kit.runtime.overlay.asked.value, isNull);
      expect(kit.server.calls('pair-by-click'), hasLength(1));
      await kit.end();
    });

    testWidgets('"Not now" sends nothing and is remembered across launches', (tester) async {
      final kit = await opened(tester, {'cg_click_id': pairClick, 'cg_link_id': pairLink});
      kit.runtime.overlay.answer(false);
      await kit.settle(const Duration(seconds: 30));
      expect(kit.server.besidesWakeCheck, isEmpty);
      expect(kit.runtime.gate.isPaired, isFalse);
      expect(kit.runtime.overlay.asked.value, isNull);
      await kit.end();
      await opened(tester, {'cg_click_id': pairClick, 'cg_link_id': pairLink}, again: kit);
      await kit.settle(const Duration(seconds: 30));
      expect(kit.runtime.overlay.asked.value, isNull);
      // One small check for each launch, and nothing else
      expect(kit.server.calls('version'), hasLength(2));
      expect(kit.server.transport.sent, hasLength(2));
      await kit.end();
    });

    testWidgets('a click Clikgate gave no answer about is asked about again at the next start', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.routes['pair-by-click'] = (_) => Server.json({'error': 'busy'}, 503);
      await opened(tester, {'cg_click_id': pairClick, 'cg_link_id': pairLink}, again: kit);
      kit.runtime.overlay.answer(true);
      await kit.settle(const Duration(seconds: 30));
      expect(kit.server.calls('pair-by-click'), hasLength(1));
      expect(kit.runtime.gate.isPaired, isFalse);
      expect(kit.runtime.overlay.asked.value, isNull, reason: 'not twice in one launch');
      await kit.end();
      await opened(tester, {'cg_click_id': pairClick, 'cg_link_id': pairLink}, again: kit);
      expect(kit.runtime.overlay.asked.value, isNotNull);
      // Refused this time (the code's ten minutes are over): remembered
      kit.server.routes['pair-by-click'] = (_) => Server.json({'error': 'not_found'}, 404);
      kit.runtime.overlay.answer(true);
      await kit.settle(const Duration(seconds: 1));
      expect(kit.runtime.gate.isPaired, isFalse);
      await kit.end();
      await opened(tester, {'cg_click_id': pairClick, 'cg_link_id': pairLink}, again: kit);
      await kit.settle(const Duration(seconds: 30));
      expect(kit.runtime.overlay.asked.value, isNull);
      await kit.end();
    });

    for (final (what, link) in [
      ('any other link', {'cg_click_id': 'clk_01JE0000000000000000000ABC', 'cg_link_id': 'lnk_01JE0000000000000000000ABC'}),
      ('a pairing link ID with an ordinary click', {'cg_click_id': 'clk_01JE0000000000000000000ABC', 'cg_link_id': pairLink}),
      ('a pairing click under an ordinary link ID', {'cg_click_id': pairClick, 'cg_link_id': 'lnk_01JE0000000000000000000ABC'}),
      ('no link at all', <String, String>{}),
    ]) {
      testWidgets('$what asks nothing, sends nothing and writes nothing', (tester) async {
        final kit = await opened(tester, link);
        await kit.settle(const Duration(seconds: 30));
        expect(kit.runtime.overlay.asked.value, isNull);
        expect(kit.server.besidesWakeCheck, isEmpty);
        expect(kit.files.writes, 0);
        expect(kit.runtime.gate.offReason, OffReason.notPublished);
        await kit.end();
      });
    }

    testWidgets('while nothing is published, each return to the front only asks the SDK five times which link opened the app',
        (tester) async {
      final kit = await opened(tester, {'cg_click_id': 'clk_01JE0000000000000000000ABC', 'cg_link_id': 'lnk_01JE0000000000000000000ABC'});
      await kit.settle(const Duration(seconds: 30));
      final reads = kit.files.reads;
      final asked = kit.core.linkAsked;
      for (var i = 0; i < 2; i++) {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await kit.settle();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await kit.settle(const Duration(seconds: 30));
      }
      expect(kit.core.linkAsked - asked, 2 * 5);
      expect(kit.server.besidesWakeCheck, isEmpty, reason: 'no network call');
      expect(kit.files.reads, reads, reason: 'no file read');
      expect(kit.files.writes, 0, reason: 'no file written');
      expect(kit.runtime.overlay.asked.value, isNull);
      // The README says so
      final readme = File('README.md').readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
      expect(readme, contains('each time the app comes to the front, asks it up to five times'));
      expect(readme, contains('Those looks are reads of what the SDK holds in memory: no network call, no file, nothing drawn.'));
      await kit.end();
    });

    testWidgets('a phone that opted out is asked nothing', (tester) async {
      final kit = HubKit.make(tester);
      kit.core.refuses = true;
      await opened(tester, {'cg_click_id': pairClick, 'cg_link_id': pairLink}, again: kit);
      await kit.settle(const Duration(seconds: 30));
      expect(kit.runtime.overlay.asked.value, isNull);
      expect(kit.server.besidesWakeCheck, isEmpty);
      await kit.end();
    });

    testWidgets('an app given no signing key is asked nothing', (tester) async {
      final kit = HubKit.make(tester);
      kit.core.link = {'cg_click_id': pairClick, 'cg_link_id': pairLink};
      await kit.launch(published: false, configure: false);
      ClikgateMessages.configure(signingKeys: const []);
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      await kit.settle(const Duration(seconds: 30));
      expect(kit.runtime.overlay.asked.value, isNull);
      expect(kit.core.linkAsked, 0);
      await kit.end();
    });
  });

  group('a referral invite button', () {
    Map<String, Object?> invite(int n, {String mode = 'live'}) => messageDoc(n,
        mode: mode,
        layout: cardLayout(children: [
          {'id': 'title', 'type': 'heading', 'text': 't_title'},
          {
            'id': 'go',
            'type': 'button',
            'text': 't_go',
            'action': <String, Object?>{'type': 'referral_invite'},
          },
        ]));

    testWidgets('is not shown in an app without the line for referrals; with the line it shows and opens the share sheet',
        (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(invite(1));
      await kit.launch(referrals: false);
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 6));
      expect(find.byType(MessageSurface), findsNothing);
      expect(kit.server.eventsOf('inapp_render_skipped', ['reason']), ['${messageId(1)} action_unavailable']);
      expect(kit.core.invited, isEmpty);
      // The app adds its one line (here with the test's stand-in for the share sheet): no new manifest is needed
      ClikgateMessages.onReferralInvite(kit.core.invite);
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Got it'));
      await kit.settle();
      expect(kit.core.invited, [null]);
      // Taken away again, the message leaves
      ClikgateMessages.onReferralInvite(null);
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });

    testWidgets('"Check my setup" names the missing line, only when a message has such a button', (tester) async {
      Future<HubKit> testBuild({required bool withButton, required bool referrals}) async {
        final kit = HubKit.make(tester);
        kit.core.sdkKey = 'cg_sdk_test_abc';
        kit.server.manifest['mode'] = 'test';
        kit.server.publish(withButton ? invite(1, mode: 'test') : messageDoc(1, mode: 'test'), signers: [kit.server.test]);
        await kit.launch(configure: false);
        if (referrals) ClikgateMessages.onReferralInvite(kit.core.invite);
        kit.runtime.attach([kit.server.test.text(), kit.server.backup.text()], later: false);
        await tester.pumpWidget(kit.app(page));
        await kit.settle(const Duration(seconds: 2));
        return kit;
      }

      var kit = await testBuild(withButton: true, referrals: false);
      var steps = {for (final step in await ClikgateMessages.checkSetup()) step.name: step.passed};
      expect(steps['referral_invite'], isFalse);
      expect(kit.log.where((line) => line.contains('ClikgateMessages.onReferralInvite(shareReferralLink)')), hasLength(1));
      await kit.settle(const Duration(seconds: 1));
      final sent = Server.bodyOf(kit.server.calls('report').last)['setup_check'] as Map<Object?, Object?>;
      expect(sent['referral_invite'], isFalse);
      await kit.end();

      kit = await testBuild(withButton: true, referrals: true);
      steps = {for (final step in await ClikgateMessages.checkSetup()) step.name: step.passed};
      expect(steps['referral_invite'], isTrue);
      expect(kit.log.where((line) => line.contains('onReferralInvite')), isEmpty);
      await kit.end();

      kit = await testBuild(withButton: false, referrals: false);
      steps = {for (final step in await ClikgateMessages.checkSetup()) step.name: step.passed};
      expect(steps.containsKey('referral_invite'), isFalse);
      expect(steps['sdk_version'], isTrue);
      await kit.end();
    });
  });

  group('pairing with a code, and unpairing', () {
    testWidgets('a code is sent with the phone\'s own preview ID; unpairing forgets it and tells Clikgate', (tester) async {
      final kit = await HubKit.start(tester, published: false);
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      expect(await kit.pairAnswering('clikgate-pair:k7p2qx'), isTrue);
      await kit.settle();
      final sent = Server.bodyOf(kit.server.calls('pair').single);
      expect(sent['code'], 'K7P2QX');
      final id = sent['preview_id'];
      expect(id, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(kit.runtime.gate.previewId, id);
      expect(kit.runtime.gate.isActive, isTrue);

      await ClikgateMessages.unpair();
      await kit.settle();
      expect(Server.bodyOf(kit.server.calls('unpair').single), {'preview_id': id});
      expect(kit.runtime.gate.isPaired, isFalse);
      expect(kit.runtime.gate.previewId, isNull);
      expect(kit.runtime.gate.isActive, isFalse, reason: 'only the pairing kept it awake');
      // A phone that isn't paired sends nothing when it is unpaired again
      await ClikgateMessages.unpair();
      await kit.settle();
      expect(kit.server.calls('unpair'), hasLength(1));
      await kit.end();
    });

    testWidgets('a code asks the person on the phone first; "Not now", or no way to ask, sends nothing', (tester) async {
      final kit = await HubKit.start(tester, published: false);
      // No host widget on the screen yet: nobody can be asked, so nothing is sent
      expect(await ClikgateMessages.pair('K7P2QX'), isFalse);
      expect(kit.server.besidesWakeCheck, isEmpty);
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      final taken = ClikgateMessages.pair('K7P2QX');
      await kit.settle();
      final question = kit.runtime.overlay.asked.value;
      expect(question, isNotNull);
      expect(question!.title, 'Pair this phone to preview drafts?');
      expect(kit.server.besidesWakeCheck, isEmpty, reason: 'nothing is sent before the answer');
      kit.runtime.overlay.answer(false);
      expect(await taken, isFalse);
      await kit.settle();
      expect(kit.server.calls('pair'), isEmpty);
      expect(kit.runtime.gate.isPaired, isFalse);
      // The question going with its screen is no "Pair" either
      final gone = ClikgateMessages.pair('K7P2QX');
      await kit.settle();
      expect(kit.runtime.overlay.asked.value, isNotNull);
      await tester.pumpWidget(const SizedBox());
      await kit.settle();
      expect(await gone, isFalse);
      expect(kit.server.calls('pair'), isEmpty);
      await kit.end();
    });

    testWidgets('with the breaker open for this launch, a code is neither asked about nor sent', (tester) async {
      // Seen on a phone: the breaker opened, the add-on slept for the rest of the launch, and a code typed in
      // afterwards was still sent and taken. The pairing could wake nothing, so no preview wait followed and the
      // dashboard's preview never came; the code, which works once, was spent
      final kit = await HubKit.start(tester);
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      await kit.settle(const Duration(seconds: 2));
      expect(kit.runtime.gate.isActive, isTrue);
      for (var i = 0; i < Safety.breakerFailures; i++) {
        Safety.onFailure(null, SkipReason.internalError, false, null);
      }
      await kit.settle();
      expect(kit.runtime.gate.offReason, OffReason.breaker);
      final before = kit.server.transport.sent.length;
      final taken = ClikgateMessages.pair('K7P2QX');
      await kit.settle();
      expect(kit.runtime.overlay.asked.value, isNull, reason: 'nobody is asked to pair a phone that can show nothing');
      expect(await taken, isFalse);
      expect(kit.server.calls('pair'), isEmpty);
      expect(kit.runtime.gate.isPaired, isFalse);
      expect(kit.runtime.gate.previewId, isNull, reason: 'no preview ID is made for it either');
      expect(kit.server.transport.sent.length, before, reason: 'no call at all');
      await kit.end();
    });

    testWidgets('a text that is no code, a refused code, and an answer naming another preview ID pair nothing', (tester) async {
      final kit = await HubKit.start(tester, published: false);
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      expect(await ClikgateMessages.pair('not a code!'), isFalse);
      expect(kit.server.besidesWakeCheck, isEmpty);
      kit.server.routes['pair'] = (_) => Server.json({'error': 'not_found'}, 404);
      expect(await kit.pairAnswering('K7P2QX'), isFalse);
      kit.server.routes['pair'] = (_) => Server.json({'paired': false, 'preview_id': 'ffffffffffffffffffffffffffffffff'});
      expect(await kit.pairAnswering('K7P2QX'), isFalse);
      expect(kit.runtime.gate.isPaired, isFalse);
      expect(kit.runtime.gate.isActive, isFalse);
      await kit.end();
    });
  });
}
