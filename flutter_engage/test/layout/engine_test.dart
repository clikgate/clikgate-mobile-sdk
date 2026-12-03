import 'package:clikgate_engage/src/layout/engine.dart';
import 'package:clikgate_engage/src/layout/model.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/layout/styles.dart';
import 'package:clikgate_engage/src/layout/text.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const _wide = 'ias_01JFIXTUREWIDE000000000000';
const _square = 'ias_01JFIXTURESQUARE0000000000';
const _images = {_wide: ImageSize(1080, 540), _square: ImageSize(480, 480)};

Map<String, Object?> _text(String id, {String text = 't', Map<String, Object?>? style}) =>
    b(id, 'text', {'text': text, if (style != null) 'style': style});

Map<String, Object?> _slide(String id, String text, {String mode = 'custom', Map<String, Object?> more = const {}}) => {
      'id': id,
      'design_mode': mode,
      'root': box('${id}_root', [_text('${id}_text', text: text)]),
      ...more,
    };

Map<String, Object?> _carousel(List<Object?> slides, [Map<String, Object?>? settings]) =>
    {'schema_version': 1, 'slides': slides, if (settings != null) 'carousel': settings};

/// Remembers what it measured and gives the frame back after every [every] new measurements.
class _SlicedMeter implements TextMeter {
  _SlicedMeter(this.every);

  final int every;
  final Map<String, double> known = {};
  int _sinceSlice = 0;
  int slices = 0;

  @override
  List<int> get weights => const [400, 700];

  @override
  double advance(String text, int weight) {
    final key = '$weight:$text';
    final found = known[key];
    if (found != null) return found;
    if (_sinceSlice >= every) {
      _sinceSlice = 0;
      slices++;
      throw const SliceEnd();
    }
    _sinceSlice++;
    return known[key] = text.runes.length * (weight >= 600 ? 0.55 : 0.5);
  }
}

class _FixedMeter implements TextMeter {
  _FixedMeter(this.value);

  final double value;

  @override
  List<int> get weights => const [];

  @override
  double advance(String text, int weight) => value;
}

void main() {
  tearDown(() {
    MsgClock.reset();
    Faults.hook = null;
  });

  group('the frame', () {
    test('an exact design is laid out 360 units wide and scaled evenly to the width it gets', () {
      final plan = planOf(
        layout(box('root', [_text('a')], style: {'padding': 10})),
        texts: {'t': 'Hello'},
        width: 180,
      );
      final frame = plan.frames.single;
      expect(frame.mode, DesignMode.custom);
      expect(frame.widthUnits, 360);
      expect(frame.scale, 0.5);
      expect(frame.width, 180);
      // One line of 15 x 1.4 inside 10 of padding
      expect(frame.heightUnits, near(41));
      expect(frame.height, near(20.5));
      expect(plan.height, near(20.5));
      expect(plan.slideWidth, 180);
      final text = placed(frame, 'a');
      expect([text.x, text.y, text.w, text.h], [10, 10, 340, near(21)]);
      expect(frame.rootId, 'root');
      expect(frame.blocks.first.block.id, 'root');
      expect(frame.blocks.first.depth, 0);
      expect(text.depth, 1);
    });

    test('"Match my app" is laid out at the width itself', () {
      final plan = planOf(layout(box('root', [_text('a')]), mode: 'match_app'), texts: {'t': 'Hello'}, width: 412);
      final frame = plan.frames.single;
      expect(frame.widthUnits, 412);
      expect(frame.scale, 1);
      // The root's own padding (16) on every side
      expect(placed(frame, 'a').w, 412 - 32);
    });

    test('the same design has the same lines at every width', () {
      final content = layout(box('root', [_text('a')], style: {'padding': 20}));
      const texts = {'t': 'A sentence long enough to need a few lines on a frame of three hundred and sixty units.'};
      final narrow = planOf(content, texts: texts, width: 280).frames.single;
      final wide = planOf(content, texts: texts, width: 430).frames.single;
      expect(placed(narrow, 'a').text!.lines, placed(wide, 'a').text!.lines);
      expect(placed(narrow, 'a').text!.lines.length, greaterThan(1));
      expect(narrow.heightUnits, wide.heightUnits);
    });

    test('a width or a text size that can\'t be is refused', () {
      final content = layout(box('root', [_text('a')]));
      for (final width in [0.0, 0.5, -10.0, 10001.0, double.nan, double.infinity]) {
        expect(refusal(() => planOf(content, texts: {'t': 'x'}, width: width)), SkipReason.layoutFailed, reason: '$width');
      }
      expect(refusal(() => planOf(content, texts: {'t': 'x'}, width: 1)), isNull);
      expect(refusal(() => planOf(content, texts: {'t': 'x'}, width: 10000)), isNull);
      for (final scale in [0.49, 4.01, double.nan, -1.0]) {
        expect(refusal(() => planOf(content, texts: {'t': 'x'}, textScale: scale)), SkipReason.layoutFailed, reason: '$scale');
      }
    });

    test('a frame taller than 4,000 units is refused', () {
      Map<String, Object?> tall(double each) => layout(box('root', [
            box('a', [_text('ta')], style: {'height': each}),
            box('b', [_text('tb')], style: {'height': each}),
          ]));
      expect(refusal(() => planOf(tall(2000), texts: {'t': 'x'})), isNull);
      expect(refusal(() => planOf(tall(2000.5), texts: {'t': 'x'})), SkipReason.invalidLayout, reason: 'the parser already stops it');
      final three = layout(box('root', [
        for (final id in ['a', 'b', 'c']) box(id, [_text('t$id')], style: {'height': 1500}),
      ]));
      expect(refusal(() => planOf(three, texts: {'t': 'x'})), SkipReason.frameTooTall);
    });
  });

  group('text', () {
    test('font sizes grow with the phone\'s text size; padding and spacing don\'t', () {
      final content = layout(box('root', [_text('a'), _text('b')], style: {'padding': 10, 'spacing': 6}));
      final normal = planOf(content, texts: {'t': 'Hi'}).frames.single;
      final large = planOf(content, texts: {'t': 'Hi'}, textScale: 1.3).frames.single;
      expect(placed(normal, 'a').text!.fontSize, 15);
      expect(placed(large, 'a').text!.fontSize, near(19.5));
      expect(placed(large, 'a').text!.lineHeight, near(27.3));
      expect(placed(large, 'a').x, 10);
      expect(placed(large, 'b').y, near(10 + 27.3 + 6));
      expect(placed(normal, 'b').y, near(10 + 21 + 6));
    });

    test('exact designs and "Match my app" each grow by their own amount', () {
      final plan = planOf(
        _carousel([_slide('exact', 't'), _slide('themed', 't', mode: 'match_app')]),
        format: 'inline_carousel',
        texts: {'t': 'Hi'},
      );
      expect(placed(plan.frames[0], 'exact_text').text!.fontSize, 15);
      final grown = LayoutEngine.plan(
        RenderInput(
          message: LayoutParser.parse('inline_carousel', _carousel([_slide('exact', 't'), _slide('themed', 't', mode: 'match_app')])),
          texts: const {'t': 'Hi'},
          env: const RenderEnvironment(availableWidth: 360, textScaleFixed: 1.15, textScaleMatch: 1.3),
          meter: HalfEmMeter(),
        ),
        Deadline(Deadline.plan),
      );
      expect(placed(grown.frames[0], 'exact_text').text!.fontSize, near(15 * 1.15));
      expect(placed(grown.frames[1], 'themed_text').text!.fontSize, near(15 * 1.3));
    });

    test('text in a box of a fixed height shrinks to fit, when the layout says so', () {
      Map<String, Object?> content(double height, {bool shrink = true}) => layout(
            box('root', [
              _text('a', style: {'position': {'x': 0, 'y': 0, 'w': 60, 'h': height}}),
            ], direction: 'layered'),
            more: {if (shrink) 'text_overflow': 'shrink'},
          );
      const texts = {'t': 'aaaa bbbb cccc'};
      // 7.5 a character: three lines of 21 at full size, two once nine characters fit in 60 (at 88%)
      var text = placed(planOf(content(40), texts: texts).frames.single, 'a');
      expect(text.text!.lines, ['aaaa bbbb', 'cccc']);
      expect(text.text!.shrink, near(0.88, 0.0001));
      expect(text.text!.fontSize, near(13.2));
      expect(text.text!.lineHeight, near(18.48));
      expect(text.text!.overflowed, isFalse);
      expect(text.h, 40);
      // Never below 85%: then the box grows, and the text is whole
      text = placed(planOf(content(20), texts: texts).frames.single, 'a');
      expect(text.text!.lines, ['aaaa bbbb', 'cccc']);
      expect(text.text!.shrink, near(0.85, 0.0001));
      expect(text.text!.fontSize, near(12.75));
      expect(text.h, near(2 * 12.75 * 1.4));
      expect(text.text!.overflowed, isTrue);
      // Text that fits isn't touched
      text = placed(planOf(content(80), texts: texts).frames.single, 'a');
      expect(text.text!.lines.length, 3);
      expect(text.text!.shrink, 1);
      expect(text.h, 80);
      // Without "shrink" the box grows at full size
      text = placed(planOf(content(40, shrink: false), texts: texts).frames.single, 'a');
      expect(text.text!.lines.length, 3);
      expect(text.text!.shrink, 1);
      expect(text.h, near(63));
      expect(text.text!.overflowed, isTrue);
    });

    test('a label is as wide as its words; too long for its space it shrinks, then wraps', () {
      final content = layout(
        box('root', [
          b('short', 'button', {'text': 'short', 'action': closes}),
          b('long', 'button', {'text': 'long', 'action': closes}),
          b('set', 'badge', {'text': 'short', 'style': {'width': 120}}),
        ], style: {'padding': 20}),
        more: {'text_overflow': 'shrink'},
      );
      final frame = planOf(content, texts: {
        'short': 'Go',
        // 46 characters at 7.5 is 345; the room is 320 less 40 of padding: 280. At 85% it is 293.25: two lines
        'long': 'A label that is much too long for its one line',
      }).frames.single;
      final short = placed(frame, 'short');
      expect(short.w, near(2 * 7.5 + 40));
      expect(short.h, 44, reason: 'a button is at least a finger high');
      expect(short.text!.lines, ['Go']);
      final long = placed(frame, 'long');
      expect(long.text!.shrink, near(0.85, 0.0001));
      expect(long.text!.lines.length, 2);
      expect(long.w, 320, reason: 'all the room once it takes more than a line');
      expect(long.h, near(2 * 15 * 0.85 * 1.25 + 24));
      final badge = placed(frame, 'set');
      expect(badge.w, 120);
      expect(badge.h, near(12 * 1.25 + 8));
    });

    test('letter spacing is added once for every letter', () {
      final frame = planOf(
        layout(box('root', [
          b('plain', 'badge', {'text': 't'}),
          b('spaced', 'badge', {'text': 't', 'style': {'letter_spacing': 2}}),
          b('marks', 'badge', {'text': 'm', 'style': {'letter_spacing': 2}}),
        ])),
        texts: {'t': 'abcd', 'm': 'áb́'},
      ).frames.single;
      // 6 a character at size 12, and 8 of padding on each side
      expect(placed(frame, 'plain').w, near(4 * 6 + 16));
      expect(placed(frame, 'spaced').w, near(4 * 6 + 4 * 2 + 16));
      expect(placed(frame, 'spaced').text!.letterSpacing, 2);
      // Four characters measured, two letters spaced
      expect(placed(frame, 'marks').w, near(4 * 6 + 2 * 2 + 16));
    });

    test('text is drawn with a weight the font has, and measured with it', () {
      final meter = HalfEmMeter(const [400, 700]);
      final frame = planOf(
        layout(box('root', [
          b('h', 'heading', {'text': 't', 'style': {'font_weight': 600}}),
          _text('p', style: {'font_weight': 300}),
          b('c', 'countdown', {'to': '2030-01-01T00:00:00Z', 'label': 't', 'style': {'font_weight': 800}}),
        ])),
        texts: {'t': 'Hi'},
        meter: meter,
      ).frames.single;
      expect(placed(frame, 'h').text!.fontWeight, 700);
      expect(placed(frame, 'h').style.fontWeight, 600, reason: 'what the design asked for');
      expect(placed(frame, 'p').text!.fontWeight, 400);
      expect(placed(frame, 'c').text!.fontWeight, 700);
      expect(placed(frame, 'c').caption!.fontWeight, 400);
      expect(meter.asked.toSet(), {'700:Hi', '400:Hi'});
    });

    test('what is drawn must have its words; an image may go without its description', () {
      const missing = SkipReason.textMissing;
      expect(refusal(() => planOf(layout(box('root', [b('h', 'heading', {'text': 'gone'})])))), missing);
      expect(refusal(() => planOf(layout(box('root', [_text('p')])))), missing);
      expect(refusal(() => planOf(layout(box('root', [b('g', 'badge', {'text': 'gone'})])))), missing);
      expect(refusal(() => planOf(layout(box('root', [b('go', 'button', {'text': 'gone', 'action': closes})])))), missing);
      // A caption whose text has no words is an empty caption that still takes its gap
      final captions = planOf(layout(box('root', [
        b('c', 'countdown', {'to': '2030-01-01T00:00:00Z', 'label': 'gone'}),
        b('p', 'progress', {'goal_keys': ['a'], 'label': 'gone'}),
      ]))).frames.single;
      expect(placed(captions, 'c').caption!.lines, isEmpty);
      expect(placed(captions, 'c').h, near(4 + 28 * 1.2));
      expect(placed(captions, 'p').caption!.lines, isEmpty);
      expect(placed(captions, 'p').h, near(6 + 8));
      // Words that are there but empty are words
      expect(refusal(() => planOf(layout(box('root', [_text('p')])), texts: {'t': ''})), isNull);
      final frame = planOf(
        layout(box('root', [b('pic', 'image', {'asset_id': _wide, 'alt': 'gone'})])),
        images: _images,
      ).frames.single;
      expect(placed(frame, 'pic').h, 180);
    });

    test('a block holds only so much text', () {
      // 2,000 code points a block, counted once it is filled in and cleaned
      Map<String, Object?> content() => layout(box('root', [_text('a', text: 'one'), _text('b', text: 'two')]));
      expect(refusal(() => planOf(content(), texts: {'one': 'a' * 2000, 'two': 'b' * 2000})), isNull);
      expect(refusal(() => planOf(content(), texts: {'one': 'a' * 1000, 'two': 'b' * 2001})), SkipReason.textTooLong);
      expect(refusal(() => planOf(content(), texts: {'one': '😀' * 2000, 'two': ''})), isNull, reason: 'code points');
      expect(refusal(() => planOf(content(), texts: {'one': '😀' * 2001, 'two': ''})), SkipReason.textTooLong);
      expect(refusal(() => planOf(content(), texts: {'one': '${'a' * 2000}\u0000\u0007', 'two': ''})), isNull,
          reason: 'what cleaning drops');
      // A caption too
      final captioned = layout(box('root', [b('c', 'countdown', {'to': '2030-01-01T00:00:00Z', 'label': 'one'})]));
      expect(refusal(() => planOf(captioned, texts: {'one': 'a' * 2001})), SkipReason.textTooLong);
      // A description isn't laid out
      final pictured = layout(box('root', [_text('a', text: 'one'), b('pic', 'image', {'asset_id': _wide, 'alt': 'alt'})]));
      expect(refusal(() => planOf(pictured, texts: {'one': 'a', 'alt': 'b' * 2001}, images: _images)), isNull);
      // Every slide counts, shown or not: one bad slide refuses the whole carousel
      final slides = _carousel([
        _slide('s1', 'one'),
        _slide('s2', 'two', more: {'starts_at': '2030-01-01T00:00:00Z'}),
      ]);
      expect(refusal(() => planOf(slides, format: 'inline_carousel', texts: {'one': 'a', 'two': 'b' * 2000})), isNull);
      expect(refusal(() => planOf(slides, format: 'inline_carousel', texts: {'one': 'a', 'two': 'b' * 2001})),
          SkipReason.textTooLong);
    });

    test('a measure that isn\'t a real width stops the layout', () {
      final content = layout(box('root', [_text('a')]));
      for (final value in [double.nan, double.infinity]) {
        expect(refusal(() => planOf(content, texts: {'t': 'x'}, meter: _FixedMeter(value))), SkipReason.layoutFailed,
            reason: '$value');
      }
      expect(refusal(() => planOf(content, texts: {'t': 'x'}, meter: _FixedMeter(0))), isNull);
      // A measure is never below zero
      final negative = planOf(content, texts: {'t': 'x'}, meter: _FixedMeter(-1)).frames.single;
      expect(placed(negative, 'a').text!.widths, [0]);
    });
  });

  group('containers', () {
    test('right-to-left mirrors every box and the side text lines up on', () {
      final content = layout(box('root', [
        b('tag', 'badge', {'text': 'tag'}),
        _text('p'),
        _text('mid', style: {'text_align': 'center'}),
        _text('far', style: {'text_align': 'end'}),
        box('row', [b('ic', 'icon', {'name': 'gift'}), _text('in')], direction: 'horizontal', style: {'spacing': 8, 'align': 'end'}),
      ], style: {'padding': [0, 10, 0, 30]}));
      const texts = {'tag': 'NEW', 't': 'Hello'};
      final ltr = planOf(content, texts: texts).frames.single;
      final rtl = planOf(content, texts: texts, rtl: true).frames.single;
      for (final id in ['root', 'tag', 'p', 'mid', 'far', 'row', 'ic', 'in']) {
        final a = placed(ltr, id);
        final c = placed(rtl, id);
        expect(c.x, near(360 - a.x - a.w), reason: id);
        expect([c.y, c.w, c.h], [a.y, a.w, a.h], reason: id);
      }
      expect(placed(ltr, 'tag').x, 30);
      expect(placed(rtl, 'tag').x, near(360 - 30 - 34));
      expect([placed(ltr, 'p').textAlign, placed(rtl, 'p').textAlign], [Align.start, Align.end]);
      expect([placed(ltr, 'mid').textAlign, placed(rtl, 'mid').textAlign], [Align.center, Align.center]);
      expect([placed(ltr, 'far').textAlign, placed(rtl, 'far').textAlign], [Align.end, Align.start]);
      // In a row, align places a block up and down and never sets the side its text lines up on
      expect([placed(ltr, 'in').textAlign, placed(rtl, 'in').textAlign], [Align.start, Align.end]);
    });

    test('layers: each child at its place, painted by z in the layout\'s order, the container as tall as its lowest child', () {
      final content = layout(box('root', [
        _text('top', style: {'position': {'x': 20, 'y': 100, 'w': 100, 'z': 2}}),
        _text('plain'),
        _text('also', style: {'position': {'x': 5, 'y': 5, 'w': 50, 'h': 300, 'z': 2}}),
        _text('low', style: {'position': {'x': 0, 'y': 0, 'z': 1}}),
      ], direction: 'layered'));
      final frame = planOf(content, texts: {'t': 'x'}).frames.single;
      expect([for (final block in frame.blocks) block.block.id], ['root', 'plain', 'low', 'top', 'also']);
      expect([for (final block in frame.blocks) block.z], [0, 0, 1, 2, 2]);
      final top = placed(frame, 'top');
      expect([top.x, top.y, top.w, top.h], [20, 100, 100, near(21)]);
      // Without a place of its own: the container's corner and width
      final plain = placed(frame, 'plain');
      expect([plain.x, plain.y, plain.w], [0, 0, 360]);
      expect(placed(frame, 'low').w, 360);
      expect(placed(frame, 'also').h, 300);
      expect(frame.heightUnits, 305);
    });

    test('opacity carries into everything inside', () {
      final frame = planOf(
        layout(box('root', [
          box('inner', [_text('a', style: {'opacity': 0.4}), _text('b')], style: {'opacity': 0.5}),
          _text('c'),
        ], style: {'opacity': 0.5})),
        texts: {'t': 'x'},
      ).frames.single;
      expect(placed(frame, 'root').opacity, 0.5);
      expect(placed(frame, 'inner').opacity, 0.25);
      expect(placed(frame, 'a').opacity, near(0.1, 0.0001));
      expect(placed(frame, 'b').opacity, 0.25);
      expect(placed(frame, 'c').opacity, 0.5);
      expect(placed(frame, 'a').style.opacity, 0.4);
    });

    test('a row: fixed children keep their width, the rest share what is left, dividers take its height', () {
      final frame = planOf(
        layout(box('root', [
          box('row', [
            b('ic', 'icon', {'name': 'gift'}),
            b('line', 'divider'),
            _text('one'),
            b('gap', 'spacer', {'size': 'small'}),
            _text('two', style: {'width': 50}),
          ], direction: 'horizontal', style: {'spacing': 4, 'padding': 8}),
        ])),
        texts: {'t': 'Some words here that wrap'},
      ).frames.single;
      // 344 inside; icon 24, divider 1, spacer 8, the set text 50, four gaps of 4: 245 left for the one that shares
      final one = placed(frame, 'one');
      expect(one.w, near(245));
      expect(one.x, near(8 + 24 + 4 + 1 + 4));
      final row = placed(frame, 'row');
      expect(placed(frame, 'line').h, near(row.h - 16));
      expect(placed(frame, 'gap').h, near(row.h - 16));
      expect(placed(frame, 'gap').w, 8);
      expect(placed(frame, 'two').w, 50);
      // Children line up by their middles unless told otherwise
      final icon = placed(frame, 'ic');
      expect(icon.y + icon.h / 2, near(row.y + row.h / 2));
    });

    test('images: their own shape, the file\'s, or 16 to 9', () {
      final frame = planOf(
        layout(box('root', [
          b('own', 'image', {'asset_id': _wide, 'alt': 'alt', 'aspect': 4}),
          b('file', 'image', {'asset_id': _square, 'alt': 'alt'}),
          b('sized', 'image', {'asset_id': _wide, 'alt': 'alt', 'style': {'width': 100, 'height': 30}}),
        ])),
        images: _images,
      ).frames.single;
      expect(placed(frame, 'own').h, 90);
      expect(placed(frame, 'file').h, 360);
      expect([placed(frame, 'sized').w, placed(frame, 'sized').h], [100, 30]);
      // A picture with a side of 0 is refused; one whose size isn't known is 16 to 9
      expect(
        refusal(() => planOf(layout(box('root', [b('pic', 'image', {'asset_id': _wide, 'alt': 'alt'})])),
            images: const {_wide: ImageSize(0, 0)})),
        SkipReason.imageSize,
      );
      final odd = planOf(
        layout(box('root', [b('pic', 'image', {'asset_id': _wide, 'alt': 'alt'})])),
        images: const {_wide: ImageSize.unknown()},
      ).frames.single;
      expect(placed(odd, 'pic').h, near(360 * 9 / 16));
    });

    test('a design with a dark tree is drawn from it in the dark', () {
      final content = {
        ...layout(box('root', [_text('day')])),
        'dark': {
          'mode': 'custom',
          'root': box('night_root', [_text('night', style: {'color': '#FFFFFF'})]),
        },
      };
      final light = planOf(content, texts: {'t': 'x'}).frames.single;
      final dark = planOf(content, texts: {'t': 'x'}, dark: true).frames.single;
      expect([for (final block in light.blocks) block.block.id], ['root', 'day']);
      expect([for (final block in dark.blocks) block.block.id], ['night_root', 'night']);
      expect(dark.rootId, 'night_root');
      expect(placed(dark, 'night').style.color, 0xFFFFFFFF);
    });
  });

  group('countdowns and progress', () {
    final target = DateTime.utc(2030, 1, 2, 2, 3, 4).millisecondsSinceEpoch;

    test('a countdown shows what is left, under its caption', () {
      final frame = planOf(
        layout(box('root', [b('c', 'countdown', {'to': '2030-01-02T02:03:04Z', 'label': 'cap'})])),
        texts: {'cap': 'Ends in'},
        clockMs: DateTime.utc(2030).millisecondsSinceEpoch,
      ).frames.single;
      final countdown = placed(frame, 'c');
      expect(countdown.text!.lines, ['1d 02:03:04']);
      expect(countdown.text!.fontSize, 28);
      expect(countdown.caption!.lines, ['Ends in']);
      expect(countdown.caption!.fontSize, 13);
      // The caption's line, 4 between, the digits' line
      expect(countdown.h, near(13 * 1.4 + 4 + 28 * 1.2));
    });

    test('once it has ended it takes no space, or shows zeros when the layout says so', () {
      Map<String, Object?> content(String? onEnd) => layout(box('root', [
            _text('a'),
            b('c', 'countdown', {'to': '2030-01-02T02:03:04Z', if (onEnd != null) 'on_end': onEnd}),
            _text('z'),
          ], style: {'spacing': 10}));
      final before = planOf(content(null), texts: {'t': 'x'}, clockMs: target - 1).frames.single;
      expect(placed(before, 'c').text!.lines, ['0d 00:00:00']);
      expect(before.blocks.length, 4);
      final ended = planOf(content(null), texts: {'t': 'x'}, clockMs: target).frames.single;
      expect([for (final block in ended.blocks) block.block.id], ['root', 'a', 'z']);
      expect(placed(ended, 'z').y, near(21 + 10), reason: 'no gap is left where it was');
      final zeros = planOf(content('show_zero'), texts: {'t': 'x'}, clockMs: target + 5000).frames.single;
      expect(placed(zeros, 'c').text!.lines, ['0d 00:00:00']);
    });

    test('the digits are written the same way every second', () {
      expect(LayoutEngine.countdownText(target, target - 1000), '0d 00:00:01');
      expect(LayoutEngine.countdownText(target, target - 59 * 1000 - 999), '0d 00:00:59');
      expect(LayoutEngine.countdownText(target, target - 3600 * 1000), '0d 01:00:00');
      expect(LayoutEngine.countdownText(target, target - 100 * 86400 * 1000 - 61 * 1000), '100d 00:01:01');
      expect(LayoutEngine.countdownText(target, target + 5), '0d 00:00:00');
      expect(LayoutEngine.countdownText(0, 0), '0d 00:00:00');
    });

    test('progress counts the goals reached', () {
      final frame = planOf(
        layout(box('root', [
          b('p', 'progress', {'goal_keys': ['kyc', 'funded', 'paid'], 'label': 'cap'}),
          b('bare', 'progress', {'goal_keys': ['kyc']}),
        ])),
        texts: {'cap': '1 of 3 done'},
        goalsDone: {'funded', 'something_else'},
      ).frames.single;
      final progress = placed(frame, 'p');
      expect([progress.done, progress.total], [1, 3]);
      expect(progress.h, near(13 * 1.4 + 6 + 8));
      expect(progress.caption!.lines, ['1 of 3 done']);
      final bare = placed(frame, 'bare');
      expect([bare.done, bare.total, bare.h], [0, 1, 8]);
      expect(bare.caption, isNull);
    });
  });

  group('carousels', () {
    final january = DateTime.utc(2027).millisecondsSinceEpoch;

    test('every slide is as tall as the tallest', () {
      final plan = planOf(
        _carousel([_slide('s1', 'short'), _slide('s2', 'long')]),
        format: 'inline_carousel',
        texts: {'short': 'Hi', 'long': 'A text of several lines.\nTwo\nThree\nFour'},
      );
      expect([for (final frame in plan.frames) frame.slideId], ['s1', 's2']);
      expect([for (final frame in plan.frames) frame.index], [0, 1]);
      expect(plan.frames[0].heightUnits, near(4 * 21));
      expect(plan.frames[1].heightUnits, near(4 * 21));
      // A slide's root takes the shared height; its content stays at the top
      expect(placed(plan.frames[0], 's1_root').h, near(84));
      expect(placed(plan.frames[0], 's1_text').y, 0);
      expect(placed(plan.frames[0], 's1_text').h, near(21), reason: 'its own content keeps its height');
      expect(plan.height, near(84));
      expect(plan.slidesWaiting, isFalse);
    });

    test('slides on different frames are compared by what they take on the screen', () {
      final plan = planOf(
        _carousel([
          _slide('exact', 'a'),
          _slide('themed', 'b', mode: 'match_app'),
        ]),
        format: 'inline_carousel',
        texts: {'a': 'One\nTwo\nThree\nFour', 'b': 'One'},
        width: 180,
      );
      final exact = plan.frames[0];
      final themed = plan.frames[1];
      expect([exact.widthUnits, exact.scale], [360, 0.5]);
      expect([themed.widthUnits, themed.scale], [180, 1]);
      // The exact slide is 84 units, 42 on this screen; the themed one is a line of 21 and 32 of padding: 53
      expect(themed.height, near(53));
      expect(exact.height, near(53));
      expect(exact.heightUnits, near(106));
    });

    test('an Image banner slide is centred in the carousel\'s height', () {
      final plan = planOf(
        _carousel([
          {
            'id': 'pic',
            'design_mode': 'image_banner',
            'root': box('pic_root', [b('image', 'image', {'asset_id': _wide, 'alt': 'alt'})]),
          },
          _slide('words', 'long'),
        ]),
        format: 'inline_carousel',
        texts: {'long': [for (var i = 0; i < 12; i++) 'line'].join('\n')},
        images: _images,
      );
      final picture = plan.frames[0];
      expect(picture.heightUnits, near(252));
      expect(placed(picture, 'pic_root').y, near((252 - 180) / 2));
      expect(placed(picture, 'image').y, near(36));
      expect(placed(plan.frames[1], 'words_root').y, 0);
    });

    test('a slide shows from its start to its end', () {
      List<String?> shown(int clockMs) => [
            for (final frame in planOf(
              _carousel([
                _slide('always', 't'),
                _slide('later', 't', more: {'starts_at': '2027-01-01T00:00:00Z'}),
                _slide('until', 't', more: {'ends_at': '2027-01-01T00:00:00Z'}),
              ]),
              format: 'inline_carousel',
              texts: {'t': 'x'},
              clockMs: clockMs,
            ).frames)
              frame.slideId,
          ];
      expect(shown(january - 1), ['always', 'until']);
      expect(shown(january), ['always', 'later']);
      expect(shown(january + 1), ['always', 'later']);
    });

    test('a slide hides once its goal is reached, or when it is to be left out', () {
      MessagePlan plan({Set<String> goals = const {}, List<String> leaveOut = const []}) => planOf(
            _carousel([
              _slide('kyc', 't', more: {'hide_when_goal': 'kyc_done'}),
              _slide('fund', 't', more: {'hide_when_goal': 'funded'}),
              _slide('news', 't'),
            ]),
            format: 'inline_carousel',
            texts: {'t': 'x'},
            goalsDone: goals,
            leaveOut: leaveOut,
          );
      expect(plan().frames.length, 3);
      expect([for (final frame in plan(goals: {'kyc_done'}).frames) frame.slideId], ['fund', 'news']);
      expect([for (final frame in plan(goals: {'kyc_done'}).frames) frame.index], [0, 1]);
      expect([for (final frame in plan(leaveOut: ['news', 'kyc']).frames) frame.slideId], ['fund']);
      // One left: one frame. None left: nothing to show, and no height
      expect(plan(goals: {'kyc_done', 'funded'}).frames.single.slideId, 'news');
      final none = plan(goals: {'kyc_done', 'funded'}, leaveOut: ['news']);
      expect(none.frames, isEmpty);
      expect(none.height, 0);
    });

    test('a slide whose picture isn\'t on the phone yet is left out; a single message waits whole', () {
      Map<String, Object?> pictured(String id, String asset) => {
            'id': id,
            'design_mode': 'custom',
            'root': box('${id}_root', [b('${id}_pic', 'image', {'asset_id': asset, 'alt': 'alt'})]),
          };
      final plan = planOf(
        _carousel([pictured('here', _wide), pictured('coming', _square)]),
        format: 'inline_carousel',
        images: const {_wide: ImageSize(1080, 540)},
      );
      expect(plan.frames.single.slideId, 'here');
      expect(plan.slidesWaiting, isTrue);
      // The same for a picture that fills a box
      final filled = _carousel([
        _slide('plain', 't'),
        {
          'id': 'filled',
          'design_mode': 'custom',
          'root': box('filled_root', [_text('ft')], style: {'background': {'image': _square}}),
        },
      ]);
      expect(planOf(filled, format: 'inline_carousel', texts: {'t': 'x'}).frames.single.slideId, 'plain');
      expect(planOf(filled, format: 'inline_carousel', texts: {'t': 'x'}, images: _images).frames.length, 2);
      expect(
        refusal(() => planOf(layout(box('root', [b('pic', 'image', {'asset_id': _wide, 'alt': 'alt'})])))),
        SkipReason.assetMissing,
      );
      expect(
        refusal(() => planOf(layout(box('root', [_text('a')], style: {'background': {'image': _wide}})), texts: {'t': 'x'})),
        SkipReason.assetMissing,
      );
    });

    test('a "peek" carousel keeps the edge of its place for the next slide', () {
      final slides = [_slide('s1', 't'), _slide('s2', 't', mode: 'match_app')];
      final full = planOf(_carousel(slides), format: 'inline_carousel', texts: {'t': 'x'}, width: 400);
      final peek = planOf(_carousel(slides, {'slide_size': 'peek'}), format: 'inline_carousel', texts: {'t': 'x'}, width: 400);
      expect(full.slideWidth, 400);
      expect(peek.slideWidth, 360);
      expect(peek.frames[0].width, near(360));
      expect(peek.frames[0].scale, 1);
      expect(full.frames[0].scale, near(400 / 360));
      expect(peek.frames[1].widthUnits, 360);
      expect(full.frames[1].widthUnits, 400);
      expect(peek.carousel!.peek, isTrue);
      expect(LayoutEngine.slideWidth(30, peek.carousel), 15);
      expect(LayoutEngine.slideWidth(30, full.carousel), 30);
    });

    test('slide widths: "peek" and "centered_peek" by their spacing, never below half the place', () {
      final slides = [_slide('s1', 't'), _slide('s2', 't', mode: 'match_app'), _slide('s3', 't')];
      MessagePlan plan(Map<String, Object?> settings, double width) =>
          planOf(_carousel(slides, settings), format: 'inline_carousel', texts: {'t': 'x'}, width: width);
      final centred = plan({'slide_size': 'centered_peek', 'slide_gap': 16, 'side_inset': 40}, 328);
      expect(centred.slideWidth, 216);
      expect(centred.frames[0].width, near(216));
      expect(centred.frames[1].widthUnits, 216, reason: 'match my app is laid out at the slide width itself');
      expect(plan({'slide_size': 'centered_peek'}, 328).slideWidth, 264);
      expect(plan({'slide_size': 'peek', 'slide_gap': 0, 'side_inset': 16}, 328).slideWidth, 312);
      expect(plan({'slide_size': 'full', 'slide_gap': 32, 'side_inset': 64}, 328).slideWidth, 328);
      // The floor: half the place
      expect(plan({'slide_size': 'centered_peek', 'slide_gap': 32, 'side_inset': 64}, 288).slideWidth, 144);
      expect(plan({'slide_size': 'peek'}, 64).slideWidth, 32);
      // Rounded to 4 decimals
      expect(plan({'slide_size': 'centered_peek'}, 82.4).slideWidth, 41.2);
      expect(plan({'slide_size': 'centered_peek'}, 100.12345).slideWidth, 50.0617);
    });

    test('with one slide shown, the slide is as wide as the place, whatever the settings', () {
      const settings = {'slide_size': 'centered_peek', 'slide_gap': 16, 'side_inset': 40};
      final ended = _slide('s2', 't', more: {'ends_at': '2020-01-01T00:00:00Z'});
      final one = planOf(_carousel([_slide('s1', 't'), ended], settings),
          format: 'inline_carousel', texts: {'t': 'x'}, width: 328, clockMs: DateTime.utc(2026).millisecondsSinceEpoch);
      expect(one.frames.length, 1);
      expect(one.slideWidth, 328);
      expect(one.frames.single.width, near(328));
      final both = planOf(_carousel([_slide('s1', 't'), ended], settings), format: 'inline_carousel', texts: {'t': 'x'}, width: 328);
      expect(both.frames.length, 2);
      expect(both.slideWidth, 216);
      // No settings (a place that rotates messages) and one slide: the place's width
      expect(LayoutEngine.slideWidth(328, one.carousel, 1), 328);
      expect(LayoutEngine.slideWidth(328, null), 328);
    });

    test('a slide keeps what the layout says about it', () {
      const tap = {'type': 'deep_link', 'path': '/offers'};
      final plan = planOf(
        _carousel([
          _slide('s1', 't', more: {'layout': 'banner', 'background': '#102030', 'tap_action': tap}),
          _slide('s2', 't'),
        ]),
        format: 'inline_carousel',
        texts: {'t': 'x'},
      );
      expect(plan.frames[0].banner, isTrue);
      expect(plan.frames[0].background, 0xFF102030);
      expect(plan.frames[0].tapAction, tap);
      expect([plan.frames[1].banner, plan.frames[1].background, plan.frames[1].tapAction], [false, 0, null]);
      expect(plan.format, MessageFormat.inlineCarousel);
    });
  });

  group('styles', () {
    ResolvedStyle styleOf(Map<String, Object?> block, {String mode = 'custom', bool dark = false, MessageTheme? theme}) => placed(
          planOf(
            layout(box('root', [block]), mode: mode),
            texts: {'t': 'x'},
            images: _images,
            dark: dark,
            theme: theme,
          ).frames.single,
          block['id']! as String,
        ).style;

    test('an exact design takes the published values unless it sets its own', () {
      var s = styleOf(b('a', 'heading', {'text': 't'}));
      expect([s.fontSize, s.fontWeight, s.lineHeight, s.color], [22, 700, 1.25, 0xFF1A1A1A]);
      s = styleOf(_text('a'));
      expect([s.fontSize, s.fontWeight, s.lineHeight, s.color], [15, 400, 1.4, 0xFF1A1A1A]);
      s = styleOf(b('a', 'badge', {'text': 't'}));
      expect([s.fontSize, s.fontWeight, s.background, s.pill], [12, 600, 0xFFF0F0F0, true]);
      expect([s.padTop, s.padRight, s.padBottom, s.padLeft], [4, 8, 4, 8]);
      s = styleOf(b('a', 'button', {'text': 't', 'action': closes}));
      expect([s.background, s.color, s.cornerRadius, s.minHeight, s.borderWidth], [0xFF1A1A1A, 0xFFFFFFFF, 12, 44, 0]);
      expect([s.padTop, s.padRight], [12, 20]);
      s = styleOf(b('a', 'button', {'text': 't', 'action': closes, 'variant': 'secondary'}));
      expect([s.background, s.color, s.borderWidth, s.borderColor], [0, 0xFF1A1A1A, 1, 0xFF1A1A1A]);
      s = styleOf(b('a', 'button', {'text': 't', 'action': closes, 'variant': 'text'}));
      expect([s.background, s.color, s.borderWidth, s.padRight], [0, 0xFF1A1A1A, 0, 8]);
      s = styleOf(b('a', 'icon', {'name': 'gift', 'style': {'size': 'large'}}));
      expect([s.iconSize, s.color], [32, 0xFF1A1A1A]);
      expect(styleOf(b('a', 'icon', {'name': 'gift'})).iconSize, 24);
      expect(styleOf(b('a', 'divider')).background, 0xFFE0E0E0);
      s = styleOf(b('a', 'countdown', {'to': '2030-01-01T00:00:00Z'}));
      expect([s.fontSize, s.fontWeight, s.lineHeight], [28, 700, 1.2]);
      s = styleOf(b('a', 'progress', {'goal_keys': ['g']}));
      expect([s.color, s.track], [0xFF1A1A1A, 0xFFE0E0E0]);
    });

    test('what the design sets wins', () {
      final s = styleOf(_text('a', style: {
        'color': '#11223344',
        'background': '#FFEEDD',
        'font_size': 30,
        'font_weight': 300,
        'line_height': 2,
        'letter_spacing': 1,
        'padding': [1, 2, 3, 4],
        'corner_radius': 7,
        'border': {'width': 3, 'color': '#00FF00'},
        'shadow': {'x': 1, 'y': 2, 'blur': 3, 'spread': 4},
        'opacity': 0.5,
        'width': 200,
        'height': 90,
        'align': 'center',
        'text_align': 'end',
      }));
      expect([s.color, s.background, s.fontSize, s.fontWeight, s.lineHeight, s.letterSpacing], [0x44112233, 0xFFFFEEDD, 30, 300, 2, 1]);
      expect([s.padTop, s.padRight, s.padBottom, s.padLeft, s.cornerRadius, s.pill], [1, 2, 3, 4, 7, false]);
      expect([s.borderWidth, s.borderColor], [3, 0xFF00FF00]);
      expect([s.shadowX, s.shadowY, s.shadowBlur, s.shadowSpread, s.shadowColor], [1, 2, 3, 4, 0x40000000],
          reason: 'a quarter-opaque black when the design names no colour');
      expect([s.opacity, s.width, s.height, s.align, s.textAlign], [0.5, 200, 90, Align.center, Align.end]);
      expect(styleOf(_text('a', style: {'shadow': {'color': '#FF000080'}})).shadowColor, 0x80FF0000);
      expect(styleOf(_text('a')).shadowColor, 0);
    });

    test('corners: a word, or an exact radius which wins over the word', () {
      expect(styleOf(_text('a', style: {'corner': 'pill'})).pill, isTrue);
      var s = styleOf(_text('a', style: {'corner': 'rounded'}));
      expect([s.cornerRadius, s.pill], [12, false]);
      s = styleOf(b('a', 'badge', {'text': 't', 'style': {'corner': 'square'}}));
      expect([s.cornerRadius, s.pill], [0, false]);
      s = styleOf(b('a', 'badge', {'text': 't', 'style': {'corner': 'pill', 'corner_radius': 5}}));
      expect([s.cornerRadius, s.pill], [5, false]);
      s = styleOf(b('a', 'badge', {'text': 't', 'style': {'corner_radius': 5, 'corner': 'pill'}}));
      expect([s.cornerRadius, s.pill], [5, false]);
    });

    test('a gradient or an image fill takes the place of a colour', () {
      var s = styleOf(b('a', 'badge', {
        'text': 't',
        'style': {
          'background': {
            'gradient': {
              'angle': 90,
              'stops': [
                {'color': '#000000'},
                {'color': '#FFFFFF'},
              ],
            },
          },
        },
      }));
      expect(s.background, 0);
      expect(s.gradient!.angle, 90);
      expect(s.gradient!.stops.length, 2);
      s = styleOf(_text('a', style: {'background': {'image': _square}}));
      expect([s.background, s.backgroundImage], [0, _square]);
    });

    test('"Match my app" takes everything from the app\'s theme', () {
      const light = MessageTheme.lightDefaults;
      var s = styleOf(b('a', 'heading', {'text': 't'}), mode: 'match_app');
      expect([s.fontSize, s.fontWeight, s.lineHeight, s.color], [20, 600, 1.25, light[3]]);
      s = styleOf(b('a', 'heading', {'text': 't', 'style': {'size': 'large', 'emphasis': 'high'}}), mode: 'match_app');
      expect([s.fontSize, s.fontWeight], [24, 700]);
      s = styleOf(_text('a', style: {'size': 'small', 'emphasis': 'low'}), mode: 'match_app');
      expect([s.fontSize, s.fontWeight, s.color], [13, 300, light[6]]);
      s = styleOf(_text('a', style: {'color': 'accent', 'emphasis': 'low'}), mode: 'match_app');
      expect(s.color, light[4]);
      s = styleOf(b('a', 'badge', {'text': 't'}), mode: 'match_app');
      expect([s.fontSize, s.background, s.color, s.pill], [12, light[4], light[5], true]);
      s = styleOf(b('a', 'button', {'text': 't', 'action': closes, 'style': {'size': 'large'}}), mode: 'match_app');
      expect([s.fontSize, s.minHeight, s.background, s.color, s.cornerRadius], [17, 52, light[0], light[5], 12]);
      expect([s.padTop, s.padRight], [8, 20]);
      s = styleOf(b('a', 'button', {'text': 't', 'action': closes, 'variant': 'secondary'}), mode: 'match_app');
      expect([s.background, s.color, s.borderWidth, s.borderColor], [0, light[0], 1, light[0]]);
      s = styleOf(b('a', 'button', {'text': 't', 'action': closes, 'variant': 'text', 'style': {'color': 'secondary'}}), mode: 'match_app');
      expect([s.background, s.color, s.borderWidth, s.padRight], [0, light[1], 0, 8]);
      s = styleOf(b('a', 'icon', {'name': 'gift', 'style': {'size': 'small'}}), mode: 'match_app');
      expect([s.iconSize, s.color], [16, light[4]]);
      expect(styleOf(b('a', 'divider'), mode: 'match_app').background, light[6]);
      s = styleOf(b('a', 'progress', {'goal_keys': ['g']}), mode: 'match_app');
      expect([s.color, s.track], [light[0], light[6]]);
      s = styleOf(b('a', 'countdown', {'to': '2030-01-01T00:00:00Z'}), mode: 'match_app');
      expect([s.fontSize, s.fontWeight, s.color], [28, 700, light[3]]);
    });

    test('the root of a "Match my app" message is the app\'s surface, padded and rounded', () {
      final frame = planOf(
        layout(box('root', [box('inner', [_text('a')])], style: {'size': 'large'}), mode: 'match_app'),
        texts: {'t': 'x'},
      ).frames.single;
      final root = placed(frame, 'root').style;
      expect([root.background, root.padTop, root.padLeft, root.spacing, root.cornerRadius], [0xFFFFFFFF, 20, 20, 12, 12]);
      final inner = placed(frame, 'inner').style;
      expect([inner.background, inner.padTop, inner.spacing, inner.cornerRadius], [0, 0, 8, 0]);
    });

    test('in the dark it takes the theme\'s dark colours, and the app\'s own colours and corners replace the neutral ones', () {
      const dark = MessageTheme.darkDefaults;
      expect(styleOf(_text('a'), mode: 'match_app', dark: true).color, dark[3]);
      final theme = MessageTheme(cornerRadius: 4)
        ..setColor('primary', 0xFF112233)
        ..setColor('surface', 0xFFFAFAFA)
        ..setColor('text', 0xFF000000, 0xFFEEEEEE)
        ..setColor('brand', 0xFF123456);
      // A brand colour given once serves the dark too; surface and text keep their dark defaults unless given
      expect([theme.light[0], theme.dark[0]], [0xFF112233, 0xFF112233]);
      expect([theme.light[2], theme.dark[2]], [0xFFFAFAFA, dark[2]]);
      expect([theme.light[3], theme.dark[3]], [0xFF000000, 0xFFEEEEEE]);
      final button = b('a', 'button', {'text': 't', 'action': closes});
      var s = styleOf(button, mode: 'match_app', theme: theme);
      expect([s.background, s.cornerRadius], [0xFF112233, 4]);
      s = styleOf(_text('a'), mode: 'match_app', theme: theme, dark: true);
      expect(s.color, 0xFFEEEEEE);
      // The neutral palette itself is never changed
      expect(MessageTheme().light, MessageTheme.lightDefaults);
    });

    test('the corner as drawn: half the height for a pill, never more than half a side', () {
      final frame = planOf(
        layout(box('root', [
          b('pill', 'badge', {'text': 't'}),
          _text('round', style: {'corner_radius': 100, 'width': 50}),
          _text('small', style: {'corner_radius': 4}),
        ])),
        texts: {'t': 'x'},
      ).frames.single;
      expect(placed(frame, 'pill').radius, near(23 / 2));
      expect(placed(frame, 'round').radius, near(21 / 2));
      expect(placed(frame, 'small').radius, 4);
    });
  });

  group('what the widgets get', () {
    test('the pictures a frame draws, each with its box in pixels', () {
      final frame = planOf(
        layout(box('root', [
          b('pic', 'image', {'asset_id': _wide, 'alt': 'alt', 'fit': 'contain'}),
          _text('a'),
        ], style: {'background': {'image': _square}, 'padding': 10})),
        texts: {'t': 'x'},
        images: _images,
        width: 300,
      ).frames.single;
      final needs = frame.images(2.5);
      expect([for (final need in needs) need.key], [r'root$bg', 'pic']);
      expect(needs[0].assetId, _square);
      expect(needs[0].cover, isTrue);
      // 360 x 211 units (170 of picture, 21 of text, 20 of padding) at 300 / 360 and 2.5 pixels a point
      expect([needs[0].width, needs[0].height], [750, (211 * 300 / 360 * 2.5).ceil()]);
      expect(needs[1].assetId, _wide);
      expect(needs[1].cover, isFalse);
      expect([needs[1].width, needs[1].height], [(340 * 300 / 360 * 2.5).ceil(), (170 * 300 / 360 * 2.5).ceil()]);
      expect(planOf(layout(box('root', [_text('a')])), texts: {'t': 'x'}).frames.single.images(3), isEmpty);
    });

    test('a block keeps what the layout says about it', () {
      const action = {'type': 'web', 'url': 'https://example.com/terms'};
      const tap = {'type': 'deep_link', 'path': '/wallet'};
      final plan = planOf(
        {
          ...layout(box('root', [
            b('go', 'button', {'text': 't', 'variant': 'secondary', 'action': action}),
            b('ic', 'icon', {'name': 'wallet'}),
            b('h', 'heading', {'text': 't', 'translation_key': 'home.title'}),
            b('pic', 'image', {'asset_id': _wide, 'alt': 'alt'}),
            b('p', 'progress', {'goal_keys': ['a', 'b']}),
            b('c', 'countdown', {'to': '2030-01-01T00:00:00Z', 'on_end': 'show_zero'}),
          ])),
          'tap_action': tap,
          'dismiss': {'swipe': true},
        },
        texts: {'t': 'x'},
        images: _images,
      );
      final frame = plan.frames.single;
      expect(frame.tapAction, tap);
      expect(placed(frame, 'go').block.action, action);
      expect(placed(frame, 'go').block.variant, 1);
      expect(placed(frame, 'ic').block.icon, 'wallet');
      expect(placed(frame, 'h').block.translationKey, 'home.title');
      expect([placed(frame, 'pic').block.assetId, placed(frame, 'pic').block.altId], [_wide, 'alt']);
      expect(placed(frame, 'p').block.goalKeys, ['a', 'b']);
      expect(placed(frame, 'c').block.hideAtEnd, isFalse);
      expect(placed(frame, 'c').block.toMs, DateTime.utc(2030).millisecondsSinceEpoch);
      expect(plan.dismiss.swipe, isTrue);
      expect(plan.format, MessageFormat.inlineCard);
      expect(plan.env.availableWidth, 360);
      for (final block in frame.blocks) {
        expect(block.children, isNull, reason: 'a finished plan is one flat list');
      }
    });

    test('where text is drawn inside its box', () {
      final content = layout(box('root', [
        _text('p', style: {'padding': [6, 8, 6, 8]}),
        b('go', 'button', {'text': 't', 'action': closes}),
        b('left', 'button', {'text': 't', 'action': closes, 'style': {'text_align': 'start', 'width': 200}}),
        b('c', 'countdown', {'to': '2030-01-01T00:00:00Z', 'label': 't'}),
        b('bare', 'countdown', {'to': '2030-01-01T00:00:00Z'}),
        b('pr', 'progress', {'goal_keys': ['a'], 'label': 't'}),
      ], style: {'align': 'end'}));
      final ltr = planOf(content, texts: {'t': 'Go'}).frames.single;
      final rtl = planOf(content, texts: {'t': 'Go'}, rtl: true).frames.single;
      // Running text starts under its top padding, on the side its container gives it
      expect(placed(ltr, 'p').textTop, 6);
      expect([placed(ltr, 'p').lineAlign, placed(rtl, 'p').lineAlign], [Align.end, Align.start]);
      // A label's line sits in the middle of its box, both ways, unless its design says otherwise
      final go = placed(ltr, 'go');
      expect(go.h, 44);
      expect(go.textTop, near((44 - 15 * 1.25) / 2));
      expect([go.textAlign, go.lineAlign], [Align.center, Align.center]);
      expect(placed(rtl, 'go').lineAlign, Align.center);
      expect([placed(ltr, 'left').lineAlign, placed(rtl, 'left').lineAlign], [Align.start, Align.end]);
      // A countdown's digits and a progress bar come under the caption and its gap
      expect(placed(ltr, 'c').gaugeTop, near(13 * 1.4 + 4));
      expect(placed(ltr, 'bare').gaugeTop, 0);
      expect(placed(ltr, 'pr').gaugeTop, near(13 * 1.4 + 6));
      expect(placed(ltr, 'pr').h - placed(ltr, 'pr').gaugeTop, near(PlacedBlock.progressBar));
      expect(placed(ltr, 'c').h - placed(ltr, 'c').gaugeTop, near(placed(ltr, 'c').text!.lineHeight));
    });

    test('how much text grows with the phone\'s setting', () {
      expect(RenderEnvironment.textScale(1, 1.3), 1);
      expect(RenderEnvironment.textScale(1.15, 1.3), 1.15);
      expect(RenderEnvironment.textScale(2, 1.3), 1.3);
      expect(RenderEnvironment.textScale(2, 1.15), 1.15);
      expect(RenderEnvironment.textScale(2, 5), 1.3, reason: 'never more than 1.3');
      expect(RenderEnvironment.textScale(0.85, 1.3), 1, reason: 'a setting below 1.0 lays out at 1.0');
      expect(RenderEnvironment.textScale(2, 0.5), 1.15, reason: 'the cap is kept from 1.15 to 1.3');
      expect(RenderEnvironment.textScale(2, double.nan), 1.3, reason: 'a cap that isn\'t a number is the most');
      // "Match my app" follows the setting from 1.0 to 2.0, whatever the organisation's cap
      expect(RenderEnvironment.matchTextScale(1.3), 1.3);
      expect(RenderEnvironment.matchTextScale(1.8), 1.8);
      expect(RenderEnvironment.matchTextScale(3), 2);
      expect(RenderEnvironment.matchTextScale(0.85), 1);
      expect(RenderEnvironment.matchTextScale(double.nan), 1);
      expect(RenderEnvironment.textScaleFor(DesignMode.matchApp, 1.8, 1.15), 1.8);
      expect(RenderEnvironment.textScaleFor(DesignMode.custom, 1.8, 1.15), 1.15);
      expect(RenderEnvironment.textScaleFor(DesignMode.imageBanner, 1.8, 1.3), 1.3);
      expect(RenderEnvironment.textScale(0, 1.3), 1);
      expect(RenderEnvironment.textScale(double.nan, 1.3), 1);
    });
  });

  group('time', () {
    test('a layout that takes too long stops at the next block or word', () {
      var now = 0;
      MsgClock.micros = () => now;
      // 4 ms a measure: the 400 ms a plan may take are gone after 100 of the 160 this layout needs
      final slow = _SlowMeter(() => now += 4000);
      final content = layout(box('root', [for (var i = 0; i < 20; i++) _text('t$i')]));
      expect(
        () => planOf(content, texts: {'t': 'some words to measure in every block'}, meter: slow, deadline: Deadline(Deadline.plan)),
        throwsA(isA<BudgetExceeded>()),
      );
      // It stopped at the very next word
      expect(slow.calls, inInclusiveRange(100, 101));
      // With time enough the same layout is planned
      MsgClock.reset();
      final patient = _SlowMeter(() {});
      planOf(content, texts: {'t': 'some words to measure in every block'}, meter: patient);
      expect(patient.calls, 160);
    });

    test('a deadline that has already passed stops before anything is measured', () {
      var now = 0;
      MsgClock.micros = () => now;
      final deadline = Deadline(const Duration(milliseconds: 1));
      now = 5000;
      final meter = HalfEmMeter();
      expect(() => planOf(layout(box('root', [_text('a')])), texts: {'t': 'x'}, meter: meter, deadline: deadline),
          throwsA(isA<BudgetExceeded>()));
      expect(meter.asked, isEmpty);
    });

    test('planning again after the frame was given back gives the same plan', () {
      final content = {
        ...layout(
          box('root', [
            b('h', 'heading', {'text': 'title'}),
            box('row', [b('tag', 'badge', {'text': 'tag'}), _text('p', text: 'body')], direction: 'horizontal', style: {'spacing': 8}),
            _text('fixed', text: 'body', style: {'height': 30, 'font_size': 20}),
            b('go', 'button', {'text': 'title', 'action': closes}),
            b('c', 'countdown', {'to': '2030-01-01T00:00:00Z', 'label': 'tag'}),
          ], style: {'padding': 16, 'spacing': 8}),
          more: {'text_overflow': 'shrink'},
        ),
      };
      const texts = {
        'title': 'A heading of a few words',
        'tag': 'NEW',
        'body': 'Body copy that runs over several lines so that there is something to measure, word after word.',
      };
      final whole = _SlicedMeter(1 << 30);
      final expected = describe(planOf(content, texts: texts, meter: whole));
      expect(whole.slices, 0);

      final sliced = _SlicedMeter(7);
      MessagePlan? plan;
      var passes = 0;
      while (plan == null) {
        passes++;
        expect(passes, lessThan(200));
        try {
          plan = planOf(content, texts: texts, meter: sliced);
        } on SliceEnd {
          // The next frame: again from the start, with what was measured remembered
        }
      }
      expect(sliced.slices, greaterThan(3));
      expect(passes, sliced.slices + 1);
      expect(describe(plan), expected);
      expect(sliced.known.length, whole.known.length, reason: 'nothing was measured that the whole run didn\'t need');
    });

    test('each step is marked for the fault tests', () {
      final seen = <GuardSite>{};
      Faults.hook = seen.add;
      planOf(layout(box('root', [_text('a')])), texts: {'t': 'x'});
      expect(seen, {GuardSite.parse, GuardSite.plan, GuardSite.style, GuardSite.measure});
      // A step that breaks stops the plan with whatever it threw
      for (final site in [GuardSite.plan, GuardSite.style, GuardSite.measure]) {
        Faults.hook = (at) {
          if (at == site) throw StateError('broken at ${site.name}');
        };
        expect(() => planOf(layout(box('root', [_text('a')])), texts: {'t': 'x'}), throwsStateError, reason: site.name);
      }
    });
  });
}

/// Takes its time over every measure.
class _SlowMeter implements TextMeter {
  _SlowMeter(this.tick);

  final void Function() tick;
  int calls = 0;

  @override
  List<int> get weights => const [];

  @override
  double advance(String text, int weight) {
    calls++;
    tick();
    return text.runes.length * 0.5;
  }
}
