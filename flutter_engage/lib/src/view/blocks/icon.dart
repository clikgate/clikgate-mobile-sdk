import 'dart:math' as math;

import 'package:flutter/painting.dart';

import '../../layout/parser.dart';
import '../../layout/plan.dart';
import '../painters.dart';
import 'box.dart';

/// The fixed icon set, in the order of [LayoutParser.icons], as shapes on a 24 x 24 grid: the same strokes every
/// platform and the dashboard's preview draw. Shapes are separated by `;`, each a letter and then numbers: `l` a
/// line through points, `p` a closed outline, `r` a rounded box (two corners), `e` an ellipse (two corners), `d`
/// a dot (its centre). A capital letter is filled as well as outlined.
const List<String> iconShapes = [
  'l 4 12 19 12;l 13 6 19 12 13 18', // arrow_right
  'l 6 17 6 11 8 6 12 4 16 6 18 11 18 17 6 17;l 10 20 14 20', // bell
  'r 4 6 20 20;l 4 10 20 10;l 8 3 8 7', // calendar
  'l 5 12 10 17 19 7', // check
  'e 3 3 21 21;l 12 7 12 12 16 14', // clock
  'l 6 6 18 18;l 18 6 6 18', // close
  'r 4 10 20 20;r 3 7 21 10;l 12 7 12 20', // gift
  'P 12 20 4 12 4 8 7 5 10 5 12 8 14 5 17 5 20 8 20 12', // heart
  'e 3 3 21 21;l 12 11 12 17;D 12 7.5', // info
  'R 5 11 19 20;l 8 11 8 7 12 4 16 7 16 11', // lock
  'P 4 10 14 5 14 19 4 14;l 17 9 20 7', // megaphone
  'r 7 3 17 21;l 11 18 13 18', // phone
  'p 12 3 19 6 19 12 12 21 5 12 5 6', // shield
  'r 5 8 19 20;l 9 8 9 6 12 4 15 6 15 8', // shopping_bag
  'P 12 3 14.6 9 21 9.3 16 13.4 17.6 20 12 16.4 6.4 20 8 13.4 3 9.3 9.4 9', // star
  'p 3 12 12 3 21 3 21 12 12 21;D 16.5 7.5', // tag
  'r 3 7 21 17;l 14 7 14 17', // ticket
  'P 7 4 17 4 16 11 12 14 8 11;l 12 14 12 18 8 20 16 20', // trophy
  'e 8 4 16 12;l 4 21 6 16 12 14 18 16 20 21', // user
  'e 4 5 11 12;e 13 5 20 12;l 2 20 7 15 12 18 17 15 22 20', // users
  'r 3 6 21 19;R 14 10 21 15', // wallet
  'p 12 3 22 20 2 20;l 12 9 12 14;D 12 17', // warning
];

/// Icons: the named icon in the middle of its box, as large as its shorter side, in the block's colour, with
/// strokes two grid units wide and round ends. An icon says nothing to a screen reader.
class IconPainter implements BlockPainter {
  const IconPainter();

  @override
  BlockDrawing? prepare(PlacedBlock placed, DrawContext ctx) {
    final drawing = _Icon(placed, ctx);
    return drawing.boxed || drawing.width > 0 ? drawing : null;
  }
}

class _Icon extends BoxDrawing {
  _Icon(super.placed, super.ctx) {
    final index = LayoutParser.icons.indexOf(placed.block.icon ?? '');
    final w = finite(placed.w);
    final h = finite(placed.h);
    if (index < 0 || index >= iconShapes.length || w <= 0 || h <= 0) return;
    final unit = math.min(w, h) / 24;
    final left = (w - 24 * unit) / 2;
    final top = (h - 24 * unit) / 2;
    for (final shape in iconShapes[index].split(';')) {
      final words = shape.split(' ');
      final letter = words.first;
      final n = [for (final word in words.skip(1)) double.tryParse(word) ?? 0];
      Offset at(int i) => Offset(left + n[i] * unit, top + n[i + 1] * unit);
      final kind = letter.toLowerCase();
      if (kind == 'd') {
        _solid.addOval(Rect.fromCircle(center: at(0), radius: 1.3 * unit));
        continue;
      }
      final path = Path();
      if (kind == 'r') {
        path.addRRect(RRect.fromRectAndRadius(Rect.fromPoints(at(0), at(2)), Radius.circular(2 * unit)));
      } else if (kind == 'e') {
        path.addOval(Rect.fromPoints(at(0), at(2)));
      } else {
        path.moveTo(at(0).dx, at(0).dy);
        for (var i = 2; i + 1 < n.length; i += 2) {
          path.lineTo(at(i).dx, at(i).dy);
        }
        if (kind == 'p') path.close();
      }
      _stroke.addPath(path, Offset.zero);
      if (letter != kind) _solid.addPath(path, Offset.zero);
    }
    width = 2 * unit;
  }

  final Path _stroke = Path();
  final Path _solid = Path();

  /// The strokes' width; 0 when there is no icon to draw.
  double width = 0;

  @override
  String? get label => null;

  @override
  void content(Canvas canvas, Size size, RRect shape) {
    if (width <= 0) return;
    final paint = Paint()..color = Color(ink);
    canvas.drawPath(_solid, paint);
    canvas.drawPath(
      _stroke,
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }
}
