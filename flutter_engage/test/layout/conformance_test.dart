import 'package:clikgate_engage/src/layout/engine.dart';
import 'package:clikgate_engage/src/layout/model.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

/// The engine against the reference renderer every platform is checked with: the same layouts, the same text
/// measure (half an em a character), every box compared. `fixtures/layout_conformance.json` holds the reference's
/// answers for its own fixtures and a few harder layouts, at normal and large text, left-to-right and
/// right-to-left, light and dark. A mismatch is this engine's mistake, never the file's.
void main() {
  final cases = (fixture('layout_conformance.json') as List<Object?>).cast<Map<String, Object?>>();

  test('the file holds the 14 layouts in their 8 variants', () {
    expect(cases.length, 14);
    for (final item in cases) {
      expect((item['variants'] as List<Object?>).length, 8, reason: '${item['name']}');
    }
  });

  var compared = 0;
  for (final item in cases) {
    final name = item['name'] as String;
    test('every box of "$name" is where the reference renderer puts it', () {
      final format = item['format'] as String;
      final message = LayoutParser.parse(format, item['layout']);
      final texts = (item['texts'] as Map<String, Object?>).cast<String, String>();
      final clock = DateTime.parse(item['clock'] as String).millisecondsSinceEpoch;
      final goals = (item['goals_done'] as List<Object?>).cast<String>().toSet();
      final images = <String, ImageSize>{
        for (final entry in (item['images'] as Map<String, Object?>).entries)
          entry.key: ImageSize(((entry.value as List<Object?>)[0] as num).toInt(), ((entry.value as List<Object?>)[1] as num).toInt()),
      };
      // The reference lays every slide out 360 wide: a "peek" carousel's slides are that wide in a place 400 wide
      final width = 360 + (message.carousel?.peek ?? false ? LayoutEngine.peek : 0.0);
      for (final variant in (item['variants'] as List<Object?>).cast<Map<String, Object?>>()) {
        final scale = (variant['text_scale'] as num).toDouble();
        final rtl = variant['direction'] == 'rtl';
        final dark = variant['appearance'] == 'dark';
        final label = '$name scale $scale rtl $rtl dark $dark';
        final plan = LayoutEngine.plan(
          RenderInput(
            message: message,
            texts: texts,
            images: images,
            env: RenderEnvironment(
              availableWidth: width,
              textScaleFixed: scale,
              textScaleMatch: scale,
              rtl: rtl,
              dark: dark,
              clockMs: clock,
              goalsDone: goals,
            ),
            meter: HalfEmMeter(),
          ),
          Deadline(const Duration(seconds: 30)),
        );
        final frames = (variant['frames'] as List<Object?>).cast<Map<String, Object?>>();
        expect(plan.frames.length, frames.length, reason: label);
        for (var f = 0; f < frames.length; f++) {
          final frame = plan.frames[f];
          final want = frames[f];
          expect(frame.slideId, want['slide_id'], reason: label);
          expect(frame.mode.wire, want['mode'], reason: label);
          expect(frame.widthUnits, 360, reason: '$label width');
          expect(frame.scale, 1, reason: '$label scale');
          expect(frame.heightUnits, near(want['height'] as num), reason: '$label height');
          final boxes = (want['boxes'] as List<Object?>).cast<List<Object?>>();
          expect(frame.blocks.length, boxes.length, reason: '$label box count');
          for (var i = 0; i < boxes.length; i++) {
            compared++;
            final got = frame.blocks[i];
            final box = boxes[i];
            final where = '$label box ${got.block.id}';
            expect(got.block.id, box[0], reason: where);
            expect(got.block.kind.wire, box[1], reason: where);
            expect(got.x, near(box[2] as num), reason: '$where x');
            expect(got.y, near(box[3] as num), reason: '$where y');
            expect(got.w, near(box[4] as num), reason: '$where w');
            expect(got.h, near(box[5] as num), reason: '$where h');
            expect(got.z, box[6], reason: '$where z');
            expect(got.opacity, near(box[7] as num, 0.0002), reason: '$where opacity');
            final kind = got.block.kind;
            if (box[8] != null) {
              expect(kind.isText || kind.isLabel, isTrue, reason: where);
              expect(got.text!.lines, box[8], reason: '$where lines');
            } else {
              expect(kind.isText || kind.isLabel, isFalse, reason: '$where has no lines');
            }
            if (box[9] != null) expect(got.text!.fontSize, near(box[9] as num), reason: '$where font size');
            expect(got.textAlign.name, box[10], reason: '$where text align');
            expect(got.text?.shrink ?? 1, near(box[11] as num, 0.0001), reason: '$where shrink');
            expect(kind == BlockKind.countdown ? got.text!.lines.single : null, box[12], reason: '$where digits');
            expect(got.caption?.lines, box[13], reason: '$where caption');
            if (box[15] != null) {
              expect(got.total, box[15], reason: where);
              expect(got.done, box[14], reason: where);
            }
          }
        }
      }
    });
  }

  test('all 712 boxes were compared', () {
    expect(compared, greaterThanOrEqualTo(712));
  });
}
