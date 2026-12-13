import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

/// What lies behind a full-screen message: its own colour over the whole window when it has one, else the
/// dimmed app around its column (as on Android), the column itself on the theme's surface.
void main() {
  const dim = Color(0x73000000);

  /// The colour boxes of the add-on that are exactly [color], largest first.
  List<Rect> filled(WidgetTester tester, Color color) {
    final out = <Rect>[
      for (final element in find.byWidgetPredicate((widget) => widget is ColoredBox && widget.color == color).evaluate())
        tester.getRect(find.byElementPredicate((candidate) => candidate == element)),
    ];
    out.sort((a, b) => (b.width * b.height).compareTo(a.width * a.height));
    return out;
  }

  void window(WidgetTester tester, double width, double height) {
    tester.view.physicalSize = Size(width * 3, height * 3);
    addTearDown(tester.view.resetPhysicalSize);
  }

  Future<void> show(WidgetTester tester, Kit kit, Map<String, Object?> layout) async {
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_full', format: 'full_screen', layout: layout)));
    await kit.settle();
  }

  Future<void> close(Kit kit) async {
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
  }

  messageTest('one colour of its own fills the window behind it', (tester, kit) async {
    window(tester, 1024, 768);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await show(tester, kit, cardLayout(rootStyle: {'background': '#102030', 'padding': 16}));
    expect(filled(tester, const Color(0xFF102030)).first, const Rect.fromLTWH(0, 0, 1024, 768));
    expect(filled(tester, dim), isEmpty);
    await close(kit);
  });

  messageTest('with a gradient of its own the app stays dimmed around it, its column on the theme\'s surface',
      (tester, kit) async {
    window(tester, 1024, 768);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await show(
        tester,
        kit,
        cardLayout(rootStyle: {
          'padding': 16,
          'background': {
            'gradient': {
              'stops': [
                {'color': '#102030'},
                {'color': '#405060'},
              ],
            },
          },
        }));
    final surface = tester.getRect(find.byType(MessageSurface));
    expect(surface.width, 540);
    expect(filled(tester, dim).first, const Rect.fromLTWH(0, 0, 1024, 768), reason: 'the dimmed app behind it');
    // Its column: 600 wide in the middle, on the theme's surface, as tall as the message
    final column = filled(tester, const Color(0xFFFFFFFF)).first;
    expect([column.left, column.width, column.top], [212, 600, 0]);
    expect(column.height, closeTo(surface.height, 0.5));
    await close(kit);
  });

  messageTest('without a colour of its own a narrow window is dimmed below it', (tester, kit) async {
    window(tester, 390, 844);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await show(tester, kit, cardLayout(rootStyle: {'padding': 16}));
    final surface = tester.getRect(find.byType(MessageSurface));
    expect(surface.bottom, lessThan(844 / 2));
    expect(filled(tester, dim).first, const Rect.fromLTWH(0, 0, 390, 844));
    await close(kit);
  });
}
