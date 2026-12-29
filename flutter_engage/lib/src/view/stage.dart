import 'package:flutter/widgets.dart';

import '../layout/plan.dart';
import '../runtime/pipeline.dart';
import 'painters.dart' show BlockDrawing;
import 'surface.dart';

/// What the blocks add-on does on screen: it draws a message with one of its blocks (each state of it a frame
/// Engage draws), and adds to the boxes of its parts. Unused while no add-on is in use.
abstract class BlockStage {
  /// The add-on, once the app has given it to `ClikgateMessages.useBlocks`.
  static BlockStage? installed;

  /// The message [shown] draws, as the add-on draws it; null for one without its blocks.
  Widget? surface(MessageSurface shown);

  /// The box [placed] of a frame of [prepared] on screen: [leaf] as Engage made it, or what the add-on puts there.
  Widget leaf(Prepared prepared, PlacedBlock placed, Widget leaf);

  /// What paints [drawing], the drawing of the box [placed] of a frame of [prepared], when the add-on paints it
  /// its own way; null for Engage's own painter.
  CustomPainter? painter(Prepared prepared, PlacedBlock placed, BlockDrawing drawing);
}
