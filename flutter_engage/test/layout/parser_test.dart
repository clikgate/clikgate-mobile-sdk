import 'package:clikgate_engage/src/layout/model.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const _asset = 'ias_01JFIXTUREWIDE000000000000';
const _asset2 = 'ias_01JFIXTURESQUARE0000000000';

Map<String, Object?> _text(String id, [Map<String, Object?>? style]) => b(id, 'text', {'text': 't', if (style != null) 'style': style});

Map<String, Object?> _button(String id) => b(id, 'button', {'text': 't', 'action': closes});

Map<String, Object?> _image(String id) => b(id, 'image', {'asset_id': _asset, 'alt': 'alt'});

/// A root with [child] alone, in [mode].
Map<String, Object?> _with(Map<String, Object?> child, {String mode = 'custom', String? direction}) =>
    layout(box('root', [child], direction: direction), mode: mode);

/// A layout whose one text block has [style].
Map<String, Object?> _styled(Map<String, Object?> style, {String mode = 'custom'}) => _with(_text('a', style), mode: mode);

RawStyle _styleOf(Map<String, Object?> style, {String mode = 'custom', bool layered = false}) => LayoutParser.parse(
      'inline_card',
      layout(box('root', [_text('a', style)], direction: layered ? 'layered' : null), mode: mode),
    ).frames.single.root.children.single.style;

/// A block that reads [key] (a style a text block doesn't read: a badge, a row, a container), with [style].
Map<String, Object?> _reader(String key, Map<String, Object?> style) => switch (key) {
      'background' => b('a', 'badge', {'text': 't', 'style': style}),
      'justify' => box('a', [_text('x')], direction: 'horizontal', style: style),
      _ => box('a', [_text('x')], style: style),
    };

/// The style of [_reader].
RawStyle _readerStyle(String key, Map<String, Object?> style, {String mode = 'custom'}) =>
    LayoutParser.parse('inline_card', _with(_reader(key, style), mode: mode)).frames.single.root.children.single.style;

Map<String, Object?> _slide(String id, [Map<String, Object?> more = const {}]) => {
      'id': id,
      'design_mode': 'custom',
      'root': box('${id}_root', [_text('${id}_text')]),
      ...more,
    };

Map<String, Object?> _carousel(List<Object?> slides, [Map<String, Object?> more = const {}]) =>
    {'schema_version': 1, 'slides': slides, ...more};

SkipReason? _carouselRefusal(Object? content) => parseRefusal(content, format: 'inline_carousel');

void main() {
  const invalid = SkipReason.invalidLayout;
  const unknownField = SkipReason.unknownField;
  const unknownStyle = SkipReason.unknownStyle;
  const tooMuch = SkipReason.limitExceeded;

  group('the document', () {
    test('a layout that is all right is read: its mode, its blocks, how it is closed', () {
      final message = LayoutParser.parse(
        'bottom_sheet',
        layout(
          box('root', [
            b('h', 'heading', {'text': 'title', 'translation_key': 'home.title'}),
            box('row', [_image('pic'), _button('go')], direction: 'horizontal'),
          ]),
          more: {'text_overflow': 'shrink'},
        ),
      );
      expect(message.format, MessageFormat.bottomSheet);
      expect(message.shrinkText, isTrue);
      expect(message.carousel, isNull);
      final frame = message.frames.single;
      expect(frame.slideId, isNull);
      expect(frame.mode, DesignMode.custom);
      expect(frame.darkRoot, isNull);
      expect(frame.tapAction, isNull);
      final root = frame.root;
      expect(root.kind, BlockKind.container);
      expect(root.direction, Direction.vertical);
      expect(root.children[0].textId, 'title');
      expect(root.children[0].translationKey, 'home.title');
      final row = root.children[1];
      expect(row.direction, Direction.horizontal);
      expect(row.children[0].assetId, _asset);
      expect(row.children[0].altId, 'alt');
      expect(row.children[0].cover, isTrue);
      expect(row.children[1].action, closes);
      expect(row.children[1].variant, 0);
    });

    test('what isn\'t an object, or names no version, is not a layout', () {
      expect(parseRefusal(null), invalid);
      expect(parseRefusal('{}'), invalid);
      expect(parseRefusal(<Object?>[]), invalid);
      expect(parseRefusal({'root': box('root', [_text('a')])}), invalid);
      expect(parseRefusal({'schema_version': '1', 'root': box('root', [_text('a')])}), invalid);
      expect(parseRefusal({'schema_version': true, 'root': box('root', [_text('a')])}), invalid);
    });

    test('a version other than 1 or 2 is one this package doesn\'t draw', () {
      for (final version in <Object>[3, 0, 1.5, 99]) {
        expect(parseRefusal({'schema_version': version, 'root': box('root', [_text('a')])}),
            SkipReason.schemaVersionUnsupported, reason: '$version');
      }
      // 1.0 is 1
      expect(parseRefusal({'schema_version': 1.0, 'design_mode': 'custom', 'root': box('root', [_text('a')])}), isNull);
    });

    test('a format or a design mode it doesn\'t know is not a layout', () {
      expect(parseRefusal(_with(_text('a')), format: 'story'), invalid);
      expect(parseRefusal(_with(_text('a')), format: ''), invalid);
      expect(parseRefusal(_with(_text('a'), mode: 'web_view')), invalid);
      expect(parseRefusal({'schema_version': 1, 'design_mode': null, 'root': box('root', [_text('a')])}), invalid);
      // Without a mode it is "Match my app"
      expect(LayoutParser.parse('dialog', {'schema_version': 1, 'root': box('root', [_text('a')])}).frames.single.mode,
          DesignMode.matchApp);
    });

    test('a field it doesn\'t know, anywhere at the top, stops the message', () {
      expect(parseRefusal({..._with(_text('a')), 'script': 'x'}), unknownField);
      // A carousel's fields in a message that isn't one
      expect(parseRefusal({..._with(_text('a')), 'slides': <Object?>[]}), unknownField);
      expect(parseRefusal({..._with(_text('a')), 'carousel': <String, Object?>{}}), unknownField);
    });

    test('a layout starts with a container', () {
      expect(parseRefusal({'schema_version': 1}), invalid);
      expect(parseRefusal(layout(_text('a'))), invalid);
      expect(parseRefusal(layout({'id': 'root', 'type': 'web'})), invalid);
      expect(parseRefusal({'schema_version': 1, 'root': 'root'}), invalid);
    });

    test('long text wraps unless the layout says it shrinks', () {
      expect(LayoutParser.parse('dialog', _with(_text('a'))).shrinkText, isFalse);
      expect(LayoutParser.parse('dialog', {..._with(_text('a')), 'text_overflow': 'wrap'}).shrinkText, isFalse);
      expect(parseRefusal({..._with(_text('a')), 'text_overflow': 'clip'}), invalid);
      expect(parseRefusal({..._with(_text('a')), 'text_overflow': null}), invalid);
    });

    test('the step is marked for the fault tests', () {
      final seen = <GuardSite>[];
      Faults.hook = seen.add;
      addTearDown(() => Faults.hook = null);
      LayoutParser.parse('dialog', _with(_text('a')));
      expect(seen, [GuardSite.parse]);
    });
  });

  group('blocks', () {
    test('a block type it doesn\'t know stops the message', () {
      expect(parseRefusal(_with(b('a', 'video'))), SkipReason.unknownBlock);
      expect(parseRefusal(_with({'id': 'a'})), SkipReason.unknownBlock);
      expect(parseRefusal(_with({'id': 'a', 'type': 7})), SkipReason.unknownBlock);
      expect(parseRefusal(layout(box('root', ['text']))), invalid);
    });

    test('a field a block type doesn\'t have stops the message, whatever it is', () {
      final cases = <Map<String, Object?>>[
        {..._text('a'), 'action': closes},
        {..._text('a'), 'tap_action': closes},
        {..._text('a'), 'children': <Object?>[]},
        {..._text('a'), 'on_press': closes},
        {..._image('a'), 'text': 't'},
        {..._button('a'), 'translation_key': 'k'},
        {...b('a', 'divider'), 'size': 'small'},
        {...b('a', 'spacer'), 'name': 'gift'},
        {...b('a', 'icon', {'name': 'gift'}), 'label': 't'},
        {...b('a', 'countdown', {'to': '2030-01-01T00:00:00Z'}), 'goal_keys': ['a']},
        {...b('a', 'progress', {'goal_keys': ['a']}), 'to': '2030-01-01T00:00:00Z'},
        {...box('a', [_text('b')]), 'text': 't'},
      ];
      for (final block in cases) {
        expect(parseRefusal(_with(block)), unknownField, reason: '$block');
      }
    });

    test('every block has an id of its own, of letters, digits, _ and - and at most 40 characters', () {
      expect(parseRefusal(_with(_text('a' * 40))), isNull);
      expect(parseRefusal(_with(_text('a' * 41))), invalid);
      expect(parseRefusal(_with(_text('A-b_9'))), isNull);
      expect(parseRefusal(_with(_text(''))), invalid);
      expect(parseRefusal(_with(_text('a b'))), invalid);
      expect(parseRefusal(_with(_text('a\n'))), invalid);
      expect(parseRefusal(_with({'type': 'text', 'text': 't'})), invalid);
      expect(parseRefusal(_with({'id': 5, 'type': 'text', 'text': 't'})), invalid);
      expect(parseRefusal(layout(box('root', [_text('a'), _text('a')]))), invalid);
      expect(parseRefusal(layout(box('root', [_text('root')]))), invalid);
    });

    test('text is named by an id of small letters, digits and _', () {
      expect(parseRefusal(_with(b('a', 'text', {'text': 'a' * 40}))), isNull);
      expect(parseRefusal(_with(b('a', 'text', {'text': 'a' * 41}))), invalid);
      expect(parseRefusal(_with(b('a', 'text', {'text': 'Title'}))), invalid);
      expect(parseRefusal(_with(b('a', 'text', {'text': 'my-text'}))), invalid);
      expect(parseRefusal(_with(b('a', 'text'))), invalid);
      expect(parseRefusal(_with(b('a', 'heading', {'text': 3}))), invalid);
      expect(parseRefusal(_with(b('a', 'badge', {'text': null}))), invalid);
      expect(parseRefusal(_with(b('a', 'text', {'text': 't', 'translation_key': 'wallet.fund-now_2'}))), isNull);
      expect(parseRefusal(_with(b('a', 'text', {'text': 't', 'translation_key': 'has space'}))), invalid);
      expect(parseRefusal(_with(b('a', 'text', {'text': 't', 'translation_key': 'k' * 121}))), invalid);
      expect(parseRefusal(_with(b('a', 'text', {'text': 't', 'translation_key': null}))), isNull);
    });

    test('containers: three directions, at least one child', () {
      for (final direction in ['vertical', 'horizontal', 'layered']) {
        final root = LayoutParser.parse('dialog', _with(_text('a'), direction: direction)).frames.single.root;
        expect(root.direction.name, direction);
      }
      expect(parseRefusal(_with(_text('a'), direction: 'diagonal')), invalid);
      expect(parseRefusal(layout({'id': 'root', 'type': 'container', 'direction': null, 'children': [_text('a')]})), invalid);
      expect(parseRefusal(layout(box('root', <Object?>[]))), invalid);
      expect(parseRefusal(layout({'id': 'root', 'type': 'container'})), invalid);
      expect(parseRefusal(layout({'id': 'root', 'type': 'container', 'children': 'a'})), invalid);
      // Layers are for exact designs
      expect(parseRefusal(_with(_text('a'), direction: 'layered', mode: 'match_app')), invalid);
    });

    test('images: an asset, a description, how they fit, their shape', () {
      final image = LayoutParser.parse(
        'dialog',
        _with({..._image('a'), 'fit': 'contain', 'aspect': 1.5}),
      ).frames.single.root.children.single;
      expect(image.cover, isFalse);
      expect(image.aspect, 1.5);
      expect(parseRefusal(_with(b('a', 'image', {'asset_id': _asset}))), invalid, reason: 'no description');
      expect(parseRefusal(_with(b('a', 'image', {'alt': 'alt'}))), invalid);
      expect(parseRefusal(_with(b('a', 'image', {'asset_id': 'https://example.com/a.png', 'alt': 'alt'}))), invalid);
      expect(parseRefusal(_with(b('a', 'image', {'asset_id': 'ias_short', 'alt': 'alt'}))), invalid);
      expect(parseRefusal(_with({..._image('a'), 'fit': 'stretch'})), invalid);
      expect(parseRefusal(_with({..._image('a'), 'fit': null})), invalid);
      expect(parseRefusal(_with({..._image('a'), 'aspect': 0.1})), isNull);
      expect(parseRefusal(_with({..._image('a'), 'aspect': 10})), isNull);
      expect(parseRefusal(_with({..._image('a'), 'aspect': 0.09})), invalid);
      expect(parseRefusal(_with({..._image('a'), 'aspect': 10.01})), invalid);
      expect(parseRefusal(_with({..._image('a'), 'aspect': '2'})), invalid);
      expect(parseRefusal(_with({..._image('a'), 'aspect': null})), isNull);
    });

    test('buttons: a label, one of three looks, and an action that is an object', () {
      for (final (index, variant) in ['primary', 'secondary', 'text'].indexed) {
        final button = LayoutParser.parse('dialog', _with({..._button('a'), 'variant': variant})).frames.single.root.children.single;
        expect(button.variant, index);
      }
      expect(parseRefusal(_with({..._button('a'), 'variant': 'ghost'})), invalid);
      expect(parseRefusal(_with(b('a', 'button', {'text': 't'}))), invalid, reason: 'no action');
      expect(parseRefusal(_with(b('a', 'button', {'text': 't', 'action': null}))), invalid);
      expect(parseRefusal(_with(b('a', 'button', {'text': 't', 'action': 'close'}))), invalid);
      expect(parseRefusal(_with(b('a', 'button', {'action': closes}))), invalid, reason: 'no label');
    });

    test('icons come from the fixed set', () {
      for (final name in LayoutParser.icons) {
        expect(parseRefusal(_with(b('a', 'icon', {'name': name}))), isNull, reason: name);
      }
      expect(LayoutParser.icons.length, 22);
      expect(parseRefusal(_with(b('a', 'icon', {'name': 'rocket'}))), SkipReason.unknownIcon);
      expect(parseRefusal(_with(b('a', 'icon', {'name': 'Gift'}))), SkipReason.unknownIcon);
      expect(parseRefusal(_with(b('a', 'icon'))), invalid);
      expect(parseRefusal(_with(b('a', 'icon', {'name': 3}))), invalid);
    });

    test('spacers come in three sizes', () {
      for (final (index, size) in ['small', 'medium', 'large'].indexed) {
        expect(LayoutParser.parse('dialog', _with(b('a', 'spacer', {'size': size}))).frames.single.root.children.single.size, index);
      }
      expect(LayoutParser.parse('dialog', _with(b('a', 'spacer'))).frames.single.root.children.single.size, 1);
      expect(parseRefusal(_with(b('a', 'spacer', {'size': 'huge'}))), invalid);
      expect(parseRefusal(_with(b('a', 'spacer', {'size': 16}))), invalid);
    });

    test('countdowns: a date and time, what happens at the end, an optional caption', () {
      Block countdown(Map<String, Object?> more) =>
          LayoutParser.parse('dialog', _with(b('a', 'countdown', more))).frames.single.root.children.single;
      final utc = DateTime.utc(2026, 12, 25, 9).millisecondsSinceEpoch;
      expect(countdown({'to': '2026-12-25T09:00:00Z'}).toMs, utc);
      expect(countdown({'to': '2026-12-25T09:00:00Z'}).hideAtEnd, isTrue);
      expect(countdown({'to': '2026-12-25T09:00:00Z', 'on_end': 'show_zero'}).hideAtEnd, isFalse);
      expect(countdown({'to': '2026-12-25T09:00:00Z', 'label': 'cap'}).labelId, 'cap');
      expect(countdown({'to': '2026-12-25T09:00:00Z', 'label': null}).labelId, isNull);
      // Only the one stored form is read (the API stores every date in it): any other way of writing a moment is
      // refused
      for (final written in [
        '2026-12-25T09:00:00+00:00',
        '2026-12-25T10:00:00+01:00',
        '2026-12-25T10:00:00+0100',
        '2026-12-25T04:00:00-05:00',
        '2026-12-25 09:00:00Z',
        '2026-12-25T09:00Z',
        '2026-12-25T09:00:00z',
        '2026-12-25T09:00:00.000Z',
        '2026-12-25T09:00:00,000000Z',
        '2026-12-25T09:00:00',
        '2026-12-25T09:00',
        '2026-12-25',
        '2026-12-25T09:00:00.250Z',
        '2026-02-30T00:00:00Z',
        '2026-12-25T09:00:60Z',
        '0000-12-25T09:00:00Z',
      ]) {
        expect(parseRefusal(_with(b('a', 'countdown', {'to': written}))), invalid, reason: written);
      }
      expect(countdown({'to': '2028-02-29T23:59:59Z'}).toMs, DateTime.utc(2028, 2, 29, 23, 59, 59).millisecondsSinceEpoch);
      for (final written in <Object?>[
        null,
        '',
        'tomorrow',
        '2026-13-01T00:00:00Z',
        '2026-12-32T00:00:00Z',
        '2026-12-25T24:00:00Z',
        '2026-12-25T09:60:00Z',
        '2026-12-25T09',
        '26-12-25T09:00:00Z',
        '2026-12-25T09:00:00Z ',
        '2026-12-25T09:00:00 UTC',
        '20261225T090000Z',
        1798189200,
        '2026-12-25T09:00:00Z${'0' * 30}',
      ]) {
        expect(parseRefusal(_with(b('a', 'countdown', {'to': written}))), invalid, reason: '$written');
      }
      expect(parseRefusal(_with(b('a', 'countdown'))), invalid);
      expect(parseRefusal(_with(b('a', 'countdown', {'to': '2026-12-25T09:00:00Z', 'on_end': 'explode'}))), invalid);
      expect(parseRefusal(_with(b('a', 'countdown', {'to': '2026-12-25T09:00:00Z', 'label': 'Cap'}))), invalid);
    });

    test('progress follows one to ten goals', () {
      Map<String, Object?> progress(Object? goals) => _with(b('a', 'progress', {'goal_keys': goals}));
      expect(LayoutParser.parse('dialog', progress(['kyc', 'funded'])).frames.single.root.children.single.goalKeys, ['kyc', 'funded']);
      expect(parseRefusal(progress([for (var i = 0; i < 10; i++) 'g$i'])), isNull);
      expect(parseRefusal(progress([for (var i = 0; i < 11; i++) 'g$i'])), invalid);
      expect(parseRefusal(progress(<Object?>[])), invalid);
      expect(parseRefusal(progress('kyc')), invalid);
      expect(parseRefusal(progress(['KYC'])), invalid);
      expect(parseRefusal(progress([1])), invalid);
      expect(parseRefusal(_with(b('a', 'progress'))), invalid);
      expect(parseRefusal(_with(b('a', 'progress', {'goal_keys': ['kyc'], 'label': 'steps_done'}))), isNull);
    });

    test('an Image banner holds its image, buttons and spacers only, and has its image', () {
      final banner = layout(box('root', [_image('pic'), _button('go'), b('gap', 'spacer')]), mode: 'image_banner');
      expect(parseRefusal(banner), isNull);
      for (final other in [
        _text('t'),
        b('h', 'heading', {'text': 't'}),
        b('i', 'icon', {'name': 'gift'}),
        b('d', 'divider'),
        b('c', 'countdown', {'to': '2030-01-01T00:00:00Z'}),
        b('p', 'progress', {'goal_keys': ['a']}),
        b('g', 'badge', {'text': 't'}),
      ]) {
        expect(parseRefusal(layout(box('root', [_image('pic'), other]), mode: 'image_banner')), invalid, reason: '$other');
      }
      expect(parseRefusal(layout(box('root', [_button('go')]), mode: 'image_banner')), invalid, reason: 'no image');
    });
  });

  group('limits', () {
    Map<String, Object?> blocks(int count) => layout(box('root', [for (var i = 0; i < count - 1; i++) _text('t$i')]));

    test('30 blocks, and not one more', () {
      expect(parseRefusal(blocks(30)), isNull);
      expect(parseRefusal(blocks(31)), tooMuch);
      // Counted through every level
      expect(
        parseRefusal(layout(box('root', [
          box('a', [for (var i = 0; i < 14; i++) _text('a$i')]),
          box('b', [for (var i = 0; i < 14; i++) _text('b$i')]),
        ]))),
        tooMuch,
      );
    });

    test('containers nest three levels, and not one more', () {
      Map<String, Object?> nested(int levels) {
        Map<String, Object?> node = _text('leaf');
        for (var level = levels; level >= 1; level--) {
          node = box('c$level', [node]);
        }
        return layout(node);
      }

      expect(parseRefusal(nested(3)), isNull);
      expect(parseRefusal(nested(4)), tooMuch);
    });

    test('two buttons, and not one more', () {
      expect(parseRefusal(layout(box('root', [_button('a'), _button('b')]))), isNull);
      expect(parseRefusal(layout(box('root', [_button('a'), _button('b'), _button('c')]))), tooMuch);
    });

    test('three images in a message, one in a slide, and not one more', () {
      Map<String, Object?> images(int count) => layout(box('root', [for (var i = 0; i < count; i++) _image('i$i')]));
      expect(parseRefusal(images(3)), isNull);
      expect(parseRefusal(images(4)), tooMuch);
      Map<String, Object?> slide(String id, int count) => {
            'id': id,
            'design_mode': 'custom',
            'root': box('${id}r', [for (var i = 0; i < count; i++) _image('$id$i')]),
          };
      expect(_carouselRefusal(_carousel([slide('a', 1), slide('b', 1)])), isNull);
      expect(_carouselRefusal(_carousel([slide('a', 1), slide('b', 2)])), tooMuch);
    });

    test('two to eight slides', () {
      List<Object?> slides(int count) => [for (var i = 0; i < count; i++) _slide('s$i')];
      expect(_carouselRefusal(_carousel(slides(2))), isNull);
      expect(_carouselRefusal(_carousel(slides(8))), isNull);
      expect(_carouselRefusal(_carousel(slides(1))), tooMuch);
      expect(_carouselRefusal(_carousel(slides(9))), tooMuch);
      expect(_carouselRefusal(_carousel(slides(0))), tooMuch);
    });

    test('each tree is counted by itself: a dark design, each slide', () {
      // 30 blocks light and 30 dark
      final both = {
        ...blocks(30),
        'dark': {
          'mode': 'custom',
          'root': box('root', [for (var i = 0; i < 29; i++) _text('t$i')]),
        },
      };
      expect(parseRefusal(both), isNull);
      // Two buttons in each of two slides
      Map<String, Object?> slide(String id) => {'id': id, 'root': box('${id}r', [_button('${id}a'), _button('${id}b')])};
      expect(_carouselRefusal(_carousel([slide('a'), slide('b')])), isNull);
    });
  });

  group('styles', () {
    test('every number has its least and its most', () {
      const bounds = <String, List<num>>{
        'font_size': [8, 96],
        'line_height': [0.8, 3],
        'letter_spacing': [-5, 20],
        'spacing': [0, 200],
        'corner_radius': [0, 200],
        'opacity': [0, 1],
        'width': [1, 2000],
        'height': [1, 2000],
      };
      // Each on a block that reads it: spacing on a container, and the tightest letter spacing at a font size of
      // 50 (letters never overlap: letter spacing is at least a tenth of the font size, negated)
      Map<String, Object?> styled(String key, Object? value) => switch (key) {
            'spacing' => _with(_reader(key, {key: value})),
            'letter_spacing' => _styled({key: value, 'font_size': 50}),
            _ => _styled({key: value}),
          };
      for (final entry in bounds.entries) {
        final least = entry.value[0];
        final most = entry.value[1];
        expect(parseRefusal(styled(entry.key, least)), isNull, reason: '${entry.key} $least');
        expect(parseRefusal(styled(entry.key, most)), isNull, reason: '${entry.key} $most');
        expect(parseRefusal(styled(entry.key, least - 0.01)), invalid, reason: '${entry.key} below');
        expect(parseRefusal(styled(entry.key, most + 0.01)), invalid, reason: '${entry.key} above');
        expect(parseRefusal(styled(entry.key, '$least')), invalid, reason: '${entry.key} as text');
        expect(parseRefusal(styled(entry.key, true)), invalid, reason: '${entry.key} as true');
        expect(parseRefusal(styled(entry.key, null)), invalid, reason: '${entry.key} as null');
        expect(parseRefusal(styled(entry.key, double.nan)), invalid, reason: '${entry.key} not a number');
        expect(parseRefusal(styled(entry.key, double.infinity)), invalid, reason: '${entry.key} without end');
      }
      final style = _styleOf({
        'font_size': 18, 'line_height': 1.5, 'letter_spacing': -0.5, 'corner_radius': 9, 'opacity': 0.5, //
        'width': 120, 'height': 40,
      });
      expect([style.fontSize, style.lineHeight, style.letterSpacing, style.cornerRadius, style.opacity, style.width, style.height],
          [18, 1.5, -0.5, 9, 0.5, 120, 40]);
      expect(_readerStyle('spacing', {'spacing': 4}).spacing, 4);
    });

    test('every choice is one of its words', () {
      const words = <String, List<String>>{
        'align': ['start', 'center', 'end'],
        'text_align': ['start', 'center', 'end'],
        'size': ['small', 'medium', 'large'],
        'emphasis': ['low', 'normal', 'high'],
        'corner': ['square', 'rounded', 'pill'],
      };
      // Each in a design mode whose text blocks read it: size and emphasis are "Match my app"'s
      String mode(String key) => key == 'size' || key == 'emphasis' ? 'match_app' : 'custom';
      for (final entry in words.entries) {
        for (final word in entry.value) {
          expect(parseRefusal(_styled({entry.key: word}, mode: mode(entry.key))), isNull, reason: '${entry.key} $word');
        }
        expect(parseRefusal(_styled({entry.key: 'justify'}, mode: mode(entry.key))), invalid, reason: entry.key);
        expect(parseRefusal(_styled({entry.key: 1}, mode: mode(entry.key))), invalid, reason: entry.key);
        expect(parseRefusal(_styled({entry.key: null}, mode: mode(entry.key))), invalid, reason: entry.key);
      }
      final style = _styleOf({'align': 'end', 'text_align': 'center', 'corner': 'pill'});
      expect([style.align, style.textAlign, style.corner], [Align.end, Align.center, 2]);
      final themed = _styleOf({'size': 'large', 'emphasis': 'low'}, mode: 'match_app');
      expect([themed.size, themed.emphasis], [2, 0]);
      // A row's justify, in both modes
      for (final (index, word) in const ['start', 'center', 'end', 'between'].indexed) {
        expect(_readerStyle('justify', {'justify': word}).justify, Justify.values[index]);
        expect(_readerStyle('justify', {'justify': word}, mode: 'match_app').justify, Justify.values[index]);
      }
      for (final bad in <Object?>['middle', 1, null]) {
        expect(parseRefusal(_with(_reader('justify', {'justify': bad}))), invalid, reason: '$bad');
      }
      final none = _styleOf({});
      expect([none.align, none.textAlign, none.size, none.emphasis, none.corner, none.justify],
          [null, null, -1, -1, -1, Justify.start]);
      expect(none.fontSize.isNaN && none.width.isNaN && none.opacity.isNaN, isTrue);
    });

    test('a style it doesn\'t know stops the message: above all a font', () {
      for (final key in ['font', 'font_family', 'font_file', 'font_url', 'typeface', 'transform', 'on_tap', 'action']) {
        expect(parseRefusal(_styled({key: 'x'})), unknownStyle, reason: key);
        expect(parseRefusal(_styled({key: 'x'}, mode: 'match_app')), unknownStyle, reason: '$key in Match my app');
      }
    });

    test('"Match my app" has six styles and no exact values', () {
      expect(
        parseRefusal(_styled(
          {'align': 'center', 'size': 'small', 'emphasis': 'high', 'corner': 'pill', 'color': 'accent'},
          mode: 'match_app',
        )),
        isNull,
      );
      // A text block reads no fill: a badge does
      expect(parseRefusal(_styled({'background': 'surface'}, mode: 'match_app')), unknownStyle);
      expect(parseRefusal(_with(_reader('background', {'background': 'surface'}), mode: 'match_app')), isNull);
      for (final key in [
        'text_align', 'font_size', 'font_weight', 'line_height', 'letter_spacing', 'padding', 'spacing', 'corner_radius', //
        'border', 'shadow', 'position', 'opacity', 'width', 'height',
      ]) {
        expect(parseRefusal(_styled({key: 1}, mode: 'match_app')), unknownStyle, reason: key);
      }
      // Its colours are the theme's, by name
      for (final (index, token) in ColorValue.tokens.indexed) {
        final style = _readerStyle('background', {'color': token, 'background': token}, mode: 'match_app');
        expect(ColorValue.tokenOf(style.color), index);
        expect(ColorValue.tokenOf(style.background), index);
      }
      expect(parseRefusal(_styled({'color': '#FF0000'}, mode: 'match_app')), invalid);
      expect(parseRefusal(_styled({'color': 'danger'}, mode: 'match_app')), invalid);
      expect(parseRefusal(_with(_reader('background', {'background': '#FF0000'}), mode: 'match_app')), invalid);
      // Gradients and image fills are for exact designs
      expect(
        parseRefusal(_with(
            _reader('background', {
              'background': {
                'gradient': {
                  'stops': [
                    {'color': '#000000'},
                    {'color': '#FFFFFF'},
                  ],
                },
              },
            }),
            mode: 'match_app')),
        invalid,
      );
      expect(parseRefusal(_with(_reader('background', {'background': {'image': _asset}}), mode: 'match_app')), invalid);
    });

    test('exact colours are #RRGGBB or #RRGGBBAA', () {
      expect(_styleOf({'color': '#1A2B3C'}).color, 0xFF1A2B3C);
      expect(_styleOf({'color': '#1a2b3c'}).color, 0xFF1A2B3C);
      expect(_styleOf({'color': '#1A2B3C80'}).color, 0x801A2B3C);
      expect(_styleOf({'color': '#00000000'}).color, 0);
      expect(_styleOf({'background': '#FFFFFFFF'}).background, 0xFFFFFFFF);
      expect(_styleOf({}).color, ColorValue.none);
      for (final bad in <Object?>['#FFF', '#1A2B3', '1A2B3C', '#1A2B3G', 'red', 'primary', 0xFF0000, null, '#1A2B3C8', '#1A2B3C\n']) {
        expect(parseRefusal(_styled({'color': bad})), invalid, reason: '$bad');
      }
    });

    test('a font weight is one of the nine', () {
      for (var weight = 100; weight <= 900; weight += 100) {
        expect(_styleOf({'font_weight': weight}).fontWeight, weight);
      }
      for (final bad in <Object?>[0, 50, 450, 1000, '400', 400.5, null, true]) {
        expect(parseRefusal(_styled({'font_weight': bad})), invalid, reason: '$bad');
      }
      // A whole number by value: a JSON reader can't tell 700 from 700.0
      expect(_styleOf({'font_weight': 700.0}).fontWeight, 700);
    });

    test('padding is one, two or four numbers, in CSS order', () {
      List<double> padding(Object? value) => _styleOf({'padding': value}).numbers.sublist(RawStyle.padding, RawStyle.padding + 4);
      expect(padding(12), [12, 12, 12, 12]);
      expect(padding([8]), [8, 8, 8, 8]);
      expect(padding([4, 8]), [4, 8, 4, 8]);
      expect(padding([1, 2, 3, 4]), [1, 2, 3, 4]);
      expect(padding(200), [200, 200, 200, 200]);
      for (final bad in <Object?>[
        [1, 2, 3],
        [1, 2, 3, 4, 5],
        <Object?>[],
        201,
        -1,
        [4, -1],
        [4, '8'],
        '12',
        null,
      ]) {
        expect(parseRefusal(_styled({'padding': bad})), invalid, reason: '$bad');
      }
      expect(_styleOf({}).numbers[RawStyle.padding].isNaN, isTrue);
    });

    test('a border has a width and a colour, and nothing else', () {
      final style = _styleOf({'border': {'width': 2, 'color': '#FF0000'}});
      expect(style.numbers[RawStyle.border], 2);
      expect(style.borderColor, 0xFFFF0000);
      expect(_styleOf({'border': {'color': '#FF0000'}}).numbers[RawStyle.border], 1, reason: 'one unit when not said');
      expect(parseRefusal(_styled({'border': {'width': 20, 'color': '#FF0000'}})), isNull);
      expect(parseRefusal(_styled({'border': {'width': 20.5, 'color': '#FF0000'}})), invalid);
      expect(parseRefusal(_styled({'border': {'width': -1, 'color': '#FF0000'}})), invalid);
      expect(parseRefusal(_styled({'border': {'width': 1}})), invalid, reason: 'no colour');
      expect(parseRefusal(_styled({'border': {'width': 1, 'color': 'primary'}})), invalid);
      expect(parseRefusal(_styled({'border': '1px solid'})), invalid);
      expect(parseRefusal(_styled({'border': {'width': 1, 'color': '#FF0000', 'style': 'dashed'}})), unknownStyle);
    });

    test('a shadow has x, y, blur, spread and a colour, and nothing else', () {
      final style = _styleOf({'shadow': {'x': -2, 'y': 4, 'blur': 12, 'spread': 3, 'color': '#00000033'}});
      expect(style.numbers.sublist(RawStyle.shadow, RawStyle.shadow + 4), [-2, 4, 12, 3]);
      expect(style.shadowColor, 0x33000000);
      final bare = _styleOf({'shadow': <String, Object?>{}});
      expect(bare.numbers.sublist(RawStyle.shadow, RawStyle.shadow + 4), [0, 0, 0, 0]);
      expect(bare.shadowColor, ColorValue.none);
      expect(_styleOf({}).numbers[RawStyle.shadow].isNaN, isTrue);
      const bounds = <String, List<num>>{
        'x': [-50, 50],
        'y': [-50, 50],
        'blur': [0, 100],
        'spread': [-50, 50],
      };
      for (final entry in bounds.entries) {
        expect(parseRefusal(_styled({'shadow': {entry.key: entry.value[0]}})), isNull, reason: entry.key);
        expect(parseRefusal(_styled({'shadow': {entry.key: entry.value[1]}})), isNull, reason: entry.key);
        expect(parseRefusal(_styled({'shadow': {entry.key: entry.value[0] - 1}})), invalid, reason: entry.key);
        expect(parseRefusal(_styled({'shadow': {entry.key: entry.value[1] + 1}})), invalid, reason: entry.key);
      }
      expect(parseRefusal(_styled({'shadow': {'color': 'black'}})), invalid);
      expect(parseRefusal(_styled({'shadow': 4})), invalid);
      expect(parseRefusal(_styled({'shadow': {'inset': true}})), unknownStyle);
    });

    test('a place of its own is for a block inside a layered container', () {
      final style = _styleOf({'position': {'x': 10, 'y': 20, 'w': 100, 'h': 50, 'z': 3}}, layered: true);
      expect(style.positioned, isTrue);
      expect([style.positionX, style.positionY, style.positionW, style.positionH, style.z], [10, 20, 100, 50, 3]);
      final bare = _styleOf({'position': <String, Object?>{}}, layered: true);
      expect(bare.positioned, isTrue);
      expect([bare.positionX, bare.positionY, bare.z], [0, 0, 0]);
      expect(bare.positionW.isNaN && bare.positionH.isNaN, isTrue);
      expect(_styleOf({}, layered: true).positioned, isFalse);
      Map<String, Object?> at(Map<String, Object?> position) => _with(_text('a', {'position': position}), direction: 'layered');
      expect(parseRefusal(_styled({'position': {'x': 0, 'y': 0}})), invalid, reason: 'not in a layered container');
      // A layer ends inside the frame: one without a width starts inside it
      const bounds = <String, List<num>>{
        'x': [0, 359],
        'y': [0, 4000],
        'w': [1, 360],
        'h': [1, 4000],
      };
      expect(parseRefusal(at({'x': 360})), invalid);
      expect(parseRefusal(at({'x': 300, 'w': 60})), isNull);
      expect(parseRefusal(at({'x': 300, 'w': 61})), invalid);
      expect(parseRefusal(at({'y': 3000, 'h': 1000})), isNull);
      expect(parseRefusal(at({'y': 3000, 'h': 1001})), invalid);
      for (final entry in bounds.entries) {
        expect(parseRefusal(at({entry.key: entry.value[0]})), isNull, reason: entry.key);
        expect(parseRefusal(at({entry.key: entry.value[1]})), isNull, reason: entry.key);
        expect(parseRefusal(at({entry.key: entry.value[0] - 1})), invalid, reason: entry.key);
        expect(parseRefusal(at({entry.key: entry.value[1] + 1})), invalid, reason: entry.key);
      }
      expect(parseRefusal(at({'z': 30})), isNull);
      // A whole number by value, as a JSON reader may give it
      expect(_styleOf({'position': {'z': 2.0}}, layered: true).z, 2);
      for (final bad in <Object?>[31, -1, 1.5, '1', null]) {
        expect(parseRefusal(at({'z': bad})), invalid, reason: 'z $bad');
      }
      expect(parseRefusal(at({'x': 0, 'rotate': 45})), unknownStyle);
      expect(parseRefusal(_with(_text('a', {'position': 'absolute'}), direction: 'layered')), invalid);
    });

    test('a gradient has two to five stops, in order, and an angle', () {
      Gradient gradient(Map<String, Object?> written) => _styleOf({'background': {'gradient': written}}).gradient!;
      final plain = gradient({
        'stops': [
          {'color': '#000000'},
          {'color': '#808080'},
          {'color': '#FFFFFF'},
        ],
      });
      expect(plain.angle, 180, reason: 'top to bottom when not said');
      expect([for (final stop in plain.stops) stop.at], [0, 0.5, 1], reason: 'spread evenly');
      expect([for (final stop in plain.stops) stop.argb], [0xFF000000, 0xFF808080, 0xFFFFFFFF]);
      final placed = gradient({
        'angle': 360,
        'stops': [
          {'color': '#0000FF', 'at': 0.9},
          {'color': '#FF0000', 'at': 0.1},
          {'color': '#00FF00', 'at': 0.1},
        ],
      });
      expect(placed.angle, 0);
      expect([for (final stop in placed.stops) stop.argb], [0xFFFF0000, 0xFF00FF00, 0xFF0000FF], reason: 'by place, then as written');
      expect(gradient({'angle': 45.5, 'stops': [{'color': '#000000'}, {'color': '#FFFFFF'}]}).angle, 45.5);
      final style = _styleOf({'background': {'gradient': {'stops': [{'color': '#000000'}, {'color': '#FFFFFF'}]}}});
      expect(style.background, ColorValue.none);
      expect(style.backgroundImage, isNull);

      Map<String, Object?> fill(Object? gradient) => _styled({'background': {'gradient': gradient}});
      List<Object?> stops(int count) => [for (var i = 0; i < count; i++) {'color': '#000000'}];
      expect(parseRefusal(fill({'stops': stops(5)})), isNull);
      expect(parseRefusal(fill({'stops': stops(6)})), invalid);
      expect(parseRefusal(fill({'stops': stops(1)})), invalid);
      expect(parseRefusal(fill(<String, Object?>{})), invalid);
      expect(parseRefusal(fill({'stops': 'rainbow'})), invalid);
      expect(parseRefusal(fill('linear')), invalid);
      expect(parseRefusal(fill({'angle': 361, 'stops': stops(2)})), invalid);
      expect(parseRefusal(fill({'angle': -1, 'stops': stops(2)})), invalid);
      expect(parseRefusal(fill({'stops': [{'color': '#000000', 'at': 1.1}, {'color': '#FFFFFF'}]})), invalid);
      expect(parseRefusal(fill({'stops': [{'color': 'primary'}, {'color': '#FFFFFF'}]})), invalid);
      expect(parseRefusal(fill({'stops': [{'at': 0}, {'color': '#FFFFFF'}]})), invalid, reason: 'a stop without a colour');
      expect(parseRefusal(fill({'stops': ['#000000', '#FFFFFF']})), invalid);
      // Nothing else sits in a fill, a gradient or a stop
      expect(parseRefusal(fill({'type': 'radial', 'stops': stops(2)})), unknownStyle);
      expect(parseRefusal(fill({'stops': [{'color': '#000000', 'opacity': 1}, {'color': '#FFFFFF'}]})), unknownStyle);
      expect(parseRefusal(_styled({'background': {'gradient': {'stops': stops(2)}, 'image': _asset}})), unknownStyle);
    });

    test('an image fill names a stored image', () {
      final style = _styleOf({'background': {'image': _asset2}});
      expect(style.backgroundImage, _asset2);
      expect(style.gradient, isNull);
      expect(parseRefusal(_styled({'background': {'image': 'https://example.com/x.png'}})), invalid);
      expect(parseRefusal(_styled({'background': {'image': _asset, 'fit': 'cover'}})), unknownStyle);
      expect(parseRefusal(_styled({'background': <String, Object?>{}})), invalid);
      expect(parseRefusal(_styled({'background': {'color': '#FFFFFF'}})), invalid);
    });

    test('a style is an object, or nothing', () {
      expect(parseRefusal(_with({..._text('a'), 'style': null})), isNull);
      expect(parseRefusal(_with({..._text('a'), 'style': 'bold'})), invalid);
      expect(parseRefusal(_with({..._text('a'), 'style': <Object?>[]})), invalid);
    });
  });

  group('how a message is closed and tapped', () {
    Dismiss dismiss(String format, [Object? written]) =>
        LayoutParser.parse(format, {..._with(_text('a')), if (written != null) 'dismiss': written}).dismiss;

    test('each format has its own ways of closing unless the layout says otherwise', () {
      Dismiss d = dismiss('bottom_sheet');
      expect([d.closeButton, d.tapOutside, d.swipe], [true, true, true]);
      d = dismiss('dialog');
      expect([d.closeButton, d.tapOutside, d.swipe], [true, true, false]);
      d = dismiss('full_screen');
      expect([d.closeButton, d.tapOutside, d.swipe], [true, false, false]);
      d = dismiss('dialog', {'close_button': false, 'tap_outside': false, 'swipe': true});
      expect([d.closeButton, d.tapOutside, d.swipe], [false, false, true]);
      d = dismiss('bottom_sheet', {'swipe': false});
      expect([d.closeButton, d.tapOutside, d.swipe], [true, true, false]);
    });

    test('a full-screen message always has its close button', () {
      expect(parseRefusal({..._with(_text('a')), 'dismiss': {'close_button': false}}, format: 'full_screen'), invalid);
      expect(parseRefusal({..._with(_text('a')), 'dismiss': {'close_button': true}}, format: 'full_screen'), isNull);
    });

    test('nothing else sits in the closing rules', () {
      expect(parseRefusal({..._with(_text('a')), 'dismiss': {'back_button': false}}, format: 'dialog'), unknownField);
      expect(parseRefusal({..._with(_text('a')), 'dismiss': {'swipe': 'down'}}, format: 'dialog'), invalid);
      expect(parseRefusal({..._with(_text('a')), 'dismiss': {'swipe': null}}, format: 'dialog'), invalid);
      expect(parseRefusal({..._with(_text('a')), 'dismiss': 'never'}, format: 'dialog'), invalid);
      expect(parseRefusal({..._with(_text('a')), 'dismiss': null}, format: 'dialog'), isNull);
    });

    test('a tap on the whole message is for banners and cards', () {
      const action = {'type': 'deep_link', 'path': '/wallet'};
      for (final format in ['inline_banner', 'inline_card']) {
        expect(LayoutParser.parse(format, {..._with(_text('a')), 'tap_action': action}).frames.single.tapAction, action);
      }
      for (final format in ['bottom_sheet', 'dialog', 'full_screen']) {
        expect(parseRefusal({..._with(_text('a')), 'tap_action': action}, format: format), invalid, reason: format);
      }
      expect(parseRefusal({..._with(_text('a')), 'tap_action': '/wallet'}), invalid);
      expect(LayoutParser.parse('inline_card', {..._with(_text('a')), 'tap_action': null}).frames.single.tapAction, isNull);
    });
  });

  group('a dark design', () {
    Map<String, Object?> withDark(Object? dark, {String mode = 'custom'}) => {..._with(_text('a'), mode: mode), 'dark': dark};

    test('is a second tree, for Custom design', () {
      final frame = LayoutParser.parse('dialog', withDark({'mode': 'custom', 'root': box('root', [_text('night')])})).frames.single;
      expect(frame.root.children.single.id, 'a');
      expect(frame.darkRoot!.children.single.id, 'night');
      expect(LayoutParser.parse('dialog', withDark({'mode': 'same'})).frames.single.darkRoot, isNull);
      expect(LayoutParser.parse('dialog', withDark(<String, Object?>{})).frames.single.darkRoot, isNull);
      expect(LayoutParser.parse('dialog', withDark(null)).frames.single.darkRoot, isNull);
    });

    test('is refused anywhere else, and read as strictly as the design itself', () {
      expect(parseRefusal(withDark({'mode': 'same'}, mode: 'match_app')), invalid);
      expect(parseRefusal({...layout(box('root', [_image('i')]), mode: 'image_banner'), 'dark': {'mode': 'same'}}), invalid);
      expect(parseRefusal(withDark({'mode': 'inverted'})), invalid);
      expect(parseRefusal(withDark('same')), invalid);
      expect(parseRefusal(withDark({'mode': 'custom'})), invalid, reason: 'no tree');
      expect(parseRefusal(withDark({'mode': 'custom', 'root': _text('x')})), invalid);
      expect(parseRefusal(withDark({'mode': 'custom', 'root': box('root', [b('v', 'video')])})), SkipReason.unknownBlock);
      expect(parseRefusal(withDark({'mode': 'same', 'theme': 'night'})), unknownField);
    });
  });

  group('carousels', () {
    test('settings: what is written, and the rest as it is by default', () {
      CarouselSettings settings([Object? written]) => LayoutParser.parse(
            'inline_carousel',
            _carousel([_slide('a'), _slide('b')], {if (written != null) 'carousel': written}),
          ).carousel!;
      var s = settings();
      expect([s.peek, s.autoSwipe, s.intervalSeconds, s.loop, s.indicator, s.byPriority], [false, true, 5, true, 0, false]);
      s = settings(<String, Object?>{});
      expect([s.peek, s.autoSwipe, s.intervalSeconds, s.loop, s.indicator, s.byPriority], [false, true, 5, true, 0, false]);
      s = settings({'slide_size': 'peek', 'movement': 'swipe', 'interval_seconds': 8, 'indicator': 'counter', 'order': 'priority'});
      expect([s.peek, s.autoSwipe, s.intervalSeconds, s.loop, s.indicator, s.byPriority], [true, false, 8, false, 2, true]);
      expect(CarouselSettings.indicators[s.indicator], 'counter');
      // A carousel that only moves by hand loops when the layout says so
      expect(settings({'movement': 'swipe', 'loop': true}).loop, isTrue);
      expect(settings({'movement': 'auto', 'loop': false}).loop, isFalse);
      for (final seconds in [3, 4, 5, 6, 8]) {
        expect(settings({'interval_seconds': seconds}).intervalSeconds, seconds);
      }
      for (final (index, indicator) in ['pill', 'dots', 'counter', 'none'].indexed) {
        expect(settings({'indicator': indicator}).indicator, index);
      }
    });

    test('settings it doesn\'t know, or can\'t be, load the carousel with their defaults', () {
      CarouselSettings loaded(Object? written) =>
          LayoutParser.parse('inline_carousel', _carousel([_slide('a'), _slide('b')], {'carousel': written})).carousel!;
      List<Object> read(CarouselSettings s) => [s.peek, s.autoSwipe, s.intervalSeconds, s.loop, s.indicator, s.byPriority];
      const defaults = [false, true, 5, true, 0, false];
      expect(read(loaded({'speed': 'fast'})), defaults, reason: 'a key it doesn\'t know is ignored');
      expect(loaded({'interval_seconds': 7}).intervalSeconds, 5);
      expect(loaded({'interval_seconds': 2}).intervalSeconds, 5);
      expect(loaded({'interval_seconds': 5.0}).intervalSeconds, 5);
      expect(loaded({'interval_seconds': '5'}).intervalSeconds, 5);
      expect(loaded({'slide_size': 'half'}).peek, isTrue, reason: 'a slide size it doesn\'t know is "peek"');
      expect(loaded({'movement': 'spin'}).autoSwipe, isTrue);
      expect(loaded({'loop': 'yes'}).loop, isTrue);
      expect(loaded({'loop': null}).loop, isTrue);
      expect(loaded({'indicator': 'bars'}).indicator, 0);
      expect(loaded({'order': 'random'}).byPriority, isFalse);
      expect(read(loaded('auto')), defaults);
    });

    test('slide size and spacing: what is written, else the defaults ("side_inset" 24 when centred)', () {
      CarouselSettings settings([Object? written]) => LayoutParser.parse(
            'inline_carousel',
            _carousel([_slide('a'), _slide('b')], {if (written != null) 'carousel': written}),
          ).carousel!;
      List<Object> read(CarouselSettings s) => [s.peek, s.centred, s.gap, s.inset, s.radius];
      expect(read(settings()), [false, false, 8, 32, 0]);
      expect(read(settings({'slide_size': 'full'})), [false, false, 8, 32, 0]);
      expect(read(settings({'slide_size': 'peek'})), [true, false, 8, 32, 0]);
      expect(read(settings({'slide_size': 'centered_peek'})), [true, true, 8, 24, 0]);
      expect(read(settings({'slide_size': 'centered_peek', 'slide_gap': 16, 'side_inset': 40, 'slide_corner_radius': 12})),
          [true, true, 16, 40, 12]);
      // Each end of each range, and a whole number written with a point
      expect(read(settings({'slide_size': 'peek', 'slide_gap': 0, 'side_inset': 16, 'slide_corner_radius': 0})),
          [true, false, 0, 16, 0]);
      expect(read(settings({'slide_size': 'peek', 'slide_gap': 32, 'side_inset': 64, 'slide_corner_radius': 24})),
          [true, false, 32, 64, 24]);
      expect(read(settings({'slide_size': 'peek', 'slide_gap': 8.0, 'side_inset': 40.0})), [true, false, 8, 40, 0]);
    });

    test('carousel settings never stop a carousel: what isn\'t known or can\'t be is read leniently', () {
      CarouselSettings settings(Map<String, Object?> written) =>
          LayoutParser.parse('inline_carousel', _carousel([_slide('a'), _slide('b')], {'carousel': written})).carousel!;
      List<Object> read(CarouselSettings s) => [s.peek, s.centred, s.gap, s.inset, s.radius];
      // A slide size it doesn't know is "peek"
      for (final size in ['stacked', 'half', '', 2, null, true]) {
        expect(read(settings({'slide_size': size})), [true, false, 8, 32, 0], reason: '$size');
      }
      // A key it doesn't know is left alone
      expect(read(settings({'slide_size': 'centered_peek', 'bounce': true, 'speed': 'fast'})), [true, true, 8, 24, 0]);
      // A number out of its range, not whole or not a number is its default
      for (final bad in <Object?>[-1, 65, 4.5, '8', true, null, double.nan, double.infinity, <Object?>[]]) {
        expect(read(settings({'slide_size': 'peek', 'slide_gap': bad})), [true, false, 8, 32, 0], reason: '$bad');
        expect(read(settings({'slide_size': 'centered_peek', 'side_inset': bad})), [true, true, 8, 24, 0], reason: '$bad');
        expect(read(settings({'slide_size': 'peek', 'slide_corner_radius': bad})), [true, false, 8, 32, 0], reason: '$bad');
      }
      expect(settings({'slide_gap': 33}).gap, 8);
      expect(settings({'side_inset': 15}).inset, 32);
      expect(settings({'side_inset': 65}).inset, 32);
      expect(settings({'slide_corner_radius': 25}).radius, 0);
      // An action can't hide in a key nothing reads
      expect(
        _carouselRefusal(_carousel([_slide('a'), _slide('b')], {
          'carousel': {'extra': {'tap_action': closes}},
        })),
        invalid,
      );
    });

    test('a slide: its own design, dates, goal, colour and tap', () {
      const tap = {'type': 'web', 'url': 'https://example.com/a'};
      final message = LayoutParser.parse(
        'inline_carousel',
        _carousel([
          _slide('first', {
            'layout': 'banner',
            'tap_action': tap,
            'starts_at': '2026-12-01T00:00:00Z',
            'ends_at': '2026-12-31T23:59:59Z',
            'hide_when_goal': 'kyc_done',
            'background': '#102030',
            'dark': {
              'mode': 'custom',
              'root': box('night', [_text('n')]),
            },
          }),
          {
            'id': 'second',
            'root': box('r2', [_text('t2')]),
          },
        ]),
      );
      expect(message.frames.length, 2);
      final first = message.frames[0];
      expect(first.slideId, 'first');
      expect(first.mode, DesignMode.custom);
      expect(first.banner, isTrue);
      expect(first.tapAction, tap);
      expect(first.startsAtMs, DateTime.utc(2026, 12).millisecondsSinceEpoch);
      expect(first.endsAtMs, DateTime.utc(2026, 12, 31, 23, 59, 59).millisecondsSinceEpoch);
      expect(first.hideWhenGoal, 'kyc_done');
      expect(first.background, 0xFF102030);
      expect(first.darkRoot!.id, 'night');
      final second = message.frames[1];
      expect(second.mode, DesignMode.matchApp);
      expect(second.banner, isFalse);
      expect([second.tapAction, second.hideWhenGoal, second.darkRoot], [null, null, null]);
      expect([second.startsAtMs, second.endsAtMs, second.background], [0, 0, 0]);
    });

    test('a slide that isn\'t right stops the message', () {
      SkipReason? refusalOf(Object? slide) => _carouselRefusal(_carousel([_slide('a'), slide]));
      expect(refusalOf('slide'), invalid);
      expect(refusalOf({'root': box('r', [_text('t')])}), invalid, reason: 'no id');
      expect(refusalOf(_slide('a')), invalid, reason: 'the same id twice');
      expect(refusalOf({'id': 'b'}), invalid, reason: 'no tree');
      expect(refusalOf(_slide('b', {'layout': 'poster'})), invalid);
      expect(refusalOf(_slide('b', {'design_mode': 'html'})), invalid);
      expect(refusalOf(_slide('b', {'starts_at': 'soon'})), invalid);
      expect(refusalOf(_slide('b', {'ends_at': 1798761600})), invalid);
      expect(refusalOf(_slide('b', {'hide_when_goal': 'KYC'})), invalid);
      expect(refusalOf(_slide('b', {'background': 'surface'})), invalid);
      expect(refusalOf(_slide('b', {'tap_action': 'close'})), invalid);
      expect(refusalOf(_slide('b', {'autoplay': true})), unknownField);
      expect(refusalOf(_slide('b', {'starts_at': null, 'ends_at': null, 'hide_when_goal': null, 'background': null, 'tap_action': null})), isNull);
      expect(_carouselRefusal({'schema_version': 1}), invalid, reason: 'no slides');
      expect(_carouselRefusal({'schema_version': 1, 'slides': 'many'}), invalid);
    });
  });

  group('no action hides where nothing looks', () {
    test('a carousel\'s own tap action or tree, which nothing reads, may hold none', () {
      expect(_carouselRefusal(_carousel([_slide('a'), _slide('b')], {'tap_action': closes})), invalid);
      expect(_carouselRefusal(_carousel([_slide('a'), _slide('b')], {'root': box('root', [_button('go')])})), invalid);
      // Without an action in it, what a carousel doesn't read is left alone, as the API leaves it
      expect(_carouselRefusal(_carousel([_slide('a'), _slide('b')], {'root': box('root', [_text('t')]), 'tap_action': null})), isNull);
    });

    test('a dark design that isn\'t used may hold none', () {
      final unused = {..._with(_text('a')), 'dark': {'mode': 'same', 'root': box('root', [_button('go')])}};
      expect(parseRefusal(unused), invalid);
      expect(parseRefusal({..._with(_text('a')), 'dark': {'mode': 'same', 'root': box('root', [_text('t')])}}), isNull);
    });

    test('what an action itself holds is the action\'s own', () {
      const custom = {
        'type': 'custom',
        'key': 'open_kyc',
        'values': {'action': 'start', 'tap_action': 'x'},
      };
      const deep = {
        'type': 'deep_link',
        'path': '/wallet',
        'fallback': {'path': '/home'},
      };
      final message = LayoutParser.parse(
        'inline_card',
        {
          ...layout(box('root', [
            b('one', 'button', {'text': 't', 'action': custom}),
            b('two', 'button', {'text': 't', 'action': deep}),
          ])),
          'tap_action': custom,
        },
      );
      expect(message.frames.single.root.children[0].action, custom);
      expect(message.frames.single.root.children[1].action, deep);
      expect(message.frames.single.tapAction, custom);
    });

    test('a frame lists every block of its trees, for whoever checks them before anything is planned', () {
      final message = LayoutParser.parse('dialog', {
        ...layout(box('root', [
          box('row', [_image('pic'), _button('go')], direction: 'horizontal'),
          _text('p', {'background': {'image': _asset2}}),
        ])),
        'dark': {
          'mode': 'custom',
          'root': box('night', [_button('night_go')]),
        },
      });
      final blocks = message.frames.single.blocks;
      expect([for (final block in blocks) block.id], ['root', 'row', 'pic', 'go', 'p', 'night', 'night_go']);
      expect([for (final block in blocks) if (block.action != null) block.id], ['go', 'night_go']);
      expect([for (final block in blocks) if (block.assetId != null) block.assetId], [_asset]);
      expect([for (final block in blocks) if (block.style.backgroundImage != null) block.style.backgroundImage], [_asset2]);
    });

    test('both trees of a design keep their own', () {
      final message = LayoutParser.parse('dialog', {
        ...layout(box('root', [_button('day')])),
        'dark': {
          'mode': 'custom',
          'root': box('root', [_button('night'), _button('night2')]),
        },
      });
      expect(message.frames.single.root.children.single.action, closes);
      expect(message.frames.single.darkRoot!.children.length, 2);
    });
  });

  test('the style names each kind of block reads, kept as numbers, are the ones their names make', () {
    int mask(List<String> names) {
      var out = 0;
      for (final name in names) {
        expect(LayoutWalk.styles, contains(name));
        out |= 1 << LayoutWalk.styles.indexOf(name);
      }
      return out;
    }

    const look = ['background', 'corner', 'corner_radius', 'border', 'shadow', 'opacity'];
    const box = ['align', 'width', 'height', 'position'];
    const text = ['text_align', 'color', 'font_size', 'font_weight', 'line_height', 'letter_spacing'];
    expect(LayoutWalk.customReads, [
      mask([...look, ...box, 'padding', 'spacing', 'justify']),
      mask([...look, ...box, ...text, 'padding']),
      mask([...look, ...box, ...text, 'padding']),
      mask([...look, ...box]),
      mask([...look, ...box, ...text, 'padding']),
      mask([...look, ...box, ...text, 'padding']),
      mask([...look, ...box, 'color', 'size']),
      mask([...look, ...box]),
      mask(['position']),
      mask([...look, 'align', 'width', 'position', ...text]),
      mask([...look, 'align', 'width', 'position', 'color']),
    ]);
    expect(LayoutWalk.matchReads, [
      mask(['align', 'size', 'corner', 'background', 'justify']),
      mask(['align', 'size', 'emphasis', 'corner', 'color']),
      mask(['align', 'size', 'emphasis', 'corner', 'color']),
      mask(['align', 'corner']),
      mask(['align', 'size', 'corner', 'color', 'background']),
      mask(['align', 'size', 'corner', 'color', 'background']),
      mask(['align', 'size', 'corner', 'color']),
      mask(['align', 'corner']),
      0,
      mask(['align', 'corner', 'color']),
      mask(['align', 'corner', 'color']),
    ]);
    // What a row or a layered container leaves out
    expect(mask(['justify']), 0x100000);
    expect(mask(['padding', 'spacing']), 0x10100);
  });
}
