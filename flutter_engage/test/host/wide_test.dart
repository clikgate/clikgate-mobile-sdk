import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

/// The colour boxes of the add-on that are exactly [color], largest first.
List<Rect> _filled(WidgetTester tester, Color color) {
  final out = <Rect>[
    for (final element in find.byWidgetPredicate((widget) => widget is ColoredBox && widget.color == color).evaluate())
      tester.getRect(find.byElementPredicate((candidate) => candidate == element)),
  ];
  out.sort((a, b) => (b.width * b.height).compareTo(a.width * a.height));
  return out;
}

Map<String, Object?> _tall(int headings, {String mode = 'custom'}) => cardLayout(mode: mode, children: [
      for (var i = 0; i < headings; i++) {'id': 'h$i', 'type': 'heading', 'text': 't_title', 'style': mode == 'custom' ? {'font_size': 40} : null},
    ]);

/// Tablets, a phone held sideways, split screen and resized windows: every kind of message has a widest, sits in
/// the middle on its own colour, scrolls when it is taller than its room, and follows the window.
void main() {
  void window(WidgetTester tester, double width, double height) {
    tester.view.physicalSize = Size(width * 3, height * 3);
    addTearDown(tester.view.resetPhysicalSize);
  }

  messageTest('on a tablet a bottom sheet is 640 wide at most, in the middle, its design frame 540 on the sheet\'s colour',
      (tester, kit) async {
    window(tester, 1024, 768);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_sheet', format: 'bottom_sheet')));
    await kit.settle();
    final surface = tester.getRect(find.byType(MessageSurface));
    expect(surface.width, 540);
    expect(surface.center.dx, 512);
    expect(surface.bottom, 768);
    // The sheet itself: the card's own white, 640 wide, as tall as the message
    final sheet = _filled(tester, const Color(0xFFFFFFFF)).first;
    expect([sheet.left, sheet.width, sheet.bottom, sheet.height], [192, 640, 768, surface.height]);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
  });

  messageTest('a "Match my app" sheet is laid out at the sheet\'s width, and a dialog is 480 wide at most', (tester, kit) async {
    window(tester, 1024, 768);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_sheet', format: 'bottom_sheet', layout: cardLayout(mode: 'match_app'))));
    await kit.settle();
    expect(tester.getRect(find.byType(MessageSurface)).width, 640);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_dialog', format: 'dialog', layout: cardLayout(mode: 'match_app'))));
    await kit.settle();
    final dialog = tester.getRect(find.byType(MessageSurface));
    expect(dialog.width, 480);
    expect(dialog.center, const Offset(512, 384));
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
  });

  messageTest('a full-screen message fills the window with its own colour, its column 600 wide in the middle, from the top',
      (tester, kit) async {
    window(tester, 1024, 768);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_full',
        format: 'full_screen', layout: cardLayout(rootStyle: {'background': '#102030', 'padding': 16}))));
    await kit.settle();
    final surface = tester.getRect(find.byType(MessageSurface));
    expect([surface.width, surface.center.dx, surface.top], [540, 512, 0]);
    expect(_filled(tester, const Color(0xFF102030)).first, const Rect.fromLTWH(0, 0, 1024, 768));
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
    // In "Match my app" the column is the frame: 600 wide, on the theme's surface
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_match', format: 'full_screen', layout: cardLayout(mode: 'match_app'))));
    await kit.settle();
    expect(tester.getRect(find.byType(MessageSurface)).width, 600);
    expect(_filled(tester, const Color(0xFFFFFFFF)).first, const Rect.fromLTWH(0, 0, 1024, 768));
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
  });

  messageTest('a bottom sheet takes nine tenths of the window\'s height at most, and scrolls inside that', (tester, kit) async {
    window(tester, 390, 844);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_tall', format: 'bottom_sheet', layout: _tall(25))));
    await kit.settle();
    expect(kit.runtime.overlay.up!.fits, isFalse);
    final list = tester.getRect(find.descendant(of: find.byType(ClikgateMessagesHost), matching: find.byType(ListView)).last);
    expect(list.height, closeTo(0.9 * 844, 0.01));
    expect(list.bottom, 844);
    // It starts at its top, and scrolls
    final top = tester.getTopLeft(find.byType(MessageSurface)).dy;
    expect(top, closeTo(844 - 0.9 * 844, 0.01));
    await tester.dragFrom(const Offset(195, 600), const Offset(0, -300));
    await kit.settle();
    expect(tester.getTopLeft(find.byType(MessageSurface)).dy, lessThan(top - 200));
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
    // One that fits is as tall as it is
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_short', format: 'bottom_sheet')));
    await kit.settle();
    expect(kit.runtime.overlay.up!.fits, isTrue);
    expect(tester.getRect(find.byType(MessageSurface)).height, lessThan(300));
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
  });

  messageTest('with the phone held sideways a dialog keeps its margins and a full-screen message scrolls when it is taller',
      (tester, kit) async {
    window(tester, 844, 390);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_dialog', format: 'dialog', layout: _tall(20))));
    await kit.settle();
    expect(kit.runtime.overlay.up!.fits, isFalse);
    var list = tester.getRect(find.descendant(of: find.byType(ClikgateMessagesHost), matching: find.byType(ListView)).last);
    expect([list.top, list.height], [24, 390 - 48]);
    expect(list.width, 480);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_full', format: 'full_screen', layout: _tall(20))));
    await kit.settle();
    expect(kit.runtime.overlay.up!.fits, isFalse);
    list = tester.getRect(find.descendant(of: find.byType(ClikgateMessagesHost), matching: find.byType(ListView)).last);
    expect([list.top, list.height], [0, 390]);
    expect(tester.getRect(find.byType(MessageSurface)).width, 540);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
  });

  messageTest('the window, not the device: made narrower in split screen, a pop-up is drawn again for what it has now',
      (tester, kit) async {
    window(tester, 1024, 768);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_dialog', format: 'dialog', layout: cardLayout(mode: 'match_app'))));
    await kit.settle();
    expect(tester.getRect(find.byType(MessageSurface)).width, 480);
    tester.view.physicalSize = const Size(340 * 3, 768 * 3);
    await kit.settle();
    await kit.settle();
    expect(tester.getRect(find.byType(MessageSurface)).width, 340 - 48);
    expect(kit.heard.of('shown'), ['shown iam_dialog #1'], reason: 'the same showing');
    expect(kit.heard.of('redrawn'), ['redrawn iam_dialog #1']);
    tester.view.physicalSize = const Size(700 * 3, 768 * 3);
    await kit.settle();
    await kit.settle();
    expect(tester.getRect(find.byType(MessageSurface)).width, 480);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
    expect(Safety.live, isEmpty);
  });

  messageTest('what the system\'s bars and cut-outs take at the sides is not the window\'s', (tester, kit) async {
    window(tester, 600, 400);
    tester.view.padding = const FakeViewPadding(left: 50 * 3, right: 50 * 3);
    addTearDown(tester.view.resetPadding);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_sheet', format: 'bottom_sheet', layout: cardLayout(mode: 'match_app'))));
    await kit.settle();
    final sheet = tester.getRect(find.byType(MessageSurface));
    expect([sheet.left, sheet.width], [50, 500]);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
  });

  messageTest('in a wide place a banner is drawn in a column 600 wide at most, in the middle; beside it the app shows',
      (tester, kit) async {
    window(tester, 1024, 768);
    kit.source.places['match'] = one(requestOf('iam_match', layout: cardLayout(mode: 'match_app')));
    kit.source.places['custom'] =
        one(requestOf('iam_custom', layout: cardLayout(rootStyle: {'background': '#FFF4E5', 'padding': 16})));
    kit.source.places['picture'] = one(requestOf('iam_plain', layout: cardLayout(rootStyle: {'padding': 16})));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('match'), ClikgatePlace('custom'), ClikgatePlace('picture')]));
    await kit.settle();
    final surfaces = [for (final element in find.byType(MessageSurface).evaluate()) tester.getRect(find.byElementPredicate((e) => e == element))];
    expect([surfaces[0].width, surfaces[0].center.dx], [600, 512]);
    expect([surfaces[1].width, surfaces[1].center.dx], [540, 512]);
    // The design frame is narrower than its column: the 30 on each side are the message's own colour
    final column = _filled(tester, const Color(0xFFFFF4E5)).first;
    expect([column.left, column.width, column.height], [212, 600, surfaces[1].height]);
    // A design without one colour of its own has nothing drawn around it
    expect(surfaces[2].width, 540);
    expect(find.ancestor(of: find.byType(MessageSurface).at(2), matching: find.byType(ColoredBox)).evaluate().where((element) {
      final box = tester.getRect(find.byElementPredicate((e) => e == element));
      return box.width == 600;
    }), isEmpty);
  });
}
