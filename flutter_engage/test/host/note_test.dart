import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/layout/styles.dart' show MessageTheme;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

/// The add-on's own words. The note a paired preview phone shows for a message made for a place: a small card at
/// the bottom of the screen in the app's colours and font, never the text style around the host (in a MaterialApp
/// the framework's error style, underlined in yellow), and never a dimmed screen. The question it asks before a
/// phone is paired: in the app's font and a text style of its own, each answer one node for a screen reader.
void main() {
  const said = 'This message appears on home (home_top)';
  const show = 'Show it here';

  /// A phone of 390 by 844 with a notch and a home bar.
  void phone(WidgetTester tester) {
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
    addTearDown(tester.view.reset);
  }

  /// The app's page: a touch anywhere on it is counted.
  Widget page(void Function() touched) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: touched,
        child: const SizedBox.expand(child: Text('the app', textDirection: TextDirection.ltr)),
      );

  final apps = <String, Widget Function(Kit kit, Widget page)>{
    'MaterialApp': (kit, page) => MaterialApp(
          navigatorObservers: [kit.runtime.routes],
          builder: (_, child) => ClikgateMessagesHost(child: child!),
          home: Scaffold(body: page),
        ),
    'CupertinoApp': (kit, page) => CupertinoApp(
          navigatorObservers: [kit.runtime.routes],
          builder: (_, child) => ClikgateMessagesHost(child: child!),
          home: CupertinoPageScaffold(child: page),
        ),
    'WidgetsApp': (kit, page) => WidgetsApp(
          color: const Color(0xFF000000),
          builder: (_, __) => ClikgateMessagesHost(child: page),
        ),
  };

  Future<void> paired(Kit kit) async {
    await kit.runtime.gate.pairing();
    await kit.runtime.gate.paired();
  }

  Finder card() => find.ancestor(of: find.text(said), matching: find.byType(DecoratedBox)).first;
  Color cardColour(WidgetTester tester) => (tester.widget<DecoratedBox>(card()).decoration as BoxDecoration).color!;
  TextStyle painted(WidgetTester tester, String text) => tester.renderObject<RenderParagraph>(find.text(text)).text.style!;

  for (final app in apps.entries) {
    messageTest('under a ${app.key} the note is a small card at the bottom in its own text style, and covers nothing',
        (tester, kit) async {
      phone(tester);
      kit.runtime.meter.family = 'Inter';
      var touched = 0;
      var asked = 0;
      await tester.pumpWidget(app.value(kit, page(() => touched++)));
      await paired(kit);
      kit.runtime.overlay.showNote(PreviewNote(said, show, () => asked++));
      await kit.settle();
      expect(find.text(said), findsOneWidget);

      // The text style is the note's own, from the app's theme as the add-on knows it, never the one around the
      // host (a MaterialApp's is its error style: red, monospace, a yellow double underline)
      final own = DefaultTextStyle.of(tester.element(find.text(said))).style;
      expect(own.inherit, isFalse);
      expect(own.color, const Color(0xFF111827));
      expect(own.fontFamily, 'Inter');
      expect(own.fontSize, 14);
      expect(own.decoration, isNull);
      expect(own, isNot(const DefaultTextStyle.fallback().style));
      for (final text in [said, show]) {
        final style = painted(tester, text);
        expect(style.decoration, isNull, reason: text);
        expect(style.decorationColor, isNull, reason: text);
        expect(style.fontFamily, 'Inter', reason: text);
      }
      expect(painted(tester, said).color, const Color(0xFF111827));
      expect(painted(tester, show).color, const Color(0xFF2563EB));
      expect(painted(tester, show).fontWeight, FontWeight.w700);

      // A small card at the bottom, inside the safe area: not a screen-sized box with the words in its middle
      final box = tester.getRect(card());
      expect(box.height, lessThan(100));
      expect(box.bottom, 844 - 34 - 12);
      expect(box.left, greaterThanOrEqualTo(12));
      expect(box.right, lessThanOrEqualTo(390 - 12));
      expect(tester.getRect(find.text(said)).center.dy, closeTo(box.center.dy, 12));
      expect(cardColour(tester), const Color(0xFFFFFFFF));

      // Nothing dims the app or takes its touches: a touch above the card reaches the app
      expect(
          find.descendant(
              of: find.byType(ValueListenableBuilder<PreviewNote?>),
              matching: find.byWidgetPredicate((widget) => widget is ModalBarrier || widget is ColoredBox)),
          findsNothing);
      await tester.tapAt(const Offset(195, 300));
      await tester.tapAt(Offset(195, box.top - 4));
      expect(touched, 2);
      expect(kit.runtime.overlay.note, isNotNull);

      await tester.tap(find.text(show));
      await kit.settle();
      expect(asked, 1);
      expect(find.text(said), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  messageTest('the note takes the app\'s colours, light or dark as the phone is set or as the app says',
      (tester, kit) async {
    phone(tester);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await paired(kit);
    final theme = MessageTheme(
      light: const [0xFF0050AA, 0xFF0F766E, 0xFFFFF8E1, 0xFF3E2723, 0xFFF59E0B, 0xFFFFFFFF, 0xFF6B7280],
      dark: const [0xFF90CAF9, 0xFF2DD4BF, 0xFF263238, 0xFFECEFF1, 0xFFFBBF24, 0xFF0B1220, 0xFF9CA3AF],
    );

    Future<void> expectColours(PreviewNote note, int surface, int text, int primary, String why) async {
      kit.runtime.overlay.showNote(note);
      await kit.settle();
      expect(cardColour(tester), Color(surface), reason: why);
      expect(DefaultTextStyle.of(tester.element(find.text(said))).style.color, Color(text), reason: why);
      expect(painted(tester, show).color, Color(primary), reason: why);
      kit.runtime.overlay.hideNote();
      await kit.settle();
    }

    final neutral = PreviewNote(said, show, () {});
    final given = PreviewNote(said, show, () {}, theme);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await expectColours(neutral, 0xFFFFFFFF, 0xFF111827, 0xFF2563EB, 'neutral, light');
    await expectColours(given, 0xFFFFF8E1, 0xFF3E2723, 0xFF0050AA, 'the app\'s, light');
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await expectColours(neutral, 0xFF1F2937, 0xFFF9FAFB, 0xFF60A5FA, 'neutral, dark');
    await expectColours(given, 0xFF263238, 0xFFECEFF1, 0xFF90CAF9, 'the app\'s, dark');
    // The app's own word for light or dark wins over the phone's
    kit.runtime.appearance = 1;
    await expectColours(given, 0xFFFFF8E1, 0xFF3E2723, 0xFF0050AA, 'always light');
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    kit.runtime.appearance = 2;
    await expectColours(given, 0xFF263238, 0xFFECEFF1, 0xFF90CAF9, 'always dark');
    expect(tester.takeException(), isNull);
  });

  messageTest('a screen reader hears the note when it comes, can dismiss it, and finds a button of at least 44 by 44',
      (tester, kit) async {
    phone(tester);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await paired(kit);
    var asked = 0;
    kit.runtime.overlay.showNote(PreviewNote(said, show, () => asked++));
    await kit.settle();

    final note = tester.getSemantics(find.text(said));
    final data = note.getSemanticsData();
    expect(data.label, said);
    expect(data.flagsCollection.isLiveRegion, isTrue);
    expect(data.hasAction(SemanticsAction.dismiss), isTrue);
    final button = tester.getSemantics(find.text(show)).getSemanticsData();
    expect(button.label, show);
    expect(button.flagsCollection.isButton, isTrue);
    expect(button.hasAction(SemanticsAction.tap), isTrue);
    final target = tester.getSize(find.ancestor(of: find.text(show), matching: find.byType(GestureDetector)).first);
    expect(target.width, greaterThanOrEqualTo(44));
    expect(target.height, greaterThanOrEqualTo(44));

    note.owner!.performAction(note.id, SemanticsAction.dismiss);
    await kit.settle();
    expect(kit.runtime.overlay.note, isNull);
    expect(find.text(said), findsNothing);
    expect(asked, 0, reason: 'dismissing it shows nothing');
  });

  messageTest('the note goes by itself: after 8 seconds, after 4 when its place is in front, never with a screen reader on',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await paired(kit);
    final overlay = kit.runtime.overlay;

    overlay.showNote(PreviewNote(said, show, () {}));
    await kit.settle(const Duration(seconds: 7));
    expect(overlay.note, isNotNull);
    await kit.settle(const Duration(seconds: 2));
    expect(overlay.note, isNull);

    overlay.showNote(PreviewNote(said, show, () {}, null, true));
    await kit.settle(const Duration(seconds: 3));
    expect(overlay.note, isNotNull);
    await kit.settle(const Duration(seconds: 2));
    expect(overlay.note, isNull);

    // Nothing moves on the way in or out: with animations switched off it is the same note
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true, disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    overlay.showNote(PreviewNote(said, show, () {}, null, true));
    await tester.pump();
    expect(find.text(said), findsOneWidget, reason: 'there at its first frame');
    await kit.settle(const Duration(seconds: 30));
    expect(overlay.note, isNotNull, reason: 'a screen reader user may need longer than any time limit');
    await tester.tap(find.text(show));
    await kit.settle();
    expect(overlay.note, isNull);
  });

  Question pairing(List<bool> answers) =>
      Question('Pair this phone?', 'Example will show drafts on this phone.', 'Pair', 'Not now', answers.add);

  for (final app in apps.entries) {
    messageTest('under a ${app.key} the question is in its own text style, and its answers are read with their words',
        (tester, kit) async {
      phone(tester);
      kit.runtime.meter.family = 'Inter';
      final answers = <bool>[];
      await tester.pumpWidget(app.value(kit, page(() {})));
      expect(kit.runtime.overlay.ask(pairing(answers)), isTrue);
      await tester.pump();

      final own = DefaultTextStyle.of(tester.element(find.text('Pair this phone?'))).style;
      expect(own.inherit, isFalse);
      expect(own.color, const Color(0xFF111827));
      expect(own.fontFamily, 'Inter');
      expect(own.fontSize, 14);
      expect(own.decoration, isNull);
      expect(own, isNot(const DefaultTextStyle.fallback().style));
      for (final text in ['Pair this phone?', 'Example will show drafts on this phone.', 'Pair', 'Not now']) {
        final style = painted(tester, text);
        expect(style.decoration, isNull, reason: text);
        expect(style.decorationColor, isNull, reason: text);
        expect(style.fontFamily, 'Inter', reason: text);
      }
      expect(painted(tester, 'Pair this phone?').fontWeight, FontWeight.w700);
      expect(painted(tester, 'Pair this phone?').fontSize, 16);
      expect(painted(tester, 'Example will show drafts on this phone.').fontWeight, isNot(FontWeight.w900));
      expect(painted(tester, 'Pair').color, const Color(0xFF2563EB));
      expect(painted(tester, 'Not now').color, const Color(0xFF6B7280));

      for (final label in ['Pair', 'Not now']) {
        final button = tester.getSemantics(find.text(label)).getSemanticsData();
        expect(button.label, label);
        expect(button.flagsCollection.isButton, isTrue, reason: label);
        expect(button.hasAction(SemanticsAction.tap), isTrue, reason: label);
        final target = tester.getSize(find.ancestor(of: find.text(label), matching: find.byType(GestureDetector)).first);
        expect(target.width, greaterThanOrEqualTo(44), reason: label);
        expect(target.height, greaterThanOrEqualTo(44), reason: label);
      }
      await tester.tap(find.text('Pair'));
      await tester.pump();
      expect(answers, [true]);
      await kit.settle();
      expect(tester.takeException(), isNull);
    });
  }
}
