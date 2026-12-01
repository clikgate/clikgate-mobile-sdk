import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../layout/model.dart' as layout;
import '../layout/plan.dart';
import '../layout/styles.dart';
import '../safety/guard.dart';

/// What the drawing of one block may use. Everything in it is finished: nothing is measured, fetched or decoded
/// while a block is drawn.
class DrawContext {
  const DrawContext(this.session, this.frame, this.env, this.texts, this._images, this.fontFamily);

  final MessageSession session;
  final FramePlan frame;
  final RenderEnvironment env;

  /// Text id to words, in the language shown, placeholders filled in.
  final Map<String, String> texts;
  final Map<String, ui.Image> _images;

  /// The app's own font; null for the framework's default.
  final String? fontFamily;

  /// The decoded picture of an image block ([fill] false) or of a block's image fill; null when the block has
  /// none.
  ui.Image? image(PlacedBlock placed, {bool fill = false}) =>
      _images['${frame.index}/${placed.block.id}${fill ? ImageNeed.fillSuffix : ''}'];

  ui.TextDirection get direction => env.rtl ? ui.TextDirection.rtl : ui.TextDirection.ltr;

  /// The lines of a placed text, each laid out and ready to paint, in order. Sizes are in the frame's design
  /// units: the frame as a whole is scaled to the screen, so text is never scaled by the phone's setting a
  /// second time. Each line is set in its own paragraph's direction ([PlacedText.fromRight]).
  List<TextPainter> lines(PlacedText text, int color) => [
        for (var i = 0; i < text.lines.length; i++)
          TextPainter(
            text: TextSpan(
              text: text.lines[i],
              style: TextStyle(
                color: Color(color),
                fontFamily: fontFamily,
                fontSize: text.fontSize,
                fontWeight: FontWeight.values[(text.fontWeight ~/ 100 - 1).clamp(0, 8)],
                letterSpacing: text.letterSpacing,
              ),
            ),
            textDirection: switch (text.fromRight) {
              final sides? when i < sides.length => sides[i] ? ui.TextDirection.rtl : ui.TextDirection.ltr,
              _ => direction,
            },
            textScaler: TextScaler.noScaling,
            maxLines: 1,
          )..layout(),
      ];
}

/// The drawing of one placed block, made once while the message is got ready. It only draws: the layout engine
/// has already decided where the block is and how large.
abstract class BlockDrawing {
  /// Draws the block into its own box; [size] is the box in the frame's design units. Called inside the guard.
  void paint(Canvas canvas, Size size);

  /// When this tells its listeners, the block is painted again (a countdown's tick). Null: it never changes.
  Listenable? get repaint => null;

  /// What a screen reader says for the block; null when it passes it by.
  String? get label => null;

  /// The block is a heading for screen readers.
  bool get heading => false;

  /// Gives back what the drawing holds.
  void dispose() {}
}

/// Makes the drawing of one block type. The block types (heading, text, image, button, badge, icon, divider,
/// spacer, countdown, progress) and the container's own decoration are each drawn by one of these.
abstract class BlockPainter {
  /// Called once for each placed block while the message is got ready, on the screen's isolate, inside the
  /// guard and in slices. Returns null when the block has nothing to draw.
  BlockDrawing? prepare(PlacedBlock placed, DrawContext ctx);
}

/// The painters by block type. Everything starts with the plain one, which draws every type well enough to be
/// right (boxes, text as broken, pictures, bars); the finished look of a type replaces it type by type.
class BlockPainters {
  final List<BlockPainter> _byKind = List<BlockPainter>.filled(layout.BlockKind.values.length, const PlainPainter());

  void register(layout.BlockKind kind, BlockPainter painter) => _byKind[kind.index] = painter;

  BlockPainter of(layout.BlockKind kind) => _byKind[kind.index];
}

/// Draws any block type from its resolved style: the box (colour or gradient, image fill, corners, border,
/// shadow with spread), text line by line where the engine broke it, a picture fitted to its box, a progress
/// bar, a countdown's digits as they stood when the message was planned.
class PlainPainter implements BlockPainter {
  const PlainPainter();

  @override
  BlockDrawing? prepare(PlacedBlock placed, DrawContext ctx) {
    final kind = placed.block.kind;
    if (kind == layout.BlockKind.spacer || kind == layout.BlockKind.icon) return null;
    final drawing = PlainDrawing(placed, ctx);
    return drawing.empty ? null : drawing;
  }
}

class PlainDrawing extends BlockDrawing {
  PlainDrawing(this.placed, this.ctx) {
    final style = placed.style;
    final block = placed.block;
    box = boxOf(placed);
    if (box != null) boxPainter = box!.createBoxPainter();
    fill = ctx.image(placed, fill: true);
    picture = ctx.image(placed);
    final text = placed.text;
    if (text != null) lines = ctx.lines(text, style.color);
    final caption = placed.caption;
    if (caption != null) captionLines = ctx.lines(caption, style.color);
    final id = block.kind == layout.BlockKind.image ? block.altId : block.textId ?? block.labelId;
    final words = id == null ? null : ctx.texts[id];
    if (words != null && words.isNotEmpty) _label = words;
  }

  final PlacedBlock placed;
  final DrawContext ctx;
  BoxDecoration? box;
  BoxPainter? boxPainter;
  ui.Image? fill;
  ui.Image? picture;
  List<TextPainter> lines = const [];
  List<TextPainter> captionLines = const [];
  String? _label;

  /// The block draws nothing at all (a container without a decoration, a text without words).
  bool get empty {
    final kind = placed.block.kind;
    return box == null &&
        fill == null &&
        picture == null &&
        lines.isEmpty &&
        captionLines.isEmpty &&
        kind != layout.BlockKind.progress &&
        kind != layout.BlockKind.divider;
  }

  @override
  String? get label => _label;

  @override
  bool get heading => placed.block.kind == layout.BlockKind.heading;

  /// A block's box as the framework draws it: colour or gradient, corners, border and shadow. Null when the
  /// block has none of them.
  static BoxDecoration? boxOf(PlacedBlock placed) {
    final style = placed.style;
    final gradient = style.gradient;
    final bordered = style.borderWidth > 0 && style.borderColor != 0;
    if (style.background == 0 && gradient == null && !bordered && style.shadowColor == 0) return null;
    return BoxDecoration(
      color: style.background == 0 || gradient != null ? null : Color(style.background),
      gradient: gradient == null ? null : gradientOf(gradient, placed.w, placed.h),
      borderRadius: BorderRadius.circular(placed.radius),
      border: bordered ? Border.all(color: Color(style.borderColor), width: style.borderWidth) : null,
      boxShadow: style.shadowColor == 0
          ? null
          : [
              BoxShadow(
                color: Color(style.shadowColor),
                offset: Offset(style.shadowX, style.shadowY),
                blurRadius: style.shadowBlur,
                spreadRadius: style.shadowSpread,
              ),
            ],
    );
  }

  /// A gradient as every renderer draws it: the angle as in CSS (180 runs from the top to the bottom), its line
  /// as long as the box needs for the corners to get the end colours.
  static LinearGradient gradientOf(layout.Gradient gradient, double w, double h) {
    final angle = gradient.angle * math.pi / 180;
    final dx = math.sin(angle);
    final dy = -math.cos(angle);
    final length = (w * dx).abs() + (h * dy).abs();
    final x = w > 0 ? dx * length / w : 0.0;
    final y = h > 0 ? dy * length / h : 0.0;
    return LinearGradient(
      begin: Alignment(-x, -y),
      end: Alignment(x, y),
      colors: [for (final stop in gradient.stops) Color(stop.argb)],
      stops: [for (final stop in gradient.stops) stop.at],
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final style = placed.style;
    final kind = placed.block.kind;
    final bounds = Offset.zero & size;
    final shape = RRect.fromRectAndRadius(bounds, Radius.circular(placed.radius));
    boxPainter?.paint(canvas, Offset.zero, ImageConfiguration(size: size));
    final image = fill ?? picture;
    if (image != null) {
      canvas.save();
      canvas.clipRRect(shape);
      paintImage(
        canvas: canvas,
        rect: bounds,
        image: image,
        fit: fill != null || placed.block.cover ? BoxFit.cover : BoxFit.contain,
        filterQuality: FilterQuality.medium,
      );
      canvas.restore();
    }
    if (kind == layout.BlockKind.divider && box == null) {
      canvas.drawRect(bounds, Paint()..color = Color(style.color));
    }
    var top = 0.0;
    final caption = placed.caption;
    if (caption != null) {
      _lines(canvas, captionLines, caption.lineHeight, 0, 0, size.width, layout.Align.start);
      top = placed.gaugeTop;
    }
    final text = placed.text;
    if (kind == layout.BlockKind.progress) {
      const bar = PlacedBlock.progressBar;
      final track = RRect.fromRectAndRadius(Rect.fromLTWH(0, top, size.width, bar), const Radius.circular(bar / 2));
      canvas.drawRRect(track, Paint()..color = Color(style.track));
      if (placed.total > 0 && placed.done > 0) {
        final part = math.max(bar, size.width * placed.done / placed.total);
        final left = ctx.env.rtl ? size.width - part : 0.0;
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(left, top, part, bar), const Radius.circular(bar / 2)),
          Paint()..color = Color(style.color),
        );
      }
    } else if (text != null) {
      final gauge = kind == layout.BlockKind.countdown;
      _lines(canvas, lines, text.lineHeight, gauge ? top : placed.textTop, gauge ? 0 : style.padLeft,
          gauge ? size.width : size.width - style.padRight, placed.lineAlign);
    }
  }

  /// Paints [lines] one under the other from [top], each in the middle of its line's height, between [left]
  /// and [right] on the side [align] says.
  void _lines(Canvas canvas, List<TextPainter> lines, double lineHeight, double top, double left, double right,
      layout.Align align) {
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final room = right - left - line.width;
      final x = align == layout.Align.start ? left : (align == layout.Align.center ? left + room / 2 : left + room);
      line.paint(canvas, Offset(x, top + i * lineHeight + (lineHeight - line.height) / 2));
    }
  }

  @override
  void dispose() {
    boxPainter?.dispose();
    for (final line in lines) {
      line.dispose();
    }
    for (final line in captionLines) {
      line.dispose();
    }
  }
}

/// What [PlainDrawing] needs to know of a style and nothing else does.
extension StyleFacts on ResolvedStyle {
  /// The block has one plain background colour (a pop-up that covers the screen continues in it).
  bool get plainBackground => background != 0 && gradient == null && backgroundImage == null;
}
