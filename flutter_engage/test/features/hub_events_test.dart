import 'dart:convert';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hub_kit.dart';

/// The test's clock starts at 2015-01-01 00:00 UTC: this, in seconds.
const int t0 = 1420070400;

const List<Widget> page = [ClikgatePlace('home_top'), Text('the app')];

const String linkId = 'lnk_01JE0000000000000000000ABC';

List<Map<String, Object?>> eventsOf(HubKit kit, String type) => [
      for (final event in kit.server.events)
        if (event['type'] == type) event,
    ];

Future<HubKit> launched(WidgetTester tester, void Function(HubKit kit) publish,
    {List<Widget> children = page, void Function(HubKit kit)? before}) async {
  final kit = HubKit.make(tester);
  publish(kit);
  await kit.launch();
  before?.call(kit);
  await tester.pumpWidget(kit.app(children));
  await kit.settle(const Duration(seconds: 2));
  return kit;
}

/// A card with a heading and one button for each of [actions], labelled by its key.
Map<String, Object?> buttons(int n, Map<String, Map<String, Object?>> actions, {Map<String, Object?> more = const {}}) =>
    messageDoc(
      n,
      layout: cardLayout(children: [
        {'id': 'title', 'type': 'heading', 'text': 't_title'},
        for (final MapEntry(:key, :value) in actions.entries)
          {'id': key, 'type': 'button', 'text': 't_$key', 'action': value},
      ]),
      translations: {
        'en': {'t_title': 'Title $n', for (final key in actions.keys) 't_$key': 'Button $key'},
      },
      more: more,
    );

/// Another page of the app: a new page, not the one before drawn again.
Future<void> showPage(HubKit kit, List<Widget> children) =>
    kit.tester.pumpWidget(KeyedSubtree(key: UniqueKey(), child: kit.app(children)));

Future<void> leave(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
}

Future<void> comeBack(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
}

void main() {
  group('views', () {
    testWidgets('inapp_view: once a showing, with the time and share it was seen, its place and language', (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(messageDoc(1)));
      await kit.settle(const Duration(seconds: 70));
      // Drawn again (a new manifest, the page rebuilt): the same showing
      kit.server.revise();
      await kit.refresh();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 10));
      final views = eventsOf(kit, 'inapp_view');
      expect(views, hasLength(1));
      final view = views.single;
      expect(view['message_id'], messageId(1));
      expect(view['version'], 1);
      expect(view['place_key'], 'home_top');
      expect(view['language'], 'en');
      expect(view['used_fallback'] ?? false, isFalse);
      expect(view['preview'], isFalse);
      expect(view['visible_ms'], allOf(greaterThanOrEqualTo(1000), lessThanOrEqualTo(60000)));
      expect(view['visible_percent'], allOf(greaterThanOrEqualTo(50), lessThanOrEqualTo(100)));
      expect(DateTime.tryParse(view['occurred_at']! as String), isNotNull);
      expect(view['event_id'], matches(RegExp(r'^[A-Za-z0-9_-]{8,64}$')));
      await kit.end();
    });

    testWidgets('inapp_view: the language shown and used_fallback when the app\'s language had no words', (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(messageDoc(1)),
          before: (kit) => ClikgateMessages.setLanguage(const Locale('fr')));
      await kit.settle(const Duration(seconds: 5));
      final view = eventsOf(kit, 'inapp_view').single;
      expect(view['language'], 'en');
      expect(view['used_fallback'], isTrue);
      await kit.end();
    });

    testWidgets('inapp_view: a pop-up\'s view has no place', (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(messageDoc(1, format: 'dialog')),
          children: const [Text('the app')]);
      await kit.settle(const Duration(seconds: 5));
      final view = eventsOf(kit, 'inapp_view').single;
      expect(view.containsKey('place_key'), isFalse);
      expect(view['visible_ms'], allOf(greaterThanOrEqualTo(1000), lessThanOrEqualTo(60000)));
      await kit.end();
    });

    testWidgets('inapp_slide_view: once for each slide of a carousel that was seen', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(messageDoc(1, format: 'inline_carousel', layout: carouselLayout(3), translations: {'en': carouselTexts(3)}));
      });
      for (var i = 0; i < 30; i++) {
        await kit.settle(const Duration(seconds: 2));
      }
      await kit.settle(const Duration(seconds: 5));
      final slides = [for (final event in eventsOf(kit, 'inapp_slide_view')) event['slide_id']];
      expect(slides.toSet(), {'s0', 's1', 's2'});
      expect(slides, hasLength(3), reason: 'each slide once in the showing');
      for (final event in eventsOf(kit, 'inapp_slide_view')) {
        expect(event['visible_ms'], allOf(greaterThanOrEqualTo(1000), lessThanOrEqualTo(60000)));
        expect(event['message_id'], messageId(1));
      }
      expect(eventsOf(kit, 'inapp_view'), hasLength(1));
      await kit.end();
    });
  });

  group('taps', () {
    testWidgets('inapp_tap names the button and the kind of action it carried out', (tester) async {
      final opened = <String>[];
      final ran = <String>[];
      final kit = await launched(tester, (kit) {
        kit.server.publish(buttons(1, {
          'b_custom': {'type': 'custom', 'key': 'noop'},
          'b_deep': {'type': 'deep_link', 'path': '/offers'},
        }));
        kit.server.publish(
          buttons(3, {
            'b_web': {'type': 'web', 'url': 'https://example.com/page', 'open_in': 'browser'},
            'b_link': {'type': 'clikgate_link', 'link_id': linkId},
          }, more: {
            'place_key': 'p3',
            'links': {
              linkId: {'web_url': 'https://example.com/promo'},
            },
          }),
        );
        kit.server.publish(
            buttons(4, {
              'b_invite': {'type': 'referral_invite'},
              'b_message': {'type': 'message', 'message_id': messageId(2)},
            }, more: {'place_key': 'p4'}));
        kit.server.publish(buttons(2, {'b_close': {'type': 'close'}}), delivery: {'follow_on_only': true});
      }, children: const [ClikgatePlace('home_top'), ClikgatePlace('p3'), ClikgatePlace('p4')], before: (kit) {
        ClikgateMessages.registerAction('noop', (_) => ran.add('noop'));
        ClikgateMessages.onOpenPath((path, _) {
          opened.add(path);
          return true;
        });
      });
      expect(find.byType(MessageSurface), findsNWidgets(3));
      for (final key in ['b_custom', 'b_deep', 'b_web', 'b_link', 'b_invite', 'b_message']) {
        await tester.ensureVisible(find.bySemanticsLabel('Button $key'));
        await kit.settle();
        await tester.tap(find.bySemanticsLabel('Button $key'));
        await kit.settle(const Duration(seconds: 4));
      }
      // The follow-on took the place of the message whose button opened it; its close button closes it
      await tester.ensureVisible(find.bySemanticsLabel('Button b_close'));
      await kit.settle();
      await tester.tap(find.bySemanticsLabel('Button b_close'));
      await kit.settle(const Duration(seconds: 6));
      expect(ran, ['noop']);
      expect(opened, ['/offers']);
      expect(kit.core.invited, hasLength(1));
      expect(kit.host.opened, hasLength(2));
      expect(kit.server.eventsOf('inapp_tap', ['button_id', 'action_type', 'link_id', 'place_key']), [
        '${messageId(1)} b_custom custom null home_top',
        '${messageId(1)} b_deep deep_link null home_top',
        '${messageId(3)} b_web web null p3',
        '${messageId(3)} b_link clikgate_link $linkId p3',
        '${messageId(4)} b_invite referral_invite null p4',
        '${messageId(4)} b_message message null p4',
        '${messageId(2)} b_close close null p4',
      ]);
      await kit.end();
    });
  });

  group('dismissals', () {
    Future<HubKit> popUp(WidgetTester tester, String format) => launched(
          tester,
          (kit) => kit.server.publish(messageDoc(1, format: format)),
          children: const [Text('the app')],
        );

    for (final (how, format) in [('close', 'dialog'), ('outside', 'dialog'), ('swipe', 'bottom_sheet'), ('back', 'full_screen')]) {
      testWidgets('inapp_dismiss for "$how", with its reason', (tester) async {
        final kit = await popUp(tester, format);
        expect(kit.runtime.overlay.up?.session.ref.messageId, messageId(1));
        switch (how) {
          case 'close':
            await tester.tap(find.bySemanticsLabel('Close'));
          case 'outside':
            await tester.tapAt(const Offset(10, 10));
          case 'swipe':
            await tester.drag(find.byType(MessageSurface), const Offset(0, 300), warnIfMissed: false);
          case 'back':
            await tester.binding.handlePopRoute();
        }
        await kit.settle(const Duration(seconds: 4));
        expect(kit.runtime.overlay.up, isNull);
        expect(kit.server.eventsOf('inapp_dismiss'), [messageId(1)]);
        expect(kit.server.eventsOf('inapp_dismiss', ['reason']), ['${messageId(1)} $how']);
        await kit.end();
      });
    }

    testWidgets('no inapp_dismiss when a message comes down for any other reason', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(messageDoc(1, format: 'dialog', notAfter: t0 + 20));
        kit.server.publish(messageDoc(2));
        kit.server.publish(messageDoc(3, place: 'two', notAfter: t0 + 20));
        kit.server.publish(messageDoc(4, place: 'three'));
      }, children: const [ClikgatePlace('home_top'), ClikgatePlace('two'), ClikgatePlace('three')]);
      expect(kit.runtime.overlay.up?.session.ref.messageId, messageId(1));
      expect(find.byType(MessageSurface), findsNWidgets(4));
      // The signed end of a pop-up and of a message in a place
      await kit.settle(const Duration(seconds: 25));
      expect(kit.runtime.overlay.up, isNull);
      // The message left the manifest
      kit.server.messages.removeWhere((entry) => entry['id'] == messageId(2));
      kit.server.revise();
      await kit.refresh();
      expect(find.byType(MessageSurface), findsOneWidget);
      // The page left the screen
      await showPage(kit, const [Text('another page')]);
      await kit.settle(const Duration(seconds: 2));
      // Switched off in the app's code
      await showPage(kit, const [ClikgatePlace('three')]);
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsOneWidget);
      ClikgateMessages.setEnabled(false);
      await kit.settle(const Duration(seconds: 6));
      expect(find.byType(MessageSurface), findsNothing);
      ClikgateMessages.setEnabled(true);
      await kit.settle(const Duration(seconds: 6));
      expect(kit.server.eventsOf('inapp_dismiss'), isEmpty);
      await kit.end();
    });
  });

  group('skipped', () {
    testWidgets('inapp_render_skipped with its reason code, and for a signature the check that failed', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(messageDoc(1), signers: [kit.server.stranger]);
        kit.server.publish(buttons(2, {
          'b_x': {'type': 'teleport'},
        }));
        kit.server.publish(buttons(3, {
          'b_x': {'type': 'custom', 'key': 'not_registered'},
        }));
      });
      await kit.settle(const Duration(seconds: 6));
      expect(kit.server.eventsOf('inapp_render_skipped', ['reason', 'detail']), containsAll(<String>[
        '${messageId(1)} signature_invalid unknown_key',
        '${messageId(2)} unknown_action null',
        // A custom action the app didn't register
        '${messageId(3)} action_unavailable null',
      ]));
      for (final event in eventsOf(kit, 'inapp_render_skipped')) {
        if (event['reason'] != 'signature_invalid') expect(event.containsKey('detail'), isFalse);
      }
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });
  });

  group('on their way', () {
    testWidgets('events wait on the phone while it is offline, survive a relaunch, and go out each once', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      kit.server.publish(messageDoc(2, place: 'two'));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      kit.server.online = false;
      await kit.settle(const Duration(seconds: 5));
      // Seen while offline
      await showPage(kit, const [ClikgatePlace('two')]);
      await kit.settle(const Duration(minutes: 3));
      expect(kit.features.events.waiting.map((event) => event['message_id']), contains(messageId(2)));
      await kit.end();
      expect(utf8.decode(kit.files.files.entries.singleWhere((file) => file.key.endsWith('/events.json')).value),
          contains(messageId(2)));

      // The next launch, still offline: they are still waiting
      await kit.launch();
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      await kit.settle(const Duration(seconds: 30));
      expect(kit.features.events.waiting.map((event) => event['message_id']), contains(messageId(2)));
      // Back online: they go out
      final offline = kit.server.transport.sent.length;
      kit.server.online = true;
      await kit.settle(const Duration(minutes: 6));
      expect(kit.features.events.waiting, isEmpty);
      // What the server took: what was sent once it was back (nothing sent before got an answer)
      final taken = [
        for (final request in kit.server.transport.sent.skip(offline))
          if (request.address.path.endsWith('/events'))
            for (final event in Server.bodyOf(request)['events']! as List<Object?>) event! as Map<Object?, Object?>,
      ];
      final ids = [for (final event in taken) event['event_id']];
      expect(ids.toSet(), hasLength(ids.length), reason: 'each once');
      expect([
        for (final event in taken)
          if (event['type'] == 'inapp_view') event['message_id'],
      ], unorderedEquals(<String>[messageId(1), messageId(2)]));
      await kit.end();
    });

    testWidgets('a preview\'s events say they are a preview\'s', (tester) async {
      final kit = await launched(tester, (kit) {}, children: const [Text('the app')]);
      expect(await ClikgateMessages.pair('K7P2QX'), isTrue);
      await kit.settle();
      final device = kit.runtime.gate.previewId!;
      // A pop-up preview, signed for this phone
      final doc = buttons(1, {
        'b_noop': {'type': 'custom', 'key': 'noop'},
      }, more: {'format': 'dialog', 'place_key': null});
      doc['preview'] = {'device': device};
      doc['not_after'] = t0 + 3600;
      kit.server.publish(doc, delivery: {'preview': true, 'fingerprint': 'a' * 64});
      kit.server.manifest['show_now'] = {'message_id': messageId(1), 'mode': 'preview'};
      ClikgateMessages.registerAction('noop', (_) {});
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 3));
      expect(kit.runtime.overlay.up?.session.ref.messageId, messageId(1));
      await tester.tap(find.bySemanticsLabel('Button b_noop'));
      await kit.settle(const Duration(seconds: 6));
      final mine = [
        for (final event in kit.server.events)
          if (event['message_id'] == messageId(1)) event,
      ];
      expect(mine.map((event) => event['type']), contains('inapp_tap'));
      for (final event in mine) {
        expect(event['preview'], isTrue, reason: '${event['type']}');
      }
      await kit.end();
    });
  });

  group('nothing of the message or the person', () {
    testWidgets('no event, report or call carries a word, a value, an address or anything about the person',
        (tester) async {
      const secrets = [
        'Kaabo ore wa', 'Adaeze', 'Harmattan Sale', 'example.com', '/offers/summer', 'Button b_web', 'Button b_deep',
        'Ajoke Bello', '+2348012345678', 'ajoke@example.org',
      ];
      final kit = await launched(tester, (kit) {
        kit.server.manifest['values'] = {
          'first_name_of_referrer': 'Adaeze',
          'campaign_name': 'Harmattan Sale',
          'partner_display_name': 'Ajoke Bello',
          'phone': '+2348012345678',
          'email': 'ajoke@example.org',
        };
        kit.server.publish(messageDoc(
          1,
          layout: cardLayout(children: [
            {'id': 'title', 'type': 'heading', 'text': 't_title'},
            {'id': 'body', 'type': 'text', 'text': 't_body'},
            {'id': 'b_web', 'type': 'button', 'text': 't_web', 'action': {'type': 'web', 'url': 'https://example.com/page?c={campaign_name}'}},
            {'id': 'b_deep', 'type': 'button', 'text': 't_deep', 'action': {'type': 'deep_link', 'path': '/offers/summer'}},
          ]),
          translations: {
            'en': {
              't_title': 'Kaabo ore wa',
              't_body': '{first_name_of_referrer} invited you to {campaign_name}',
              't_web': 'Button b_web',
              't_deep': 'Button b_deep',
            },
          },
        ));
        kit.server.publish(messageDoc(2, format: 'dialog', translations: {
          'en': {...cardTexts, 't_title': 'Kaabo ore wa'},
        }));
        // One whose words are refused, and one signed by a stranger: reported, with nothing of them
        kit.server.publish(messageDoc(3, place: 'x', translations: {
          'en': {...cardTexts, 't_title': 'Kaabo ore wa'},
        }), signers: [kit.server.stranger]);
      }, before: (kit) => ClikgateMessages.onOpenPath((path, data) => true));
      await tester.tap(find.bySemanticsLabel('Close'));
      await kit.settle(const Duration(seconds: 3));
      // The words and values were shown on the phone
      expect(spoken(tester).join(' '), allOf(contains('Kaabo ore wa'), contains('Adaeze'), contains('Harmattan Sale')));
      await tester.tap(find.bySemanticsLabel('Button b_web'));
      await kit.settle(const Duration(seconds: 4));
      await tester.tap(find.bySemanticsLabel('Button b_deep'));
      await kit.settle(const Duration(seconds: 4));
      ClikgateMessages.isDebugLogEnabled = true;
      await leave(tester);
      await kit.settle(const Duration(seconds: 3));
      await comeBack(tester);
      await kit.settle(const Duration(seconds: 70));
      expect(kit.server.events, isNotEmpty);
      expect(kit.server.calls('report'), isNotEmpty);
      for (final request in kit.server.transport.sent) {
        final body = utf8.decode(request.body ?? const [], allowMalformed: true);
        final address = request.address.toString();
        final headers = request.headers.values.join('\n');
        for (final secret in secrets) {
          expect(body, isNot(contains(secret)), reason: '${request.address.path} body');
          expect(address, isNot(contains(secret)), reason: '${request.address.path} address');
          expect(headers, isNot(contains(secret)), reason: '${request.address.path} headers');
        }
      }
      for (final line in kit.log) {
        for (final secret in secrets) {
          expect(line, isNot(contains(secret)), reason: 'the log');
        }
      }
      await kit.end();
    });
  });
}
