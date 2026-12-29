import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:clikgate_engage/src/layout/engine.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/blocks.dart';
import 'package:clikgate_engage/src/blocks/lay.dart' show liveOf;
import 'package:clikgate_engage/src/layout/blocks.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/runtime/pipeline.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/trust/hash.dart';
import 'package:clikgate_engage/src/view/blocks/blocks.dart';
import 'package:clikgate_engage/src/view/meter.dart';
import 'package:clikgate_engage/src/view/painters.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

/// The real-font report: every case and variant of the conformance suite laid out with this add-on's own text
/// measuring (the framework's text engine, [FrameworkMeter]) in the stand-in font, Inter 4.1 Regular and Bold,
/// and drawn by the add-on's own surface. The report is written in the shared form, to be checked by the
/// reference's checker, which lays the same cases out with the same font and compares lines, line widths,
/// boxes and the views as drawn.
///
/// The fonts are test files only: they are in no part of the published package.
///
/// The report goes to the file named by the `LAYOUT_REPORT` environment variable, else to
/// `clikgate_engage_layout_report.json` in the system's temporary folder.
void main() {
  const fonts = {
    'Inter-Regular.ttf': '40d692fce188e4471e2b3cba937be967878f631ad3ebbbdcd587687c7ebe0c82',
    'Inter-Bold.ttf': '288316099b1e0a47a4716d159098005eef7c0066921f34e3200393dbdb01947f',
  };
  const family = 'Inter';
  // A phone with three pixels to a logical one
  const density = 3.0;

  test('the stand-in fonts are the published files, and the licence is with them', () {
    for (final entry in fonts.entries) {
      final bytes = File('test/layout/fonts/${entry.key}').readAsBytesSync();
      expect(Sha256.of(bytes).map((b) => b.toRadixString(16).padLeft(2, '0')).join(), entry.value, reason: entry.key);
    }
    expect(File('test/layout/fonts/LICENSE-Inter.txt').readAsStringSync(), contains('SIL Open Font License'));
    expect(File('pubspec.yaml').readAsStringSync(), isNot(contains('Inter')), reason: 'never declared');
  });

  testWidgets('every case, laid out and drawn in the stand-in font, makes the report', (tester) async {
    await tester.runAsync(() async {
      final loader = FontLoader(family);
      for (final name in fonts.keys) {
        loader.addFont(Future.value(ByteData.sublistView(File('test/layout/fonts/$name').readAsBytesSync())));
      }
      await loader.load();
    });
    // Measuring is never cut into slices here: the whole plan is made in one go
    MsgClock.micros = () => 0;
    addTearDown(MsgClock.reset);
    tester.view.devicePixelRatio = density;
    tester.view.physicalSize = const Size(600 * density, 800 * density);
    addTearDown(tester.view.reset);

    // The suite's Question and Reveal blocks are laid out in each of their states, as an app with them shows them
    MessageBlocks.installed = questionAndRevealBlocks;
    addTearDown(() => MessageBlocks.installed = null);
    final suite = fixture('layout_conformance.json') as Map<String, Object?>;
    final meter = FrameworkMeter()
      ..family = family
      ..weights = const [400, 700];
    final painters = BlockPainters();
    registerBlockPainters(painters);
    final cases = <Map<String, Object?>>[];
    var boxes = 0;
    for (final item in (suite['cases'] as List<Object?>).cast<Map<String, Object?>>()) {
      final message = LayoutParser.parse(item['format'] as String, item['layout']);
      final state = item['state'] as String?;
      if (state != null) liveOf(message).state = state;
      final texts = (item['texts'] as Map<String, Object?>).cast<String, String>();
      final width = (item['frame_width'] as num).toDouble();
      for (final variant in (item['variants'] as List<Object?>).cast<Map<String, Object?>>()) {
        final setting = (variant['text_setting'] as num).toDouble();
        final cap = (variant['text_cap'] as num).toDouble();
        final env = RenderEnvironment(
          availableWidth: width +
              (message.carousel?.peek ?? false
                  ? (message.carousel!.centred ? 2 : 1) * (message.carousel!.inset + message.carousel!.gap)
                  : 0.0),
          textScaleFixed: RenderEnvironment.textScale(setting, cap),
          textScaleMatch: RenderEnvironment.matchTextScale(setting),
          rtl: variant['direction'] == 'rtl',
          dark: variant['appearance'] == 'dark',
          clockMs: DateTime.parse(item['clock'] as String).millisecondsSinceEpoch,
          goalsDone: (item['goals_done'] as List<Object?>).cast<String>().toSet(),
        );
        final images = <String, ImageSize>{
          for (final entry in (item['images'] as Map<String, Object?>).entries)
            entry.key: ImageSize(
                ((entry.value as List<Object?>)[0] as num).toInt(), ((entry.value as List<Object?>)[1] as num).toInt()),
        };
        _unknownPictures(item['layout'], images);
        meter.beginSlice();
        final plan = LayoutEngine.plan(
          RenderInput(message: message, texts: texts, images: images, env: env, meter: meter),
          Deadline(const Duration(seconds: 30)),
        );
        final frames = <Map<String, Object?>>[];
        for (final frame in plan.frames) {
          final drawn = await _drawn(tester, plan, frame, texts, painters, family, density);
          frames.add({
            'slide_id': frame.slideId,
            'boxes': [
              for (final placed in frame.blocks) _box(placed, drawn[placed.block.id]!),
            ],
          });
          boxes += frame.blocks.length;
        }
        cases.add({
          'name': item['name'],
          if (state != null) 'state': state,
          'frame_width': width,
          'text_setting': setting,
          'text_cap': cap,
          'direction': variant['direction'],
          'appearance': variant['appearance'],
          'frames': frames,
        });
      }
    }
    // The 163 cases of a Question or a Reveal in one of its states among them
    expect(cases.length, 577);
    expect(boxes, 4783);
    final report = {'platform': 'flutter', 'font': 'stand_in', 'density': density, 'cases': cases};
    final path = Platform.environment['LAYOUT_REPORT'] ??
        '${Directory.systemTemp.path}${Platform.pathSeparator}clikgate_engage_layout_report.json';
    File(path).writeAsStringSync(jsonEncode(report));
    // ignore: avoid_print
    print('layout report: $path (${cases.length} cases, $boxes boxes)');
  });
}

/// A picture the case gives no size for is one whose size isn't known.
void _unknownPictures(Object? node, Map<String, ImageSize> images) {
  if (node is Map<String, Object?>) {
    for (final entry in node.entries) {
      if ((entry.key == 'asset_id' || entry.key == 'image') && entry.value is String) {
        images.putIfAbsent(entry.value as String, () => const ImageSize.unknown());
      }
      _unknownPictures(entry.value, images);
    }
  } else if (node is List<Object?>) {
    for (final value in node) {
      _unknownPictures(value, images);
    }
  }
}

/// One box of the report: the engine's own box and text facts, in frame units, and the view as drawn.
Map<String, Object?> _box(PlacedBlock placed, Rect drawn) {
  final kind = placed.block.kind;
  final text = placed.text;
  final caption = placed.caption;
  return {
    'id': placed.block.id,
    'x': placed.x,
    'y': placed.y,
    'w': placed.w,
    'h': placed.h,
    if ((kind.isText || kind.isLabel) && text != null) ...{
      'lines': text.lines,
      'line_widths': text.widths,
      'shrink': text.shrink,
    },
    if (text != null) 'font_size': text.fontSize,
    if (caption != null) ...{
      'caption_lines': caption.lines,
      'caption_widths': caption.widths,
    },
    'drawn': {'x': drawn.left, 'y': drawn.top, 'w': drawn.width, 'h': drawn.height},
  };
}

/// Where the add-on's own surface draws each block of [frame], in device pixels from the frame's top-left: the
/// frame is put on the screen as the add-on puts it, and each block's view is read back. A block that draws
/// nothing (a container without a fill, a spacer) has no view of its own; it is given the place the surface
/// keeps for it, its box at the frame's scale.
Future<Map<String, Rect>> _drawn(WidgetTester tester, MessagePlan plan, FramePlan frame, Map<String, String> texts,
    BlockPainters painters, String family, double density) async {
  final session = MessageSession(const MessageRef('iam_report', 1));
  final ctx = DrawContext(session, frame, plan.env, texts, const <String, ui.Image>{}, family);
  final drawings = <BlockDrawing?>[
    for (final placed in frame.blocks) painters.of(placed.block.kind).prepare(placed, ctx)
  ];
  final prepared = Prepared(
    session,
    RenderRequest(
        ref: session.ref,
        message: LayoutParser.parse('inline_card', _plain),
        texts: texts,
        policy: const ActionPolicy()),
    Surroundings(plan.slideWidth, density, 1, plan.env.dark),
    plan,
    [
      for (final one in plan.frames)
        PreparedFrame(one, const {}, null, one == frame ? drawings : List.filled(one.blocks.length, null))
    ],
    true,
  );
  await tester.pumpWidget(Directionality(
    textDirection: TextDirection.ltr,
    child: Align(
      alignment: Alignment.topLeft,
      child: OverflowBox(
        alignment: Alignment.topLeft,
        minWidth: 0,
        maxWidth: double.infinity,
        minHeight: 0,
        maxHeight: double.infinity,
        // (A state of a block is planned as a frame of its own number, which is not its place in the list)
        child: MessageSurface(prepared: prepared, frame: plan.frames.indexOf(frame), onTap: (_) {}),
      ),
    ),
  ));
  final origin = tester.getTopLeft(find.byType(MessageSurface));
  final views = find.descendant(of: find.byType(MessageSurface), matching: find.byType(Positioned)).evaluate().toList();
  final out = <String, Rect>{};
  var view = 0;
  for (var i = 0; i < frame.blocks.length; i++) {
    final placed = frame.blocks[i];
    final Rect logical;
    if (drawings[i] != null) {
      final box = views[view++].renderObject! as RenderBox;
      // The view's own rectangle carried through every transform above it (the frame's scaling)
      logical = MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size).shift(-origin);
    } else {
      logical = Rect.fromLTWH(placed.x, placed.y, placed.w, placed.h).scale(frame.scale);
    }
    out[placed.block.id] =
        Rect.fromLTWH(logical.left * density, logical.top * density, logical.width * density, logical.height * density);
  }
  expect(view, views.length, reason: 'every view read back');
  for (final drawing in drawings) {
    drawing?.dispose();
  }
  return out;
}

extension on Rect {
  Rect scale(double by) => Rect.fromLTWH(left * by, top * by, width * by, height * by);
}

/// A message to stand for the request's own: the surface reads only the prepared frames.
const Map<String, Object?> _plain = {
  'schema_version': 1,
  'design_mode': 'custom',
  'root': {
    'id': 'root',
    'type': 'container',
    'children': [
      {'id': 't', 'type': 'text', 'text': 't'},
    ],
  },
};
