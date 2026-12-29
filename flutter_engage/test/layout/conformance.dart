import 'dart:io';

import 'package:clikgate_engage/blocks.dart';
import 'package:clikgate_engage/src/blocks/addon.dart';
import 'package:clikgate_engage/src/blocks/lay.dart' show liveOf;
import 'package:clikgate_engage/src/blocks/pieces.dart';
import 'package:clikgate_engage/src/features/texts.dart';
import 'package:clikgate_engage/src/layout/blocks.dart';
import 'package:clikgate_engage/src/layout/engine.dart';
import 'package:clikgate_engage/src/layout/model.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/layout/screens.dart';
import 'package:clikgate_engage/src/layout/taps.dart';
import 'package:clikgate_engage/src/layout/styles.dart';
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
///
/// Clikgate Engage by itself draws none of the suite's optional blocks (a Question, a Reveal): it passes by
/// refusing every layout that holds one, with `block_not_drawn`. With [blocks] the same suite runs with the blocks
/// add-on in use, and every case of every state of a block is laid out as the reference lays it out.
void conformance({required bool blocks}) {
  const fileHash = '50ad49075921113c9b58c7a50ecaaa50417d5bc1fb28654847eb50e64f023dcb';
  setUp(() => MessageBlocks.installed = blocks ? questionAndRevealBlocks : null);
  tearDown(() => MessageBlocks.installed = null);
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
    expect(suite['engine'], '1.6.0');
    expect(suite['measure'], 'half_em');
    expect(cases.length, 104);
    expect(cases.fold<int>(0, (sum, item) => sum + (item['variants'] as List<Object?>).length), 577);
    expect(rotations.length, 2);
    expect(refused.length, 87);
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
  var notDrawn = 0;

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
      expect(_type(got), box[1], reason: where);
      expect(got.x, near(box[2] as num, within), reason: '$where x');
      expect(got.y, near(box[3] as num, within), reason: '$where y');
      expect(got.w, near(box[4] as num, within), reason: '$where w');
      expect(got.h, near(box[5] as num, within), reason: '$where h');
      expect(got.z, box[6], reason: '$where z');
      expect(got.opacity, near(box[7] as num, tolerance['opacity']!.toDouble()), reason: '$where opacity');
      final kind = got.block.kind;
      // (A part an add-on draws itself, a Question's answer field, has no lines of the engine's)
      expect(got.text == null || kind == BlockKind.countdown ? null : got.text!.lines, box[8], reason: '$where lines');
      if (box[9] != null) {
        expect(got.text!.fontSize, near(box[9] as num, within), reason: '$where font size');
      } else {
        expect(got.text, isNull, reason: '$where has no font size');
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
    expect(frame.dimmed, (want['dimmed'] as List<Object?>?) ?? const <Object?>[], reason: '$label waiting');
  }

  for (final item in cases) {
    final name = item['name'] as String;
    final width = (item['frame_width'] as num).toDouble();
    final state = item['state'] as String?;
    test('every frame and box of "$name" at $width is the reference\'s', () {
      if (state != null && !blocks) {
        // A design with a block that isn't drawn here is refused whole, in every state of it
        notDrawn += (item['variants'] as List<Object?>).length;
        expect(refusal(() => LayoutParser.parse(item['format'] as String, item['layout'])), SkipReason.blockNotDrawn);
        return;
      }
      final message = LayoutParser.parse(item['format'] as String, item['layout']);
      if (state != null) liveOf(message).state = state;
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

  test('all the boxes and hit areas were compared', () {
    // 76 layouts at their widths in 414 cases, and 2 rotation cases: 3,384 boxes and 541 hit areas; and 28 more of
    // a Question or a Reveal in one of its states, in 163 cases, which are refused unless drawn
    expect(compared, blocks ? 4831 : 3384);
    expect(areasCompared, blocks ? 1001 : 541);
    expect(notDrawn, blocks ? 0 : 163);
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
        // The optional blocks the renderer of the case draws (not given: what is drawn here)
        final drawn = (item['blocks'] as List<Object?>?)?.cast<String>();
        if (blocks && drawn != null) MessageBlocks.installed = drawn.isEmpty ? null : _Partly(drawn.join(','));
        final parsed = refusal(() => LayoutParser.parse(item['format'] as String, item['layout']));
        if (!blocks && _holdsBlock(item['layout']) || want == 'block_not_drawn') {
          // One that holds a block that isn't drawn here is refused for that before anything else
          expect(parsed, SkipReason.blockNotDrawn, reason: name);
          return;
        }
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
    test('a layout with a block that isn\'t drawn is refused for that first', () {
      final rows = (tables['blocks_not_drawn'] as List<Object?>).cast<Map<String, Object?>>();
      expect(rows, hasLength(4));
      var checked = 0;
      for (final row in rows) {
        final drawn = (row['blocks'] as List<Object?>? ?? const []).cast<String>();
        // A renderer that draws none of them is Engage as it is; one that draws some is the add-on's to show
        if (!blocks && drawn.isNotEmpty) continue;
        checked++;
        if (blocks) MessageBlocks.installed = drawn.isEmpty ? null : _Partly(drawn.join(','));
        final found = refusal(() => LayoutParser.parse(row['format'] as String, row['layout']));
        if (row['reason'] == 'invalid_layout') {
          expect(found, isNotNull, reason: 'drawing $drawn');
          expect(found, isNot(SkipReason.blockNotDrawn), reason: 'drawing $drawn');
        } else {
          expect(found?.code, row['reason'], reason: 'drawing $drawn');
          // And the detail names the block that isn't drawn
          expect(MessageBlocks.missing(row['layout']), row['detail'], reason: 'drawing $drawn');
        }
      }
      expect(checked, greaterThanOrEqualTo(1));
    });

    if (blocks) {
      test('in each state of a block: what answers to taps, what was left out and what waits', () {
        final rows = (tables['block_taps'] as List<Object?>).cast<Map<String, Object?>>();
        expect(rows, hasLength(4));
        final before = compared + areasCompared;
        for (final row in rows) {
          final message = LayoutParser.parse(row['format'] as String, _labelled(row['layout']));
          liveOf(message).state = row['state'] as String?;
          final frames = (row['frames'] as List<Object?>).cast<Map<String, Object?>>();
          const variant = {'text_setting': 1.0, 'text_cap': 1.3, 'direction': 'ltr', 'appearance': 'light'};
          final plan = LayoutEngine.plan(
              _input(message, row, row, variant, (frames.first['width'] as num).toDouble()), Deadline(const Duration(seconds: 30)));
          expect(plan.frames.length, frames.length, reason: '${row['name']}');
          for (var f = 0; f < frames.length; f++) {
            frameIs(plan.frames[f], frames[f], '${row['name']}');
          }
        }
        expect(compared + areasCompared - before, greaterThanOrEqualTo(30));
      });

      test('layout version 3 is read only with the blocks, and only for a layout with one of them', () {
        final reveal = Map<String, Object?>.of(cases.firstWhere((one) => one['name'] == 'reveal_card_closed')['layout']! as Map<String, Object?>);
        expect(refusal(() => LayoutParser.parse('inline_card', reveal)), isNull);
        final plain = {
          'schema_version': 3,
          'design_mode': 'custom',
          'root': box('r', [b('t', 'text', {'text': 't'})]),
        };
        expect(refusal(() => LayoutParser.parse('inline_card', plain)), SkipReason.invalidLayout);
        expect(refusal(() => LayoutParser.parse('inline_card', {...reveal, 'schema_version': 4})), SkipReason.schemaVersionUnsupported);
        MessageBlocks.installed = null;
        expect(refusal(() => LayoutParser.parse('inline_card', plain)), SkipReason.schemaVersionUnsupported);
        expect(refusal(() => LayoutParser.parse('inline_card', reveal)), SkipReason.blockNotDrawn);
      });

      test('the numbers of the blocks are the suite\'s', () {
        final t = tables['blocks'] as Map<String, Object?>;
        expect(questionAndRevealBlocks.names.split(','), t['optional_blocks']);
        final ms = t['animations_ms'] as Map<String, Object?>;
        for (final (name, kind) in [('flip', Times.flip), ('open', Times.open), ('shine', Times.shine), ('burst', Times.burst)]) {
          expect(Times.lengths[kind], ms[name], reason: name);
        }
        expect(Times.lengths[Times.fade], t['reduced_motion_fade_ms']);
        expect(Times.lengths[Times.step], t['step_fade_ms']);
        expect(Times.buttons, t['buttons_fade_in_ms']);
        expect(Times.confetti, t['confetti_max_ms']);
        expect(Times.copied, t['copied_shown_ms']);
        expect(FramePlan.dimmedOpacity, t['dimmed_opacity']);
        expect(Piece(Piece.reveal).states(), t['reveal_states']);
        final question = Piece(Piece.question)..asks = [for (var i = 1; i <= 3; i++) Ask('q$i', 2, 't', true)];
        expect(question.states(), t['question_states']);
        final sizes = t['sizes'] as Map<String, Object?>;
        expect(PlacedBlock.progressBar, sizes['progress_height']);
      });
    }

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

/// The box type of the layout rules: an add-on's part says its own.
String _type(PlacedBlock placed) {
  final extra = placed.block.extra;
  return extra is Piece ? extra.type : placed.block.kind.wire;
}

/// Any object anywhere in [node] whose type is `question` or `reveal`.
bool _holdsBlock(Object? node) {
  if (node is Map<String, Object?>) {
    return node['type'] == 'question' || node['type'] == 'reveal' || node.values.any(_holdsBlock);
  }
  return node is List<Object?> && node.any(_holdsBlock);
}

/// A `tap` is read here with the label a screen reader says; the suite's rows of taps give none.
Object? _labelled(Object? node) {
  if (node is Map<String, Object?>) {
    final out = {for (final entry in node.entries) entry.key: _labelled(entry.value)};
    final tap = out['tap'];
    if (tap is Map<String, Object?> && tap['label'] == null) out['tap'] = {...tap, 'label': 'title'};
    return out;
  }
  if (node is List<Object?>) return [for (final value in node) _labelled(value)];
  return node;
}

/// The add-on as a renderer that draws only some of the optional blocks ([names]) would be.
final class _Partly extends MessageBlocks {
  const _Partly(this.names);

  @override
  final String names;

  static const QuestionAndReveal _all = questionAndRevealBlocks;

  @override
  Block? read(Map<String, Object?> node, LayoutWalk walk, int depth, DesignMode mode, bool layered) =>
      _all.read(node, walk, depth, mode, layered);

  @override
  ParsedMessage check(ParsedMessage message, bool story) => _all.check(message, story);

  @override
  MessagePlan? plan(RenderInput input, MessagePlan Function(String? state, int at) one) => _all.plan(input, one);

  @override
  List<FramePlan> states(MessagePlan plan) => _all.states(plan);

  @override
  PlacedBlock? lay(Block block, LayoutPass pass, ResolvedStyle style, double maxW, double fixedW, double fixedH) =>
      _all.lay(block, pass, style, maxW, fixedW, fixedH);

  @override
  BlockTaps? taps(List<PlacedBlock> blocks, List<HitArea> candidates) => _all.taps(blocks, candidates);
}
