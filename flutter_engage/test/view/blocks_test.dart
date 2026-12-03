import 'dart:ui' as ui;

import 'package:clikgate_engage/src/layout/model.dart' as layout;
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/layout/styles.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/view/blocks/blocks.dart';
import 'package:clikgate_engage/src/view/blocks/icon.dart';
import 'package:clikgate_engage/src/view/guarded.dart';
import 'package:clikgate_engage/src/view/painters.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support.dart';
import 'blocks_support.dart';

const int red = 0xFFFF0000;
const int green = 0xFF00FF00;
const int blue = 0xFF0000FF;
const int white = 0xFFFFFFFF;
const int ink = 0xFF1A1A1A;

/// The finished look of every kind of block: drawn exactly inside its box, from its resolved style and the lines
/// the layout engine broke, in light and dark, in both design modes and in both directions; never failing on a
/// broken style or canvas; giving back everything it holds.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ui.Image picture;

  setUp(() {
    freshStart();
    picture = solidImage(red);
  });

  tearDown(() => picture.dispose());

  group('every kind', () {
    for (final exact in [true, false]) {
      for (final dark in [false, true]) {
        for (final rtl in [false, true]) {
          final name = '${exact ? 'exact design' : 'Match my app'}, ${dark ? 'dark' : 'light'}, '
              '${rtl ? 'right to left' : 'left to right'}';
          test('draws in its box: $name', () async {
            final d = drawn(exact ? custom(everyKind()) : matching(everyKind(exact: false)),
                texts: everyText, images: {pictureId: picture}, rtl: rtl, dark: dark, goalsDone: {'g1'});
            final palette = dark ? MessageTheme.darkDefaults : MessageTheme.lightDefaults;
            for (final placed in d.frame.blocks) {
              final drawing = d[placed.block.id];
              expect(drawing == null, placed.block.kind == layout.BlockKind.spacer, reason: placed.block.id);
            }
            final r = await paint(d);
            expect(d.session.alive, isTrue);

            // The card's own colour, in its padding
            final root = d.placed('root');
            expect(r.at(6, root.h / 2), exact ? white : palette[2]);
            // The picture fills its box
            final pic = d.placed('pic');
            expect(r.at(pic.x + pic.w / 2, pic.y + pic.h / 2), red);
            // The heading, in the text colour, on the side its lines start
            final title = d.placed('title');
            final text = exact ? ink : palette[3];
            final half = title.x + title.w / 2;
            final left = r.count(text, title.x, title.y, half, title.y + title.h);
            final right = r.count(text, half, title.y, title.x + title.w, title.y + title.h);
            expect(rtl ? right : left, greaterThan(20));
            expect(rtl ? left : right, 0);
            // One of two goals reached: half the bar filled from the start of the line
            final bar = d.placed('bar');
            final y = bar.y + bar.gaugeTop + PlacedBlock.progressBar / 2;
            final filled = exact ? ink : palette[0];
            final track = exact ? 0xFFE0E0E0 : palette[6];
            expect(r.at(bar.x + bar.w * (rtl ? 0.75 : 0.25), y), filled);
            expect(r.at(bar.x + bar.w * (rtl ? 0.25 : 0.75), y), track);
            // The primary button's fill and its label
            final go = d.placed('go');
            final fill = exact ? ink : palette[0];
            expect(r.at(go.x + 3, go.y + go.h / 2), fill);
            expect(r.count(exact ? white : palette[5], go.x, go.y, go.x + go.w, go.y + go.h), greaterThan(10));
            // The badge's pill and the icon
            final badge = d.placed('badge');
            expect(r.at(badge.x + badge.w / 2, badge.y + 1), exact ? 0xFFF0F0F0 : palette[4]);
            final icon = d.placed('icon');
            expect(r.count(exact ? ink : palette[4], icon.x, icon.y, icon.x + icon.w, icon.y + icon.h), greaterThan(10));
            d.dispose();
          });
        }
      }
    }
  });

  group('the box', () {
    test('a colour fills it inside its corners', () async {
      final d = drawn(custom([_heading], style: {'background': '#336699', 'corner_radius': 20, 'padding': 16}),
          texts: _words);
      final root = d.placed('root');
      final r = await paint(d);
      expect(r.at(0, 0), 0, reason: 'the corner is round');
      expect(r.at(root.w / 2, 2), 0xFF336699);
      expect(r.at(root.w / 2, root.h - 2), 0xFF336699);
      d.dispose();
    });

    test('a gradient runs at its CSS angle, its line long enough for the corners to get the end colours', () async {
      Future<(Raster, PlacedBlock)> at(int angle) async {
        final d = drawn(
            custom([_heading], style: {
              'background': {
                'gradient': {
                  'angle': angle,
                  'stops': [
                    {'color': '#FF0000', 'at': 0},
                    {'color': '#0000FF', 'at': 1},
                  ],
                },
              },
              'padding': 16,
            }),
            texts: _words);
        final r = await paint(d, only: {'root'});
        final root = d.placed('root');
        d.dispose();
        return (r, root);
      }

      final (down, box) = await at(180);
      expect(near(down.at(box.w / 2, 0), red, tolerance: 12), isTrue);
      expect(near(down.at(box.w / 2, box.h - 1), blue, tolerance: 12), isTrue);
      expect(near(down.at(0, box.h / 2), down.at(box.w - 1, box.h / 2), tolerance: 2), isTrue);
      final (across, _) = await at(90);
      expect(near(across.at(0, box.h / 2), red, tolerance: 4), isTrue);
      expect(near(across.at(box.w - 1, box.h / 2), blue, tolerance: 4), isTrue);
      final (up, _) = await at(0);
      expect(near(up.at(box.w / 2, 0), blue, tolerance: 12), isTrue);
      // At 45 degrees the far corners get the end colours exactly
      final (corner, _) = await at(45);
      expect(near(corner.at(1, box.h - 2), red, tolerance: 12), isTrue);
      expect(near(corner.at(box.w - 2, 1), blue, tolerance: 12), isTrue);
    });

    test('an image fill covers it', () async {
      final fill = solidImage(green, width: 10, height: 30);
      final d = drawn(custom([_heading], style: {'background': {'image': fillId}, 'padding': 16, 'corner_radius': 8}),
          texts: _words, images: {fillId: fill});
      final root = d.placed('root');
      final r = await paint(d, only: {'root'});
      expect(r.at(1, root.h / 2), green);
      expect(r.at(root.w - 2, root.h / 2), green);
      expect(r.at(0, 0), 0);
      d.dispose();
      fill.dispose();
    });

    test('a border is drawn inside the box, over what it holds', () async {
      final d = drawn(
          custom([
            {'id': 'pic', 'type': 'image', 'asset_id': pictureId, 'alt': 't_alt', 'style': {'width': 80, 'height': 40, 'border': {'width': 4, 'color': '#00FF00'}}},
          ], style: {'background': '#FFFFFF', 'border': {'width': 4, 'color': '#0000FF'}, 'padding': 16}),
          texts: _words,
          images: {pictureId: picture});
      final root = d.placed('root');
      final pic = d.placed('pic');
      final r = await paint(d);
      expect(r.at(root.w / 2, 1), blue);
      expect(r.at(root.w / 2, 6), white);
      expect(r.at(root.w / 2, -1), 0, reason: 'nothing outside the box');
      expect(r.at(pic.x + pic.w / 2, pic.y + 1), green);
      expect(r.at(pic.x + pic.w / 2, pic.y + pic.h / 2), red);
      d.dispose();
    });

    test('a shadow is moved, grown by its spread and drawn outside the box only', () async {
      Future<(Raster, PlacedBlock)> shadowed(Map<String, Object?> shadow, {String? background}) async {
        final d = drawn(custom([_heading], style: {if (background != null) 'background': background, 'shadow': shadow, 'padding': 16}),
            texts: _words);
        final r = await paint(d, only: {'root'});
        final root = d.placed('root');
        d.dispose();
        return (r, root);
      }

      final (moved, box) = await shadowed({'x': 0, 'y': 10, 'blur': 0, 'color': '#000000'}, background: '#FFFFFF');
      expect(moved.at(box.w / 2, box.h + 5), 0xFF000000);
      expect(moved.at(box.w / 2, box.h + 12), 0);
      expect(moved.at(box.w / 2, box.h - 2), white);
      final (spread, _) = await shadowed({'x': 0, 'y': 0, 'blur': 0, 'spread': 6, 'color': '#000000'}, background: '#FFFFFF');
      expect(spread.at(-3, box.h / 2), 0xFF000000);
      expect(spread.at(-9, box.h / 2), 0);
      // Without a fill, what is under the box shows through: the shadow is outside it only
      final (bare, _) = await shadowed({'x': 0, 'y': 0, 'blur': 0, 'spread': 6, 'color': '#000000'});
      expect(bare.at(box.w / 2, box.h / 2), 0);
      expect(bare.at(-3, box.h / 2), 0xFF000000);
      // A blur fades out from the edge; a colour with its own opacity keeps it
      final (blurred, _) = await shadowed({'x': 0, 'y': 0, 'blur': 20, 'color': '#000000'}, background: '#FFFFFF');
      final close = blurred.at(box.w / 2, box.h + 1) >>> 24;
      final far = blurred.at(box.w / 2, box.h + 12) >>> 24;
      expect(close, greaterThan(far));
      expect(far, greaterThan(0));
      final (faint, _) = await shadowed({'x': 0, 'y': 8, 'blur': 0, 'color': '#00000040'}, background: '#FFFFFF');
      expect(near(faint.at(box.w / 2, box.h + 4), 0x40000000, tolerance: 2), isTrue);
    });
  });

  group('kinds', () {
    test('buttons: primary filled, secondary outlined, text bare; labels in the middle', () async {
      final d = drawn(
          custom([
            {'id': 'a', 'type': 'button', 'text': 't_go', 'action': _close},
            {'id': 'b', 'type': 'button', 'text': 't_go', 'variant': 'secondary', 'action': _close},
          ]),
          texts: _words);
      final e = drawn(
          custom([
            {'id': 'c', 'type': 'button', 'text': 't_go', 'variant': 'text', 'action': _close},
          ]),
          texts: _words);
      final r = await paint(d);
      final t = await paint(e);
      final a = d.placed('a');
      final b = d.placed('b');
      final c = e.placed('c');
      expect(r.at(a.x + 4, a.y + a.h / 2), ink);
      expect(r.count(white, a.x + 20, a.y, a.x + a.w - 20, a.y + a.h), greaterThan(10));
      expect(r.at(a.x, a.y), white, reason: 'rounded corner');
      expect(r.at(b.x + 4, b.y + b.h / 2), white);
      expect(near(r.at(b.x, b.y + b.h / 2), ink, tolerance: 40), isTrue);
      expect(r.count(ink, b.x + 4, b.y + 4, b.x + b.w - 4, b.y + b.h - 4), greaterThan(10));
      expect(t.at(c.x + 1, c.y + c.h / 2), white);
      // The label sits in the middle of the button, inside its padding
      final (first, last) = _inkAcross(t, ink, c);
      expect(first - c.x, closeTo(8, 1.5));
      expect(c.x + c.w - 1 - last, closeTo(8, 1.5));
      expect(d['a']!.label, 'Got it');
      d.dispose();
      e.dispose();
    });

    test('a badge is a pill', () async {
      final d = drawn(custom([
        {'id': 'tag', 'type': 'badge', 'text': 't_go'},
      ]), texts: _words);
      final tag = d.placed('tag');
      final r = await paint(d);
      expect(r.at(tag.x, tag.y), white);
      expect(r.at(tag.x + tag.h / 2, tag.y + 1), 0xFFF0F0F0);
      d.dispose();
    });

    test('every icon of the set draws its shape, in the middle of its box, and says nothing', () async {
      expect(iconShapes, hasLength(LayoutParser.icons.length));
      for (final name in LayoutParser.icons) {
        final d = drawn(custom([
          {'id': 'i', 'type': 'icon', 'name': name, 'style': {'width': 64, 'height': 48, 'color': '#0000FF'}},
        ]));
        final icon = d.placed('i');
        final r = await paint(d);
        expect(r.count(blue, icon.x, icon.y, icon.x + icon.w, icon.y + icon.h), greaterThan(30), reason: name);
        // A 48-unit square in the middle of a 64-wide box
        expect(r.count(blue, icon.x, icon.y, icon.x + 7, icon.y + icon.h), 0, reason: name);
        expect(r.count(blue, icon.x + 57, icon.y, icon.x + 64, icon.y + icon.h), 0, reason: name);
        expect(d['i']!.label, isNull);
        d.dispose();
      }
    });

    test('a divider is its colour; a spacer draws nothing', () async {
      final d = drawn(custom([
        _heading,
        {'id': 'line', 'type': 'divider', 'style': {'height': 2}},
        {'id': 'gap', 'type': 'spacer'},
        {'id': 'blue', 'type': 'divider', 'style': {'background': '#0000FF', 'height': 4}},
      ]), texts: _words);
      final r = await paint(d);
      final line = d.placed('line');
      final other = d.placed('blue');
      expect(r.at(line.x + line.w / 2, line.y + 1), 0xFFE0E0E0);
      expect(r.at(other.x + other.w / 2, other.y + 2), blue);
      expect(d['gap'], isNull);
      expect(d['line']!.label, isNull);
      d.dispose();
    });

    test('screen readers: words, headings and descriptions', () {
      final d = drawn(custom(everyKind()), texts: everyText, images: {pictureId: picture});
      expect(d['title']!.label, 'Welcome');
      expect(d['title']!.heading, isTrue);
      expect(d['body']!.heading, isFalse);
      expect(d['pic']!.label, 'A red square');
      expect(d['badge']!.label, 'NEW');
      expect(d['count']!.label, 'Ends in');
      expect(d['bar']!.label, 'Steps done');
      expect(d['icon']!.label, isNull);
      expect(d['root']!.label, isNull);
      d.dispose();
    });

    test('a progress bar with every goal reached is full; with none, only its track', () async {
      for (final goals in [<String>{}, {'g1', 'g2'}]) {
        final d = drawn(custom([
          {'id': 'bar', 'type': 'progress', 'goal_keys': ['g1', 'g2']},
        ]), goalsDone: goals);
        final bar = d.placed('bar');
        final r = await paint(d);
        final y = bar.y + PlacedBlock.progressBar / 2;
        expect(r.at(bar.x + bar.w - 6, y), goals.isEmpty ? 0xFFE0E0E0 : ink);
        expect(r.at(bar.x + 6, y), goals.isEmpty ? 0xFFE0E0E0 : ink);
        d.dispose();
      }
    });

    test('text keeps to its padding and its alignment', () async {
      final d = drawn(custom([
        {'id': 'mid', 'type': 'text', 'text': 't_title', 'style': {'text_align': 'center', 'padding': [0, 40, 0, 40]}},
        {'id': 'end', 'type': 'text', 'text': 't_title', 'style': {'text_align': 'end', 'padding': [0, 40, 0, 40]}},
      ]), texts: _words);
      final r = await paint(d);
      final mid = d.placed('mid');
      final end = d.placed('end');
      expect(r.count(ink, mid.x, mid.y, mid.x + 40, mid.y + mid.h), 0);
      expect(r.count(ink, mid.x + mid.w - 40, mid.y, mid.x + mid.w, mid.y + mid.h), 0);
      final left = r.count(ink, mid.x, mid.y, mid.x + mid.w / 2, mid.y + mid.h);
      final right = r.count(ink, mid.x + mid.w / 2, mid.y, mid.x + mid.w, mid.y + mid.h);
      expect((left - right).abs(), lessThan(left ~/ 5 + 10));
      expect(r.count(ink, end.x, end.y, end.x + end.w / 2, end.y + end.h), 0);
      expect(r.count(ink, end.x + end.w - 40, end.y, end.x + end.w, end.y + end.h), 0);
      expect(r.count(ink, end.x + end.w / 2, end.y, end.x + end.w - 40, end.y + end.h), greaterThan(20));
      d.dispose();
    });

    test('a block without a style of its own is drawn from the defaults; without words, nothing', () {
      final d = drawn(custom([
        {'id': 'empty', 'type': 'text', 'text': 't_none'},
        {'id': 'bare', 'type': 'container', 'children': [_heading]},
      ]), texts: {..._words, 't_none': ''});
      expect(d['empty'], isNull);
      expect(d['bare'], isNull);
      expect(d['title'], isNotNull);
      d.dispose();
    });
  });

  group('the countdown', () {
    final end = DateTime.utc(2027).millisecondsSinceEpoch;
    Map<String, Object?> counting({String onEnd = 'hide'}) => custom([
          {'id': 'count', 'type': 'countdown', 'to': '2027-01-01T00:00:00Z', 'on_end': onEnd},
        ]);

    testWidgets('ticks once a second while it is on screen, and stops at its end', (tester) async {
      final start = tester.binding.clock.now();
      MsgClock.wallMs = () => end - 10000 + tester.binding.clock.now().difference(start).inMilliseconds;
      final d = drawn(counting(), clockMs: MsgClock.wallMs());
      final repaint = d['count']!.repaint!;
      var told = 0;
      void listener() => told++;
      // Not on screen: nothing ticks
      await tester.pump(const Duration(seconds: 2));
      expect(told, 0);
      repaint.addListener(listener);
      await tester.pump(const Duration(milliseconds: 1500));
      expect(told, 2);
      repaint.removeListener(listener);
      await tester.pump(const Duration(seconds: 2));
      expect(told, 2, reason: 'off screen it stops');
      repaint.addListener(listener);
      await tester.pump(const Duration(seconds: 10));
      // From 4.5 s left to the end: one tick for each second, none after
      expect(told, 6);
      await tester.pump(const Duration(seconds: 5));
      expect(told, 6);
      repaint.removeListener(listener);
      d.dispose();
      MsgClock.reset();
    });

    testWidgets('stops when its message ends or its drawing is given back', (tester) async {
      final start = tester.binding.clock.now();
      MsgClock.wallMs = () => end - 60000 + tester.binding.clock.now().difference(start).inMilliseconds;
      final d = drawn(counting(onEnd: 'show_zero'), clockMs: MsgClock.wallMs());
      final repaint = d['count']!.repaint!;
      var told = 0;
      repaint.addListener(() => told++);
      await tester.pump(const Duration(seconds: 2));
      expect(told, greaterThan(0));
      d.session.close();
      final before = told;
      await tester.pump(const Duration(seconds: 3));
      expect(told, before);
      final other = drawn(counting(), clockMs: MsgClock.wallMs());
      final ticks = other['count']!.repaint!..addListener(() => told++);
      other.dispose();
      expect(other['count']!.repaint, isNull);
      // Given back: a listener added later is never told, and no timer is left behind
      ticks.addListener(() => told++);
      await tester.pump(const Duration(seconds: 3));
      expect(told, before);
      d.dispose();
      MsgClock.reset();
    });

    test('its digits are drawn as the clock says, under the caption', () async {
      MsgClock.wallMs = () => DateTime.utc(2026, 12, 30, 21, 58, 57).millisecondsSinceEpoch;
      final d = drawn(
          custom([
            {'id': 'count', 'type': 'countdown', 'to': '2026-12-31T00:00:00Z', 'label': 't_title', 'style': {'color': '#0000FF'}},
          ]),
          texts: _words,
          clockMs: MsgClock.wallMs());
      final count = d.placed('count');
      final r = await paint(d);
      final caption = count.caption!;
      expect(r.count(blue, count.x, count.y, count.x + count.w, count.y + caption.lineHeight), greaterThan(20));
      expect(r.count(blue, count.x, count.y + count.gaugeTop, count.x + count.w, count.y + count.h), greaterThan(100));
      d.dispose();
      MsgClock.reset();
    });
  });

  group('never breaks', () {
    // Every value a style or a box could hold that no renderer expects
    final breakers = <String, void Function(PlacedBlock placed)>{
      'no width': (p) => p.w = 0,
      'no height': (p) => p.h = 0,
      'a width that is not a number': (p) => p.w = double.nan,
      'an endless height': (p) => p.h = double.infinity,
      'a negative width': (p) => p.w = -20,
      'a corner radius that is not a number': (p) => p.style.cornerRadius = double.nan,
      'a negative corner radius': (p) => p.style.cornerRadius = -8,
      'a pill without a height': (p) => p
        ..style.pill = true
        ..h = double.nan,
      'a vast border': (p) => p.style
        ..borderWidth = 1e9
        ..borderColor = red,
      'a border that is not a number': (p) => p.style
        ..borderWidth = double.nan
        ..borderColor = red,
      'a shadow of numbers that are not numbers': (p) => p.style
        ..shadowColor = red
        ..shadowBlur = double.nan
        ..shadowX = double.infinity
        ..shadowSpread = double.nan,
      'a shadow that shrinks to nothing': (p) => p.style
        ..shadowColor = red
        ..shadowSpread = -1e6,
      'a gradient of one stop': (p) => p.style.gradient = const layout.Gradient(90, [layout.GradientStop(red, 0)]),
      'a gradient of no stops': (p) => p.style.gradient = const layout.Gradient(45, []),
      'colours that are not opaque': (p) => p.style
        ..color = 0x01FFFFFF
        ..background = 0x02000000,
      'more goals reached than followed': (p) => p
        ..done = 9
        ..total = 2,
    };

    for (final entry in breakers.entries) {
      test('a painter given ${entry.key} draws what it can and fails nothing', () {
        final d = drawn(custom(everyKind()), texts: everyText, images: {pictureId: picture});
        final painters = BlockPainters();
        registerBlockPainters(painters);
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        for (final placed in d.frame.blocks) {
          entry.value(placed);
          final drawing = Guard.run<BlockDrawing?>(
              GuardSite.mount, d.session, null, () => painters.of(placed.block.kind).prepare(placed, d.ctx));
          if (drawing == null) continue;
          GuardedPainter(d.session, drawing.paint).paint(canvas, Size(placed.w, placed.h));
          drawing.dispose();
        }
        recorder.endRecording().dispose();
        expect(d.session.alive, isTrue, reason: '${d.session.failure}');
        d.dispose();
      });
    }

    test('a canvas that throws ends the message and nothing reaches the app', () {
      final d = drawn(custom(everyKind()), texts: everyText, images: {pictureId: picture});
      for (final placed in d.frame.blocks) {
        final drawing = d[placed.block.id];
        if (drawing == null) continue;
        final session = MessageSession(MessageRef('iam_${placed.block.id}', 1));
        GuardedPainter(session, drawing.paint).paint(_ThrowingCanvas(), Size(placed.w, placed.h));
        expect(session.failure, SkipReason.renderFailed, reason: placed.block.id);
      }
      d.dispose();
    });

    test('every drawing gives back what it holds, once, however often it is asked', () {
      final alive = Map<Object, String>.identity();
      void on(ObjectEvent event) {
        if (event is ObjectCreated) alive[event.object] = event.className;
        if (event is ObjectDisposed) alive.remove(event.object);
      }

      FlutterMemoryAllocations.instance.addListener(on);
      try {
        final d = drawn(custom(everyKind()), texts: everyText, images: {pictureId: picture});
        for (final drawing in d.drawings.values) {
          drawing?.repaint?.addListener(() {});
        }
        expect(alive.values, contains('TextPainter'));
        d.dispose();
        d.dispose();
        expect(alive, isEmpty);
      } finally {
        FlutterMemoryAllocations.instance.removeListener(on);
      }
    });
  });
}

const Map<String, Object?> _close = {'type': 'close'};

/// The first and the last column of [box] with a pixel of [argb] in it.
(int, int) _inkAcross(Raster r, int argb, PlacedBlock box) {
  var first = 1 << 30;
  var last = -1;
  for (var x = box.x.floor(); x < box.x + box.w; x++) {
    if (r.count(argb, x, box.y, x + 1, box.y + box.h) > 0) {
      if (x < first) first = x;
      last = x;
    }
  }
  return (first, last);
}
const Map<String, Object?> _heading = {'id': 'title', 'type': 'heading', 'text': 't_title'};
const Map<String, String> _words = {'t_title': 'Welcome', 't_go': 'Got it', 't_alt': 'A red square'};

/// A canvas that keeps its save count and throws at everything it is asked to draw.
class _ThrowingCanvas implements Canvas {
  @override
  int getSaveCount() => 1;

  @override
  void save() {}

  @override
  void restoreToCount(int count) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('the canvas is broken');
}
