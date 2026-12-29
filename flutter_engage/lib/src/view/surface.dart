import 'package:flutter/rendering.dart' show RenderProxyBox;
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
import 'stage.dart';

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

/// Marks what takes a tap of its own inside a message or a story (a tap area, one of a story's controls): a
/// touch that starts on it is that control's, and is never also read as a tap or a hold on what is around it.
const Object tapMarker = _TapMarker();

class _TapMarker {
  const _TapMarker();
}

/// Marks a block whose words hold a value the app gave for this drawing: a picture of the message taken for
/// somebody else covers it.
class FromApp extends SingleChildRenderObjectWidget {
  const FromApp({super.key, super.child});

  @override
  RenderFromApp createRenderObject(BuildContext context) => RenderFromApp();
}

class RenderFromApp extends RenderProxyBox {}

class MessageSurface extends StatefulWidget {
  /// The least a touch area measures each way, in logical pixels.
  static const double minTouch = 44;

  /// How much of itself a tappable block shows while a finger is on it.
  static const double pressedOpacity = 0.6;

  const MessageSurface(
      {super.key, required this.prepared, required this.frame, required this.onTap, this.height, this.onFocus, this.onHold});

  final Prepared prepared;
  final int frame;

  /// A button or a tappable block ([blockId]) or the whole frame (null) was tapped.
  final void Function(String? blockId) onTap;

  /// The height the frame takes on screen (a carousel gives every slide the tallest one's); null: its own.
  final double? height;

  /// Told when a screen reader's focus comes to one of the message's buttons (true) and leaves it (false): a
  /// carousel stands still meanwhile.
  final void Function(bool focused)? onFocus;

  /// Told while the message waits on the person (true: a field is open, an answer is being given) and when it no
  /// longer does (false): a story's clock stands still meanwhile.
  final void Function(bool held)? onHold;

  @override
  State<MessageSurface> createState() => _SurfaceState();
}

class _SurfaceState extends State<MessageSurface> {
  /// The tappable block a finger is on; null for none.
  final CalmNotifier<String?> _pressed = CalmNotifier<String?>(null);

  @override
  void dispose() {
    _pressed.dispose();
    super.dispose();
  }

  void _press(String? id) => Guard.call(GuardSite.touch, widget.prepared.session, () => _pressed.value = id);

  @override
  Widget build(BuildContext context) {
    final prepared = widget.prepared;
    final frame = widget.frame;
    final height = widget.height;
    final session = prepared.session;
    return Guard.run<Widget>(GuardSite.build, session, const SizedBox.shrink(), () {
      // A message with an optional block is the blocks add-on's to draw
      final stage = BlockStage.installed;
      final own = stage?.surface(widget);
      if (own != null) return own;
      final ready = prepared.frames[frame];
      final plan = ready.plan;
      final children = <Widget>[];
      // The boxes that take a tap: the ones that kept theirs when the frame was laid out and whose action passed
      // its check. Each answers in its own area (at least 44 logical pixels each way where there is room, inside
      // the frame, never over another's), which is not drawn and moves nothing
      final taps = <String>{
        for (final area in plan.hitAreas)
          if (ready.actions.containsKey(area.id)) area.id,
      };
      // The layout's own order, which a screen reader follows whatever the boxes' places (blocks are listed in
      // painting order, where a layered container puts its children by how high they lie)
      final order = <String, int>{};
      void walk(Block block) {
        order.putIfAbsent(block.id, () => order.length);
        // (What an optional block holds is read as its parts are, in their order)
        if (block.extra == null) block.children.forEach(walk);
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
      final named = _words(prepared, plan.tapLabelId);
      final namer = ready.tap == null || named != null ? null : (heading != null ? headingBlock : pictureBlock);
      // The tappable box a block lies inside (a tappable card's own text and picture): it is pressed with the
      // box, and read as part of it
      String? holder;
      var holderDepth = 0;
      var holderDims = false;
      var after = 0.0;
      for (var i = 0; i < plan.blocks.length; i++) {
        final placed = plan.blocks[i];
        final block = placed.block;
        final drawing = ready.drawings[i];
        final root = block.id == plan.rootId;
        if (holder != null && placed.depth <= holderDepth) holder = null;
        final inside = holder;
        final tappable = taps.contains(block.id);
        final whole = root && ready.tap != null;
        if (drawing == null && !tappable && !whole && (stage == null || block.extra == null)) continue;
        Widget leaf = drawing == null
            ? const SizedBox.expand()
            : CustomPaint(
                painter: stage?.painter(prepared, placed, drawing) ??
                    GuardedPainter(session, drawing.paint, repaint: drawing.repaint));
        if (placed.opacity < 1) leaf = Opacity(opacity: placed.opacity < 0 ? 0 : placed.opacity, child: leaf);
        // A button keeps its own look; any other tappable box is drawn fainter while a finger is on it
        final dims = inside != null ? holderDims : tappable && block.tapAction != null && block.pressEffect;
        if (dims) {
          final id = inside ?? block.id;
          leaf = ValueListenableBuilder<String?>(
            valueListenable: _pressed,
            builder: (_, pressed, child) =>
                pressed == id ? Opacity(opacity: MessageSurface.pressedOpacity, child: child) : child!,
            child: leaf,
          );
        }
        if (prepared.fromApp.isNotEmpty &&
            (prepared.fromApp.contains(block.textId) || prepared.fromApp.contains(block.labelId))) {
          leaf = FromApp(child: leaf);
        }
        final label = drawing?.label;
        final at = after = order[block.id]?.toDouble() ?? after + 1e-3;
        final key = OrdinalSortKey(at);
        if (whole) leaf = GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => _tap(null), child: leaf);
        if (tappable && inside == null) {
          // One node for a screen reader, read as a button with its name; what it holds is part of it. It is
          // reached with a keyboard (or a switch working as one) too, and Enter or Space taps it
          void tapped() => _tap(block.id);
          final focus = widget.onFocus;
          leaf = Semantics(
            container: true,
            button: true,
            label: _words(prepared, block.tapLabelId) ?? label,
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
          if (block.children.isNotEmpty) (holder, holderDepth, holderDims) = (block.id, placed.depth, dims);
        } else if (inside != null || root && ready.tap != null) {
          // (The tap on the whole frame is offered by the frame's own node)
          leaf = ExcludeSemantics(child: leaf);
        } else if (drawing?.untilMs != null) {
          // A countdown says its label and the time left, as it is when the screen reader reaches it
          leaf = _CountdownSemantics(drawing: drawing!, label: label, sortKey: key, child: leaf);
        } else if (label != null && i != namer) {
          leaf = Semantics(
            container: true,
            label: label,
            header: drawing!.heading,
            image: block.assetId != null,
            sortKey: key,
            excludeSemantics: true,
            child: leaf,
          );
        } else {
          leaf = ExcludeSemantics(child: leaf);
        }
        if (stage != null) leaf = stage.leaf(prepared, placed, leaf);
        children.add(Positioned(left: placed.x, top: placed.y, width: placed.w, height: placed.h, child: leaf));
      }
      // The tap areas, over everything drawn: a touch inside one is that box's, whatever is drawn there
      for (final area in plan.hitAreas) {
        if (!taps.contains(area.id)) continue;
        children.add(Positioned(
          left: area.x,
          top: area.y,
          width: area.w,
          height: area.h,
          child: MetaData(
            metaData: tapMarker,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTapDown: (_) => _press(area.id),
              onTapUp: (_) => _press(null),
              onTapCancel: () => _press(null),
              onTap: () => _tap(area.id),
            ),
          ),
        ));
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
      final tap = ready.tap;
      if (tap != null) {
        // The whole message can be tapped: one node around the frame offers the tap, named by the name the
        // layout gives it, else by its heading or its picture's description (whose own node is left out, so it
        // is read once), and holds the blocks' own nodes, read in order
        body = Semantics(
          container: true,
          explicitChildNodes: true,
          button: true,
          label: named ?? heading ?? picture,
          onTap: () => _tap(null),
          child: body,
        );
      }
      return GuardScope(session: session, child: body);
    });
  }

  void _tap(String? blockId) => Guard.call(GuardSite.touch, widget.prepared.session, () => widget.onTap(blockId));

  /// The words of text [id] as the message's own texts have them; null when there are none.
  static String? _words(Prepared prepared, String? id) {
    final words = id == null ? null : prepared.request.texts[id];
    return words == null || words.isEmpty ? null : words;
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
