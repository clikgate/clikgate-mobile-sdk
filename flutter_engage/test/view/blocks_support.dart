import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:clikgate_engage/src/layout/engine.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/layout/styles.dart';
import 'package:clikgate_engage/src/layout/text.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/view/blocks/blocks.dart';
import 'package:clikgate_engage/src/view/painters.dart';
import 'package:flutter/painting.dart';

/// Measures every character as one em, as the test font draws it: lines break the same on every machine, and
/// where they are drawn.
class EvenMeter implements TextMeter {
  @override
  List<int> get weights => const [];

  @override
  double advance(String text, int weight) => text.runes.length.toDouble();
}

const String pictureId = 'ias_01JFIXTURESQUARE0000000000';
const String fillId = 'ias_01JFIXTUREFILL000000000000';

/// A picture of one colour.
ui.Image solidImage(int argb, {int width = 40, int height = 40}) {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()), Paint()..color = Color(argb));
  final picture = recorder.endRecording();
  final image = picture.toImageSync(width, height);
  picture.dispose();
  return image;
}

/// One message, planned, with a drawing made for each block by the finished painters.
class Drawn {
  Drawn(this.plan, this.ctx, this.drawings);

  final MessagePlan plan;
  final DrawContext ctx;

  /// By block id; null where the block draws nothing.
  final Map<String, BlockDrawing?> drawings;

  FramePlan get frame => plan.frames.first;
  MessageSession get session => ctx.session;

  PlacedBlock placed(String id) => frame.blocks.firstWhere((placed) => placed.block.id == id);

  BlockDrawing? operator [](String id) => drawings[id];

  void dispose() {
    for (final drawing in drawings.values) {
      drawing?.dispose();
    }
  }
}

/// [layout] planned and made ready to draw, the way the pipeline does it.
Drawn drawn(
  Map<String, Object?> layout, {
  Map<String, String> texts = const {},
  Map<String, ui.Image> images = const {},
  bool rtl = false,
  bool dark = false,
  MessageTheme? theme,
  double width = 360,
  int clockMs = 1796083200000,
  Set<String> goalsDone = const {},
  BlockPainters? painters,
}) {
  final message = LayoutParser.parse('inline_card', layout);
  final plan = LayoutEngine.plan(
    RenderInput(
      message: message,
      texts: texts,
      images: {for (final id in images.keys) id: ImageSize(images[id]!.width, images[id]!.height)},
      env: RenderEnvironment(availableWidth: width, rtl: rtl, dark: dark, clockMs: clockMs, goalsDone: goalsDone),
      meter: EvenMeter(),
      theme: theme,
    ),
    Deadline(const Duration(seconds: 5)),
  );
  final frame = plan.frames.first;
  final pictures = <String, ui.Image>{
    for (final need in frame.images(1))
      if (images[need.assetId] != null) '${frame.index}/${need.key}': images[need.assetId]!,
  };
  final session = MessageSession(const MessageRef('iam_blocks', 1));
  final ctx = DrawContext(session, frame, plan.env, texts, pictures, null);
  final all = painters ?? BlockPainters();
  if (painters == null) registerBlockPainters(all);
  return Drawn(plan, ctx, {
    for (final placed in frame.blocks) placed.block.id: all.of(placed.block.kind).prepare(placed, ctx),
  });
}

/// What a drawing put on the canvas, pixel by pixel.
class Raster {
  Raster(this.width, this.height, this.bytes, this.margin);

  final int width;
  final int height;
  final ByteData bytes;

  /// How far the frame's corner is from the picture's: room for shadows.
  final int margin;

  /// The colour at [x], [y] of the frame (design units, one pixel each), as ARGB.
  int at(num x, num y) {
    final px = x.floor() + margin;
    final py = y.floor() + margin;
    if (px < 0 || py < 0 || px >= width || py >= height) return 0;
    final i = (py * width + px) * 4;
    return (bytes.getUint8(i + 3) << 24) | (bytes.getUint8(i) << 16) | (bytes.getUint8(i + 1) << 8) | bytes.getUint8(i + 2);
  }

  /// How many pixels of the box from [left], [top] to [right], [bottom] are [argb] (within [tolerance] in each
  /// channel).
  int count(int argb, num left, num top, num right, num bottom, {int tolerance = 8}) {
    var n = 0;
    for (var y = top.floor(); y < bottom; y++) {
      for (var x = left.floor(); x < right; x++) {
        if (near(at(x, y), argb, tolerance: tolerance)) n++;
      }
    }
    return n;
  }
}

/// Two colours are the same within [tolerance] in each channel.
bool near(int a, int b, {int tolerance = 8}) {
  for (var shift = 0; shift < 32; shift += 8) {
    if (((a >> shift & 0xFF) - (b >> shift & 0xFF)).abs() > tolerance) return false;
  }
  return true;
}

/// Paints every drawing of [d] at its box, as the surface does, and reads the pixels back.
Future<Raster> paint(Drawn d, {int margin = 30, Set<String>? only}) async {
  final frame = d.frame;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.translate(margin.toDouble(), margin.toDouble());
  for (final placed in frame.blocks) {
    final drawing = d.drawings[placed.block.id];
    if (drawing == null || (only != null && !only.contains(placed.block.id))) continue;
    canvas.save();
    canvas.translate(placed.x, placed.y);
    drawing.paint(canvas, Size(placed.w, placed.h));
    canvas.restore();
  }
  final width = frame.widthUnits.ceil() + 2 * margin;
  final height = frame.heightUnits.ceil() + 2 * margin;
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  final bytes = await image.toByteData();
  image.dispose();
  return Raster(width, height, bytes!, margin);
}

/// A card in exact design holding [children], on a white background with 16 of padding.
Map<String, Object?> custom(List<Map<String, Object?>> children, {Map<String, Object?>? style, Map<String, Object?>? more}) => {
      'schema_version': 1,
      'design_mode': 'custom',
      'root': {
        'id': 'root',
        'type': 'container',
        'style': style ?? {'background': '#FFFFFF', 'padding': 16, 'spacing': 8},
        'children': children,
      },
      ...?more,
    };

/// A card in "Match my app" holding [children].
Map<String, Object?> matching(List<Map<String, Object?>> children) => {
      'schema_version': 1,
      'design_mode': 'match_app',
      'root': {'id': 'root', 'type': 'container', 'children': children},
    };

/// One block of every kind (but the container, which holds them), with what each may have.
List<Map<String, Object?>> everyKind({bool exact = true}) => [
      {'id': 'title', 'type': 'heading', 'text': 't_title'},
      {'id': 'body', 'type': 'text', 'text': 't_body'},
      {'id': 'pic', 'type': 'image', 'asset_id': pictureId, 'alt': 't_alt', if (exact) 'style': {'width': 80, 'height': 40}},
      {'id': 'badge', 'type': 'badge', 'text': 't_badge'},
      {'id': 'icon', 'type': 'icon', 'name': 'star'},
      {'id': 'line', 'type': 'divider'},
      {'id': 'gap', 'type': 'spacer'},
      {'id': 'count', 'type': 'countdown', 'to': '2026-12-31T00:00:00Z', 'label': 't_count'},
      {'id': 'bar', 'type': 'progress', 'goal_keys': ['g1', 'g2'], 'label': 't_bar'},
      {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
      {'id': 'more', 'type': 'button', 'text': 't_more', 'variant': 'secondary', 'action': {'type': 'close'}},
    ];

const Map<String, String> everyText = {
  't_title': 'Welcome',
  't_body': 'A line of text that is long enough to break into two lines in a card.',
  't_alt': 'A red square',
  't_badge': 'NEW',
  't_count': 'Ends in',
  't_bar': 'Steps done',
  't_go': 'Got it',
  't_more': 'Later',
};
