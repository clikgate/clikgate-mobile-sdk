import 'dart:io';

import 'package:clikgate_engage/src/features/texts.dart';
import 'package:clikgate_engage/src/layout/engine.dart';
import 'package:clikgate_engage/src/layout/model.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/layout/screens.dart';
import 'package:clikgate_engage/src/layout/taps.dart';
import 'package:clikgate_engage/src/layout/text.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/trust/hash.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

/// The engine against the shared conformance suite every platform passes: the same layouts, the same text
/// measure (half an em a code point), every frame and every box compared, every layout that must be refused
/// refused with its reason, the rotating places, and every row of the tables. `fixtures/layout_conformance.json`
/// is the suite exactly as published (its SHA-256 is checked below, so a later suite is a swap of the file and of
/// that one line). A mismatch is this engine's mistake, never the file's.
void main() {
  const fileHash = 'e3d99586b1c29d94a5acc8a7405b57a67c424a3e180a660652574a1a9e466af8';
  final suite = fixture('layout_conformance.json') as Map<String, Object?>;
  final cases = (suite['cases'] as List<Object?>).cast<Map<String, Object?>>();
  final rotations = (suite['rotations'] as List<Object?>).cast<Map<String, Object?>>();
  final refused = (suite['refused'] as List<Object?>).cast<Map<String, Object?>>();
  final tables = suite['tables'] as Map<String, Object?>;
  final tolerance = (suite['tolerance'] as Map<String, Object?>).cast<String, num>();
  final within = tolerance['box']!.toDouble();

  test('the file is the published suite, byte for byte, for this engine version', () {
    final bytes = File('test/layout/fixtures/layout_conformance.json').readAsBytesSync();
    final hex = Sha256.of(bytes).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    expect(hex, fileHash);
    expect(suite['engine'], '1.5.0');
    expect(suite['measure'], 'half_em');
    expect(cases.length, 76);
    expect(cases.fold<int>(0, (sum, item) => sum + (item['variants'] as List<Object?>).length), 414);
    expect(rotations.length, 2);
    expect(refused.length, 37);
  });

  test('the shared limits are the engine\'s', () {
    final limits = suite['limits'] as Map<String, Object?>;
    expect(limits['frame_height'], Limits.maxFrameHeight);
    expect(limits['lines_per_block'], Limits.maxLines);
    expect(limits['text_per_block'], Limits.maxBlockText);
    expect(limits['box_edges'], [Limits.boxMin, Limits.boxMax]);
    expect(tolerance['epsilon'], TextBreaker.epsilon);
  });

  var compared = 0;
  var areasCompared = 0;

  /// Compares one planned frame with the suite's.
  void frameIs(FramePlan frame, Map<String, Object?> want, String label) {
    expect(frame.slideId, want['slide_id'], reason: '$label slide');
    expect(frame.mode.wire, want['mode'], reason: '$label mode');
    expect(frame.widthUnits, near(want['width'] as num, within), reason: '$label width');
    expect(frame.scale, near(want['scale'] as num, within), reason: '$label scale');
    expect(frame.textScale, near(want['text_scale'] as num, within), reason: '$label text scale');
    expect(frame.heightUnits, near(want['height'] as num, within), reason: '$label height');
    final boxes = (want['boxes'] as List<Object?>).cast<List<Object?>>();
    expect(frame.blocks.length, boxes.length, reason: '$label box count');
    for (var i = 0; i < boxes.length; i++) {
      compared++;
      final got = frame.blocks[i];
      final box = boxes[i];
      final where = '$label box ${got.block.id}';
      expect(got.block.id, box[0], reason: where);
      expect(got.block.kind.wire, box[1], reason: where);
      expect(got.x, near(box[2] as num, within), reason: '$where x');
      expect(got.y, near(box[3] as num, within), reason: '$where y');
      expect(got.w, near(box[4] as num, within), reason: '$where w');
      expect(got.h, near(box[5] as num, within), reason: '$where h');
      expect(got.z, box[6], reason: '$where z');
      expect(got.opacity, near(box[7] as num, tolerance['opacity']!.toDouble()), reason: '$where opacity');
      final kind = got.block.kind;
      if (box[8] != null) {
        expect(kind.isText || kind.isLabel, isTrue, reason: where);
        expect(got.text!.lines, box[8], reason: '$where lines');
      } else {
        expect(kind.isText || kind.isLabel, isFalse, reason: '$where has no lines');
      }
      if (box[9] != null) {
        expect(got.text!.fontSize, near(box[9] as num, within), reason: '$where font size');
      } else {
        expect(kind.isText || kind.isLabel || kind == BlockKind.countdown, isFalse, reason: '$where has no font size');
      }
      expect(got.textAlign.name, box[10], reason: '$where text align');
      expect(got.text?.shrink ?? 1, near(box[11] as num, tolerance['shrink']!.toDouble()), reason: '$where shrink');
      expect(kind == BlockKind.countdown ? got.text!.lines.single : null, box[12], reason: '$where digits');
      expect(got.caption?.lines, box[13], reason: '$where caption');
      expect(kind == BlockKind.progress ? got.done : null, box[14], reason: '$where done');
      expect(kind == BlockKind.progress ? got.total : null, box[15], reason: '$where total');
    }
    // Where each tappable box answers to taps, and the boxes that lost their tap
    final areas = ((want['hit_areas'] as List<Object?>?) ?? const []).cast<List<Object?>>();
    expect([for (final area in frame.hitAreas) area.id], [for (final area in areas) area[0]], reason: '$label tappable');
    for (var i = 0; i < areas.length; i++) {
      areasCompared++;
      final got = frame.hitAreas[i];
      final where = '$label hit area ${got.id}';
      expect(got.x, near(areas[i][1] as num, within), reason: '$where x');
      expect(got.y, near(areas[i][2] as num, within), reason: '$where y');
      expect(got.w, near(areas[i][3] as num, within), reason: '$where w');
      expect(got.h, near(areas[i][4] as num, within), reason: '$where h');
    }
    expect(frame.tapDropped, (want['tap_dropped'] as List<Object?>?) ?? const <Object?>[], reason: '$label taps dropped');
  }

  for (final item in cases) {
    final name = item['name'] as String;
    final width = (item['frame_width'] as num).toDouble();
    test('every frame and box of "$name" at $width is the reference\'s', () {
      final message = LayoutParser.parse(item['format'] as String, item['layout']);
      for (final variant in (item['variants'] as List<Object?>).cast<Map<String, Object?>>()) {
        final label = '$name $width ${variant['text_setting']}/${variant['text_cap']} ${variant['direction']} '
            '${variant['appearance']}';
        final plan = LayoutEngine.plan(_input(message, item, item, variant, width), Deadline(const Duration(seconds: 30)));
        final frames = (variant['frames'] as List<Object?>).cast<Map<String, Object?>>();
        expect(plan.frames.length, frames.length, reason: '$label frame count');
        for (var f = 0; f < frames.length; f++) {
          frameIs(plan.frames[f], frames[f], label);
        }
      }
    });
  }

  for (final item in rotations) {
    final name = item['name'] as String;
    final width = (item['frame_width'] as num).toDouble();
    test('the rotating place "$name" at $width shares its height as the reference does', () {
      final messages = (item['messages'] as List<Object?>).cast<Map<String, Object?>>();
      for (final variant in (item['variants'] as List<Object?>).cast<Map<String, Object?>>()) {
        final label = '$name $width ${variant['text_setting']} ${variant['direction']}';
        final planned = LayoutEngine.planRotation([
          for (final one in messages)
            _input(LayoutParser.parse(one['format'] as String, one['layout']), one, item, variant, width),
        ], Deadline(const Duration(seconds: 30)));
        final frames = (variant['frames'] as List<Object?>).cast<Map<String, Object?>>();
        expect(planned.refused, everyElement(isNull), reason: label);
        expect(planned.plans.length, frames.length, reason: label);
        for (var f = 0; f < frames.length; f++) {
          final plan = planned.plans[f]!;
          expect(plan.frames.length, 1, reason: label);
          // A rotating place's messages are its slides m1, m2, ... in the order given; a message's own plan
          // names no slide
          final want = Map<String, Object?>.of(frames[f]);
          expect(want['slide_id'], 'm${f + 1}', reason: label);
          want['slide_id'] = null;
          frameIs(plan.frames.single, want, label);
        }
      }
    });
  }

  test('all 3,384 boxes and all 541 hit areas were compared', () {
    expect(compared, 3384);
    expect(areasCompared, 541);
  });

  group('every layout the suite refuses is refused, with its reason', () {
    // An invalid layout is refused by the parser, before anything is laid out, with this package's own word for
    // what is wrong with it; every other reason is the suite's own
    const invalid = {
      SkipReason.invalidLayout,
      SkipReason.limitExceeded,
      SkipReason.schemaVersionUnsupported,
      SkipReason.unknownBlock,
      SkipReason.unknownField,
      SkipReason.unknownStyle,
      SkipReason.unknownIcon,
    };
    for (final item in refused) {
      final name = item['name'] as String;
      test(name, () {
        final want = item['reason'] as String;
        final width = (item['frame_width'] as num).toDouble();
        final variant = {
          'text_setting': item['text_setting'],
          'text_cap': 1.3,
          'direction': item['direction'],
          'appearance': 'light',
        };
        final parsed = refusal(() => LayoutParser.parse(item['format'] as String, item['layout']));
        if (want == 'invalid_layout') {
          expect(parsed, isIn(invalid), reason: '$name ${item['detail']}');
          return;
        }
        expect(parsed, isNull, reason: name);
        final message = LayoutParser.parse(item['format'] as String, item['layout']);
        final reason = refusal(
            () => LayoutEngine.plan(_input(message, item, item, variant, width), Deadline(const Duration(seconds: 30))));
        expect(reason?.code, want, reason: name);
        if (name.endsWith('_rtl')) {
          final ltr = {...variant, 'direction': 'ltr'};
          expect(
            refusal(() => LayoutEngine.plan(_input(message, item, item, ltr, width), Deadline(const Duration(seconds: 30)))),
            isNull,
            reason: 'fine left to right',
          );
        }
      });
    }
  });

  group('the tables', () {
    test('directions', () {
      final rows = (tables['directions'] as List<Object?>).cast<List<Object?>>();
      expect(rows, isNotEmpty);
      for (final row in rows) {
        expect(Languages.rightToLeft(row[0] as String) ? 'rtl' : 'ltr', row[1], reason: '${row[0]}');
      }
    });

    test('available widths', () {
      final rows = (tables['available_widths'] as List<Object?>).cast<Map<String, Object?>>();
      expect(rows, isNotEmpty);
      for (final row in rows) {
        final format = MessageFormat.of(row['format'])!;
        final available = LayoutEngine.availableWidth(
            format, (row['screen_width'] as num).toDouble(), (row['place_width_ratio'] as num?)?.toDouble());
        expect(available, near(row['available_width'] as num, 1e-9), reason: '$row');
        expect(LayoutEngine.designScale(_min(available, LayoutEngine.columnMaxWidth)), near(row['design_scale'] as num, 5e-7),
            reason: '$row');
        // A carousel's: each slide size with its default settings
        final slides = (row['slide_width'] as Map<String, Object?>?) ?? const {};
        for (final entry in slides.entries) {
          final settings = LayoutParser.parse('inline_carousel', _carouselOf({'slide_size': entry.key})).carousel;
          expect(LayoutEngine.slideWidth(available, settings), near(entry.value as num, 1e-9), reason: '$row');
        }
        expect(slides.length, format == MessageFormat.inlineCarousel ? 3 : 0, reason: '$row');
      }
    });

    test('slide widths: the settings as read, and the track', () {
      final rows = (tables['slide_widths'] as List<Object?>).cast<Map<String, Object?>>();
      expect(rows, isNotEmpty);
      for (final row in rows) {
        final s = LayoutParser.parse('inline_carousel', _carouselOf(row['carousel'])).carousel!;
        final size = row['slide_size'];
        expect(s.peek, size != 'full', reason: '$row');
        expect(s.centred, size == 'centered_peek', reason: '$row');
        expect([s.gap, s.inset, s.radius], [row['slide_gap'], row['side_inset'], row['slide_corner_radius']],
            reason: '$row');
        final place = (row['place_width'] as num).toDouble();
        final slide = LayoutEngine.slideWidth(place, s, row['slides'] as int);
        expect(slide, near(row['slide_width'] as num, 1e-9), reason: '$row');
        // The track the carousel draws: the gap kept down to the narrowest slide, the inset what is left of the
        // side, the slide in front at the start ("peek") or in the middle, one pitch from slide to slide
        final sides = s.centred ? 2 : 1;
        final gap = slide == place ? 0.0 : (s.gap < (place - slide) / sides ? s.gap : (place - slide) / sides);
        expect(gap, near(row['gap'] as num, 1e-4), reason: '$row');
        expect(slide == place ? 0.0 : (place - slide) / sides - gap, near(row['inset'] as num, 1e-4), reason: '$row');
        expect(s.centred && slide != place ? (place - slide) / 2 : 0.0, near(row['x'] as num, 1e-4), reason: '$row');
        expect(slide + gap, near(row['pitch'] as num, 1e-4), reason: '$row');
      }
    });

    test('wide places: a slide is 600 at most, and more of the next one shows', () {
      final rows = (tables['wide_slides'] as List<Object?>).cast<Map<String, Object?>>();
      expect(rows, hasLength(21));
      for (final row in rows) {
        final s = LayoutParser.parse('inline_carousel', _carouselOf(row['carousel'])).carousel!;
        final track = LayoutEngine.track((row['place_width'] as num).toDouble(), s, row['slides'] as int);
        expect(track.slide, near(row['slide_width'] as num, 1e-4), reason: '$row');
        expect(track.gap, near(row['gap'] as num, 1e-4), reason: '$row');
        expect(track.inset, near(row['inset'] as num, 1e-4), reason: '$row');
        expect(track.x, near(row['x'] as num, 1e-4), reason: '$row');
        expect(track.pitch, near(row['pitch'] as num, 1e-4), reason: '$row');
      }
      // The same track for the rows of narrower places
      for (final row in (tables['slide_widths'] as List<Object?>).cast<Map<String, Object?>>()) {
        final s = LayoutParser.parse('inline_carousel', _carouselOf(row['carousel'])).carousel!;
        final track = LayoutEngine.track((row['place_width'] as num).toDouble(), s, row['slides'] as int);
        expect([track.slide, track.gap, track.inset, track.x, track.pitch],
            [for (final key in ['slide_width', 'gap', 'inset', 'x', 'pitch']) near(row[key] as num, 1e-4)], reason: '$row');
      }
    });

    test('screens: where each format sits in a window, what fills around it, and when it scrolls', () {
      final rows = (tables['screens'] as List<Object?>).cast<Map<String, Object?>>();
      expect(rows, hasLength(49));
      for (final row in rows) {
        final story = row['format'] == 'story_part';
        final format = MessageFormat.of(story ? 'full_screen' : row['format'])!;
        final mode = DesignMode.values[DesignMode.wires.indexOf(row['mode'] as String)];
        final got = Placement.of(format, mode, (row['window_width'] as num).toDouble(), (row['window_height'] as num).toDouble(),
            (row['frame_height'] as num).toDouble(), (row['place_width_ratio'] as num?)?.toDouble());
        final surface = (row['surface'] as List<Object?>).cast<num>();
        expect([got.surfaceX, got.surfaceY, got.surfaceWidth, got.surfaceHeight], [for (final value in surface) near(value, 1e-4)],
            reason: '$row');
        expect(got.columnX, near(row['column_x'] as num, 1e-4), reason: '$row');
        expect(got.columnWidth, near(row['column_width'] as num, 1e-4), reason: '$row');
        expect(got.scale, near(row['scale'] as num, 5e-7), reason: '$row');
        expect(got.frameX, near(row['frame_x'] as num, 1e-4), reason: '$row');
        expect(got.frameWidth, near(row['frame_width'] as num, 1e-4), reason: '$row');
        expect(got.contentHeight, near(row['content_height'] as num, 1e-4), reason: '$row');
        expect(got.viewportHeight, near(row['viewport_height'] as num, 1e-4), reason: '$row');
        expect(got.scrolls, row['scrolls'], reason: '$row');
        // What fills around the frame, light and dark, from the case of that name planned at the column's width
        final item = cases.firstWhere((one) => one['name'] == row['case']);
        final message = LayoutParser.parse(item['format'] as String, item['layout']);
        for (final appearance in ['light', 'dark']) {
          final variant = {'text_setting': 1.0, 'text_cap': 1.3, 'direction': 'ltr', 'appearance': appearance};
          final plan = LayoutEngine.plan(_input(message, item, item, variant, got.columnWidth), Deadline(const Duration(seconds: 30)));
          final want = row[appearance == 'dark' ? 'fill_dark' : 'fill'] as String?;
          expect(plan.frames.first.fill, want == null ? 0 : _argb(want), reason: '$row $appearance');
          expect(plan.frames.first.heightUnits, near(row['frame_height'] as num, within), reason: '$row');
        }
      }
    });

    test('hit areas: at least 44 each way, inside the frame, never overlapping, four at most', () {
      final rows = (tables['hit_areas'] as List<Object?>).cast<Map<String, Object?>>();
      expect(rows, hasLength(22));
      for (final row in rows) {
        final frame = (row['frame'] as List<Object?>).cast<num>();
        HitArea box(Object? raw) {
          final list = raw! as List<Object?>;
          return HitArea(list[0]! as String, (list[1]! as num).toDouble(), (list[2]! as num).toDouble(),
              (list[3]! as num).toDouble(), (list[4]! as num).toDouble());
        }

        final boxes = [for (final raw in row['boxes']! as List<Object?>) box(raw)];
        final kept = Taps.resolve(boxes);
        expect([for (final one in kept) one.id], row['tappable'], reason: '${row['name']}');
        expect([
          for (final one in boxes)
            if (!kept.contains(one)) one.id,
        ], row['dropped'], reason: '${row['name']}');
        final areas = Taps.areas(kept, frame[0].toDouble(), frame[1].toDouble(), (row['scale'] as num).toDouble());
        final want = [for (final raw in row['areas']! as List<Object?>) box(raw)];
        expect(areas.length, want.length, reason: '${row['name']}');
        for (var i = 0; i < want.length; i++) {
          expect(areas[i].id, want[i].id, reason: '${row['name']}');
          expect([areas[i].x, areas[i].y, areas[i].w, areas[i].h],
              [near(want[i].x, within), near(want[i].y, within), near(want[i].w, within), near(want[i].h, within)],
              reason: '${row['name']} ${want[i].id}');
        }
      }
    });

    test('text scales', () {
      final rows = (tables['text_scales'] as List<Object?>).cast<List<Object?>>();
      expect(rows, isNotEmpty);
      for (final row in rows) {
        final mode = DesignMode.values[DesignMode.wires.indexOf(row[0] as String)];
        // A setting of null is one that isn't a number
        final setting = (row[1] as num?)?.toDouble() ?? double.nan;
        expect(RenderEnvironment.textScaleFor(mode, setting, (row[2] as num).toDouble()), near(row[3] as num, 1e-9),
            reason: '$row');
      }
    });

    test('placeholders', () {
      final table = tables['placeholders'] as Map<String, Object?>;
      final values = (table['values'] as Map<String, Object?>).cast<String, String>();
      final rows = (table['rows'] as List<Object?>).cast<List<Object?>>();
      expect(rows, isNotEmpty);
      for (final row in rows) {
        expect(TextsFeature.fill(row[0] as String, (name) => values[name]), row[1], reason: '${row[0]}');
      }
    });

    test('countdown digits and the stored date form', () {
      final rows = (tables['countdown_digits'] as List<Object?>).cast<Map<String, Object?>>();
      expect(rows, isNotEmpty);
      final now = DateTime.utc(2026, 6, 1, 12).millisecondsSinceEpoch;
      for (final row in rows) {
        if (row.containsKey('stored_form')) {
          final content = layout(box('root', [b('c', 'countdown', {'to': row['to']})]));
          expect(parseRefusal(content) == null, row['stored_form'], reason: '${row['to']}');
          continue;
        }
        final to = now + ((row['seconds_left'] as num) * 1000).round();
        final shown = LayoutEngine.countdownShown(to, row['on_end'] == 'hide', now);
        expect(shown, row['visible'], reason: '$row');
        expect(shown ? LayoutEngine.countdownText(to, now) : null, row['digits'], reason: '$row');
      }
    });

    test('limits, one on each side', () {
      final rows = (tables['limits'] as List<Object?>).cast<Map<String, Object?>>();
      expect(rows, isNotEmpty);
      const variant = {'text_setting': 1.0, 'text_cap': 1.3, 'direction': 'ltr', 'appearance': 'light'};
      for (final row in rows) {
        final message = LayoutParser.parse('dialog', row['layout']);
        final reason = refusal(
            () => LayoutEngine.plan(_input(message, row, row, variant, 360), Deadline(const Duration(seconds: 30))));
        expect(reason?.code, row['refused'], reason: '${row['name']}');
      }
    });
  });
}

/// What a case gives the engine: [item]'s texts and pictures, [context]'s clock and goals, [variant]'s text
/// setting, direction and appearance, at [width]. A carousel's place is its slide width and the inset and gap on
/// each side a neighbour shows.
RenderInput _input(ParsedMessage message, Map<String, Object?> item, Map<String, Object?> context,
    Map<String, Object?> variant, double width) {
  final texts = (item['texts'] as Map<String, Object?>? ?? const {}).cast<String, String>();
  // A picture the case gives no size for is one whose size isn't known
  final images = <String, ImageSize>{
    for (final asset in _assets(item['layout'])) asset: const ImageSize.unknown(),
    for (final entry in (item['images'] as Map<String, Object?>? ?? const {}).entries)
      entry.key: ImageSize(((entry.value as List<Object?>)[0] as num).toInt(), ((entry.value as List<Object?>)[1] as num).toInt()),
  };
  final clock = context['clock'] as String?;
  final setting = (variant['text_setting'] as num?)?.toDouble() ?? double.nan;
  final cap = (variant['text_cap'] as num).toDouble();
  return RenderInput(
    message: message,
    texts: texts,
    images: images,
    env: RenderEnvironment(
      availableWidth: width + _sides(message.carousel),
      textScaleFixed: RenderEnvironment.textScale(setting, cap),
      textScaleMatch: RenderEnvironment.matchTextScale(setting),
      rtl: variant['direction'] == 'rtl',
      dark: variant['appearance'] == 'dark',
      clockMs: clock == null ? DateTime.utc(2026).millisecondsSinceEpoch : DateTime.parse(clock).millisecondsSinceEpoch,
      goalsDone: (context['goals_done'] as List<Object?>? ?? const []).cast<String>().toSet(),
    ),
    meter: HalfEmMeter(),
  );
}

double _min(double a, double b) => a < b ? a : b;

/// `#RRGGBB` or `#RRGGBBAA` as ARGB.
int _argb(String text) {
  final value = int.parse(text.substring(1), radix: 16);
  return text.length == 7 ? 0xFF000000 | value : ((value & 0xFF) << 24) | (value >> 8);
}

/// What a carousel with [settings] keeps of its place for the neighbours: the inset and the gap on each side
/// one shows.
double _sides(CarouselSettings? settings) => settings == null || !settings.peek
    ? 0
    : (settings.centred ? 2 : 1) * (settings.inset + settings.gap);

/// A carousel of two plain slides with the settings [carousel].
Map<String, Object?> _carouselOf(Object? carousel) => {
      'schema_version': 1,
      'carousel': carousel,
      'slides': [
        for (final id in ['a', 'b'])
          {
            'id': id,
            'root': box('r$id', [b('t$id', 'text', {'text': 't'})]),
          },
      ],
    };

/// Every picture a layout names.
Iterable<String> _assets(Object? node) sync* {
  if (node is Map<String, Object?>) {
    for (final entry in node.entries) {
      if ((entry.key == 'asset_id' || entry.key == 'image') && entry.value is String) yield entry.value as String;
      yield* _assets(entry.value);
    }
  } else if (node is List<Object?>) {
    for (final value in node) {
      yield* _assets(value);
    }
  }
}
