import 'package:flutter/widgets.dart';

import '../runtime/pipeline.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import 'guarded.dart';

/// One frame of a prepared message on the screen: every block's drawing at the box the plan gave it. Nothing
/// here measures anything: the frame is a stack of fixed boxes in design units, scaled as a whole to the width
/// it was planned for (a Custom design or an Image banner keeps its 360-unit frame on every screen).
class MessageSurface extends StatelessWidget {
  const MessageSurface({super.key, required this.prepared, required this.frame, required this.onTap, this.height});

  final Prepared prepared;
  final int frame;

  /// A button ([blockId]) or the whole frame (null) was tapped.
  final void Function(String? blockId) onTap;

  /// The height the frame takes on screen (a carousel gives every slide the tallest one's); null: its own.
  final double? height;

  @override
  Widget build(BuildContext context) {
    final session = prepared.session;
    return Guard.run<Widget>(GuardSite.build, session, const SizedBox.shrink(), () {
      final ready = prepared.frames[frame];
      final plan = ready.plan;
      final children = <Widget>[];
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
        if (action != null) {
          final blockId = root ? null : placed.block.id;
          void tapped() => Guard.call(GuardSite.touch, session, () => onTap(blockId));
          leaf = GestureDetector(behavior: HitTestBehavior.opaque, onTap: tapped, child: leaf);
          // A node of its own for every block, so a screen reader reads the message part by part, in order
          leaf = Semantics(container: true, button: true, label: label, onTap: tapped, excludeSemantics: true, child: leaf);
        } else if (label != null) {
          leaf = Semantics(
            container: true,
            label: label,
            header: drawing!.heading,
            image: placed.block.assetId != null,
            excludeSemantics: true,
            child: leaf,
          );
        } else {
          leaf = ExcludeSemantics(child: leaf);
        }
        children.add(Positioned(left: placed.x, top: placed.y, width: placed.w, height: placed.h, child: leaf));
      }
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
      return GuardScope(session: session, child: body);
    });
  }
}
