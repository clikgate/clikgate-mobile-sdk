import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/runtime/picture.dart';
import 'package:clikgate_engage/src/runtime/values.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/view/surface.dart' show RenderFromApp;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

/// The picture a paired preview phone sends back: the message alone, never the screen around it.
void main() {
  Future<void> pair(Kit kit) async {
    await kit.runtime.gate.pairing();
    await kit.runtime.gate.paired();
  }

  /// The colours of a few points of a PNG.
  Future<(int, int, List<int>)> read(WidgetTester tester, Uint8List png, List<Offset> at) async {
    late ui.Image image;
    late ByteData pixels;
    await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(png);
      image = (await codec.getNextFrame()).image;
      pixels = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    });
    final out = [
      for (final point in at)
        pixels.getUint32((point.dy.toInt() * image.width + point.dx.toInt()) * 4),
    ];
    return (image.width, image.height, out);
  }

  // A page painted red: none of it may be in a picture
  Widget red(Kit kit, List<Widget> children) => MaterialApp(
        builder: (context, child) => ClikgateMessagesHost(child: child!),
        home: Scaffold(backgroundColor: const Color(0xFFFF0000), body: ListView(children: children)),
      );

  Future<MessagePicture?> take(WidgetTester tester, Kit kit, int showId) async {
    MessagePicture? picture;
    await tester.runAsync(() async => picture = await MessagePictures.take(kit.runtime, showId));
    return picture;
  }

  messageTest('a message in a place: the picture is the message alone, at its own size, with the three checks', (tester, kit) async {
    await pair(kit);
    kit.source.places['home_top'] = one(requestOf('iam_card', preview: true));
    await tester.pumpWidget(red(kit, const [
      Padding(padding: EdgeInsets.all(40), child: ClikgatePlace('home_top')),
    ]));
    await kit.settle();
    final picture = await take(tester, kit, 1);
    expect(picture, isNotNull);
    expect(picture!.fits, isTrue);
    expect(picture.textNotCutOff, isTrue);
    expect(picture.imagesLoaded, isTrue);
    expect(picture.dark, isFalse);
    expect(picture.width, 720);
    final (width, height, colours) = await read(tester, picture.png, const [Offset(2, 2), Offset(470, 2)]);
    // A design frame is never drawn wider than 540, however wide its place is: the picture is the frame alone.
    // The test screen has three pixels to a logical one
    expect(width, 540 * 3);
    expect(height, greaterThan(100));
    expect(colours, everyElement(0xFFFFFFFF), reason: 'the card\'s own white, not the red page behind it');
  });

  messageTest('a pop-up: what is dimmed behind it is not in the picture, and a preview carries no mark', (tester, kit) async {
    await pair(kit);
    await tester.pumpWidget(red(kit, const [SizedBox(height: 10)]));
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_pop', format: 'dialog', preview: true)));
    await kit.settle();
    expect(find.text('Preview'), findsNothing, reason: 'no mark on the phone');
    final picture = await take(tester, kit, 1);
    expect(picture, isNotNull);
    final (width, _, colours) = await read(tester, picture!.png, const [Offset(30, 30), Offset(60, 20)]);
    expect(width, 480 * 3);
    expect(colours, everyElement(0xFFFFFFFF), reason: 'the top corner of the picture is the message itself');
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
  });

  messageTest('nothing is taken on a phone that isn\'t a paired preview phone, in a test build or a store build', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(red(kit, const [ClikgatePlace('home_top')]));
    await kit.settle();
    expect(await take(tester, kit, 1), isNull);
    await pair(kit);
    expect(await take(tester, kit, 1), isNotNull);
    kit.runtime.gate.unpaired();
    expect(await take(tester, kit, 1), isNull);
    await kit.settle();
  });

  messageTest('no picture of a place that is still opening, of a message that is leaving or gone', (tester, kit) async {
    await pair(kit);
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(red(kit, const [ClikgatePlace('home_top')]));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    await tester.pump(const Duration(milliseconds: 60));
    expect(await take(tester, kit, 1), isNull, reason: 'still opening: ask again a moment later');
    await kit.settle();
    expect(await take(tester, kit, 1), isNotNull);
    kit.source.places['home_top'] = null;
    kit.runtime.invalidate();
    await kit.settle();
    expect(await take(tester, kit, 1), isNull);

    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_pop', format: 'dialog')));
    await kit.settle();
    kit.runtime.overlay.dismiss('close');
    expect(await take(tester, kit, 2), isNull);
    await kit.settle();
  });

  messageTest('the checks say what is wrong: a pop-up that needs scrolling, text that grew past its box, a place too small',
      (tester, kit) async {
    await pair(kit);
    await tester.pumpWidget(red(kit, const [
      SizedBox(height: 40, child: ClipRect(child: OverflowBox(alignment: Alignment.topLeft, maxHeight: 40, child: ClikgatePlace('small')))),
    ]));
    kit.runtime.overlay.show(OverlayRequest(requestOf(
      'iam_tall',
      format: 'dialog',
      layout: cardLayout(children: [
        for (var i = 0; i < 12; i++) {'id': 'h$i', 'type': 'heading', 'text': 't_title', 'style': {'font_size': 60}},
      ]),
    )));
    await kit.settle();
    final tall = await take(tester, kit, 1);
    expect(tall!.fits, isFalse);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();

    // (A dialog is up to 480 wide and leaves 24 above and below it: a window tall enough for this one)
    tester.view.physicalSize = const Size(800 * 3, 900 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    await kit.settle();
    kit.runtime.overlay.show(OverlayRequest(requestOf(
      'iam_cut',
      format: 'dialog',
      layout: cardLayout(children: [
        {'id': 'h', 'type': 'heading', 'text': 't_long', 'style': {'height': 20, 'font_size': 30}},
      ]),
      texts: {'t_long': 'A heading that is much too long for the small box its design gives it, so the box has to grow'},
    )));
    await kit.settle();
    final cut = await take(tester, kit, 2);
    expect(cut!.fits, isTrue);
    expect(cut.textNotCutOff, isFalse);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
  });

  messageTest('a very large message gives a picture of at most four megapixels', (tester, kit) async {
    await pair(kit);
    tester.view.physicalSize = const Size(3000, 9000);
    addTearDown(tester.view.resetPhysicalSize);
    kit.source.places['home_top'] = one(requestOf('iam_big', layout: cardLayout(children: [
      for (var i = 0; i < 20; i++) {'id': 'h$i', 'type': 'heading', 'text': 't_title', 'style': {'font_size': 40}},
    ])));
    await tester.pumpWidget(red(kit, const [ClikgatePlace('home_top')]));
    await kit.settle();
    final picture = await take(tester, kit, 1);
    final (width, height, _) = await read(tester, picture!.png, const [Offset(1, 1)]);
    expect(width * height, lessThanOrEqualTo(MessagePictures.maxPixels));
    expect(width, lessThanOrEqualTo(MessagePictures.maxSide));
    expect(height, lessThanOrEqualTo(MessagePictures.maxSide));
  });
  messageTest('a picture never holds a value the app gave: every text and every label with one is covered, always',
      (tester, kit) async {
    addTearDown(LocalValues.reset);
    await pair(kit);
    LocalValues.declared = {'first_name', 'balance'};
    LocalValues.source = (needed) => {'first_name': 'Ada', 'balance': 'NGN 5,000'};
    RenderRequest card(String look) => RenderRequest(
          ref: const MessageRef('iam_card', 1, preview: true),
          message: LayoutParser.parse(
              'inline_card',
              cardLayout(children: [
                {'id': 'title', 'type': 'heading', 'text': 't_title'},
                {'id': 'body', 'type': 'text', 'text': 't_body'},
                {'id': 'bar', 'type': 'progress', 'goal_keys': ['g1', 'g2'], 'label': 't_bar'},
                {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
              ])),
          texts: const {
            't_title': 'Hi {{first_name}}',
            't_body': 'A short line of text.',
            't_bar': 'You have {{balance}}',
            't_go': 'Go on, {{first_name}}',
          },
          policy: const ActionPolicy(),
          local: const LocalNames({'first_name': 'there', 'balance': 'a balance'}),
          look: look,
        );
    kit.source.places['home_top'] = one(card('first'));
    await tester.pumpWidget(red(kit, const [
      Padding(padding: EdgeInsets.all(40), child: ClikgatePlace('home_top')),
    ]));
    await kit.settle();
    expect(spoken(tester).join(' '), contains('Ada'), reason: 'on the phone the values show');

    /// Where each block that holds a value of the app's lies in the picture, and a point of the plain text.
    List<Rect> held() {
      final box = kit.runtime.showings[1]!.boundary.currentContext!.findRenderObject()!;
      final out = <Rect>[];
      void find(RenderObject node) {
        if (node is RenderFromApp) out.add(MatrixUtils.transformRect(node.getTransformTo(box), Offset.zero & node.size));
        node.visitChildren(find);
      }

      find(box);
      return out;
    }

    final blocks = held();
    expect(blocks, hasLength(3), reason: 'the heading, the bar with its label, and the button with its label');
    // Three pixels to a logical one. A point just inside each such block, and its middle
    final points = [
      for (final rect in blocks) ...[(rect.topLeft + const Offset(1, 1)) * 3, rect.center * 3],
    ];
    const inBody = Offset(338 * 4.5, 62 * 4.5);
    final covered = await take(tester, kit, 1);
    final (_, _, hidden) = await read(tester, covered!.png, [...points, inBody]);
    expect(hidden.sublist(0, points.length), everyElement(0x9CA3AFFF),
        reason: 'one flat colour over each whole block: nothing of a value is in the picture, not even as pixels');
    expect(hidden.last, 0xFFFFFFFF, reason: 'a text without a value is as it is');
    // No stored state changes this: not what an older version kept of a phone paired to show its values
    await kit.runtime.gate.state!.put('show_values', true);
    final again = await take(tester, kit, 1);
    final (_, _, still) = await read(tester, again!.png, points);
    expect(still, everyElement(0x9CA3AFFF));
    // A message without the app's values is never touched
    LocalValues.source = (needed) => const <Object?, Object?>{};
    kit.source.places['home_top'] = one(card('again'));
    kit.runtime.invalidate();
    await kit.settle();
    expect(held(), isEmpty);
    final plain = await take(tester, kit, 1);
    final (_, _, fallback) = await read(tester, plain!.png, [for (final rect in blocks) (rect.topLeft + const Offset(1, 1)) * 3]);
    expect(fallback, isNot(contains(0x9CA3AFFF)), reason: 'a fallback is the organisation\'s own word, not a value');
  });
}
