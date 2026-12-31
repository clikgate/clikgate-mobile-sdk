// The whole add-on on Engage's own test hub: a signed guidance manifest from the server, Engage's verifier, the
// add-on's choice of what to show and the bubbles on the screen.
// ignore_for_file: implementation_imports, avoid_relative_lib_imports
import 'dart:convert';

import 'package:clikgate_engage/src/assets/transport.dart' show HttpAnswer;
import 'package:clikgate_engage/src/safety/clock.dart' show MsgClock;
import 'package:clikgate_engage/src/safety/guard.dart' show Safety;
import 'package:clikgate_engage_guidance/clikgate_engage_guidance.dart';
import 'package:clikgate_engage_guidance/src/guidance_runtime.dart';
import 'package:flutter/material.dart';
import 'package:flutter/widgets.dart' as widgets show Offstage;
import 'package:flutter_test/flutter_test.dart';

import '../../flutter_engage/test/features/hub_kit.dart';

Map<String, Object?> _bubble(String text) => {
      'id': 'root',
      'type': 'container',
      'children': [
        {'id': 'b_$text', 'type': 'text', 'text': text},
      ],
    };

/// Three coach marks on the home screen, each pointing at its own widget, with words in English.
Map<String, Object?> coachDoc(int n, {int version = 1}) => messageDoc(
      n,
      format: 'coach_marks',
      version: version,
      layout: {
        'schema_version': 2,
        'steps': [
          {'id': 's1', 'anchor': {'name': 'deposit_button'}, 'root': _bubble('t_one')},
          {'id': 's2', 'anchor': {'name': 'balance_card'}, 'root': _bubble('t_two')},
          {'id': 's3', 'anchor': {'name': 'history_list'}, 'root': _bubble('t_three')},
        ],
        'controls': {'next': 't_next', 'back': 't_back', 'skip': 't_skip', 'done': 't_done'},
      },
      translations: {
        'en': {
          't_one': 'Deposit here v$version',
          't_two': 'Your balance',
          't_three': 'What you did',
          't_next': 'Onward',
          't_back': 'Previous',
          't_skip': 'Not now',
          't_done': 'All set',
        },
      },
      more: {'screen': 'home'},
    );

/// The server's guidance manifest, beside the in-app one [HubKit.server] answers.
class Guide {
  Guide(this.kit) {
    final plain = Server();
    kit.server.routes['manifest'] = (request) {
      if (!request.address.path.contains('/guidance/')) return plain.transport.answer(request);
      if (!kit.server.online) return null;
      if (failing) return HttpAnswer(503, utf8.encode('{}'));
      final refuse = refusing;
      if (refuse != null) return HttpAnswer(refuse, utf8.encode('{"error":{"code":"guidance_widgets_unavailable"}}'));
      return server.transport.answer(request);
    };
  }

  final HubKit kit;
  final Server server = Server();
  bool failing = false;

  /// The status every guidance list call is refused with (401, 403, 410); null: answered.
  int? refusing;

  List<Sent> get calls => [
        for (final request in kit.server.transport.sent)
          if (request.address.path.endsWith('/guidance/manifest')) request,
      ];
}

Widget homePage(HubKit kit, {ValueNotifier<bool>? hideHistory}) => kit.app([
      const SizedBox(height: 80),
      const Center(child: ClikgateAnchor(name: 'deposit_button', child: SizedBox(width: 120, height: 48))),
      const SizedBox(height: 120),
      const Center(child: ClikgateAnchor(name: 'balance_card', child: SizedBox(width: 200, height: 80))),
      const SizedBox(height: 120),
      ValueListenableBuilder<bool>(
        valueListenable: hideHistory ?? ValueNotifier(false),
        builder: (_, hidden, child) => widgets.Offstage(offstage: hidden, child: child),
        child: const Center(child: ClikgateAnchor(name: 'history_list', child: SizedBox(width: 200, height: 80))),
      ),
    ], routeName: 'home');

Future<(HubKit, Guide, GuidanceRuntime)> launch(WidgetTester tester,
    {void Function(Guide guide)? before, ValueNotifier<bool>? hideHistory}) async {
  final kit = HubKit.make(tester);
  final guide = Guide(kit);
  before?.call(guide);
  await kit.launch(published: true);
  final guidance = GuidanceRuntime(kit.runtime)..start();
  addTearDown(guidance.stop);
  await tester.pumpWidget(homePage(kit, hideHistory: hideHistory));
  await kit.settle(const Duration(seconds: 3));
  return (kit, guide, guidance);
}

Future<void> finish(HubKit kit, GuidanceRuntime guidance) async {
  guidance.stop();
  await kit.end();
}

void main() {
  testWidgets('signed coach marks go from the manifest to the screen, every step with its words and controls',
      (tester) async {
    final (kit, guide, guidance) = await launch(tester, before: (guide) => guide.server.publish(coachDoc(1)));
    expect(guide.calls, isNotEmpty);
    expect(guidance.entries, hasLength(1));
    expect(guidance.up, isNotNull);
    expect(spoken(tester), contains('Deposit here v1'));
    expect(find.text('Onward'), findsOneWidget);
    expect(find.text('Not now'), findsOneWidget);

    await tester.tap(find.text('Onward'));
    await kit.settle();
    expect(spoken(tester), contains('Your balance'));
    expect(find.text('Previous'), findsOneWidget);
    expect(spoken(tester), isNot(contains('Deposit here v1')));

    await tester.tap(find.text('Onward'));
    await kit.settle();
    expect(spoken(tester), contains('What you did'));
    expect(find.text('All set'), findsOneWidget);

    await tester.tap(find.text('Previous'));
    await kit.settle();
    expect(spoken(tester), contains('Your balance'));
    await finish(kit, guidance);
  });

  testWidgets('a bubble that is up is not taken for one that failed to draw', (tester) async {
    final (kit, _, guidance) = await launch(tester, before: (guide) => guide.server.publish(coachDoc(1)));
    expect(guidance.up, isNotNull);
    await kit.settle(const Duration(seconds: 2));
    expect(guidance.up, isNotNull, reason: 'still up once the drawing check has passed');
    expect(Safety.mayShow(guidance.up!.ref), isTrue);
    // Engage's crash note is off once the bubble has settled: an app crash now is not taken for the message's
    expect(kit.runtime.gate.sentinel!.store.map('drawing'), isEmpty);
    await finish(kit, guidance);
  });

  testWidgets('a version older than one already seen is refused, also on the next fetch', (tester) async {
    final (kit, guide, guidance) = await launch(tester, before: (guide) => guide.server.publish(coachDoc(1, version: 2)));
    expect(guidance.entries.single.entry.ref.version, 2);
    // The server goes back to version 1
    guide.server.manifest['messages'] = <Object?>[];
    guide.server.publish(coachDoc(1));
    await guidance.fetch();
    await kit.settle();
    expect(guidance.entries, isEmpty);
    // A fresh add-on (the app launched again) still remembers version 2
    guidance.stop();
    final again = GuidanceRuntime(kit.runtime);
    await again.fetch();
    await kit.settle();
    expect(again.entries, isEmpty);
    await finish(kit, guidance);
  });

  testWidgets('the manifest is asked for again only when Engage asked for its own, with the ETag', (tester) async {
    final (kit, guide, guidance) = await launch(tester, before: (guide) => guide.server.publish(coachDoc(1)));
    final first = guide.calls.length;
    expect(first, 1);
    await kit.settle(const Duration(minutes: 10));
    expect(guide.calls.length, first, reason: 'nothing changed on the Engage side');
    await kit.refresh();
    await kit.settle(const Duration(seconds: 2));
    expect(guide.calls.length, first + 1);
    expect(guide.calls.last.headers['If-None-Match'], isNotNull);
    await finish(kit, guidance);
  });

  testWidgets('after a failure the manifest waits a minute, then longer', (tester) async {
    final (kit, guide, guidance) = await launch(tester, before: (guide) => guide.failing = true);
    expect(guide.calls, hasLength(1));
    await kit.settle(const Duration(seconds: 50));
    expect(guide.calls, hasLength(1));
    await kit.settle(const Duration(seconds: 12));
    expect(guide.calls, hasLength(2));
    await kit.settle(const Duration(seconds: 100));
    expect(guide.calls, hasLength(2), reason: 'the second wait is two minutes');
    guide.failing = false;
    await kit.settle(const Duration(seconds: 25));
    expect(guide.calls, hasLength(3));
    expect(MsgClock.raw(), isPositive);
    await finish(kit, guidance);
  });

  for (final status in [401, 403, 410]) {
    testWidgets('a list refused with $status is asked for again only an hour later, after Engage asks for its own',
        (tester) async {
      final (kit, guide, guidance) = await launch(tester, before: (guide) => guide.refusing = status);
      expect(guide.calls, hasLength(1));
      // Engage asks for its own list a few times within the hour: guidance doesn't follow
      for (var i = 0; i < 3; i++) {
        await kit.settle(const Duration(minutes: 15));
        await kit.refresh();
      }
      await kit.settle(const Duration(minutes: 14));
      expect(guide.calls, hasLength(1));
      // The hour is over, but nothing happens until Engage's next call
      await kit.settle(const Duration(minutes: 5));
      expect(guide.calls, hasLength(1));
      guide.refusing = null;
      await kit.refresh();
      await kit.settle(const Duration(seconds: 3));
      expect(guide.calls, hasLength(2));
      await finish(kit, guidance);
    });
  }

  testWidgets('the list and its ETag are kept for the next launch, whose first call can be answered "not modified"',
      (tester) async {
    final (kit, guide, guidance) = await launch(tester, before: (guide) => guide.server.publish(coachDoc(1)));
    expect(guidance.entries, hasLength(1));
    final etag = guide.calls.single.headers['If-None-Match'];
    expect(etag, isNull, reason: 'nothing kept before the first launch');
    // The next launch: a new add-on, the same disk
    guidance.stop();
    final again = GuidanceRuntime(kit.runtime);
    await again.fetch();
    await kit.settle();
    expect(guide.calls.last.headers['If-None-Match'], isNotNull);
    expect(again.entries, hasLength(1), reason: 'taken from the kept list on a 304');
    expect(again.entries.single.entry.ref.messageId, messageId(1));
    await finish(kit, guidance);
  });

  testWidgets('nothing is asked for while the app is in the background', (tester) async {
    final (kit, guide, guidance) = await launch(tester, before: (guide) => guide.failing = true);
    expect(guide.calls, hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await kit.settle(const Duration(minutes: 5));
    expect(guide.calls, hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await kit.settle(const Duration(seconds: 3));
    expect(guide.calls, hasLength(2));
    await finish(kit, guidance);
  });

  testWidgets('a step whose widget is offstage is not pointed at', (tester) async {
    final hidden = ValueNotifier(false);
    final (kit, _, guidance) =
        await launch(tester, before: (guide) => guide.server.publish(coachDoc(1)), hideHistory: hidden);
    hidden.value = true;
    await kit.settle();
    await tester.tap(find.text('Onward'));
    await kit.settle();
    await tester.tap(find.text('Onward'));
    await kit.settle();
    expect(spoken(tester), isNot(contains('What you did')));
    await finish(kit, guidance);
  });

  testWidgets('each step is counted once, also when drawn again', (tester) async {
    final (kit, _, guidance) = await launch(tester, before: (guide) => guide.server.publish(coachDoc(1)));
    await tester.tap(find.text('Onward'));
    await kit.settle(const Duration(seconds: 2));
    await tester.tap(find.text('Previous'));
    await kit.settle(const Duration(seconds: 2));
    await tester.tap(find.text('Onward'));
    await kit.settle(const Duration(seconds: 2));
    expect(guidance.up!.counted, {0, 1});
    await finish(kit, guidance);
    final views = kit.server.eventsOf('inapp_view');
    expect(views, hasLength(1));
  });
}
