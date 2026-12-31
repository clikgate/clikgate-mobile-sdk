// Drawn with Engage's own test kit (the same repository), so bubbles are planned and painted as Engage draws them.
// ignore_for_file: implementation_imports, avoid_relative_lib_imports
import 'dart:convert';

import 'package:clikgate_engage/src/assets/transport.dart' show HttpAnswer;
import 'package:clikgate_engage/src/features/contracts.dart' show Entry, MessageEvent;
import 'package:clikgate_engage/src/runtime/extensions.dart' show RenderRequest;
import 'package:clikgate_engage/src/safety/guard.dart' show MessageRef;
import 'package:clikgate_engage/src/trust/actions.dart' show ActionPolicy;
import 'package:clikgate_engage_guidance/clikgate_engage_guidance.dart';
import 'package:clikgate_engage_guidance/src/guidance_read.dart';
import 'package:clikgate_engage_guidance/src/guidance_runtime.dart';
import 'package:clikgate_engage_guidance/src/guidance_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../flutter_engage/test/kit.dart';

const String id = 'iam_01JGUIDANCE000000000000001';

Map<String, Object?> bubble(String text, {String? button}) => {
      'id': 'root',
      'type': 'container',
      'style': {'background': '#FFFFFF', 'padding': 16, 'spacing': 8},
      'children': [
        {'id': 'b_$text', 'type': 'text', 'text': text},
        if (button != null) {'id': 'go', 'type': 'button', 'text': button, 'action': {'type': 'close'}},
      ],
    };

const Map<String, String> texts = {
  't_one': 'Deposit here',
  't_two': 'Your balance',
  't_next': 'Next',
  't_back': 'Back',
  't_skip': 'Skip',
  't_done': 'Done',
  't_go': 'Got it',
};

class Shown {
  Shown(this.runtime, this.events, this.showing);

  final GuidanceRuntime runtime;
  final List<MessageEvent> events;
  final GuidanceShowing showing;

  List<String> get types => [for (final event in events) '${event.type}:${event.reason ?? ''}:${event.slideId ?? ''}'];
}

Widget page(Kit kit, {bool second = true}) => kit.app([
      const SizedBox(height: 120),
      const Center(child: ClikgateAnchor(name: 'deposit_button', child: SizedBox(width: 120, height: 48))),
      const SizedBox(height: 200),
      if (second) const Center(child: ClikgateAnchor(name: 'balance_card', child: SizedBox(width: 200, height: 80))),
    ]);

Future<Shown> show(WidgetTester tester, Kit kit, String format, Map<String, Object?> content) async {
  final layout = parseGuidance(format, content);
  final runtime = GuidanceRuntime(kit.runtime);
  final events = <MessageEvent>[];
  runtime.record = events.add;
  final ref = MessageRef(id, 1);
  final entry = Entry(ref: ref, message: const {}, parsed: layout.steps.first.layout);
  final requests = [
    for (final step in layout.steps)
      RenderRequest(ref: ref, message: step.layout, texts: texts, policy: const ActionPolicy()),
  ];
  final context = tester.element(find.byType(ClikgateAnchor).first);
  final showing = runtime.present(GuidanceEntry(entry, layout), requests, Overlay.of(context, rootOverlay: true));
  await kit.settle();
  return Shown(runtime, events, showing);
}

void main() {
  group('placeBubble', () {
    const screen = Size(400, 800);
    const bubbleSize = Size(300, 100);

    test('below the anchor when it fits, centred and inside the edges', () {
      final at = placeBubble(const Rect.fromLTWH(140, 100, 120, 48), Placement.auto,
          rtl: false, screen: screen, bubble: bubbleSize);
      expect(at, const Offset(50, 156));
    });

    test('above when there is no room below', () {
      final at = placeBubble(const Rect.fromLTWH(0, 700, 120, 48), Placement.auto,
          rtl: false, screen: screen, bubble: bubbleSize);
      expect(at.dy, 700 - 8 - 100);
      expect(at.dx, 16);
    });

    test('start and end follow the reading direction, and fall back below when they do not fit', () {
      const wide = Size(1000, 800);
      const anchor = Rect.fromLTWH(400, 300, 100, 40);
      expect(placeBubble(anchor, Placement.start, rtl: false, screen: wide, bubble: bubbleSize).dx, 400 - 8 - 300);
      expect(placeBubble(anchor, Placement.start, rtl: true, screen: wide, bubble: bubbleSize).dx, 508);
      final narrow = placeBubble(anchor, Placement.end, rtl: false, screen: screen, bubble: bubbleSize);
      expect(narrow.dy, 348);
    });
  });

  messageTest('a bubble that may be swiped away is closed by a swipe, reported as swipe', (tester, kit) async {
    await tester.pumpWidget(page(kit));
    await kit.settle();
    final shown = await show(tester, kit, 'tooltip', {
      'schema_version': 2,
      'design_mode': 'custom',
      'root': bubble('t_one'),
      'anchor': {'name': 'deposit_button', 'placement': 'below'},
      'dismiss': {'close_button': false, 'tap_outside': false, 'swipe': true},
    });
    final swipeable = find.byWidgetPredicate((w) => w is GestureDetector && w.onVerticalDragEnd != null);
    expect(swipeable, findsOneWidget);
    // A slow drag is not a swipe
    await tester.timedDrag(swipeable, const Offset(0, 30), const Duration(seconds: 1));
    await kit.settle();
    expect(find.byType(GuidanceView), findsOneWidget);
    await tester.fling(swipeable, const Offset(0, -120), 1000);
    await kit.settle();
    expect(shown.types.last, '${MessageEvent.dismiss}:swipe:');
    expect(find.byType(GuidanceView), findsNothing);
    expectNothingEscaped(tester);
  });

  messageTest('a tooltip is drawn beside its anchor, read first, and closes with its close control', (tester, kit) async {
    await tester.pumpWidget(page(kit));
    await kit.settle();
    final shown = await show(tester, kit, 'tooltip', {
      'schema_version': 2,
      'design_mode': 'custom',
      'root': bubble('t_one'),
      'anchor': {'name': 'deposit_button', 'placement': 'below'},
    });
    expect(spoken(tester), containsAllInOrder(['Deposit here', 'Close']));
    final close = find.bySemanticsLabel('Close');
    expect(tester.getSize(close).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(close).height, greaterThanOrEqualTo(44));
    final anchor = tester.getRect(find.byType(ClikgateAnchor).first);
    expect(tester.getTopLeft(find.byType(GuidanceView)).dy, lessThanOrEqualTo(anchor.bottom));

    await tester.pump(const Duration(seconds: 1));
    expect(shown.types, contains('${MessageEvent.view}::'));
    await tester.tap(close);
    await kit.settle();
    expect(shown.types.last, '${MessageEvent.dismiss}:close_button:');
    expect(find.byType(GuidanceView), findsNothing);
    expectNothingEscaped(tester);
  });

  messageTest('a tooltip with a time closes by itself', (tester, kit) async {
    await tester.pumpWidget(page(kit));
    await kit.settle();
    final shown = await show(tester, kit, 'tooltip', {
      'schema_version': 2,
      'design_mode': 'custom',
      'root': bubble('t_one'),
      'anchor': {'name': 'deposit_button'},
      'dismiss': {'close_button': false, 'tap_outside': false},
      'auto_dismiss_seconds': 3,
    });
    expect(find.bySemanticsLabel('Close'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
    await kit.settle();
    expect(shown.types.last, '${MessageEvent.dismiss}:auto:');
    expectNothingEscaped(tester);
  });

  messageTest('a spotlight dims the rest, keeps a tap outside from the app, and Back closes it', (tester, kit) async {
    await tester.pumpWidget(page(kit));
    await kit.settle();
    final shown = await show(tester, kit, 'spotlight', {
      'schema_version': 2,
      'design_mode': 'custom',
      'root': bubble('t_one'),
      'anchor': {'name': 'deposit_button'},
      'dismiss': {'close_button': true, 'tap_outside': false},
    });
    expect(find.descendant(of: find.byType(GuidanceView), matching: find.byType(CustomPaint)), findsWidgets);
    await tester.tapAt(const Offset(5, 790));
    await kit.settle();
    expect(find.byType(GuidanceView), findsOneWidget);
    // The app's page under it never leaves while it is up: Back is the spotlight's
    await tester.binding.handlePopRoute();
    await kit.settle();
    expect(shown.types.last, '${MessageEvent.dismiss}:back:');
    expect(find.byType(GuidanceView), findsNothing);
    expectNothingEscaped(tester);
  });

  messageTest('Escape closes a spotlight', (tester, kit) async {
    await tester.pumpWidget(page(kit));
    await kit.settle();
    final shown = await show(tester, kit, 'spotlight', {
      'schema_version': 2,
      'design_mode': 'custom',
      'root': bubble('t_one'),
      'anchor': {'name': 'deposit_button'},
    });
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await kit.settle();
    expect(shown.types.last, '${MessageEvent.dismiss}:back:');
  });

  Map<String, Object?> tour() => {
        'schema_version': 2,
        'design_mode': 'custom',
        'steps': [
          {'id': 's1', 'anchor': {'name': 'deposit_button'}, 'root': bubble('t_one')},
          {'id': 's2', 'anchor': {'name': 'balance_card', 'placement': 'above'}, 'root': bubble('t_two')},
        ],
        'controls': {'next': 't_next', 'back': 't_back', 'skip': 't_skip', 'done': 't_done', 'counter': true},
      };

  messageTest('coach marks go step by step with a counter, Back from step 2, and Done at the end', (tester, kit) async {
    await tester.pumpWidget(page(kit));
    await kit.settle();
    final shown = await show(tester, kit, 'coach_marks', tour());
    expect(spoken(tester), containsAll(['Deposit here', '1 / 2', 'Skip', 'Next']));
    expect(spoken(tester), isNot(contains('Back')));
    await tester.pump(const Duration(seconds: 1));
    expect(shown.types, containsAllInOrder(['${MessageEvent.view}::', '${MessageEvent.slideView}::s1']));

    await tester.tap(find.bySemanticsLabel('Next'));
    await kit.settle();
    expect(spoken(tester), containsAll(['Your balance', '2 / 2', 'Back', 'Done']));
    await tester.pump(const Duration(seconds: 1));
    expect(shown.types.last, '${MessageEvent.slideView}::s2');
    expect(shown.types.where((t) => t.startsWith('${MessageEvent.view}:')), hasLength(1));
    await tester.tap(find.bySemanticsLabel('Back'));
    await kit.settle();
    expect(spoken(tester), containsAll(['Deposit here', '1 / 2']));
    await tester.tap(find.bySemanticsLabel('Next'));
    await kit.settle();

    await tester.tap(find.bySemanticsLabel('Done'));
    await kit.settle();
    expect(shown.types.last, '${MessageEvent.dismiss}:done:s2');
    expectNothingEscaped(tester);
  });

  messageTest('Skip ends the tour', (tester, kit) async {
    await tester.pumpWidget(page(kit));
    await kit.settle();
    final shown = await show(tester, kit, 'coach_marks', tour());
    await tester.tap(find.bySemanticsLabel('Skip'));
    await kit.settle();
    expect(shown.types.last, '${MessageEvent.dismiss}:skip:s1');
  });

  messageTest('a step whose anchor is gone ends the tour there, reported as not found', (tester, kit) async {
    await tester.pumpWidget(page(kit));
    await kit.settle();
    final shown = await show(tester, kit, 'coach_marks', tour());
    await tester.pumpWidget(page(kit, second: false));
    await kit.settle();
    await tester.tap(find.bySemanticsLabel('Next'));
    await kit.settle();
    final skipped = shown.events.last;
    expect(skipped.type, MessageEvent.skipped);
    expect(skipped.reason, 'anchor_not_found');
    expect(skipped.detail, 'balance_card');
    expect(skipped.slideId, 's2');
    expect(find.byType(GuidanceView), findsNothing);
    expectNothingEscaped(tester);
  });

  messageTest('reduced motion: no fade', (tester, kit) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(page(kit));
    await kit.settle();
    await show(tester, kit, 'tooltip', {
      'schema_version': 2,
      'design_mode': 'custom',
      'root': bubble('t_one'),
      'anchor': {'name': 'deposit_button'},
    });
    final fade = tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity));
    expect(fade.duration, Duration.zero);
  });

  messageTest('the add-on report names the formats once per app and add-on version', (tester, kit) async {
    final runtime = GuidanceRuntime(kit.runtime)..version = ClikgateGuidance.version;
    kit.transport.answer = (_) => HttpAnswer(404, Uint8List.fromList(utf8.encode('{"code":"installation_unknown"}')));
    await runtime.reportAddon();
    expect(kit.transport.sent.where((s) => s.address.path == '/v1/sdk/inapp/addons'), hasLength(1));
    // Not recorded yet: sent again at the next open
    await runtime.reportAddon();
    kit.transport.answer = (_) => HttpAnswer(200, Uint8List.fromList(utf8.encode('{"ok":true,"recorded":true}')));
    await runtime.reportAddon();
    await runtime.reportAddon();
    final sent = kit.transport.sent.where((s) => s.address.path == '/v1/sdk/inapp/addons').toList();
    expect(sent, hasLength(3));
    final body = jsonDecode(utf8.decode(sent.last.body!)) as Map<String, Object?>;
    expect(body, {'addon': 'guidance_widgets', 'version': ClikgateGuidance.version, 'capabilities': guidanceFormats});
    expect(sent.last.headers['Clikgate-Installation-Id'], isNotEmpty);
  });
}
