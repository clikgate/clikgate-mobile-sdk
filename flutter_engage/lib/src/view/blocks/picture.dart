import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../../layout/plan.dart';
import '../painters.dart';
import 'box.dart';

/// Images: the picture filling its box and cropped, or whole inside it, within the box's corners. What a screen
/// reader says is the image's description.
class PicturePainter implements BlockPainter {
  const PicturePainter();

  @override
  BlockDrawing? prepare(PlacedBlock placed, DrawContext ctx) {
    final drawing = _Picture(placed, ctx);
    return drawing.boxed || drawing.picture != null || drawing.label != null ? drawing : null;
  }
}

class _Picture extends BoxDrawing {
  _Picture(super.placed, super.ctx) : picture = ctx.image(placed);

  final ui.Image? picture;

  @override
  void content(Canvas canvas, Size size, RRect shape) {
    final image = picture;
    if (image != null) drawPicture(canvas, image, shape, placed.block.cover);
  }
}
