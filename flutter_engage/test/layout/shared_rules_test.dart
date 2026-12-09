import 'package:clikgate_engage/src/layout/engine.dart';
import 'package:clikgate_engage/src/layout/model.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/layout/text.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const _wide = 'ias_01JFIXTUREWIDE000000000000';

Map<String, Object?> _text(String id, {String text = 't', Map<String, Object?>? style}) =>
    b(id, 'text', {'text': text, if (style != null) 'style': style});

Map<String, Object?> _button(String id, String text) => b(id, 'button', {'text': text, 'action': closes});

RenderInput _input(Object? content, Map<String, String> texts,
        {String format = 'inline_card', double width = 360, double fixed = 1, double match = 1}) =>
    RenderInput(
      message: LayoutParser.parse(format, content),
      texts: texts,
      env: RenderEnvironment(availableWidth: width, textScaleFixed: fixed, textScaleMatch: match),
      meter: HalfEmMeter(),
    );

Deadline _time() => Deadline(const Duration(seconds: 30));

/// The rules every renderer shares, each by itself (the conformance suite checks them all together).
void main() {
  group('text', () {
    test('cleaning: line separators become line breaks, a tab a space, other control characters go', () {
      expect(cleanText('plain words'), 'plain words');
      expect(cleanText('a\r\nb\rc d e\u0085f'), 'a\nb\nc\nd\ne\nf');
      expect(cleanText('a\r\r\nb'), 'a\n\nb');
      expect(cleanText('a\tb'), 'a b');
      expect(cleanText('a\u0000b\u0007c\u001Fd\u007Fe\u0080f\u009Fg'), 'abcdefg');
      expect(cleanText(' ​\u{1F600}'), ' ​\u{1F600}', reason: 'nothing else changes');
    });

    test('a long word breaks between clusters, never inside one', () {
      List<String> lines(String text, double width) =>
          TextBreaker.breakLines(text, width, null, (line) => line.runes.length * 5.0).lines;
      // A letter and its marks
      expect(lines('ééé', 10), ['é', 'é', 'é']);
      // A joined emoji: never on either side of the joiner
      const family = '\u{1F469}‍\u{1F467}';
      expect(lines('$family$family', 15), [family, family]);
      // Flags: regional indicators in pairs from the start of a run
      const ng = '\u{1F1F3}\u{1F1EC}';
      const gh = '\u{1F1EC}\u{1F1ED}';
      expect(lines('$ng$gh', 10), [ng, gh]);
      // A subdivision flag's tags and a variation selector join their cluster
      const wales = '\u{1F3F4}\u{E0067}\u{E0062}\u{E0077}\u{E006C}\u{E0073}\u{E007F}';
      expect(Clusters.count(wales, 0, wales.length), 1);
      expect(Clusters.count('❤️', 0, 2), 1);
      // A skin tone joins its emoji
      expect(Clusters.count('\u{1F44D}\u{1F3FD}', 0, 4), 1);
      // Each piece holds as many clusters as fit, at least one
      expect(lines('abcdef', 1), ['a', 'b', 'c', 'd', 'e', 'f']);
    });

    test('letter spacing counts clusters, and a measure is never below zero', () {
      expect(letters('é'), 1);
      expect(letters('\u{1F1F3}\u{1F1EC}'), 1);
      expect(letters('a b'), 3, reason: 'a break space is a cluster too');
      final frame = planOf(
        layout(box('root', [_text('a', style: {'font_size': 10, 'letter_spacing': -1})])),
        texts: {'t': 'é'},
      ).frames.single;
      // Two code points at 5 each, one cluster at -1
      expect(placed(frame, 'a').text!.widths, [9]);
    });

    test('a label is as wide as its widest paragraph, without break spaces at its ends', () {
      expect(TextBreaker.naturalWidth('  NEW  ', (line) => line.length * 6.0), 18);
      expect(TextBreaker.naturalWidth('Line one\nLine two!', (line) => line.length * 6.0), 54);
      expect(TextBreaker.naturalWidth('', (line) => line.length * 6.0), 0);
      final frame = planOf(layout(box('root', [b('g', 'badge', {'text': 't'})])), texts: {'t': '  NEW  '}).frames.single;
      expect(placed(frame, 'g').w, 34);
    });

    test('a text is cleaned before it is laid out', () {
      final frame = planOf(layout(box('root', [_text('a')])), texts: {'t': 'one\r\ntwo\tthree\u0007'}).frames.single;
      expect(placed(frame, 'a').text!.lines, ['one', 'two three']);
    });
  });

  group('rows', () {
    test('what the narrow children leave of their share goes once to the others', () {
      final frame = planOf(
        layout(box('root', [b('a', 'badge', {'text': 's'}), _button('b', 'l'), _button('c', 'l')],
            direction: 'horizontal', style: {'spacing': 10})),
        texts: {'s': 'Hi', 'l': 'A much longer label here'},
      ).frames.single;
      // Each may take (360 - 20) / 3 at most; the badge takes 28, and the buttons share what it leaves
      expect([placed(frame, 'a').x, placed(frame, 'a').w], [0, 28]);
      expect([placed(frame, 'b').x, placed(frame, 'b').w], [38, 156]);
      expect([placed(frame, 'c').x, placed(frame, 'c').w], [204, 156]);
      expect(placed(frame, 'b').text!.lines, ['A much longer', 'label here']);
    });

    test('justify places the children when none shares the space', () {
      List<double> xs(String justify) {
        final frame = planOf(
          layout(box('root', [b('i', 'icon', {'name': 'gift'}), b('g', 'badge', {'text': 't'})],
              direction: 'horizontal', style: {'justify': justify, 'padding': 10, 'spacing': 4})),
          texts: {'t': 'NEW'},
        ).frames.single;
        return [placed(frame, 'i').x, placed(frame, 'g').x];
      }

      expect(xs('start'), [10, 38]);
      expect(xs('center'), [149, 177]);
      expect(xs('end'), [288, 316]);
      expect(xs('between'), [10, 316]);
      // With a child that shares the space, justify does nothing
      final shared = planOf(
        layout(box('root', [b('i', 'icon', {'name': 'gift'}), _text('a')],
            direction: 'horizontal', style: {'justify': 'end'})),
        texts: {'t': 'Hi'},
      ).frames.single;
      expect(placed(shared, 'i').x, 0);
    });

    test('a divider and a spacer in a row are never wider than their space', () {
      final frame = planOf(
        layout(box('root', [
          box('row', [b('d', 'divider', {'style': {'width': 50}}), b('sp', 'spacer', {'size': 'large'})],
              direction: 'horizontal', style: {'width': 30}),
        ])),
      ).frames.single;
      expect([placed(frame, 'd').w, placed(frame, 'sp').x, placed(frame, 'sp').w], [15, 15, 15]);
    });

    test('in a row, align places a block up and down and never sets the side its text lines up on', () {
      final frame = planOf(
        layout(box('root', [_text('a'), b('g', 'badge', {'text': 't'}), box('c', [_text('d')])],
            direction: 'horizontal', style: {'align': 'end'})),
        texts: {'t': 'Hi'},
      ).frames.single;
      expect(placed(frame, 'root').textAlign, Align.end);
      expect(placed(frame, 'a').textAlign, Align.start);
      expect(placed(frame, 'a').y, 2);
      expect(placed(frame, 'g').textAlign, Align.center, reason: 'a label is centred unless it says otherwise');
      expect(placed(frame, 'c').textAlign, Align.start);
      expect(placed(frame, 'd').textAlign, Align.start);
    });
  });

  group('blocks', () {
    test('a placed child without a width reaches the right edge of its container', () {
      final frame = planOf(
        layout(box('root', [_text('t', style: {'position': {'x': 300, 'y': 10}})], direction: 'layered')),
        texts: {'t': 'Hi'},
      ).frames.single;
      expect([placed(frame, 't').x, placed(frame, 't').w], [300, 60]);
      expect(frame.heightUnits, 31);
    });

    test('a picture\'s shape is kept from 1:10 to 10:1', () {
      Map<String, Object?> content() => layout(box('root', [b('p', 'image', {'asset_id': _wide, 'alt': 't'})]));
      expect(placed(planOf(content(), images: const {_wide: ImageSize(2000, 10)}).frames.single, 'p').h, 36);
      expect(placed(planOf(content(), images: const {_wide: ImageSize(10, 2000)}).frames.single, 'p').h, 3600);
    });
  });

  group('frames', () {
    test('a design frame scales to at most 540 wide; "Match my app" is laid out at the width', () {
      final wide = planOf(layout(box('root', [_text('a')])), texts: {'t': 'Hi'}, width: 800, format: 'full_screen');
      expect(wide.frames.single.scale, near(540 / 360));
      expect(wide.frames.single.width, near(540));
      expect(wide.slideWidth, 800, reason: 'centred in the width it gets');
      final narrow = planOf(layout(box('root', [_text('a')])), texts: {'t': 'Hi'}, width: 328);
      expect(narrow.frames.single.scale, near(328 / 360));
      final themed = planOf(layout(box('root', [_text('a')]), mode: 'match_app'), texts: {'t': 'Hi'}, width: 800);
      expect([themed.frames.single.widthUnits, themed.frames.single.scale], [600, 1]);
    });

    test('the widths a message gets', () {
      expect(LayoutEngine.availableWidth(MessageFormat.inlineBanner, 360), 328);
      expect(LayoutEngine.availableWidth(MessageFormat.inlineCard, 360, 0.5), 180);
      expect(LayoutEngine.availableWidth(MessageFormat.inlineCarousel, 360, 0.1), 328, reason: 'a ratio below 0.2');
      expect(LayoutEngine.availableWidth(MessageFormat.dialog, 360), 312);
      expect(LayoutEngine.availableWidth(MessageFormat.dialog, 800), 480);
      expect(LayoutEngine.availableWidth(MessageFormat.bottomSheet, 412), 412);
      expect(LayoutEngine.designScale(800), near(540 / 360));
    });

    test('each design mode takes its own text scale, and the frame says which', () {
      final content = {
        'schema_version': 1,
        'slides': [
          {'id': 'exact', 'design_mode': 'custom', 'root': box('r1', [_text('a')])},
          {'id': 'themed', 'design_mode': 'match_app', 'root': box('r2', [_text('b')])},
        ],
      };
      final plan = LayoutEngine.plan(
        _input(content, {'t': 'Hi'}, format: 'inline_carousel', fixed: 1.15, match: 1.8),
        _time(),
      );
      expect(plan.frames[0].textScale, 1.15);
      expect(plan.frames[1].textScale, 1.8);
      expect(placed(plan.frames[1], 'b').text!.fontSize, near(15 * 1.8));
      // What the engine is given is kept to each mode's range
      final over = LayoutEngine.plan(_input(content, {'t': 'Hi'}, format: 'inline_carousel', fixed: 2, match: 3), _time());
      expect([over.frames[0].textScale, over.frames[1].textScale], [1.3, 2]);
      final under = LayoutEngine.plan(_input(content, {'t': 'Hi'}, format: 'inline_carousel', fixed: 0.8, match: 0.8), _time());
      expect([under.frames[0].textScale, under.frames[1].textScale], [1, 1]);
    });

    test('a carousel\'s roots take the shared height; one slide left is one frame at its own height', () {
      final content = {
        'schema_version': 1,
        'slides': [
          {'id': 's1', 'root': box('r1', [_text('a', text: 'short')], style: {'background': 'surface'})},
          {'id': 's2', 'root': box('r2', [_text('b', text: 'long')])},
          {'id': 's3', 'starts_at': '2030-01-01T00:00:00Z', 'root': box('r3', [_text('c', text: 'short')])},
        ],
      };
      final texts = {'short': 'Hi', 'long': 'One\nTwo\nThree'};
      final plan = planOf(content, format: 'inline_carousel', texts: texts);
      expect(plan.frames.length, 2, reason: 'the slide that hasn\'t started is left out');
      expect(placed(plan.frames[0], 'r1').h, near(63 + 32));
      expect(placed(plan.frames[0], 'a').y, 16, reason: 'its content stays at the top');
      final one = planOf(content, format: 'inline_carousel', texts: texts, goalsDone: const {}, leaveOut: const ['s2']);
      expect(one.frames.single.heightUnits, near(21 + 32));
    });

    test('the plan says when it must be made again', () {
      final countdown = layout(box('root', [b('c', 'countdown', {'to': '2030-01-01T00:00:00Z'})]));
      expect(planOf(countdown).changesAtMs, DateTime.utc(2030).millisecondsSinceEpoch);
      final zero = layout(box('root', [b('c', 'countdown', {'to': '2030-01-01T00:00:00Z', 'on_end': 'show_zero'})]));
      expect(planOf(zero).changesAtMs, 0);
      expect(planOf(countdown, clockMs: DateTime.utc(2031).millisecondsSinceEpoch).changesAtMs, 0);
      final slides = {
        'schema_version': 1,
        'slides': [
          {'id': 's1', 'ends_at': '2029-01-01T00:00:00Z', 'root': box('r1', [_text('a')])},
          {'id': 's2', 'starts_at': '2028-01-01T00:00:00Z', 'root': box('r2', [_text('b')])},
        ],
      };
      expect(planOf(slides, format: 'inline_carousel', texts: {'t': 'x'}).changesAtMs,
          DateTime.utc(2028).millisecondsSinceEpoch);
    });
  });

  group('rotating places', () {
    final banner = layout(box('root', [_text('a', text: 's')], style: {'padding': 10}));
    final card = layout(box('root', [_text('b', text: 's')]), mode: 'match_app');

    test('the messages share the tallest one\'s height, each laid out by itself', () {
      final planned = LayoutEngine.planRotation([
        _input(banner, {'s': 'Short'}, format: 'inline_banner'),
        _input(card, {'s': 'One\nTwo\nThree'}),
      ], _time());
      expect(planned.refused, [null, null]);
      final heights = [for (final plan in planned.plans) plan!.frames.single.heightUnits];
      expect(heights, [95, 95]);
      expect(placed(planned.plans[0]!.frames.single, 'root').h, 95);
      expect(placed(planned.plans[0]!.frames.single, 'a').y, 10);
      expect(placed(planned.plans[1]!.frames.single, 'b').h, 63);
    });

    test('a message refused by itself is left out, and the others show', () {
      final planned = LayoutEngine.planRotation([
        _input(banner, {'s': 'a' * 2001}, format: 'inline_banner'),
        _input(card, {'s': 'One'}),
      ], _time());
      expect(planned.refused[0]!.reason, SkipReason.textTooLong);
      expect(planned.plans[0], isNull);
      expect(planned.plans[1]!.frames.single.heightUnits, 21 + 32);
    });

    test('at most five messages', () {
      final planned = LayoutEngine.planRotation(
          [for (var i = 0; i < 7; i++) _input(card, {'s': 'One'})], _time());
      expect(planned.plans.length, 5);
    });
  });

  group('the shared limits', () {
    test('200 lines a block, a caption too', () {
      Map<String, Object?> content() => layout(box('root', [_text('a', style: {'width': 1, 'font_size': 8})]));
      expect(refusal(() => planOf(content(), texts: {'t': List.filled(200, 'a').join(' ')})), isNull);
      expect(refusal(() => planOf(content(), texts: {'t': List.filled(201, 'a').join(' ')})), SkipReason.tooManyLines);
      final caption = layout(box('root', [
        box('narrow', [b('p', 'progress', {'goal_keys': ['a'], 'label': 't'})], style: {'width': 1}),
      ]));
      expect(refusal(() => planOf(caption, texts: {'t': List.filled(201, 'a').join(' ')})), SkipReason.tooManyLines);
    });

    test('every box edge within -360 to 4,360 units, after mirroring', () {
      Map<String, Object?> layer(String id, Object? child) =>
          box(id, [child], direction: 'layered', style: {'position': {'x': 300, 'y': 0, 'w': 60}});
      final content = layout(box('root', [
        layer('c1', layer('c2', _text('t', style: {'position': {'x': 300, 'y': 0, 'w': 60}}))),
      ], direction: 'layered'));
      expect(refusal(() => planOf(content, texts: {'t': 'x'})), isNull);
      expect(refusal(() => planOf(content, texts: {'t': 'x'}, rtl: true)), SkipReason.boxOutOfBounds);
      // A "Match my app" frame wider than the edge limit
      expect(refusal(() => planOf(layout(box('root', [_text('a')]), mode: 'match_app'), texts: {'t': 'x'}, width: 4400, format: 'bottom_sheet')),
          SkipReason.boxOutOfBounds);
    });

    test('a picture with a side of 0 is refused in every root, shown or not', () {
      final content = {
        ...layout(box('root', [_text('a')])),
        'dark': {
          'mode': 'custom',
          'root': box('night', [b('p', 'image', {'asset_id': _wide, 'alt': 't'})]),
        },
      };
      expect(refusal(() => planOf(content, texts: {'t': 'x'}, images: const {_wide: ImageSize(0, 480)})),
          SkipReason.imageSize);
      expect(refusal(() => planOf(content, texts: {'t': 'x'}, images: const {_wide: ImageSize(480, 480)})), isNull);
    });
  });

  group('reading a layout', () {
    test('a block reads only its own styles', () {
      expect(parseRefusal(layout(box('root', [b('p', 'image', {'asset_id': _wide, 'alt': 't', 'style': {'padding': 4}})]))),
          SkipReason.unknownStyle);
      expect(parseRefusal(layout(box('root', [b('s', 'spacer', {'style': {'height': 20}})]))), SkipReason.unknownStyle);
      expect(parseRefusal(layout(box('root', [_text('a', style: {'emphasis': 'high'})]))), SkipReason.unknownStyle);
      expect(parseRefusal(layout(box('root', [_text('a')], direction: 'layered', style: {'spacing': 4}))),
          SkipReason.unknownStyle);
      expect(parseRefusal(layout(box('root', [_text('a')], style: {'justify': 'end'}))), SkipReason.unknownStyle,
          reason: 'justify is for rows');
      expect(parseRefusal(layout(box('root', [_text('a')], direction: 'horizontal', style: {'justify': 'end'}))), isNull);
      expect(parseRefusal(layout(box('root', [b('c', 'countdown', {'to': '2030-01-01T00:00:00Z', 'style': {'height': 9}})]))),
          SkipReason.unknownStyle);
    });

    test('letters never overlap: letter spacing is at least a tenth of the font size, negated', () {
      expect(parseRefusal(layout(box('root', [_text('a', style: {'letter_spacing': -1.5})]))), isNull);
      expect(parseRefusal(layout(box('root', [_text('a', style: {'letter_spacing': -1.51})]))), SkipReason.invalidLayout);
      expect(parseRefusal(layout(box('root', [b('h', 'heading', {'text': 't', 'style': {'letter_spacing': -2.2}})]))), isNull);
      expect(parseRefusal(layout(box('root', [_text('a', style: {'letter_spacing': -5, 'font_size': 50})]))), isNull);
      expect(parseRefusal(layout(box('root', [_text('a', style: {'letter_spacing': -5, 'font_size': 8})]))),
          SkipReason.invalidLayout);
    });

    test('each goal of a progress bar is counted once', () {
      expect(parseRefusal(layout(box('root', [b('p', 'progress', {'goal_keys': ['a', 'b']})]))), isNull);
      expect(parseRefusal(layout(box('root', [b('p', 'progress', {'goal_keys': ['a', 'a']})]))), SkipReason.invalidLayout);
    });

    test('a slide\'s dates are in the stored form too', () {
      Map<String, Object?> carousel(String startsAt) => {
            'schema_version': 1,
            'slides': [
              {'id': 's1', 'starts_at': startsAt, 'root': box('r1', [_text('a')])},
              {'id': 's2', 'root': box('r2', [_text('b')])},
            ],
          };
      expect(parseRefusal(carousel('2030-01-01T00:00:00Z'), format: 'inline_carousel'), isNull);
      expect(parseRefusal(carousel('2030-01-01'), format: 'inline_carousel'), SkipReason.invalidLayout);
    });
  });

  group('languages', () {
    test('a script decides, else the language', () {
      for (final code in ['ar', 'ckb', 'nqo', 'syr', 'ar-EG', 'pa-Arab', 'az_Arab', 'ff-Adlm', 'AR', 'en-Arab']) {
        expect(Languages.rightToLeft(code), isTrue, reason: code);
      }
      for (final code in ['en', 'yo', 'pcm', 'ku-Latn', 'ks-Deva', '', '-', 'ar-Latn-EG']) {
        expect(Languages.rightToLeft(code), isFalse, reason: code);
      }
    });
  });
}
