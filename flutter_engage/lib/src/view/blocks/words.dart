import 'package:flutter/painting.dart';

import '../../layout/plan.dart';
import '../painters.dart';
import 'box.dart';

/// Headings, text, badges and buttons: the box, and the lines exactly where the layout engine broke them. A
/// badge's or a button's lines sit in the middle of its height; a primary button's fill, a secondary button's
/// border and a badge's pill all come from the resolved style.
class WordsPainter implements BlockPainter {
  const WordsPainter();

  @override
  BlockDrawing? prepare(PlacedBlock placed, DrawContext ctx) {
    final drawing = _Words(placed, ctx);
    return drawing.boxed || drawing.lines.isNotEmpty || drawing.label != null ? drawing : null;
  }
}

class _Words extends BoxDrawing {
  _Words(PlacedBlock placed, DrawContext ctx) : super(placed, ctx) {
    final text = placed.text;
    if (text != null) lines = ctx.lines(text, ink);
  }

  List<TextPainter> lines = const [];

  @override
  void content(Canvas canvas, Size size, RRect shape) {
    final text = placed.text;
    if (text == null) return;
    final s = placed.style;
    drawLines(canvas, lines, text.lineHeight, placed.textTop, s.padLeft, size.width - s.padRight, placed.lineAlign);
  }

  @override
  void dispose() {
    super.dispose();
    disposeLines(lines);
    lines = const [];
  }
}
