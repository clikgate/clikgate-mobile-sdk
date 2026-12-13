import 'package:clikgate_engage/src/layout/engine.dart';
import 'package:clikgate_engage/src/layout/model.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const _asset = 'ias_01JFIXTUREWIDE000000000000';

Map<String, Object?> _tap([Map<String, Object?> more = const {}, String label = 'l_tap']) => {
      'tap': {
        'action': {'type': 'deep_link', 'path': '/offers'},
        'label': label,
        ...more,
      },
    };

Map<String, Object?> _v2(Map<String, Object?> root, {String mode = 'custom', Map<String, Object?> more = const {}}) =>
    {'schema_version': 2, 'design_mode': mode, 'root': root, ...more};

Block _find(ParsedMessage message, String id) => message.frames.single.blocks.firstWhere((block) => block.id == id);

/// Layout version 2 as it is read: a tap on any block, a name for a tap on the whole message, and stories.
void main() {
  group('a block\'s tap', () {
    test('every kind of block that may be tappable reads its tap: the action as written, its name, its press effect', () {
      final message = LayoutParser.parse(
          'inline_card',
          _v2(box('root', [
            b('h', 'heading', {'text': 't', ..._tap()}),
            b('t', 'text', {'text': 't', ..._tap({'press_effect': 'none'})}),
            b('bd', 'badge', {'text': 't', ..._tap({'press_effect': 'default'})}),
            b('i', 'image', {'asset_id': _asset, 'alt': 't', ..._tap()}),
            b('ic', 'icon', {'name': 'gift', ..._tap({'press_effect': null})}),
            b('c', 'countdown', {'to': '2030-01-01T00:00:00Z', ..._tap()}),
            b('p', 'progress', {'goal_keys': ['g'], ..._tap()}),
            box('card', [b('in', 'text', {'text': 't'})], style: null)..addAll(_tap()),
          ])));
      expect(message.version, 2);
      for (final id in ['h', 't', 'bd', 'i', 'ic', 'c', 'p', 'card']) {
        final block = _find(message, id);
        expect(block.tapAction, {'type': 'deep_link', 'path': '/offers'}, reason: id);
        expect(block.tapLabelId, 'l_tap', reason: id);
        expect(block.tapIgnored, isFalse, reason: id);
        expect(block.pressEffect, id != 't', reason: id);
      }
      expect(_find(message, 'in').tapAction, isNull);
    });

    test('a button, a divider and a spacer have no tap of that kind: the field is one they don\'t have', () {
      for (final block in [
        b('x', 'button', {'text': 't', 'action': closes, ..._tap()}),
        b('x', 'divider', _tap()),
        b('x', 'spacer', _tap()),
      ]) {
        expect(parseRefusal(_v2(box('root', [block]))), SkipReason.unknownField, reason: '${block['type']}');
      }
    });

    test('a tap that can\'t be read whole never stops the message: the block is kept, without a tap', () {
      final unreadable = <Object?>[
        'open',
        42,
        <Object?>[],
        <String, Object?>{},
        {'label': 'l_tap'},
        {'action': 'close', 'label': 'l_tap'},
        {'action': {'type': 'close'}},
        {'action': {'type': 'close'}, 'label': 7},
        {'action': {'type': 'close'}, 'label': 'Not A Text Id'},
        {'action': {'type': 'close'}, 'label': 'l_tap', 'press_effect': 'bounce'},
        {'action': {'type': 'close'}, 'label': 'l_tap', 'haptic': 'light'},
      ];
      for (final tap in unreadable) {
        final content = _v2(box('root', [
          b('a', 'text', {'text': 't', 'tap': tap}),
          b('go', 'button', {'text': 't', 'action': closes}),
        ]));
        expect(parseRefusal(content), isNull, reason: '$tap');
        final block = _find(LayoutParser.parse('inline_card', content), 'a');
        expect(block.tapAction, isNull, reason: '$tap');
        expect(block.tapLabelId, isNull, reason: '$tap');
        expect(block.tapIgnored, isTrue, reason: '$tap');
      }
      // Nothing written is nothing
      final none = _find(LayoutParser.parse('inline_card', _v2(box('root', [b('a', 'text', {'text': 't', 'tap': null})]))), 'a');
      expect([none.tapAction, none.tapIgnored], [null, false]);
    });

    test('a kind of action this package doesn\'t know is still read here: the action check decides, block by block', () {
      final message = LayoutParser.parse(
          'inline_card', _v2(box('root', [b('a', 'text', {'text': 't', 'tap': {'action': {'type': 'teleport'}, 'label': 'l_tap'}})])));
      expect(_find(message, 'a').tapAction, {'type': 'teleport'});
    });

    test('older layouts are read exactly as before, and a version-1 layout may carry a tap all the same', () {
      final old = LayoutParser.parse('inline_card', layout(box('root', [b('a', 'text', {'text': 't'})])));
      expect(old.version, 1);
      expect(_find(old, 'a').tapAction, isNull);
      expect(parseRefusal({...layout(box('root', [b('a', 'text', {'text': 't', ..._tap()})]))}), isNull);
    });

    test('an action can\'t hide beside a tap: every other field is still refused', () {
      expect(
          parseRefusal(_v2(box('root', [
            b('a', 'text', {'text': 't', ..._tap(), 'action': closes}),
          ]))),
          SkipReason.unknownField);
      expect(
          parseRefusal(_v2(box('root', [
            b('a', 'text', {'text': 't', 'tap_action': closes, 'tap_label': 'l_tap'}),
          ]))),
          SkipReason.unknownField);
    });
  });

  group('a tap on the whole message', () {
    test('its name is read with it, and never stops a message by itself', () {
      final root = box('root', [b('a', 'text', {'text': 't'})]);
      final named = LayoutParser.parse('inline_banner', _v2(root, more: {'tap_action': closes, 'tap_label': 'l_all'}));
      expect(named.frames.single.tapLabelId, 'l_all');
      // A name without a tap, or one that isn't a text id, names nothing
      for (final more in <Map<String, Object?>>[
        {'tap_label': 'l_all'},
        {'tap_action': closes, 'tap_label': 'Not A Text Id'},
        {'tap_action': closes, 'tap_label': 12},
        {'tap_action': closes, 'tap_label': null},
      ]) {
        final read = LayoutParser.parse('inline_banner', _v2(root, more: more));
        expect(read.frames.single.tapLabelId, isNull, reason: '$more');
      }
      // A pop-up still has no tap on the whole of it
      expect(parseRefusal(_v2(root, more: {'tap_action': closes, 'tap_label': 'l_all'}), format: 'dialog'), SkipReason.invalidLayout);
    });
  });

  group('which boxes take a tap, once laid out', () {
    final texts = {'t': 'Hello', 'l_tap': 'Open the offer'};

    test('buttons and tappable blocks, in the order they are drawn, each with its area', () {
      final plan = planOf(
          _v2(box('root', [
            b('pic', 'image', {'asset_id': _asset, 'alt': 't', ..._tap()}),
            b('plain', 'text', {'text': 't'}),
            b('go', 'button', {'text': 't', 'action': closes}),
          ])),
          texts: texts,
          images: const {_asset: ImageSize(1200, 600)});
      final frame = plan.frames.single;
      expect([for (final area in frame.hitAreas) area.id], ['pic', 'go']);
      expect(frame.tapDropped, isEmpty);
      final pic = placed(frame, 'pic');
      final area = frame.hitAreas.first;
      expect([area.x, area.y, area.w, area.h], [pic.x, pic.y, pic.w, pic.h], reason: 'big enough: its own box');
      expect(area.holds(pic.x + 1, pic.y + 1), isTrue);
      expect(area.holds(pic.x - 1, pic.y + 1), isFalse);
    });

    test('a tappable card that holds a button loses its tap, and the button keeps its own', () {
      final card = box('card', [b('go', 'button', {'text': 't', 'action': closes})])..addAll(_tap());
      final frame = planOf(_v2(box('root', [card])), texts: texts).frames.single;
      expect([for (final area in frame.hitAreas) area.id], ['go']);
      expect(frame.tapDropped, ['card']);
    });

    test('of more than four, the first four keep their tap', () {
      final frame = planOf(
              _v2(box('root', [
                for (var i = 1; i <= 6; i++) b('t$i', 'text', {'text': 't', ..._tap()}),
              ])),
              texts: texts)
          .frames
          .single;
      expect([for (final area in frame.hitAreas) area.id], ['t1', 't2', 't3', 't4']);
      expect(frame.tapDropped, ['t5', 't6']);
    });

    test('a block whose action didn\'t pass its check is laid out as it is and has no area: the others get the room', () {
      final content = _v2(
          box('root', [
            b('a', 'icon', {'name': 'gift', ..._tap()}),
            b('b', 'icon', {'name': 'star', ..._tap()}),
          ], direction: 'horizontal', style: {'spacing': 4}));
      final message = LayoutParser.parse('inline_card', content);
      RenderInput input(Set<Block> noTap) => RenderInput(
          message: message,
          texts: texts,
          env: const RenderEnvironment(availableWidth: 360),
          meter: HalfEmMeter(),
          noTap: noTap);
      final both = LayoutEngine.plan(input(const {}), Deadline(const Duration(seconds: 5))).frames.single;
      expect([for (final area in both.hitAreas) area.id], ['a', 'b']);
      final a = both.hitAreas.first;
      expect(a.w, lessThan(44), reason: 'the two share the space between them');
      final one = LayoutEngine.plan(input({_find(message, 'b')}), Deadline(const Duration(seconds: 5))).frames.single;
      expect([for (final area in one.hitAreas) area.id], ['a']);
      expect(one.hitAreas.single.w, 44);
      expect(describe(LayoutEngine.plan(input({_find(message, 'b')}), Deadline(const Duration(seconds: 5)))),
          describe(LayoutEngine.plan(input(const {}), Deadline(const Duration(seconds: 5)))),
          reason: 'no box moved');
    });
  });

  group('a story', () {
    Map<String, Object?> part(String id, {Map<String, Object?> more = const {}, List<Object?>? children}) => {
          'id': id,
          'design_mode': 'custom',
          'root': box('root', children ?? [b('h', 'heading', {'text': 't_$id'})]),
          ...more,
        };
    Map<String, Object?> story(List<Object?> parts, {Object? thumbnail, Map<String, Object?> more = const {}}) => {
          'schema_version': 2,
          'story': {'label': 't_label', if (thumbnail != null) 'thumbnail': thumbnail},
          'parts': parts,
          ...more,
        };
    SkipReason? refused(Object? content) => refusal(() => LayoutParser.parseStory(content));

    test('is its label, its picture and 1 to 10 parts, each a full-screen layout of its own with its time and colour', () {
      final read = LayoutParser.parseStory(story([
        part('one'),
        part('two', more: {'duration_seconds': 8, 'background': '#102030', 'text_overflow': 'shrink'}),
        {'id': 'three', 'design_mode': 'match_app', 'root': box('r', [b('h', 'heading', {'text': 't'})]), 'duration_seconds': 3.0},
      ], thumbnail: {'part': 'two'}));
      expect(read.labelId, 't_label');
      expect([read.thumbnailAsset, read.thumbnailPart], [null, 'two']);
      expect([for (final one in read.parts) one.id], ['one', 'two', 'three']);
      expect([for (final one in read.parts) one.seconds], [5, 8, 3]);
      expect([for (final one in read.parts) one.background], [0, 0xFF102030, 0]);
      for (final one in read.parts) {
        expect(one.message.format, MessageFormat.fullScreen);
        expect(one.message.frames, hasLength(1));
        expect(one.message.version, 2);
        expect(one.message.dismiss.closeButton, isTrue);
      }
      expect(read.parts[1].message.shrinkText, isTrue);
      expect(read.parts[1].message.frames.single.background, 0xFF102030, reason: 'the colour around the part\'s column');
      expect(read.parts[2].message.frames.single.mode, DesignMode.matchApp);
      final withImage = LayoutParser.parseStory(story([part('one')], thumbnail: {'asset_id': _asset}));
      expect([withImage.thumbnailAsset, withImage.thumbnailPart], [_asset, null]);
      expect(LayoutParser.parseStory(story([part('one')])).thumbnailAsset, isNull);
    });

    test('a part is laid out like a full-screen message and its own colour is what fills around it', () {
      final read = LayoutParser.parseStory(story([part('one', more: {'background': '#102030'})]));
      final plan = LayoutEngine.plan(
          RenderInput(
              message: read.parts.single.message,
              texts: const {'t_one': 'Hello'},
              env: const RenderEnvironment(availableWidth: 600),
              meter: HalfEmMeter()),
          Deadline(const Duration(seconds: 5)));
      final frame = plan.frames.single;
      expect([frame.widthUnits, frame.scale, frame.fill], [360, 1.5, 0xFF102030]);
    });

    test('from 1 to 10 parts, one button a part at most, 3 to 15 whole seconds', () {
      expect(refused(story([])), SkipReason.limitExceeded);
      expect(refused(story([for (var i = 0; i < 10; i++) part('p$i')])), isNull);
      expect(refused(story([for (var i = 0; i < 11; i++) part('p$i')])), SkipReason.limitExceeded);
      Map<String, Object?> button(String id) => b(id, 'button', {'text': 't', 'action': closes});
      expect(refused(story([part('one', children: [button('a')])])), isNull);
      expect(refused(story([part('one', children: [button('a'), button('b')])])), SkipReason.limitExceeded);
      for (final seconds in <Object?>[2, 16, 3.5, '5', true, null]) {
        expect(refused(story([part('one', more: {'duration_seconds': seconds})])), SkipReason.invalidLayout, reason: '$seconds');
      }
      for (final seconds in [3, 15, 15.0]) {
        expect(refused(story([part('one', more: {'duration_seconds': seconds})])), isNull, reason: '$seconds');
      }
    });

    test('is read strictly: anything it doesn\'t know stops the whole story', () {
      expect(refused({...story([part('one')]), 'schema_version': 1}), SkipReason.schemaVersionUnsupported);
      expect(refused({...story([part('one')]), 'schema_version': 3}), SkipReason.schemaVersionUnsupported);
      expect(refused(story([part('one')], more: {'dismiss': <String, Object?>{}})), SkipReason.unknownField);
      expect(refused(story([part('one', more: {'video': 'x'})])), SkipReason.unknownField);
      expect(refused(story([part('one', more: {'tap_action': closes})])), SkipReason.unknownField);
      expect(refused(story([part('one'), part('one')])), SkipReason.invalidLayout, reason: 'two parts of one name');
      expect(refused(story([part('one')], thumbnail: {'part': 'nine'})), SkipReason.invalidLayout);
      expect(refused(story([part('one')], thumbnail: {'part': 'one', 'asset_id': _asset})), SkipReason.invalidLayout);
      expect(refused(story([part('one')], thumbnail: {'url': 'https://example.org/a.png'})), SkipReason.invalidLayout);
      expect(refused({'schema_version': 2, 'parts': [part('one')]}), SkipReason.invalidLayout, reason: 'no label');
      expect(refused({'schema_version': 2, 'story': {'label': 't', 'video': 1}, 'parts': [part('one')]}), SkipReason.unknownField);
      expect(refused(story([part('one', more: {'background': 'red'})])), SkipReason.invalidLayout);
      expect(refused(story([part('one', children: [b('v', 'video', {'src': 'x'})])])), SkipReason.unknownBlock);
      expect(refused({'schema_version': 2, 'story': {'label': 't'}, 'parts': 'parts'}), SkipReason.invalidLayout);
      // A story is not one of the formats a message is read as
      expect(refusal(() => LayoutParser.parse('story', story([part('one')]))), isNotNull);
    });

    test('a part may hold tappable blocks, read as in any layout', () {
      final read = LayoutParser.parseStory(story([
        part('one', children: [b('pic', 'image', {'asset_id': _asset, 'alt': 't', ..._tap()})]),
      ]));
      expect(read.parts.single.message.frames.single.blocks.last.tapAction, isNotNull);
    });
  });
}
