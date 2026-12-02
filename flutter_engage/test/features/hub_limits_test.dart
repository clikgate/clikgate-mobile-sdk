import 'dart:convert';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/features/features.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hub_kit.dart';

/// The test's clock starts at 2015-01-01 00:00 UTC: this, in seconds.
const int t0 = 1420070400;

const List<Widget> page = [ClikgatePlace('home_top'), Text('the app')];

/// A card with a heading `Title n` and a button `Go` that runs the app's own action `noop` (it leaves the
/// message where it is).
Map<String, Object?> card(int n,
        {String format = 'inline_card',
        String? place = 'home_top',
        Object? preview = false,
        int? notAfter,
        String mode = 'live',
        Map<String, Object?>? action}) =>
    messageDoc(
      n,
      mode: mode,
      format: format,
      place: place,
      preview: preview,
      notAfter: notAfter,
      layout: cardLayout(children: [
        {'id': 'title', 'type': 'heading', 'text': 't_title'},
        {'id': 'go', 'type': 'button', 'text': 't_go', 'action': action ?? {'type': 'custom', 'key': 'noop'}},
      ]),
      translations: {
        'en': {'t_title': 'Title $n', 't_go': 'Go $n'},
      },
    );

List<String> titles(WidgetTester tester) => [
      for (final label in spoken(tester))
        if (label.startsWith('Title ')) label,
    ];

/// A launch of the app showing [children]; the app registers its action `noop`.
Future<void> open(HubKit kit, {List<Widget> children = page, List<String>? keys}) async {
  await kit.launch(configure: keys == null);
  if (keys != null) {
    // As the kit configures the add-on, with these keys
    Features.of(kit.runtime);
    kit.runtime.attach(keys, later: false);
    await kit.tester.pump();
  }
  ClikgateMessages.registerAction('noop', (_) {});
  await kit.tester.pumpWidget(kit.app(children));
  await kit.settle(const Duration(seconds: 2));
}

/// Ends a launch and lets [away] pass before the next.
Future<void> close(HubKit kit, [Duration away = const Duration(minutes: 1)]) async {
  await kit.end();
  await kit.tester.pump(away);
}

/// What the phone has written down of each message: views and whether it was tapped.
Map<String, Object?> ledgerFile(HubKit kit) {
  final path = kit.files.files.keys.singleWhere((path) => path.endsWith('/ledger.json'));
  final json = jsonDecode(utf8.decode(kit.files.files[path]!)) as Map<String, Object?>;
  return (json['m'] as Map<String, Object?>?) ?? const {};
}

void setOrgLimits(HubKit kit, Map<String, Object?> limits) {
  kit.server.manifest['settings'] = {
    'limits': {'per_day': 50, 'per_week': 200, 'overlays_per_session': 10, ...limits},
  };
  kit.server.revise();
}

void main() {
  group('at most so many times for each person', () {
    testWidgets('max_per_person: shown in as many launches as it allows, then never again', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(card(1), delivery: {
        'limits': {'max_per_person': 2},
      });
      for (var launch = 1; launch <= 2; launch++) {
        await open(kit);
        expect(titles(tester), ['Title 1'], reason: 'launch $launch');
        await kit.settle(const Duration(seconds: 3));
        await close(kit);
      }
      await open(kit);
      expect(find.byType(MessageSurface), findsNothing);
      expect(kit.server.eventsOf('inapp_view'), [messageId(1), messageId(1)]);
      await kit.end();
    });

    testWidgets('the showing that makes "at most once", "once a day" and "once a week" true stays on screen',
        (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(card(1), delivery: {
        'limits': {'max_per_person': 1, 'per_day': 1, 'per_week': 1},
      });
      await open(kit);
      await kit.settle(const Duration(seconds: 3));
      expect(kit.server.eventsOf('inapp_view'), [messageId(1)]);
      // Drawn again for every reason there is: still there, still one view
      await kit.refresh();
      kit.server.revise();
      await kit.refresh();
      ClikgateMessages.setTheme(const ClikgateMessageTheme());
      await kit.settle(const Duration(seconds: 30));
      expect(titles(tester), ['Title 1']);
      expect(kit.server.eventsOf('inapp_view'), [messageId(1)]);
      await kit.end();
    });

    testWidgets('max_per_person: not started again in a later session of the same launch', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(card(1), delivery: {
        'limits': {'max_per_person': 1},
      });
      await open(kit);
      await kit.settle(const Duration(seconds: 3));
      expect(kit.server.eventsOf('inapp_view'), [messageId(1)]);
      // The app goes away for longer than a session lasts, and comes back to a fresh page
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await kit.settle(const Duration(minutes: 31));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(KeyedSubtree(key: UniqueKey(), child: kit.app(page)));
      await kit.settle(const Duration(seconds: 3));
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });

    testWidgets('max_per_person of a pop-up: up once; never taken down by its own count; not in the next launch',
        (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(card(1, format: 'dialog'), delivery: {
        'limits': {'max_per_person': 1},
      });
      setOrgLimits(kit, {'overlays_per_session': 1});
      await open(kit);
      expect(kit.runtime.overlay.up?.session.ref.messageId, messageId(1));
      await kit.settle(const Duration(seconds: 3));
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 30));
      expect(kit.runtime.overlay.up?.session.ref.messageId, messageId(1));
      kit.runtime.overlay.dismiss('close');
      await close(kit);
      await open(kit);
      await kit.settle(const Duration(seconds: 5));
      expect(kit.runtime.overlay.up, isNull);
      await kit.end();
    });
  });

  group('so many a day and a week', () {
    for (final own in [true, false]) {
      final whose = own ? 'its own' : 'the organisation\'s';
      testWidgets('$whose per_day: the next launch the same day shows nothing; the next day shows it', (tester) async {
        final kit = HubKit.make(tester);
        if (own) {
          kit.server.publish(card(1), delivery: {
            'limits': {'per_day': 1},
          });
        } else {
          setOrgLimits(kit, {'per_day': 1});
          kit.server.publish(card(1));
        }
        await open(kit);
        expect(titles(tester), ['Title 1']);
        await kit.settle(const Duration(seconds: 3));
        await close(kit);
        await open(kit);
        expect(find.byType(MessageSurface), findsNothing, reason: 'the same day');
        await close(kit, const Duration(hours: 24));
        await open(kit);
        expect(titles(tester), ['Title 1'], reason: 'the next day');
        await kit.end();
      });

      testWidgets('$whose per_week: blocked on the seventh day, shown again on the eighth', (tester) async {
        final kit = HubKit.make(tester);
        if (own) {
          kit.server.publish(card(1), delivery: {
            'limits': {'per_week': 2},
          });
        } else {
          setOrgLimits(kit, {'per_week': 2});
          kit.server.publish(card(1));
        }
        // Day one and day two: seen
        for (var day = 1; day <= 2; day++) {
          await open(kit);
          expect(titles(tester), ['Title 1'], reason: 'day $day');
          await kit.settle(const Duration(seconds: 3));
          await close(kit, const Duration(hours: 24));
        }
        // Day three to day seven: two views in the week already
        for (var day = 3; day <= 7; day++) {
          await open(kit);
          expect(find.byType(MessageSurface), findsNothing, reason: 'day $day');
          await close(kit, const Duration(hours: 24));
        }
        // Day eight: the first day's view is out of the week
        await open(kit);
        expect(titles(tester), ['Title 1'], reason: 'day 8');
        await kit.end();
      });
    }

    testWidgets('the organisation\'s per_day counts every message\'s views', (tester) async {
      final kit = HubKit.make(tester);
      setOrgLimits(kit, {'per_day': 1});
      kit.server.publish(card(1));
      await open(kit);
      await kit.settle(const Duration(seconds: 3));
      await close(kit);
      kit.server.publish(card(2, place: 'two'));
      await open(kit, children: const [ClikgatePlace('home_top'), ClikgatePlace('two')]);
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });
  });

  group('stop after a tap, stop after a goal', () {
    testWidgets('stop_after_tap: shown again until tapped; tapped, it stays up and never comes back', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(card(1), delivery: {
        'limits': {'stop_after_tap': true},
      });
      await open(kit);
      await kit.settle(const Duration(seconds: 3));
      await close(kit);
      await open(kit);
      expect(titles(tester), ['Title 1'], reason: 'seen, not tapped');
      await tester.tap(find.bySemanticsLabel('Go 1'));
      await kit.settle(const Duration(seconds: 3));
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 10));
      expect(titles(tester), ['Title 1'], reason: 'the tap counts when a showing starts');
      expect(kit.server.eventsOf('inapp_tap'), [messageId(1)]);
      await close(kit);
      await open(kit);
      expect(find.byType(MessageSurface), findsNothing);
      expect(ledgerFile(kit)[messageId(1)], containsPair('tap', true));
      await kit.end();
    });

    testWidgets('stop_after_goal: not shown once the goal is done, and taken down when it is', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(card(1), delivery: {
        'limits': {'stop_after_goal': true, 'goal_key': 'kyc_done'},
      });
      kit.server.publish(card(2, place: 'two'), delivery: {
        'limits': {'stop_after_goal': true, 'goal_key': 'other_goal'},
      });
      await open(kit, children: const [ClikgatePlace('home_top'), ClikgatePlace('two')]);
      expect(titles(tester), ['Title 1', 'Title 2']);
      kit.server.manifest['goals_done'] = ['kyc_done'];
      kit.server.revise();
      await kit.refresh();
      expect(titles(tester), ['Title 2']);
      await close(kit);
      await open(kit, children: const [ClikgatePlace('home_top'), ClikgatePlace('two')]);
      expect(titles(tester), ['Title 2']);
      await kit.end();
    });
  });

  group('what the phone records', () {
    testWidgets('one view a showing, written down and read back at the next launch', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(card(1));
      await open(kit);
      await kit.settle(const Duration(seconds: 3));
      kit.server.revise();
      await kit.refresh();
      // The page drawn again: the same showing
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), Text('the app, again')]));
      await kit.settle(const Duration(seconds: 30));
      expect(kit.features.ledger.count(messageId(1)), 1);
      await close(kit);
      expect(ledgerFile(kit)[messageId(1)], containsPair('n', 1));
      await open(kit);
      await kit.settle(const Duration(seconds: 3));
      // What was read back, and one view of the new showing
      expect(kit.features.ledger.count(messageId(1)), 2);
      await close(kit);
      expect(ledgerFile(kit)[messageId(1)], containsPair('n', 2));
      await kit.end();
    });

    testWidgets('a follow-on counts toward no limit', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(card(1, action: {'type': 'message', 'message_id': messageId(2)}));
      kit.server.publish(card(2), delivery: {
        'follow_on_only': true,
        'limits': {'max_per_person': 1},
      });
      await open(kit);
      await kit.settle(const Duration(seconds: 3));
      await tester.tap(find.bySemanticsLabel('Go 1'));
      await kit.settle(const Duration(seconds: 3));
      expect(titles(tester), ['Title 2']);
      await kit.settle(const Duration(seconds: 5));
      expect(kit.server.eventsOf('inapp_view'), [messageId(1), messageId(2)]);
      expect(kit.features.ledger.count(messageId(2)), 0);
      await close(kit);
      expect(ledgerFile(kit).containsKey(messageId(2)), isFalse);
      // Opened again from the same button in the next launch: its own limit of one hasn't been touched
      await open(kit);
      await tester.tap(find.bySemanticsLabel('Go 1'));
      await kit.settle(const Duration(seconds: 3));
      expect(titles(tester), ['Title 2']);
      await kit.end();
    });

    testWidgets('a preview counts toward no limit and is never written down', (tester) async {
      final kit = HubKit.make(tester);
      setOrgLimits(kit, {'overlays_per_session': 1});
      await open(kit);
      expect(await ClikgateMessages.pair('K7P2QX'), isTrue);
      await kit.settle();
      final device = kit.runtime.gate.previewId!;
      kit.server.publish(card(1, format: 'dialog', preview: {'device': device}, notAfter: t0 + 3600),
          delivery: {'preview': true, 'fingerprint': 'a' * 64});
      kit.server.manifest['show_now'] = {'message_id': messageId(1), 'mode': 'preview'};
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 3));
      expect(kit.runtime.overlay.up?.session.ref.messageId, messageId(1));
      await kit.settle(const Duration(seconds: 5));
      kit.runtime.overlay.dismiss('close');
      await kit.settle(const Duration(seconds: 3));
      expect(kit.features.ledger.count(messageId(1)), 0);
      // The dashboard's request is over
      kit.server.manifest['show_now'] = null;
      kit.server.revise();
      await kit.refresh();
      // The session's one pop-up is still to be had: a published pop-up comes up at its moment
      kit.server.publish(messageDoc(2, format: 'dialog', trigger: {'type': 'screen_view', 'screen': 'wallet'}));
      await kit.refresh();
      ClikgateMessages.setScreen('wallet');
      await kit.settle(const Duration(seconds: 3));
      expect(kit.runtime.overlay.up?.session.ref.messageId, messageId(2));
      await close(kit);
      expect(ledgerFile(kit).containsKey(messageId(1)), isFalse);
      await kit.end();
    });

    testWidgets('limits_reset_at on a paired test phone clears what was recorded before it', (tester) async {
      final kit = HubKit.make(tester);
      kit.core.sdkKey = 'cg_sdk_test_abc';
      kit.server.manifest['mode'] = 'test';
      final keys = [kit.server.live.text(), kit.server.backup.text(), kit.server.test.text()];

      kit.server.publish(card(1, mode: 'test'), signers: [kit.server.test], delivery: {
        'limits': {'max_per_person': 1, 'stop_after_tap': true},
      });
      await open(kit, keys: keys);
      expect(titles(tester), ['Title 1']);
      await kit.settle(const Duration(seconds: 3));
      await tester.tap(find.bySemanticsLabel('Go 1'));
      await kit.settle(const Duration(seconds: 3));
      await close(kit);
      await open(kit, keys: keys);
      expect(find.byType(MessageSurface), findsNothing, reason: 'seen and tapped');
      expect(await ClikgateMessages.pair('K7P2QX'), isTrue);
      await kit.settle();
      // Reset from the dashboard a moment ago
      kit.server.manifest['limits_reset_at'] =
          DateTime.fromMillisecondsSinceEpoch(tester.binding.clock.now().millisecondsSinceEpoch, isUtc: true).toIso8601String();
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 2));
      expect(titles(tester), ['Title 1']);
      expect(kit.features.ledger.count(messageId(1)), lessThanOrEqualTo(1));
      await close(kit);
      expect(ledgerFile(kit)[messageId(1)], isNot(containsPair('tap', true)));
      await kit.end();
    });
  });

  group('sessions', () {
    testWidgets('back after more than thirty minutes away, pop-ups get their allowance again', (tester) async {
      final kit = HubKit.make(tester);
      setOrgLimits(kit, {'overlays_per_session': 1});
      kit.server.publish(card(1, format: 'dialog'), delivery: {'priority': 'high'});
      kit.server.publish(card(2, format: 'bottom_sheet'));
      await open(kit, children: const [Text('the app')]);
      expect(kit.runtime.overlay.up?.session.ref.messageId, messageId(1));
      await kit.settle(const Duration(seconds: 3));
      kit.runtime.overlay.dismiss('close');
      await kit.settle(const Duration(seconds: 3));

      Future<void> away(Duration time) async {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await kit.settle(time);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await kit.settle(const Duration(seconds: 3));
      }

      // Twenty-nine minutes: the same session, its one pop-up used
      await away(const Duration(minutes: 29));
      expect(kit.runtime.overlay.up, isNull);
      // Thirty-one minutes: a new session
      await away(const Duration(minutes: 31));
      expect(kit.runtime.overlay.up, isNotNull);
      final second = kit.runtime.overlay.up!.session.ref.messageId;
      kit.runtime.overlay.dismiss('close');
      await kit.settle(const Duration(seconds: 3));
      // That session's allowance is used too
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 3));
      expect(kit.runtime.overlay.up, isNull, reason: 'one pop-up in the session that showed $second');
      await kit.end();
    });
  });
}
