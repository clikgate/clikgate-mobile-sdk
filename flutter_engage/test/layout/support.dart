import 'dart:convert';
import 'dart:io';

import 'package:clikgate_engage/src/layout/engine.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/layout/styles.dart';
import 'package:clikgate_engage/src/layout/text.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:flutter_test/flutter_test.dart';

/// Measures as the reference renderer does without a font: every character is half an em wide.
class HalfEmMeter implements TextMeter {
  HalfEmMeter([this.weights = const []]);

  @override
  final List<int> weights;

  /// Every text measured, in order, with its weight.
  final List<String> asked = [];

  @override
  double advance(String text, int weight) {
    asked.add('$weight:$text');
    // Half an em a character; a mark that only says which way text runs has no width
    return text.runes.where((point) => !Clusters.isDirection(point)).length * 0.5;
  }
}

/// A file of this test folder as decoded JSON.
Object? fixture(String name) => jsonDecode(File('test/layout/fixtures/$name').readAsStringSync());

/// A block as a layout writes it.
Map<String, Object?> b(String id, String type, [Map<String, Object?> more = const {}]) => {'id': id, 'type': type, ...more};

/// A container of [children].
Map<String, Object?> box(String id, List<Object?> children, {String? direction, Map<String, Object?>? style}) => {
      'id': id,
      'type': 'container',
      if (direction != null) 'direction': direction,
      if (style != null) 'style': style,
      'children': children,
    };

/// A layout with [root] as its root, in [mode].
Map<String, Object?> layout(Map<String, Object?> root, {String mode = 'custom', Map<String, Object?> more = const {}}) =>
    {'schema_version': 1, 'design_mode': mode, 'root': root, ...more};

const Map<String, Object?> closes = {'type': 'close'};

/// The reason [body] is refused with, or null when it isn't.
SkipReason? refusal(void Function() body) {
  try {
    body();
  } on Refused catch (refused) {
    return refused.reason;
  }
  return null;
}

SkipReason? parseRefusal(Object? content, {String format = 'inline_card'}) =>
    refusal(() => LayoutParser.parse(format, content));

/// Plans [content] the short way.
MessagePlan planOf(
  Object? content, {
  String format = 'inline_card',
  Map<String, String> texts = const {},
  Map<String, ImageSize> images = const {},
  double width = 360,
  double textScale = 1,
  bool rtl = false,
  bool dark = false,
  int clockMs = 0,
  Set<String> goalsDone = const {},
  TextMeter? meter,
  MessageTheme? theme,
  List<String> leaveOut = const [],
  Deadline? deadline,
}) =>
    LayoutEngine.plan(
      RenderInput(
        message: LayoutParser.parse(format, content),
        texts: texts,
        images: images,
        env: RenderEnvironment(
          availableWidth: width,
          textScaleFixed: textScale,
          textScaleMatch: textScale,
          rtl: rtl,
          dark: dark,
          clockMs: clockMs,
          goalsDone: goalsDone,
        ),
        meter: meter ?? HalfEmMeter(),
        theme: theme,
        leaveOut: leaveOut,
      ),
      deadline ?? Deadline(const Duration(seconds: 30)),
    );

/// The placed block with [id] in [frame].
PlacedBlock placed(FramePlan frame, String id) => frame.blocks.firstWhere((block) => block.block.id == id);

Matcher near(num value, [double within = 0.002]) => closeTo(value, within);

/// A layout's whole geometry as text, to compare two plans.
String describe(MessagePlan plan) {
  final out = StringBuffer();
  for (final frame in plan.frames) {
    out.writeln('${frame.slideId} ${frame.mode.wire} ${frame.widthUnits}x${frame.heightUnits} @${frame.scale}');
    for (final block in frame.blocks) {
      out.writeln('  ${block.block.id} ${block.x},${block.y} ${block.w}x${block.h} z${block.z} d${block.depth} '
          'o${block.opacity} ${block.textAlign.name} ${block.text?.lines} ${block.text?.fontSize} '
          '${block.caption?.lines} ${block.done}/${block.total}');
    }
  }
  return out.toString();
}
