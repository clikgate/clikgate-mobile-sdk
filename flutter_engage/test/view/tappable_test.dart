import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

Map<String, Object?> _tap(Map<String, Object?> action, String label, [String? effect]) => {
      'tap': {'action': action, 'label': label, if (effect != null) 'press_effect': effect},
    };

const Map<String, Object?> _help = {'type': 'custom', 'key': 'open_help'};
const Map<String, Object?> _offers = {'type': 'custom', 'key': 'open_offers'};
const ActionPolicy _policy = ActionPolicy(customKeys: ['open_help', 'open_offers']);

Map<String, Object?> _layout(List<Map<String, Object?>> children, {Map<String, Object?>? rootStyle, Map<String, Object?>? extra}) =>
    cardLayout(children: children, rootStyle: rootStyle, extra: {'schema_version': 2, ...?extra});

const Map<String, String> _texts = {
  't_title': 'December offer',
  't_body': 'Fund your wallet before Friday.',
  't_go': 'Got it',
  'l_help': 'Open help',
  'l_offer': 'Open the December offer',
};

/// How much of itself the block named [label] shows: 1, or less while a finger is on it.
double _shown(WidgetTester tester, String label) {
  var opacity = 1.0;
  for (final widget in tester.widgetList<Opacity>(find.ancestor(of: find.bySemanticsLabel(label), matching: find.byType(Opacity)))) {
    opacity *= widget.opacity;
  }
  for (final widget in tester.widgetList<Opacity>(find.descendant(of: find.bySemanticsLabel(label), matching: find.byType(Opacity)))) {
    opacity *= widget.opacity;
  }
  return opacity;
}

/// Any block of a message can take a tap: where it answers, how it shows a finger, and what a screen reader says.
void main() {
  messageTest('a tappable text and a tappable card each run their own action and are read as buttons with their names',
      (tester, kit) async {
    kit.performer.closes = false;
    kit.source.places['home_top'] = one(requestOf('iam_tap',
        layout: _layout([
          {'id': 'title', 'type': 'heading', 'text': 't_title', ..._tap(_offers, 'l_offer')},
          {
            'id': 'card',
            'type': 'container',
            'style': {'background': '#EEF2FF', 'padding': 12},
            ..._tap(_help, 'l_help'),
            'children': [
              {'id': 'body', 'type': 'text', 'text': 't_body'},
            ],
          },
          {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
        ]),
        texts: _texts,
        policy: _policy));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 400)]));
    await kit.settle();
    // One node for each tappable thing, named by its label; what a tappable card holds is part of it
    expect(spoken(tester), containsAllInOrder(<String>['Open the December offer', 'Open help', 'Got it']));
    expect(spoken(tester), isNot(contains('Fund your wallet before Friday.')));
    for (final label in ['Open the December offer', 'Open help', 'Got it']) {
      expect(tester.getSemantics(find.bySemanticsLabel(label)).flagsCollection.isButton, isTrue, reason: label);
    }
    await tester.tap(find.bySemanticsLabel('Open the December offer'), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 4));
    await tester.tap(find.bySemanticsLabel('Open help'), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 4));
    await tester.tap(find.bySemanticsLabel('Got it'), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 4));
    expect(kit.performer.done, ['custom open_offers', 'custom open_help', 'close']);
    expect(kit.heard.of('tapped'), [
      'tapped iam_tap #1 title custom',
      'tapped iam_tap #1 card custom',
      'tapped iam_tap #1 go close',
    ]);
    // A screen reader's own tap does the same
    tester.semantics.tap(find.semantics.byLabel('Open help'));
    await tester.pump(const Duration(seconds: 4));
    expect(kit.performer.done.last, 'custom open_help');
    expectNothingEscaped(tester);
  });

  messageTest('a small tappable icon is drawn as its design says and answers in 44 logical pixels around it',
      (tester, kit) async {
    tester.view.physicalSize = const Size(360 * 3, 700 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    kit.performer.closes = false;
    kit.source.places['home_top'] = one(requestOf('iam_icon',
        layout: _layout([
          {'id': 'title', 'type': 'heading', 'text': 't_title'},
          {'id': 'body', 'type': 'text', 'text': 't_body'},
          {'id': 'help', 'type': 'icon', 'name': 'info', 'style': {'size': 'small'}, ..._tap(_help, 'l_help')},
          {'id': 'more', 'type': 'text', 'text': 't_body'},
        ], rootStyle: {'background': '#FFFFFF', 'padding': 16, 'spacing': 20}),
        texts: _texts,
        policy: _policy));
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => ClikgateMessagesHost(child: child!),
      home: const Scaffold(body: ClikgatePlace('home_top')),
    ));
    await kit.settle();
    final box = tester.getRect(find.bySemanticsLabel('Open help'));
    expect(box.width, lessThan(30), reason: 'its drawn box is the design\'s');
    final reach = (44 - box.height) / 2;
    Future<int> tapsAt(Offset at) async {
      final before = kit.performer.done.length;
      await tester.tapAt(at);
      await tester.pump(const Duration(seconds: 4));
      return kit.performer.done.length - before;
    }

    expect(await tapsAt(box.center), 1);
    expect(await tapsAt(Offset(box.center.dx, box.top - reach + 2)), 1);
    expect(await tapsAt(Offset(box.center.dx, box.bottom + reach - 2)), 1);
    expect(await tapsAt(Offset(box.right + reach - 2, box.center.dy)), 1);
    // No further out than a finger needs, and never outside the message
    expect(await tapsAt(Offset(box.center.dx, box.top - reach - 3)), 0);
    expect(await tapsAt(Offset(box.right + reach + 3, box.center.dy)), 0);
    expect(kit.performer.done, everyElement('custom open_help'));
  });

  messageTest('two small tappable things side by side share the space between them: each tap has one meaning',
      (tester, kit) async {
    tester.view.physicalSize = const Size(360 * 3, 700 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    kit.performer.closes = false;
    kit.source.places['home_top'] = one(requestOf('iam_two',
        layout: _layout([
          {
            'id': 'row',
            'type': 'container',
            'direction': 'horizontal',
            'style': {'spacing': 4},
            'children': [
              {'id': 'a', 'type': 'icon', 'name': 'info', ..._tap(_help, 'l_help')},
              {'id': 'b', 'type': 'icon', 'name': 'gift', ..._tap(_offers, 'l_offer')},
            ],
          },
        ]),
        texts: _texts,
        policy: _policy));
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => ClikgateMessagesHost(child: child!),
      home: const Scaffold(body: ClikgatePlace('home_top')),
    ));
    await kit.settle();
    final a = tester.getRect(find.bySemanticsLabel('Open help'));
    final b = tester.getRect(find.bySemanticsLabel('Open the December offer'));
    final middle = (a.right + b.left) / 2;
    await tester.tapAt(Offset(middle - 1, a.center.dy));
    await tester.pump(const Duration(seconds: 4));
    await tester.tapAt(Offset(middle + 1, a.center.dy));
    await tester.pump(const Duration(seconds: 4));
    expect(kit.performer.done, ['custom open_help', 'custom open_offers']);
  });

  messageTest('a tappable block is drawn fainter while a finger is on it, unless its design says none; a button keeps its look',
      (tester, kit) async {
    kit.performer.closes = false;
    kit.source.places['home_top'] = one(requestOf('iam_press',
        layout: _layout([
          {'id': 'title', 'type': 'heading', 'text': 't_title', ..._tap(_offers, 'l_offer')},
          {'id': 'body', 'type': 'text', 'text': 't_body', ..._tap(_help, 'l_help', 'none')},
          {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
        ]),
        texts: _texts,
        policy: _policy));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 400)]));
    await kit.settle();
    expect(_shown(tester, 'Open the December offer'), 1);
    var finger = await tester.startGesture(tester.getCenter(find.bySemanticsLabel('Open the December offer')));
    await tester.pump(const Duration(milliseconds: 150));
    expect(_shown(tester, 'Open the December offer'), MessageSurface.pressedOpacity);
    expect(_shown(tester, 'Open help'), 1, reason: 'only the one under the finger');
    await finger.up();
    await tester.pump();
    expect(_shown(tester, 'Open the December offer'), 1);
    await tester.pump(const Duration(seconds: 4));

    finger = await tester.startGesture(tester.getCenter(find.bySemanticsLabel('Open help')));
    await tester.pump(const Duration(milliseconds: 150));
    expect(_shown(tester, 'Open help'), 1, reason: 'its design switched the effect off');
    await finger.up();
    await tester.pump(const Duration(seconds: 4));

    finger = await tester.startGesture(tester.getCenter(find.bySemanticsLabel('Got it')));
    await tester.pump(const Duration(milliseconds: 150));
    expect(_shown(tester, 'Got it'), 1);
    // A finger that slides away is no tap, and the block is as it was
    await finger.moveBy(const Offset(0, 80));
    await tester.pump();
    await finger.up();
    await tester.pump(const Duration(seconds: 4));
    expect(kit.performer.done, ['custom open_offers', 'custom open_help']);
  });

  messageTest('a tappable card dims with everything it holds', (tester, kit) async {
    kit.performer.closes = false;
    kit.source.places['home_top'] = one(requestOf('iam_card',
        layout: _layout([
          {
            'id': 'card',
            'type': 'container',
            'style': {'background': '#EEF2FF', 'padding': 12},
            ..._tap(_help, 'l_help'),
            'children': [
              {'id': 'body', 'type': 'text', 'text': 't_body'},
            ],
          },
          {'id': 'title', 'type': 'heading', 'text': 't_title'},
        ]),
        texts: _texts,
        policy: _policy));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 400)]));
    await kit.settle();
    int dimmed() => tester
        .widgetList<Opacity>(find.descendant(of: find.byType(MessageSurface), matching: find.byType(Opacity)))
        .where((widget) => widget.opacity == MessageSurface.pressedOpacity)
        .length;
    expect(dimmed(), 0);
    final finger = await tester.startGesture(tester.getCenter(find.bySemanticsLabel('Open help')));
    await tester.pump(const Duration(milliseconds: 150));
    expect(dimmed(), 2, reason: 'the card and the text inside it');
    await finger.up();
    await tester.pump(const Duration(seconds: 4));
    expect(dimmed(), 0);
  });

  messageTest('an action that fails its check leaves only that element not tappable: the message shows, and it is said',
      (tester, kit) async {
    kit.performer.closes = false;
    kit.source.places['home_top'] = one(requestOf('iam_part',
        layout: _layout([
          // A page on a plain http address: no message may open that
          {'id': 'title', 'type': 'heading', 'text': 't_title', ..._tap({'type': 'web', 'url': 'http://example.org/x'}, 'l_offer')},
          // A kind of action this version has never heard of
          {'id': 'body', 'type': 'text', 'text': 't_body', ..._tap({'type': 'teleport', 'to': 'mars'}, 'l_offer')},
          {'id': 'help', 'type': 'icon', 'name': 'info', ..._tap(_help, 'l_help')},
          {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
        ]),
        texts: _texts,
        policy: _policy));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 400)]));
    await kit.settle();
    expect(find.byType(MessageSurface), findsOneWidget, reason: 'the message is still worth showing');
    expect(spoken(tester), containsAllInOrder(<String>['December offer', 'Fund your wallet before Friday.', 'Open help', 'Got it']));
    expect(tester.getSemantics(find.bySemanticsLabel('December offer')).flagsCollection.isButton, isFalse);
    await tester.tap(find.bySemanticsLabel('December offer'), warnIfMissed: false);
    await tester.tap(find.bySemanticsLabel('Fund your wallet before Friday.'), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 4));
    expect(kit.performer.done, isEmpty);
    await tester.tap(find.bySemanticsLabel('Open help'), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 4));
    expect(kit.performer.done, ['custom open_help']);
    expect(reasonsFor(kit, 'iam_part'), unorderedEquals(<String>['action_unsafe', 'unknown_action']));
    expect(kit.heard.of('hidden'), isEmpty);
    expectNothingEscaped(tester);
  });

  messageTest('a tap this version can\'t read is not a tap: the block is drawn like any other', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_odd',
        layout: _layout([
          {'id': 'title', 'type': 'heading', 'text': 't_title', 'tap': {'action': _help, 'label': 'l_help', 'haptic': 'light'}},
          {'id': 'body', 'type': 'text', 'text': 't_body'},
        ]),
        texts: _texts,
        policy: _policy));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 400)]));
    await kit.settle();
    expect(spoken(tester), containsAllInOrder(<String>['December offer', 'Fund your wallet before Friday.']));
    await tester.tap(find.bySemanticsLabel('December offer'), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 4));
    expect(kit.performer.done, isEmpty);
    expect(reasonsFor(kit, 'iam_odd'), ['unknown_field']);
  });

  messageTest('a button that may not be opened still stops the whole message, as before', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_bad',
        layout: _layout([
          {'id': 'title', 'type': 'heading', 'text': 't_title', ..._tap(_help, 'l_help')},
          {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'web', 'url': 'http://example.org/x'}},
        ]),
        texts: _texts,
        policy: _policy));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 400)]));
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(reasonsFor(kit, 'iam_bad'), ['action_unsafe']);
  });

  messageTest('a tap beside every tap area is the whole message\'s, read out under the name the layout gives it',
      (tester, kit) async {
    kit.performer.closes = false;
    kit.source.places['home_top'] = one(requestOf('iam_whole',
        layout: _layout([
          {'id': 'title', 'type': 'heading', 'text': 't_title'},
          {'id': 'body', 'type': 'text', 'text': 't_body'},
          {'id': 'help', 'type': 'icon', 'name': 'info', ..._tap(_help, 'l_help')},
        ], extra: {
          'tap_action': _offers,
          'tap_label': 'l_offer'
        }),
        texts: _texts,
        policy: _policy));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 400)]));
    await kit.settle();
    expect(spoken(tester), containsAllInOrder(<String>['Open the December offer', 'December offer', 'Open help']));
    await tester.tap(find.bySemanticsLabel('Fund your wallet before Friday.'), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 4));
    await tester.tap(find.bySemanticsLabel('Open help'), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 4));
    expect(kit.performer.done, ['custom open_offers', 'custom open_help']);
    expect(kit.heard.of('tapped'), ['tapped iam_whole #1 - custom', 'tapped iam_whole #1 help custom']);
  });

  messageTest('a tappable block is reached with a keyboard, and Enter taps it', (tester, kit) async {
    kit.performer.closes = false;
    kit.source.places['home_top'] = one(requestOf('iam_keys',
        layout: _layout([
          {'id': 'title', 'type': 'heading', 'text': 't_title', ..._tap(_offers, 'l_offer')},
        ]),
        texts: _texts,
        policy: _policy));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 400)]));
    await kit.settle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(seconds: 4));
    expect(kit.performer.done, ['custom open_offers']);
  });
}
