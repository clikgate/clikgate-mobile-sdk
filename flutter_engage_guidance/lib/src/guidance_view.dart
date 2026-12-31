// This add-on is released with exactly one version of clikgate_engage (pubspec.yaml) and draws each bubble with
// Engage's own renderer, so it uses Engage's implementation directly.
// ignore_for_file: implementation_imports
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FlutterView;

import 'package:clikgate_engage/src/host/back.dart' show BackEntry;
import 'package:clikgate_engage/src/layout/plan.dart' show PlacedBlock;
import 'package:clikgate_engage/src/runtime/extensions.dart' show ActionSource;
import 'package:clikgate_engage/src/runtime/pipeline.dart' show Prepared;
import 'package:clikgate_engage/src/safety/clock.dart' show MsgClock;
import 'package:clikgate_engage/src/safety/guard.dart' show MessageSession;
import 'package:clikgate_engage/src/view/surface.dart' show MessageSurface;
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'anchors.dart';
import 'guidance_read.dart';
import 'guidance_runtime.dart';

/// The most a bubble is wide, and how far it keeps from the screen's edges and from its anchor.
const double bubbleMaxWidth = 340;
const double edge = 16;
const double gap = 8;

/// How much a spotlight dims the rest of the screen.
const int dimColor = 0x99000000;

/// One tooltip, spotlight or coach-mark tour on the screen, beside its anchor.
///
/// Each bubble is drawn by Engage's renderer exactly as a dialog's content is (its checks, its pictures, its taps of
/// at least 44 points). Around it: a close control (always on spotlights and coach marks), the coach marks'
/// counter and Back, Skip, Next and Done, Back and Escape that always close it, a 60% dim with the anchor left
/// clear for a spotlight, and a fade that reduced motion turns off.
class GuidanceView extends StatefulWidget {
  const GuidanceView({super.key, required this.runtime, required this.showing});

  final GuidanceRuntime runtime;
  final GuidanceShowing showing;

  @override
  State<GuidanceView> createState() => _GuidanceViewState();
}

class _GuidanceViewState extends State<GuidanceView> {
  int _step = 0;
  Prepared? _prepared;
  MessageSession? _session;
  AnchorFrame? _frame;
  Timer? _watch;
  Timer? _view;
  Timer? _auto;
  BackEntry? _back;
  ModalRoute<dynamic>? _route;
  bool _in = false;
  double _width = 0;
  final FocusNode _focus = FocusNode(debugLabel: 'clikgate guidance');

  /// Where keyboard focus was before the bubble took it: it goes back there when the bubble goes.
  FocusNode? _before;

  GuidanceShowing get showing => widget.showing;
  GuidanceLayout get layout => showing.item.layout;
  GuidanceStep get step => layout.steps[_step];

  @override
  void initState() {
    super.initState();
    _watch = Timer.periodic(const Duration(milliseconds: 200), (_) => _safely(_follow));
    // Back is the bubble's while it is up: the page it points into doesn't leave under it
    final anchor = Anchors.instance.contextOf(step.anchor, screen: _screenOf(WidgetsBinding.instance.platformDispatcher.views));
    final route = anchor == null ? null : ModalRoute.of(anchor);
    if (route != null) {
      final back = _back = BackEntry(() => _dismiss('back'));
      _route = route;
      route.registerPopEntry(back);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _frame ??= _locate();
    final width = math.min(MediaQuery.sizeOf(context).width - 2 * edge, bubbleMaxWidth);
    if (_prepared == null || width != _width) _prepare(width);
  }

  void _prepare(double width) {
    _width = width;
    // A session this view ends itself (the next step, a new width) takes nothing down
    _session
      ?..onHide = null
      ..close();
    final session = _session = MessageSession(showing.ref);
    // When Engage ends the session (a drawing fault, low memory, messages paused), the whole bubble goes: its dim,
    // its controls and its frame too
    session.onHide = () => Timer.run(() => widget.runtime.close('gone'));
    final runtime = widget.runtime.runtime;
    unawaited(runtime.pipeline.prepare(session, showing.requests[_step], runtime.around(context, width)).then((ready) {
      if (!mounted || session != _session || showing.closed) return;
      if (ready == null) return widget.runtime.close('gone');
      setState(() {
        _prepared = ready;
        _in = true;
      });
      // It is up: Engage takes its "being drawn" note off, as for its own pop-ups
      runtime.pipeline.shown(session);
      widget.runtime.firstUp(showing);
      _arm();
    }, onError: (Object _) => widget.runtime.close('gone')));
  }

  /// A bubble just came up: its view is counted after a second on screen, and focus moves to it.
  void _arm() {
    _view?.cancel();
    final at = _step;
    _view = Timer(const Duration(seconds: 1), () => _safely(() {
          if (mounted && !showing.closed && _step == at && (_frame?.visible ?? false)) widget.runtime.viewed(showing, at, 1000);
        }));
    // A tooltip that closes by itself waits for nobody using a screen reader, who may not have reached it yet
    final seconds = layout.autoDismissSeconds;
    if (seconds != null && _auto == null && !MediaQuery.accessibleNavigationOf(context)) {
      _auto = Timer(Duration(seconds: seconds), () => _safely(() => _dismiss('auto')));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _before ??= FocusManager.instance.primaryFocus;
      _focus.requestFocus();
    });
  }

  AnchorFrame? _locate() => Anchors.instance.frame(step.anchor, screen: _screen());

  Size _screen() {
    final view = View.maybeOf(context);
    return view == null ? Size.zero : view.physicalSize / view.devicePixelRatio;
  }

  static Size _screenOf(Iterable<FlutterView> views) =>
      views.isEmpty ? Size.zero : views.first.physicalSize / views.first.devicePixelRatio;

  /// A fault in the bubble ends the bubble, and goes no further.
  void _safely(void Function() run) {
    try {
      run();
    } catch (_) {
      widget.runtime.close('gone');
    }
  }

  /// Keeps the bubble beside its anchor as the screen scrolls; an anchor that went away takes it down (a coach
  /// mark's tour ends at that step, reported as not found), and so does the keyboard.
  void _follow() {
    if (!mounted || showing.closed) return;
    if (MediaQuery.viewInsetsOf(context).bottom > 0) return widget.runtime.close('gone');
    final frame = _locate();
    if (frame == null || !frame.visible) {
      if (step.id != null) widget.runtime.anchorMissing(showing.ref, step.anchor, step.id);
      return widget.runtime.close('gone');
    }
    if (frame != _frame) setState(() => _frame = frame);
  }

  void _dismiss(String reason) => widget.runtime.close(reason, stepId: step.id);

  void _go(int to) {
    if (to < 0 || to >= layout.steps.length) return;
    final frame = Anchors.instance.frame(layout.steps[to].anchor, screen: _screen());
    if (frame == null || !frame.visible) {
      widget.runtime.anchorMissing(showing.ref, layout.steps[to].anchor, layout.steps[to].id);
      return widget.runtime.close('gone');
    }
    setState(() {
      _step = to;
      _frame = frame;
      _prepared = null;
    });
    _prepare(_width);
  }

  void _tap(String? blockId) {
    final prepared = _prepared;
    // One tap at a time, and none once the message's signed time has ended
    final entry = showing.item.entry;
    final ended = entry.notAfterMs > 0 && MsgClock.wallMs() >= entry.notAfterMs;
    if (prepared == null || !prepared.session.alive || showing.acting || ended) return;
    final frame = prepared.frames.first;
    final kept = frame.plan.hitAreas.any((area) => area.id == blockId);
    final action = blockId == null ? frame.tap : (kept ? frame.actions[blockId] : null);
    if (action == null) return;
    PlacedBlock? block;
    for (final placed in frame.plan.blocks) {
      if (placed.block.id == blockId) block = placed;
    }
    final source = ActionSource(showing.ref, showing.showId, frame.plan, block, step.id);
    showing.acting = true;
    unawaited(widget.runtime.tapped(action, source, prepared.request.values, step.id).then((closes) {
      showing.acting = false;
      if (closes && mounted) widget.runtime.close('action');
    }, onError: (Object _) => showing.acting = false));
  }

  @override
  void dispose() {
    _watch?.cancel();
    _view?.cancel();
    _auto?.cancel();
    _session
      ?..onHide = null
      ..close();
    final back = _back;
    if (back != null) {
      back.done();
      _route?.unregisterPopEntry(back);
    }
    final before = _before;
    if (before != null && before.context != null && _focus.hasFocus) before.requestFocus();
    _focus.dispose();
    widget.runtime.gone(showing);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final prepared = _prepared;
    final frame = _frame;
    if (prepared == null || frame == null) return const SizedBox.shrink();
    final reduce = MediaQuery.disableAnimationsOf(context);
    final dismiss = prepared.request.message.dismiss;
    final fill = Color(prepared.frames.first.plan.fill == 0 ? 0xFFFFFFFF : prepared.frames.first.plan.fill);
    final ink = fill.computeLuminance() > 0.4 ? const Color(0xFF111827) : const Color(0xFFF9FAFB);
    final radius = prepared.request.theme?.cornerRadius ?? 12;
    final words = widget.runtime.runtime.words;
    final hole = frame.rect.inflate(6);

    Widget bubble = DecoratedBox(
      decoration: BoxDecoration(color: fill, borderRadius: BorderRadius.circular(radius)),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Stack(children: [
            MessageSurface(prepared: prepared, frame: 0, onTap: _tap),
            if (layout.spotlight || dismiss.closeButton)
              PositionedDirectional(
                  top: 0, end: 0, child: _Control(label: words['close'] ?? 'Close', ink: ink, cross: true, onTap: () => _dismiss('close_button'))),
          ]),
          if (layout.format == 'coach_marks') _controls(prepared, ink),
        ]),
      ),
    );
    if (dismiss.swipe) {
      bubble = GestureDetector(
          onVerticalDragEnd: (details) {
            if ((details.primaryVelocity ?? 0).abs() > 300) _dismiss('swipe');
          },
          child: bubble);
    }
    bubble = Focus(
      focusNode: _focus,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
        _dismiss('back');
        return KeyEventResult.handled;
      },
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        scopesRoute: layout.spotlight,
        namesRoute: layout.spotlight,
        // A tooltip isn't a page of its own: it is announced when it comes up
        liveRegion: !layout.spotlight,
        label: layout.spotlight ? words['message'] : null,
        onDismiss: () => _dismiss('back'),
        child: SizedBox(width: _width, child: bubble),
      ),
    );

    final children = <Widget>[
      if (layout.spotlight)
        Positioned.fill(
          child: ExcludeSemantics(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: dismiss.tapOutside ? () => _dismiss('tap_outside') : null,
              child: CustomPaint(painter: _Dim(hole, radius: 8)),
            ),
          ),
        )
      else if (dismiss.tapOutside)
        Positioned.fill(
            child: Listener(behavior: HitTestBehavior.translucent, onPointerDown: (_) => _dismiss('tap_outside'))),
      CustomSingleChildLayout(
        delegate: _Place(frame.rect, step.placement, Directionality.of(context) == TextDirection.rtl, _width,
            MediaQuery.paddingOf(context)),
        child: bubble,
      ),
    ];
    Widget shown = Stack(children: children);
    if (layout.spotlight) shown = BlockSemantics(child: shown);
    return Directionality(
      textDirection: prepared.request.rtl ? TextDirection.rtl : TextDirection.ltr,
      child: AnimatedOpacity(
        opacity: _in ? 1 : 0,
        duration: reduce ? Duration.zero : const Duration(milliseconds: 180),
        child: shown,
      ),
    );
  }

  Widget _controls(Prepared prepared, Color ink) {
    final texts = prepared.request.texts;
    String word(String name) => texts[layout.controls[name]] ?? '';
    final last = _step == layout.steps.length - 1;
    final count = '${_step + 1} / ${layout.steps.length}';
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(8, 0, 8, 4),
      child: DefaultTextStyle(
        style: TextStyle(color: ink, fontSize: 15, fontWeight: FontWeight.w600),
        // Long words (or large text) move the forward controls to a line of their own, never off the bubble
        child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
            if (layout.counter) Padding(padding: const EdgeInsetsDirectional.only(start: 8, end: 4), child: Text(count)),
            if (!last) _Control(label: word('skip'), ink: ink, onTap: () => _dismiss('skip')),
          ]),
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
            if (_step > 0) _Control(label: word('back'), ink: ink, onTap: () => _go(_step - 1)),
            _Control(
              label: word(last ? 'done' : 'next'),
              ink: ink,
              onTap: last ? () => _dismiss('done') : () => _go(_step + 1),
            ),
          ]),
        ]),
      ),
    );
  }
}

/// A control of at least 44 × 44 points: a word, or the close cross ([cross]) that a screen reader calls [label].
class _Control extends StatelessWidget {
  const _Control({required this.label, required this.ink, required this.onTap, this.cross = false});

  final String label;
  final Color ink;
  final VoidCallback onTap;
  final bool cross;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: cross
                  ? CustomPaint(size: const Size(14, 14), painter: _Cross(ink))
                  : Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: Text(label)),
            ),
          ),
        ),
      );
}

class _Cross extends CustomPainter {
  const _Cross(this.ink);

  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = ink
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    canvas
      ..drawLine(Offset.zero, Offset(size.width, size.height), paint)
      ..drawLine(Offset(size.width, 0), Offset(0, size.height), paint);
  }

  @override
  bool shouldRepaint(_Cross old) => old.ink != ink;
}

/// The dim of a spotlight: 60% over everything but the anchor.
class _Dim extends CustomPainter {
  const _Dim(this.hole, {required this.radius});

  final Rect hole;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(RRect.fromRectAndRadius(hole, Radius.circular(radius)));
    canvas.drawPath(path, Paint()..color = const Color(dimColor));
  }

  @override
  bool shouldRepaint(_Dim old) => old.hole != hole || old.radius != radius;
}

/// Puts the bubble beside the anchor: where its placement says when it fits there, else below, else above; always
/// inside the screen's edges. `start` and `end` follow the reading direction.
class _Place extends SingleChildLayoutDelegate {
  const _Place(this.anchor, this.placement, this.rtl, this.width, this.safe);

  final Rect anchor;
  final Placement placement;
  final bool rtl;
  final double width;
  final EdgeInsets safe;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(maxWidth: width, maxHeight: math.max(0, constraints.maxHeight - 2 * edge));

  @override
  Offset getPositionForChild(Size size, Size child) =>
      placeBubble(anchor, placement, rtl: rtl, screen: size, bubble: child, safe: safe);

  @override
  bool shouldRelayout(_Place old) =>
      old.anchor != anchor || old.placement != placement || old.rtl != rtl || old.width != width || old.safe != safe;
}

/// Where a bubble of size [bubble] goes beside [anchor] on a [screen]: the top-left corner. It keeps [edge] from the
/// screen's edges and from what the system covers ([safe]: the status bar, a notch, the home indicator).
@visibleForTesting
Offset placeBubble(Rect anchor, Placement placement,
    {required bool rtl, required Size screen, required Size bubble, EdgeInsets safe = EdgeInsets.zero}) {
  final left = edge + safe.left, right = edge + safe.right, top = edge + safe.top, bottom = edge + safe.bottom;
  double clampX(double x) => x.clamp(left, math.max(left, screen.width - bubble.width - right));
  double clampY(double y) => y.clamp(top, math.max(top, screen.height - bubble.height - bottom));
  final fitsBelow = anchor.bottom + gap + bubble.height <= screen.height - bottom;
  final fitsAbove = anchor.top - gap - bubble.height >= top;
  final centeredX = clampX(anchor.center.dx - bubble.width / 2);
  Offset below() => Offset(centeredX, clampY(anchor.bottom + gap));
  Offset above() => Offset(centeredX, clampY(anchor.top - gap - bubble.height));
  final before = (placement == Placement.start) != rtl;
  switch (placement) {
    case Placement.start || Placement.end:
      final x = before ? anchor.left - gap - bubble.width : anchor.right + gap;
      if (x >= left && x + bubble.width <= screen.width - right) {
        return Offset(x, clampY(anchor.center.dy - bubble.height / 2));
      }
      return fitsBelow || !fitsAbove ? below() : above();
    case Placement.above:
      return fitsAbove || !fitsBelow ? above() : below();
    case Placement.below:
      return fitsBelow || !fitsAbove ? below() : above();
    case Placement.auto:
      return fitsBelow || !fitsAbove ? below() : above();
  }
}
