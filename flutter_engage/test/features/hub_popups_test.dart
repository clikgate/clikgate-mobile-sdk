import 'dart:async';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hub_kit.dart';

/// When a pop-up message (a bottom sheet, a dialog, a full-screen message) comes up, and when it doesn't: the
/// whole add-on, from the manifest to the screen.
void main() {
  const page = [Text('the app')];

  /// The id of the pop-up that is up, or null.
  String? upNow(HubKit kit) => kit.runtime.overlay.up?.session.ref.messageId;

  /// Seconds since 1970 by the test's clock.
  int nowSeconds(WidgetTester tester) => tester.binding.clock.now().millisecondsSinceEpoch ~/ 1000;

  /// The test's time as an ISO 8601 date, [by] from now.
  String isoFromNow(WidgetTester tester, Duration by) => tester.binding.clock.now().toUtc().add(by).toIso8601String();

  Map<String, Object?> screenView(String screen) => {'type': 'screen_view', 'screen': screen};

  /// A layout with a heading and one button that does [action].
  Map<String, Object?> buttonLayout(Map<String, Object?> action) => cardLayout(children: [
        {'id': 'title', 'type': 'heading', 'text': 't_title'},
        {'id': 'go', 'type': 'button', 'text': 't_go', 'action': action},
      ]);

  Map<String, Object?> wordsWith(String title) => {
        'en': {...cardTexts, 't_title': title},
      };

  Future<void> screen(HubKit kit, String? name) async {
    ClikgateMessages.setScreen(name);
    await kit.settle();
  }

  Future<void> close(HubKit kit) async {
    kit.runtime.overlay.dismiss('close');
    await kit.settle(const Duration(seconds: 1));
  }

  group('comes up', () {
    testWidgets('when a named screen is shown by the app, and on no other screen', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, format: 'dialog', trigger: screenView('wallet')));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(upNow(kit), isNull, reason: 'not when the app opens');
      await screen(kit, 'home');
      expect(upNow(kit), isNull);
      await screen(kit, 'wallet');
      expect(upNow(kit), messageId(1));
      expectNothingEscaped(tester);
      await kit.end();
    });

    testWidgets('when a named route of that name is pushed', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, format: 'bottom_sheet', trigger: screenView('wallet')));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(upNow(kit), isNull);
      unawaited(tester.state<NavigatorState>(find.byType(Navigator)).pushNamed('wallet'));
      await kit.settle(const Duration(seconds: 1));
      expect(upNow(kit), messageId(1));
      await kit.end();
    });

    testWidgets('after the seconds on a screen it names, and not a moment before', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, format: 'dialog', trigger: {'type': 'seconds_on_screen', 'screen': 'wallet', 'seconds': 5}));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(upNow(kit), isNull);
      ClikgateMessages.setScreen('wallet');
      await tester.pump(const Duration(milliseconds: 4900));
      expect(upNow(kit), isNull);
      await kit.settle(const Duration(milliseconds: 400));
      expect(upNow(kit), messageId(1));
      await kit.end();
    });

    testWidgets('never after seconds on a screen that was left before they were over', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, format: 'dialog', trigger: {'type': 'seconds_on_screen', 'screen': 'wallet', 'seconds': 5}));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      ClikgateMessages.setScreen('wallet');
      await tester.pump(const Duration(seconds: 3));
      await screen(kit, 'home');
      await kit.settle(const Duration(seconds: 10));
      expect(upNow(kit), isNull);
      // Back on it: its seconds start again
      ClikgateMessages.setScreen('wallet');
      await tester.pump(const Duration(seconds: 3));
      expect(upNow(kit), isNull);
      await kit.settle(const Duration(seconds: 3));
      expect(upNow(kit), messageId(1));
      await kit.end();
    });

    testWidgets('when a goal was reached in the last day, once for each time it was reached', (tester) async {
      final kit = HubKit.make(tester);
      final listed = kit.server.publish(
        messageDoc(1, format: 'dialog', trigger: {'type': 'goal_reached', 'goal_key': 'funded'}),
        delivery: {'goal_reached_at': isoFromNow(tester, const Duration(hours: -2))},
      );
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(upNow(kit), messageId(1));
      await close(kit);
      // The same goal moment again, in the next manifest and the next launch: nothing
      kit.server.revise();
      await kit.refresh();
      await screen(kit, 'home');
      expect(upNow(kit), isNull);
      await kit.end();
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(upNow(kit), isNull);
      // Reached again
      listed['goal_reached_at'] = isoFromNow(tester, const Duration(minutes: -1));
      kit.server.revise();
      await kit.refresh();
      expect(upNow(kit), messageId(1));
      await kit.end();
    });

    testWidgets('never for a goal reached more than a day ago', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(
        messageDoc(1, format: 'dialog', trigger: {'type': 'goal_reached', 'goal_key': 'funded'}),
        delivery: {'goal_reached_at': isoFromNow(tester, const Duration(hours: -24, seconds: -1))},
      );
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      await screen(kit, 'home');
      expect(upNow(kit), isNull);
      await kit.end();
    });

    group('when a link opened the app', () {
      const link = {'cg_click_id': 'clk_01JE0000000000000000000ABC', 'cg_link_id': 'lnk_01JE0000000000000000000ABC'};

      Future<HubKit> opened(WidgetTester tester, int expires, {HubKit? again}) async {
        final kit = again ?? HubKit.make(tester);
        if (again == null) {
          kit.server.publish(messageDoc(1, format: 'dialog'), delivery: {'arrival_trigger': true});
          kit.server.routes['arrival'] = (_) => Server.json({
                'object': 'inapp_arrival',
                'message_ids': [messageId(1)],
                'values': <String, Object?>{},
                'expires_in_seconds': expires,
              });
        }
        kit.core.link = link;
        await kit.launch();
        await tester.pumpWidget(kit.app(page));
        return kit;
      }

      testWidgets('naming the message, while the answer is good; each click is asked about once, across launches',
          (tester) async {
        final kit = await opened(tester, 30);
        await kit.settle(const Duration(seconds: 4));
        final asked = kit.server.calls('arrival');
        expect(asked, hasLength(1));
        expect(Server.bodyOf(asked.single)['click_id'], link['cg_click_id']);
        expect(upNow(kit), messageId(1));
        await close(kit);
        await kit.settle(const Duration(seconds: 30));
        expect(kit.server.calls('arrival'), hasLength(1));
        expect(upNow(kit), isNull);
        await kit.end();
        // The next launch, the Clikgate SDK still naming the same click: not asked again, not shown again
        await opened(tester, 30, again: kit);
        await kit.settle(const Duration(seconds: 30));
        expect(kit.server.calls('arrival'), hasLength(1));
        expect(upNow(kit), isNull);
        await kit.end();
      });

      testWidgets('not by itself: a link-open message never comes up when the app just opens', (tester) async {
        final kit = HubKit.make(tester);
        kit.server.publish(messageDoc(1, format: 'dialog'), delivery: {'arrival_trigger': true});
        await kit.launch();
        await tester.pumpWidget(kit.app(page));
        await kit.settle(const Duration(seconds: 30));
        expect(upNow(kit), isNull);
        await kit.end();
      });

      testWidgets('never once the time the answer gave has run out', (tester) async {
        // The message comes up a moment after the answer, so the page the link opens can load: one second is over
        // by then
        final kit = await opened(tester, 1);
        await kit.settle(const Duration(seconds: 30));
        expect(kit.server.calls('arrival'), hasLength(1));
        expect(upNow(kit), isNull);
        await kit.end();
      });

      testWidgets('never when the answer says no time is left', (tester) async {
        final kit = await opened(tester, 0);
        await kit.settle(const Duration(seconds: 30));
        expect(kit.server.calls('arrival'), hasLength(1));
        expect(upNow(kit), isNull);
        await kit.end();
      });

      testWidgets('with two seconds left, it still comes', (tester) async {
        final kit = await opened(tester, 2);
        await kit.settle(const Duration(seconds: 5));
        expect(upNow(kit), messageId(1));
        await kit.end();
      });
    });
  });

  group('never', () {
    testWidgets('two at a time', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, format: 'dialog', trigger: screenView('a')));
      kit.server.publish(messageDoc(2, format: 'bottom_sheet', trigger: screenView('b')));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      await screen(kit, 'a');
      expect(upNow(kit), messageId(1));
      await screen(kit, 'b');
      expect(upNow(kit), messageId(1));
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.end();
    });

    for (final (what, settings, name) in [
      ('a screen the organisation listed as quiet', {'quiet': {'screens': ['checkout']}}, 'checkout'),
      for (final word in ['login', 'pin', 'otp', 'password', 'payment'])
        ('a screen whose name holds the quiet word "$word"', const <String, Object?>{}, 'My${word.toUpperCase()}Screen'),
    ]) {
      testWidgets('on $what; the moment is kept for the next screen that isn\'t quiet', (tester) async {
        final kit = HubKit.make(tester);
        kit.server.manifest['settings'] = {
          ...kit.server.manifest['settings']! as Map<String, Object?>,
          ...settings,
        };
        kit.server.publish(messageDoc(1, format: 'dialog'));
        await kit.launch();
        await tester.pumpWidget(kit.app(page, routeName: name));
        await kit.settle(const Duration(seconds: 3));
        expect(upNow(kit), isNull);
        await screen(kit, 'home');
        expect(upNow(kit), messageId(1));
        await kit.end();
      });
    }

    testWidgets('while the keyboard is up; it comes at the next screen once it is down', (tester) async {
      final kit = HubKit.make(tester);
      addTearDown(tester.view.reset);
      await kit.launch();
      await tester.pumpWidget(kit.app(page, routeName: 'home'));
      await kit.settle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      kit.server.publish(messageDoc(1, format: 'dialog'));
      await kit.refresh();
      await screen(kit, 'form');
      expect(upNow(kit), isNull);
      tester.view.viewInsets = FakeViewPadding.zero;
      await kit.settle();
      await screen(kit, 'next');
      expect(upNow(kit), messageId(1));
      await kit.end();
    });

    testWidgets('on a page without a name while the app names its others; it comes once that page has gone',
        (tester) async {
      final kit = HubKit.make(tester);
      await kit.launch();
      await tester.pumpWidget(kit.app(page, routeName: 'home'));
      await kit.settle();
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('a page')))));
      await kit.settle(const Duration(seconds: 1));
      kit.server.publish(messageDoc(1, format: 'dialog'));
      await kit.refresh();
      expect(upNow(kit), isNull);
      navigator.pop();
      await kit.settle(const Duration(seconds: 1));
      expect(upNow(kit), messageId(1));
      await kit.end();
    });
  });

  group('a moment', () {
    testWidgets('is won by the highest priority', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, format: 'dialog'));
      kit.server.publish(messageDoc(2, format: 'dialog'), delivery: {'priority': 'high'});
      kit.server.publish(messageDoc(3, format: 'dialog'), delivery: {'priority': 'low'});
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(upNow(kit), messageId(2));
      await close(kit);
      // The moment is used: nothing else comes up when the app opens
      await screen(kit, 'home');
      expect(upNow(kit), isNull);
      await kit.settle(const Duration(seconds: 6));
      expect(kit.server.eventsOf('inapp_view'), [messageId(2)]);
      await kit.end();
    });

    testWidgets('counts against the allowance of a session, and no more come up than it allows', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.manifest['settings'] = {
        'limits': {'per_day': 50, 'per_week': 200, 'overlays_per_session': 2},
      };
      for (final (n, name) in [(1, 'a'), (2, 'b'), (3, 'c')]) {
        kit.server.publish(messageDoc(n, format: 'dialog', trigger: screenView(name)));
      }
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      await screen(kit, 'a');
      expect(upNow(kit), messageId(1));
      await close(kit);
      await screen(kit, 'b');
      expect(upNow(kit), messageId(2));
      await close(kit);
      await screen(kit, 'c');
      expect(upNow(kit), isNull, reason: 'two a session');
      await kit.end();
    });
  });

  group('on screen', () {
    testWidgets('leaves when the end it was signed for passes, and not before', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, format: 'dialog', notAfter: nowSeconds(tester) + 20));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(upNow(kit), messageId(1));
      await tester.pump(const Duration(seconds: 17));
      expect(upNow(kit), messageId(1));
      await kit.settle(const Duration(seconds: 2));
      expect(upNow(kit), isNull);
      expect(kit.server.calls('manifest'), hasLength(1), reason: 'no word from the server');
      await kit.end();
    });

    testWidgets('leaves when its schedule ends, and not before', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, format: 'dialog', schedule: {'ends_at': isoFromNow(tester, const Duration(seconds: 20))}));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(upNow(kit), messageId(1));
      await tester.pump(const Duration(seconds: 17));
      expect(upNow(kit), messageId(1));
      await kit.settle(const Duration(seconds: 2));
      expect(upNow(kit), isNull);
      await kit.end();
    });

    testWidgets('a tap on one whose time is over does nothing but take it down', (tester) async {
      final kit = HubKit.make(tester);
      final done = <Map<String, String>>[];
      kit.server.publish(messageDoc(1,
          format: 'dialog',
          notAfter: nowSeconds(tester) + 60,
          layout: buttonLayout({'type': 'custom', 'key': 'open_kyc', 'values': <String, Object?>{}})));
      await kit.launch();
      ClikgateMessages.registerAction('open_kyc', done.add);
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(upNow(kit), messageId(1));
      // The phone's date jumps past the end, with no timer run (as after the date was set by hand)
      MsgClock.wallMs = () => tester.binding.clock.now().millisecondsSinceEpoch + 120 * 1000;
      await tester.tap(find.bySemanticsLabel('Got it'));
      await kit.settle(const Duration(seconds: 6));
      expect(upNow(kit), isNull);
      expect(done, isEmpty);
      expect(kit.server.eventsOf('inapp_tap'), isEmpty);
      expectNothingEscaped(tester);
      await kit.end();
    });
  });

  group('a follow-on', () {
    testWidgets('that is a pop-up comes up after the tapped pop-up has left', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, format: 'dialog', layout: buttonLayout({'type': 'message', 'message_id': messageId(2)})));
      kit.server.publish(messageDoc(2, format: 'bottom_sheet', translations: wordsWith('Next')), delivery: {'follow_on_only': true});
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(upNow(kit), messageId(1));
      await tester.tap(find.bySemanticsLabel('Got it'));
      await kit.settle(const Duration(milliseconds: 100));
      expect(upNow(kit), messageId(1), reason: 'still leaving');
      await kit.settle(const Duration(seconds: 2));
      expect(upNow(kit), messageId(2));
      expect(spoken(tester), contains('Next'));
      expectNothingEscaped(tester);
      await kit.end();
    });

    testWidgets('made for a place replaces the tapped message in its place', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, layout: buttonLayout({'type': 'message', 'message_id': messageId(2)})));
      kit.server.publish(messageDoc(2, place: 'elsewhere', translations: wordsWith('Next')), delivery: {'follow_on_only': true});
      await kit.launch();
      await tester.pumpWidget(kit.app([const ClikgatePlace('home_top'), ...page]));
      await kit.settle(const Duration(seconds: 2));
      expect(spoken(tester), contains('Welcome'));
      await tester.tap(find.bySemanticsLabel('Got it'));
      await kit.settle(const Duration(seconds: 2));
      expect(spoken(tester), contains('Next'));
      expect(spoken(tester), isNot(contains('Welcome')));
      expect(find.byType(MessageSurface), findsOneWidget);
      expectNothingEscaped(tester);
      await kit.end();
    });

    testWidgets('that is no longer in the manifest does nothing, and nothing escapes', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, format: 'dialog', layout: buttonLayout({'type': 'message', 'message_id': messageId(2)})));
      kit.server.publish(messageDoc(2, format: 'bottom_sheet', translations: wordsWith('Next')), delivery: {'follow_on_only': true});
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(upNow(kit), messageId(1));
      // The follow-on leaves the manifest while the pop-up is up
      kit.server.messages.removeLast();
      kit.server.revise();
      await kit.refresh();
      expect(upNow(kit), messageId(1));
      await tester.tap(find.bySemanticsLabel('Got it'));
      await kit.settle(const Duration(seconds: 5));
      expect(upNow(kit), isNull);
      expect(spoken(tester), isNot(contains('Next')));
      expectNothingEscaped(tester);
      await kit.end();
    });
  });

  group('a custom action', () {
    Map<String, Object?> custom() => buttonLayout({'type': 'custom', 'key': 'open_kyc', 'values': <String, Object?>{}});

    testWidgets('registered after the manifest arrived makes its message in a place showable, with no new manifest',
        (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, layout: custom()));
      await kit.launch();
      await tester.pumpWidget(kit.app([const ClikgatePlace('home_top'), ...page]));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsNothing, reason: 'no handler: not shown');
      final done = <Map<String, String>>[];
      ClikgateMessages.registerAction('open_kyc', done.add);
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(kit.server.calls('manifest'), hasLength(1));
      await tester.tap(find.bySemanticsLabel('Got it'));
      await kit.settle();
      expect(done, hasLength(1));
      expectNothingEscaped(tester);
      await kit.end();
    });

    testWidgets('registered after the manifest arrived makes its pop-up showable at its next moment', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, format: 'dialog', trigger: screenView('wallet'), layout: custom()));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      await screen(kit, 'wallet');
      expect(upNow(kit), isNull, reason: 'no handler: not shown');
      ClikgateMessages.registerAction('open_kyc', (_) {});
      await screen(kit, 'home');
      await screen(kit, 'wallet');
      expect(upNow(kit), messageId(1));
      expect(kit.server.calls('manifest'), hasLength(1));
      await kit.end();
    });
  });
}
