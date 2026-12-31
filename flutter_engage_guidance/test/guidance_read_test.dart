import 'dart:convert';
import 'dart:typed_data';

import 'package:clikgate_engage_guidance/src/guidance_read.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> root() => {
      'id': 'root',
      'type': 'container',
      'children': [
        {'id': 'b1', 'type': 'text', 'text': 't_one'},
      ],
    };

Map<String, Object?> tooltip([Map<String, Object?> extra = const {}]) => {
      'schema_version': 2,
      'design_mode': 'match_app',
      'root': root(),
      'anchor': {'name': 'deposit_button', 'placement': 'above'},
      ...extra,
    };

Map<String, Object?> coach({List<Object?>? steps, Map<String, Object?>? controls}) => {
      'schema_version': 2,
      'steps': steps ??
          [
            {'id': 's1', 'anchor': {'name': 'a_one'}, 'root': root()},
            {'id': 's2', 'anchor': {'name': 'a_two', 'placement': 'end'}, 'root': root()},
          ],
      'controls': controls ?? {'next': 't_n', 'back': 't_b', 'skip': 't_s', 'done': 't_d'},
    };

void main() {
  test('a tooltip is read with its anchor, placement and time', () {
    final layout = parseGuidance('tooltip', tooltip({'auto_dismiss_seconds': 5}));
    expect(layout.steps.single.anchor, 'deposit_button');
    expect(layout.steps.single.placement, Placement.above);
    expect(layout.autoDismissSeconds, 5);
    expect(layout.spotlight, isFalse);
  });

  test('a spotlight is read, and can never be without its close control or close by itself', () {
    expect(parseGuidance('spotlight', tooltip()).spotlight, isTrue);
    expect(() => parseGuidance('spotlight', tooltip({'dismiss': {'close_button': false}})), throwsA(anything));
    expect(() => parseGuidance('spotlight', tooltip({'auto_dismiss_seconds': 5})), throwsA(anything));
  });

  test('coach marks are 2 to 5 steps with unique ids and all four controls', () {
    final layout = parseGuidance('coach_marks', coach());
    expect([for (final step in layout.steps) step.id], ['s1', 's2']);
    expect(layout.steps.last.placement, Placement.end);
    expect(layout.controls, {'next': 't_n', 'back': 't_b', 'skip': 't_s', 'done': 't_d'});
    expect(layout.counter, isTrue);
    final one = coach().cast<String, Object?>()['steps']! as List<Object?>;
    expect(() => parseGuidance('coach_marks', coach(steps: [one.first])), throwsA(anything));
    expect(() => parseGuidance('coach_marks', coach(steps: [one.first, one.first])), throwsA(anything));
    expect(() => parseGuidance('coach_marks', coach(controls: {'next': 't_n'})), throwsA(anything));
  });

  test('anything this package does not know is refused whole, never half-drawn', () {
    expect(() => parseGuidance('dialog', tooltip()), throwsA(anything));
    expect(() => parseGuidance('tooltip', tooltip({'arrow': true})), throwsA(anything));
    expect(() => parseGuidance('tooltip', tooltip({'anchor': {'name': 'Bad-Name'}})), throwsA(anything));
    expect(() => parseGuidance('tooltip', tooltip({'anchor': {'name': 'ok', 'placement': 'left'}})), throwsA(anything));
    expect(() => parseGuidance('tooltip', tooltip({'auto_dismiss_seconds': 31})), throwsA(anything));
    expect(() => parseGuidance('tooltip', tooltip({'schema_version': 9})), throwsA(anything));
    expect(() => parseGuidance('tooltip', tooltip({'root': {'id': 'x', 'type': 'video'}})), throwsA(anything));
  });

  GuidanceJob job(Object body, {List<String> keys = const []}) => GuidanceJob(
        body: Uint8List.fromList(utf8.encode(jsonEncode(body))),
        keys: keys,
        mode: 'live',
        platform: 'android',
        identifier: 'com.example.app',
        nowSeconds: 1767000000,
      );

  test('a manifest that is not one is not used at all', () {
    expect(readGuidance(job({'schema_version': 2, 'messages': []})), isNull);
    expect(readGuidance(job([1, 2])), isNull);
    expect(readGuidance(job({'schema_version': 1, 'messages': List.filled(maxGuidanceMessages + 1, {})})), isNull);
  });

  test('a message without a signature this app trusts is refused and never read', () {
    final read = readGuidance(job({
      'schema_version': 1,
      'refresh_seconds': 10,
      'messages': [
        {'id': 'iam_01JGUIDANCE000000000000001', 'version': 3, 'signed': 'e30', 'signatures': []},
      ],
    }))!;
    expect(read.messages, isEmpty);
    expect(read.refused.single.$1, 'iam_01JGUIDANCE000000000000001');
    expect(read.refreshSeconds, 60);
  });
}
