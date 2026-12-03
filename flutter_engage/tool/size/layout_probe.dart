// Reaches the whole layout layer, for tool/dart_size.sh: reads a layout, its texts and the width from a file at
// run time (so nothing is folded away), plans it with a simple meter and prints what the widgets would read.
//   tool/dart_size.sh tool/size/layout_probe.dart [--functions engine.dart]
// To run it: dart tool/size/layout_probe.dart <case.json>, where the file holds
//   {"format": "...", "layout": {...}, "texts": {...}, "width": 360, "images": {"ias_...": [w, h]}}.
import 'dart:convert';
import 'dart:io';

import 'package:clikgate_engage/src/layout/engine.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/layout/styles.dart';
import 'package:clikgate_engage/src/layout/text.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';

class _Meter implements TextMeter {
  _Meter(this.weights);

  @override
  final List<int> weights;

  @override
  double advance(String text, int weight) => text.length * (0.45 + weight / 9000);
}

void main(List<String> args) {
  final input = jsonDecode(File(args[0]).readAsStringSync()) as Map<String, Object?>;
  final theme = MessageTheme(cornerRadius: (input['corner'] as num?)?.toDouble() ?? 12);
  final accent = input['accent'];
  if (accent is int) theme.setColor('accent', accent, input['accent_dark'] as int?);
  final images = <String, ImageSize>{};
  final sizes = input['images'];
  if (sizes is Map<String, Object?>) {
    for (final entry in sizes.entries) {
      final size = entry.value as List<Object?>;
      images[entry.key] = ImageSize(size[0] as int, size[1] as int);
    }
  }
  try {
    final message = LayoutParser.parse(input['format'] as String, input['layout']);
    for (final frame in message.frames) {
      stdout.writeln([for (final block in frame.blocks) block.style.backgroundImage ?? block.assetId ?? block.id]);
    }
    final scale = RenderEnvironment.textScale((input['text_scale'] as num?)?.toDouble() ?? 1, 1.3);
    final plan = LayoutEngine.plan(
      RenderInput(
        message: message,
        texts: (input['texts'] as Map<String, Object?>).cast<String, String>(),
        images: images,
        env: RenderEnvironment(
          availableWidth: (input['width'] as num).toDouble(),
          textScaleFixed: scale,
          textScaleMatch: scale,
          rtl: input['rtl'] == true,
          dark: input['dark'] == true,
          clockMs: MsgClock.wallMs(),
          goalsDone: {...?(input['goals'] as List<Object?>?)?.cast<String>()},
        ),
        theme: theme,
        meter: _Meter([...?(input['weights'] as List<Object?>?)?.cast<int>()]),
        leaveOut: [...?(input['leave_out'] as List<Object?>?)?.cast<String>()],
      ),
      Deadline(Deadline.plan),
    );
    stdout.writeln('${plan.format.wire} ${plan.frames.length} ${plan.height} ${plan.slideWidth} ${plan.slidesWaiting} '
        '${plan.dismiss.closeButton}${plan.dismiss.tapOutside}${plan.dismiss.swipe} ${plan.carousel?.indicator}');
    for (final frame in plan.frames) {
      stdout.writeln('${frame.index} ${frame.slideId} ${frame.mode.wire} ${frame.rootId} ${frame.width}x${frame.height} '
          '${frame.background} ${frame.banner} ${frame.tapAction}');
      for (final need in frame.images(2)) {
        stdout.writeln('  ${need.key} ${need.assetId} ${need.width}x${need.height} ${need.cover}');
      }
      for (final block in frame.blocks) {
        final style = block.style;
        stdout.writeln('  ${block.block.kind.wire} ${block.block.id} ${block.x} ${block.y} ${block.w} ${block.h} ${block.z} '
            '${block.depth} ${block.opacity} ${block.textAlign.index} ${block.lineAlign.index} ${block.textTop} '
            '${block.gaugeTop} ${block.radius} ${block.text?.lines} '
            '${block.text?.widest} ${block.text?.fontWeight} ${block.text?.overflowed} ${block.caption?.lines} '
            '${block.done}/${block.total} ${style.background} ${style.gradient?.stops.length} ${style.shadowColor} ${style.shadowX + style.shadowY + style.shadowBlur + style.shadowSpread} '
            '${style.borderColor} ${style.color} ${style.track} ${block.block.action} ${block.block.icon} '
            '${block.block.translationKey} ${block.block.altId}');
      }
    }
    stdout.writeln(LayoutEngine.countdownText(MsgClock.wallMs() + plan.frames.length * 1000, MsgClock.wallMs()));
  } on Refused catch (refused) {
    stdout.writeln(refused.reason.code);
  } on BudgetExceeded {
    stdout.writeln('late');
  }
}
