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
  /// second time. Each line is set in its own paragraph's direction ([PlacedText.fromRight]). [figures]: with
  /// the font's fixed-width digits where it has them (a countdown, so its digits don't move as they change).
  List<TextPainter> lines(PlacedText text, int color, {bool figures = false}) => [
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
                fontFeatures: figures ? const [ui.FontFeature.tabularFigures()] : null,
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

  /// A countdown: the moment it counts down to, in milliseconds since 1970, so a screen reader can say the time
  /// left beside the label. Null for every other block.
  int? get untilMs => null;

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

/// The painters by block type. Until the painter of a type is registered (the theme does it for every type the
/// first time the add-on wakes), a block of that type draws nothing.
class BlockPainters {
  final List<BlockPainter> _byKind = List<BlockPainter>.filled(layout.BlockKind.values.length, const _NoPainter());

  void register(layout.BlockKind kind, BlockPainter painter) => _byKind[kind.index] = painter;

  BlockPainter of(layout.BlockKind kind) => _byKind[kind.index];
}

/// Draws nothing.
class _NoPainter implements BlockPainter {
  const _NoPainter();

  @override
  BlockDrawing? prepare(PlacedBlock placed, DrawContext ctx) => null;
}

/// What is asked of a style when a message is put on the screen.
extension StyleFacts on ResolvedStyle {
  /// The block has one plain background colour (a pop-up that covers the screen continues in it).
  bool get plainBackground => background != 0 && gradient == null && backgroundImage == null;
}
