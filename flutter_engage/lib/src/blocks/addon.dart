import 'package:flutter/widgets.dart';

import '../layout/blocks.dart';
import '../layout/engine.dart';
import '../layout/model.dart';
import '../layout/parser.dart';
import '../layout/plan.dart';
import '../layout/styles.dart';
import '../runtime/pipeline.dart';
import '../view/painters.dart' show BlockDrawing;
import '../view/stage.dart';
import '../view/surface.dart';
import 'board.dart';
import 'lay.dart';
import 'reader.dart';

/// The Question and Reveal blocks of in-app messages, as Clikgate Engage sees them. It holds nothing: what a
/// showing needs lives beside Engage's own objects, so the add-on can be handed to the isolate that reads layouts.
final class QuestionAndReveal extends MessageBlocks implements BlockStage {
  const QuestionAndReveal();

  @override
  String get names => 'question,reveal';

  @override
  Block? read(Map<String, Object?> node, LayoutWalk walk, int depth, DesignMode mode, bool layered) =>
      Reader.read(node, walk, depth, mode, layered);

  @override
  ParsedMessage check(ParsedMessage message, bool story) => Reader.check(message, story);

  @override
  MessagePlan? plan(RenderInput input, MessagePlan Function(String? state, int at) one) => planStates(input, one);

  @override
  List<FramePlan> states(MessagePlan plan) => otherStates(plan);

  @override
  PlacedBlock? lay(Block block, LayoutPass pass, ResolvedStyle style, double maxW, double fixedW, double fixedH) =>
      Lay.lay(block, pass, style, maxW, fixedW, fixedH);

  @override
  BlockTaps? taps(List<PlacedBlock> blocks, List<HitArea> candidates) => blockTaps(blocks, candidates);

  @override
  Widget? surface(MessageSurface shown) => BlockBoard.surface(shown);

  @override
  Widget leaf(Prepared prepared, PlacedBlock placed, Widget leaf) => BlockBoard.leaf(prepared, placed, leaf);

  @override
  CustomPainter? painter(Prepared prepared, PlacedBlock placed, BlockDrawing drawing) =>
      BlockBoard.boards[prepared]?.painter(placed, drawing);
}
