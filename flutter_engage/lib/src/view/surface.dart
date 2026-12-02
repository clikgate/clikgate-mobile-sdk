import 'package:flutter/semantics.dart' show OrdinalSortKey, SemanticsSortKey;
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../layout/model.dart' show Block;
import '../runtime/pipeline.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import 'guarded.dart';
import 'painters.dart' show BlockDrawing;

/// One frame of a prepared message on the screen: every block's drawing at the box the plan gave it. Nothing
/// here measures anything: the frame is a stack of fixed boxes in design units, scaled as a whole to the width
/// it was planned for (a Custom design or an Image banner keeps its 360-unit frame on every screen).
/// The keys that tap a button that has keyboard focus.
final Set<LogicalKeyboardKey> _activates = {
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.space,
  LogicalKeyboardKey.select,
};

class MessageSurface extends StatelessWidget {
  /// The least a touch area measures each way, in logical pixels.
  static const double minTouch = 44;

  const MessageSurface(
      {super.key, required this.prepared, required this.frame, required this.onTap, this.height, this.onFocus});

  final Prepared prepared;
  final int frame;

  /// A button ([blockId]) or the whole frame (null) was tapped.
  final void Function(String? blockId) onTap;

  /// The height the frame takes on screen (a carousel gives every slide the tallest one's); null: its own.
  final double? height;

  /// Told when a screen reader's focus comes to one of the message's buttons (true) and leaves it (false): a
  /// carousel stands still meanwhile.
  final void Function(bool focused)? onFocus;

  @override
  Widget build(BuildContext context) {
    final session = prepared.session;
    return Guard.run<Widget>(GuardSite.build, session, const SizedBox.shrink(), () {
      final ready = prepared.frames[frame];
      final plan = ready.plan;
      final children = <Widget>[];
      // A button smaller than a finger needs (44 logical pixels each way) is drawn as it is and takes touches
      // in a larger area around it: under every block that is drawn, over a tap on the whole message
      final areas = <Widget>[];
      final least = plan.scale > 0 ? minTouch / plan.scale : minTouch;
      var under = 0;
      // The layout's own order, which a screen reader follows whatever the boxes' places (blocks are listed in
      // painting order, where a layered container puts its children by how high they lie)
      final order = <String, int>{};
      void walk(Block block) {
        order.putIfAbsent(block.id, () => order.length);
        block.children.forEach(walk);
      }

      if (plan.blocks.isNotEmpty) walk(plan.blocks.first.block);
      // What names a frame that can be tapped as a whole: its first heading, else its first picture's description
      String? heading;
      String? picture;
      var headingAt = order.length;
      var pictureAt = order.length;
      int? headingBlock;
      int? pictureBlock;
      for (var i = 0; i < plan.blocks.length; i++) {
        final placed = plan.blocks[i];
        final label = ready.drawings[i]?.label;
        if (label == null) continue;
        final at = order[placed.block.id] ?? i;
        if (ready.drawings[i]!.heading && at < headingAt) (heading, headingAt, headingBlock) = (label, at, i);
        if (placed.block.assetId != null && at < pictureAt) (picture, pictureAt, pictureBlock) = (label, at, i);
      }
      // The block that names a frame tapped as a whole is read once, as the frame's own name
      final namer = ready.tap == null ? null : (heading != null ? headingBlock : pictureBlock);
      for (var i = 0; i < plan.blocks.length; i++) {
        final placed = plan.blocks[i];
        final drawing = ready.drawings[i];
        final root = placed.block.id == plan.rootId;
        final action = root ? ready.tap : ready.actions[placed.block.id];
        if (drawing == null && action == null) continue;
        Widget leaf = drawing == null
            ? const SizedBox.expand()
            : CustomPaint(painter: GuardedPainter(session, drawing.paint, repaint: drawing.repaint));
        if (placed.opacity < 1) leaf = Opacity(opacity: placed.opacity < 0 ? 0 : placed.opacity, child: leaf);
        final label = drawing?.label;
        final at = order[placed.block.id] ?? i;
        final key = OrdinalSortKey(at.toDouble());
        if (action != null) {
          final blockId = root ? null : placed.block.id;
          void tapped() => Guard.call(GuardSite.touch, session, () => onTap(blockId));
          leaf = GestureDetector(behavior: HitTestBehavior.opaque, onTap: tapped, child: leaf);
          if (!root && (placed.w < least || placed.h < least)) {
            final wide = placed.w < least ? (least - placed.w) / 2 : 0.0;
            final tall = placed.h < least ? (least - placed.h) / 2 : 0.0;
            areas.add(Positioned(
              left: placed.x - wide,
              top: placed.y - tall,
              width: placed.w + 2 * wide,
              height: placed.h + 2 * tall,
              child: GestureDetector(behavior: HitTestBehavior.opaque, excludeFromSemantics: true, onTap: tapped),
            ));
          }
          // A node of its own for every block, so a screen reader reads the message part by part, in order. The
          // tap on the whole frame is offered by the frame's own node instead. A button is reached with a
          // keyboard (or a switch working as one) too, and Enter or Space taps it
          final focus = onFocus;
          leaf = root
              ? ExcludeSemantics(child: leaf)
              : Semantics(
                  container: true,
                  button: true,
                  label: label,
                  onTap: tapped,
                  onDidGainAccessibilityFocus: focus == null ? null : () => focus(true),
                  onDidLoseAccessibilityFocus: focus == null ? null : () => focus(false),
                  sortKey: key,
                  excludeSemantics: true,
                  child: Focus(
                    includeSemantics: false,
                    onKeyEvent: (_, event) {
                      if (event is! KeyDownEvent || !_activates.contains(event.logicalKey)) {
                        return KeyEventResult.ignored;
                      }
                      tapped();
                      return KeyEventResult.handled;
                    },
                    child: leaf,
                  ),
                );
        } else if (drawing?.untilMs != null) {
          // A countdown says its label and the time left, as it is when the screen reader reaches it
          leaf = _CountdownSemantics(drawing: drawing!, label: label, sortKey: key, child: leaf);
        } else if (label != null && i != namer) {
          leaf = Semantics(
            container: true,
            label: label,
            header: drawing!.heading,
            image: placed.block.assetId != null,
            sortKey: key,
            excludeSemantics: true,
            child: leaf,
          );
        } else {
          leaf = ExcludeSemantics(child: leaf);
        }
        children.add(Positioned(left: placed.x, top: placed.y, width: placed.w, height: placed.h, child: leaf));
        if (root) under = children.length;
      }
      children.insertAll(under, areas);
      Widget body = SizedBox(
        width: plan.widthUnits,
        height: plan.heightUnits,
        child: Stack(alignment: Alignment.topLeft, clipBehavior: Clip.none, children: children),
      );
      // The whole frame scaled evenly to the width it gets
      if (plan.scale != 1) {
        body = SizedBox(
          width: plan.width,
          height: plan.height,
          child: FittedBox(fit: BoxFit.fill, alignment: Alignment.topLeft, child: body),
        );
      }
      final tall = height;
      if (tall != null && tall > plan.height) {
        // A slide shorter than the tallest one sits in the middle of the carousel's height, on its own colour
        body = SizedBox(width: plan.width, height: tall, child: Center(child: body));
        if (plan.background != 0) body = ColoredBox(color: Color(plan.background), child: body);
      }
      final tap = ready.tap;
      if (tap != null) {
        // The whole message can be tapped: one node around the frame offers the tap, named by its heading or its
        // picture's description (whose own node is left out, so it is read once), and holds the blocks' own
        // nodes, read in order
        body = Semantics(
          container: true,
          explicitChildNodes: true,
          button: true,
          label: heading ?? picture,
          onTap: () => Guard.call(GuardSite.touch, session, () => onTap(null)),
          child: body,
        );
      }
      return GuardScope(session: session, child: body);
    });
  }
}

/// The node of a countdown: its label, and the time left as its value, brought up to date with each tick (not a
/// live region: nothing is announced by itself).
class _CountdownSemantics extends StatelessWidget {
  const _CountdownSemantics({required this.drawing, required this.label, required this.sortKey, required this.child});

  final BlockDrawing drawing;
  final String? label;
  final SemanticsSortKey sortKey;
  final Widget child;

  /// The time left until [untilMs] at [nowMs], in [words] (`time_left`, with `{d}`, `{h}`, `{m}` and `{s}`).
  static String timeLeft(int untilMs, int nowMs, Map<String, String> words) {
    var left = (untilMs - nowMs) ~/ 1000;
    if (left < 0) left = 0;
    return (words['time_left'] ?? '{d} days, {h} hours, {m} minutes and {s} seconds left')
        .replaceAll('{d}', '${left ~/ 86400}')
        .replaceAll('{h}', '${left % 86400 ~/ 3600}')
        .replaceAll('{m}', '${left % 3600 ~/ 60}')
        .replaceAll('{s}', '${left % 60}');
  }

  @override
  Widget build(BuildContext context) {
    final ticks = drawing.repaint;
    Widget node(BuildContext _, Widget? __) => Semantics(
          container: true,
          label: label,
          value: timeLeft(drawing.untilMs ?? 0, MsgClock.wallMs(), MessagesRuntime.instance.words),
          sortKey: sortKey,
          excludeSemantics: true,
          child: child,
        );
    return ticks == null ? node(context, null) : ListenableBuilder(listenable: ticks, builder: node);
  }
}
