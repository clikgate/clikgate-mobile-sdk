import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../../layout/model.dart' as layout;
import '../../layout/plan.dart';
import '../painters.dart';

/*
 * The box every kind of block is drawn in, as CSS draws a box: the shadow outside it, then its fill (a colour,
 * a gradient or a picture), then what the kind draws inside, then the border over all of it. Everything is in
 * the frame's design units: the frame is scaled to the screen as a whole. Only plain canvas calls are used.
 */

/// Text, a countdown's digits or a bar when the design gives no colour.
const int inkColor = 0xFF1A1A1A;

/// The empty part of a progress bar when the design gives no colour.
const int faintColor = 0xFFE0E0E0;

/// A number that can be drawn with: NaN and the infinities count as zero.
double finite(double value) => value.isFinite ? value : 0;

/// The drawing of one block: its box, and whatever [content] draws in it.
class BoxDrawing extends BlockDrawing {
  BoxDrawing(this.placed, DrawContext ctx) : _fill = ctx.image(placed, fill: true) {
    final block = placed.block;
    final id = block.kind == layout.BlockKind.image ? block.altId : block.textId ?? block.labelId;
    final words = id == null ? null : ctx.texts[id];
    if (words != null && words.isNotEmpty) _label = words;
  }

  final PlacedBlock placed;
  final ui.Image? _fill;
  ui.Shader? _shader;
  Size _shaderSize = Size.zero;
  String? _label;

  /// The box has something to draw: a shadow, a fill or a border.
  bool get boxed {
    final s = placed.style;
    return s.shadowColor != 0 || s.background != 0 || s.gradient != null || _fill != null || bordered;
  }

  bool get bordered => placed.style.borderWidth > 0 && placed.style.borderColor != 0;

  /// The colour of text, an icon, digits or a bar.
  int get ink => placed.style.color != 0 ? placed.style.color : inkColor;

  @override
  String? get label => _label;

  @override
  bool get heading => placed.block.kind == layout.BlockKind.heading;

  @override
  void paint(Canvas canvas, Size size) {
    if (!(size.width > 0 && size.height > 0 && size.isFinite)) return;
    final shape = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radiusIn(size)));
    _shadow(canvas, size, shape);
    _paintFill(canvas, size, shape);
    content(canvas, size, shape);
    if (bordered) {
      // Over the content, inside the box: a border never moves anything
      final width = math.min(placed.style.borderWidth, size.shortestSide / 2);
      canvas.drawRRect(
        shape.deflate(width / 2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..color = Color(placed.style.borderColor),
      );
    }
  }

  /// What the kind draws inside its box, over the fill and under the border. [shape] is the box with its corners.
  void content(Canvas canvas, Size size, RRect shape) {}

  /// The corner radius in a box of [size]: half the height for a pill, never more than half a side.
  double radiusIn(Size size) {
    final s = placed.style;
    if (s.pill) return size.height / 2;
    final radius = finite(s.cornerRadius);
    return radius <= 0 ? 0 : math.min(radius, size.shortestSide / 2);
  }

  /// The shadow, outside the box only (a box without a fill shows what is under it), its shape grown by the
  /// spread on every side and its corners with it, then blurred: a CSS blur is twice the standard deviation.
  void _shadow(Canvas canvas, Size size, RRect shape) {
    final s = placed.style;
    if (s.shadowColor == 0) return;
    final spread = finite(s.shadowSpread);
    final blur = math.max(0.0, finite(s.shadowBlur));
    final grown = Rect.fromLTRB(-spread, -spread, size.width + spread, size.height + spread)
        .shift(Offset(finite(s.shadowX), finite(s.shadowY)));
    if (grown.width <= 0 || grown.height <= 0) return;
    final ghost = RRect.fromRectAndRadius(grown, Radius.circular(math.max(0.0, shape.tlRadiusX + spread)));
    final paint = Paint()..color = Color(s.shadowColor);
    if (blur > 0) paint.maskFilter = MaskFilter.blur(BlurStyle.normal, blur / 2);
    final reach = (Offset.zero & size).expandToInclude(grown).inflate(blur * 2 + 1);
    canvas.save();
    canvas.clipPath(Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(reach)
      ..addRRect(shape));
    canvas.drawRRect(ghost, paint);
    canvas.restore();
  }

  void _paintFill(Canvas canvas, Size size, RRect shape) {
    final s = placed.style;
    final gradient = s.gradient;
    final picture = _fill;
    if (gradient != null && gradient.stops.length >= 2) {
      var shader = _shader;
      if (shader == null || _shaderSize != size) {
        shader?.dispose();
        shader = _shader = gradientIn(gradient, size);
        _shaderSize = size;
      }
      canvas.drawRRect(shape, Paint()..shader = shader);
    } else if (picture != null) {
      drawPicture(canvas, picture, shape, true);
    } else if (s.background != 0) {
      canvas.drawRRect(shape, Paint()..color = Color(s.background));
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    _shader = null;
  }
}

/// A linear gradient as CSS draws it across a box of [size]: the angle in degrees (0 upwards, 90 to the right),
/// its line through the middle and as long as the box needs for the corners to get the end colours.
ui.Gradient gradientIn(layout.Gradient gradient, Size size) {
  final angle = gradient.angle * math.pi / 180;
  final dx = math.sin(angle);
  final dy = -math.cos(angle);
  final half = ((size.width * dx).abs() + (size.height * dy).abs()) / 2;
  final middle = size.center(Offset.zero);
  final reach = Offset(dx * half, dy * half);
  return ui.Gradient.linear(
    middle - reach,
    middle + reach,
    [for (final stop in gradient.stops) Color(stop.argb)],
    [for (final stop in gradient.stops) stop.at],
  );
}

/// [image] in [shape], filling it and cropped ([cover]) or whole inside it, in the middle, within its corners.
void drawPicture(Canvas canvas, ui.Image image, RRect shape, bool cover) {
  final w = image.width.toDouble();
  final h = image.height.toDouble();
  final box = shape.outerRect;
  if (w <= 0 || h <= 0 || box.isEmpty) return;
  final across = box.width / w;
  final down = box.height / h;
  final scale = cover ? math.max(across, down) : math.min(across, down);
  canvas.save();
  canvas.clipRRect(shape);
  canvas.drawImageRect(
    image,
    Offset.zero & Size(w, h),
    Rect.fromCenter(center: box.center, width: w * scale, height: h * scale),
    Paint()
      ..filterQuality = FilterQuality.medium
      ..isAntiAlias = true,
  );
  canvas.restore();
}

/// Paints [lines] one under the other from [top], each [lineHeight] tall with its letters in the middle of that
/// height, between [left] and [right] on the side [align] says (already swapped for right-to-left). Returns
/// where the last line ends.
double drawLines(Canvas canvas, List<TextPainter> lines, double lineHeight, double top, double left, double right,
    layout.Align align) {
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final room = right - left - line.width;
    final x = switch (align) {
      layout.Align.start => left,
      layout.Align.center => left + room / 2,
      layout.Align.end => left + room,
    };
    line.paint(canvas, Offset(x, top + i * lineHeight + (lineHeight - line.height) / 2));
  }
  return top + lines.length * lineHeight;
}

void disposeLines(List<TextPainter> lines) {
  for (final line in lines) {
    line.dispose();
  }
}

/// Containers and dividers: the box alone. A divider's colour is its fill.
class BoxOnlyPainter implements BlockPainter {
  const BoxOnlyPainter();

  @override
  BlockDrawing? prepare(PlacedBlock placed, DrawContext ctx) {
    final drawing = BoxDrawing(placed, ctx);
    return drawing.boxed ? drawing : null;
  }
}

/// Spacers draw nothing.
class NothingPainter implements BlockPainter {
  const NothingPainter();

  @override
  BlockDrawing? prepare(PlacedBlock placed, DrawContext ctx) => null;
}
