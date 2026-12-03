import 'dart:convert';
import 'dart:math';

import 'package:clikgate_engage/src/layout/engine.dart';
import 'package:clikgate_engage/src/layout/model.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/layout/styles.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

/// Whatever a layout holds, reading and planning it end in one of two ways: a plan whose every number can be
/// drawn, or a refusal with a reason. Never any other error, however the layout is damaged.
void main() {
  final cases = ((fixture('layout_conformance.json') as Map<String, Object?>)['cases'] as List<Object?>)
      .cast<Map<String, Object?>>();

  Object? deep(int levels) {
    Object? node = 'leaf';
    for (var i = 0; i < levels; i++) {
      node = i.isEven ? {'children': node} : [node];
    }
    return node;
  }

  /// A copy of [node] in which everything can hold anything, as decoded JSON does.
  Object? copy(Object? node) {
    if (node is Map) return <String, Object?>{for (final entry in node.entries) entry.key as String: copy(entry.value)};
    if (node is List) return <Object?>[for (final value in node) copy(value)];
    return node;
  }

  final junk = <Object?>[
    null, true, false, -1, 0, 1, 7, 1e308, -1e308, 0.5, double.nan, double.infinity, double.negativeInfinity, //
    '', 'x', 'container', 'layered', 'custom', 'match_app', '#FFFFFF', 'primary', 'a' * 5000, '\u0000', '😀',
    <Object?>[], <String, Object?>{}, [1, 2, 3], ['a', null], {'type': 'close'},
    {
      'action': {'type': 'close'},
    },
    {'id': 'x', 'type': 'text', 'text': 'body'},
    {'gradient': <String, Object?>{}},
    {'image': 'x'},
    {'x': 1, 'y': 2, 'w': 3, 'h': 4, 'z': 5},
    List<Object?>.filled(2000, 0), deep(100), deep(40), '2026-01-01T00:00:00Z', 9007199254740993, -9007199254740993,
  ];
  const strayKeys = [
    'action', 'tap_action', 'style', 'children', 'position', 'font_family', 'script', 'root', 'slides', 'dark', //
    'text', 'type', 'id', 'on_press', 'url', 'html',
  ];

  /// Every map and list inside [node], itself included.
  void collect(Object? node, List<Object> into) {
    if (node is Map<String, Object?>) {
      into.add(node);
      for (final value in node.values) {
        collect(value, into);
      }
    } else if (node is List<Object?>) {
      into.add(node);
      for (final value in node) {
        collect(value, into);
      }
    }
  }

  void damage(Object? root, Random random) {
    final nodes = <Object>[];
    collect(root, nodes);
    final node = nodes[random.nextInt(nodes.length)];
    final value = copy(junk[random.nextInt(junk.length)]);
    if (node is Map<String, Object?>) {
      final keys = node.keys.toList();
      switch (random.nextInt(4)) {
        case 0 when keys.isNotEmpty:
          node.remove(keys[random.nextInt(keys.length)]);
        case 1 when keys.isNotEmpty:
          node[keys[random.nextInt(keys.length)]] = value;
        case 2 when keys.length > 1:
          // One field's value under another field's name
          node[keys[random.nextInt(keys.length)]] = copy(node[keys[random.nextInt(keys.length)]]);
        default:
          node[strayKeys[random.nextInt(strayKeys.length)]] = value;
      }
    } else if (node is List<Object?>) {
      switch (random.nextInt(4)) {
        case 0 when node.isNotEmpty:
          node.removeAt(random.nextInt(node.length));
        case 1 when node.isNotEmpty:
          node[random.nextInt(node.length)] = value;
        case 2 when node.isNotEmpty:
          node.addAll([for (var i = random.nextInt(40); i > 0; i--) copy(node[random.nextInt(node.length)])]);
        default:
          node.add(value);
      }
    }
  }

  test('a damaged layout is refused with a reason or drawn whole, and nothing else ever happens', () {
    final random = Random(20261201);
    final outcomes = <String, int>{};
    var planned = 0;
    for (var round = 0; round < 6000; round++) {
      final item = cases[round % cases.length];
      final content = jsonDecode(jsonEncode(item['layout']));
      final damages = 1 + random.nextInt(3);
      for (var i = 0; i < damages; i++) {
        damage(content, random);
      }
      final texts = Map<String, String>.of((item['texts'] as Map<String, Object?>).cast<String, String>());
      if (random.nextInt(8) == 0 && texts.isNotEmpty) texts.remove(texts.keys.elementAt(random.nextInt(texts.length)));
      if (random.nextInt(20) == 0) texts.updateAll((key, value) => value * 60);
      final images = <String, ImageSize>{
        for (final entry in (item['images'] as Map<String, Object?>).entries)
          if (random.nextInt(10) != 0)
            entry.key: random.nextInt(10) == 0
                ? const ImageSize(0, -5)
                : ImageSize(((entry.value as List<Object?>)[0] as num).toInt(), ((entry.value as List<Object?>)[1] as num).toInt()),
      };
      final format = random.nextInt(12) == 0 ? MessageFormat.values[random.nextInt(6)].wire : item['format'] as String;
      String outcome;
      try {
        final message = LayoutParser.parse(format, content);
        final plan = LayoutEngine.plan(
          RenderInput(
            message: message,
            texts: texts,
            images: images,
            env: RenderEnvironment(
              availableWidth: const [1.0, 37.0, 180.0, 320.0, 360.0, 412.5, 1024.0, 10000.0][random.nextInt(8)],
              textScaleFixed: const [0.5, 1.0, 1.15, 1.3, 4.0][random.nextInt(5)],
              textScaleMatch: const [0.5, 1.0, 1.3, 4.0][random.nextInt(4)],
              rtl: random.nextBool(),
              dark: random.nextBool(),
              clockMs: random.nextBool() ? 0 : DateTime.utc(2031).millisecondsSinceEpoch,
              goalsDone: random.nextBool() ? const {} : const {'a', 'kyc'},
            ),
            theme: random.nextBool() ? null : MessageTheme(cornerRadius: 3, light: const [1, 2, 3]),
            meter: HalfEmMeter(random.nextBool() ? const [] : const [300, 800]),
          ),
          Deadline(const Duration(seconds: 20)),
        );
        planned++;
        outcome = 'planned';
        for (final frame in plan.frames) {
          expect(frame.width.isFinite && frame.height.isFinite && frame.scale > 0, isTrue);
          expect(frame.heightUnits, inInclusiveRange(0, Limits.maxFrameHeight));
          expect(frame.blocks.length, inInclusiveRange(1, Limits.maxBlocks));
          for (final block in frame.blocks) {
            final numbers = [block.x, block.y, block.w, block.h, block.opacity, block.radius];
            expect(numbers.every((n) => n.isFinite), isTrue, reason: '${block.block.id} $numbers');
            expect(block.w >= 0 && block.h >= 0, isTrue);
            expect(block.opacity, inInclusiveRange(0, 1));
            for (final text in [block.text, block.caption]) {
              if (text == null) continue;
              expect(text.fontSize.isFinite && text.fontSize > 0 && text.lineHeight.isFinite, isTrue);
              expect(text.widths.every((w) => w.isFinite && w >= 0), isTrue);
              expect(text.lines.length, text.widths.length);
            }
          }
          frame.images(3);
        }
      } on Refused catch (refused) {
        outcome = refused.reason.code;
      }
      outcomes[outcome] = (outcomes[outcome] ?? 0) + 1;
    }
    // The damage reached every kind of refusal a layout can earn, and left some layouts drawable
    expect(planned, greaterThan(200));
    for (final reason in [
      'invalid_layout', 'unknown_field', 'unknown_style', 'unknown_block', 'unknown_icon', 'limit_exceeded', //
      'text_missing', 'asset_missing', 'schema_version_unsupported', 'image_size', 'text_too_long', 'frame_too_tall',
      'box_out_of_bounds',
    ]) {
      expect(outcomes[reason] ?? 0, greaterThan(0), reason: '$reason never seen: $outcomes');
    }
  });

  test('a document nested far deeper than a layout can be is refused, not followed to the bottom', () {
    Object? nest(int levels) {
      Object? node = <String, Object?>{};
      for (var i = 0; i < levels; i++) {
        node = <String, Object?>{'root': node};
      }
      return node;
    }

    final content = <String, Object?>{'schema_version': 1, 'slides': [for (var i = 0; i < 2; i++) {'id': 's$i', 'root': box('r$i', [b('t$i', 'text', {'text': 'body'})])}]};
    expect(parseRefusal(content, format: 'inline_carousel'), isNull);
    // A carousel's own "root" is never read as a design, but it is looked through for actions
    content['root'] = nest(60);
    expect(parseRefusal(content, format: 'inline_carousel'), isNull);
    content['root'] = nest(5000);
    expect(parseRefusal(content, format: 'inline_carousel'), SkipReason.invalidLayout);
  });
}
