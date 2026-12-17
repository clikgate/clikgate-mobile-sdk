import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../safety/clock.dart';
import '../safety/guard.dart';

/// Paints inside the guard. Every drawing a message makes goes through one of these, so an error while painting
/// ends the message instead of reaching the framework: the block is simply not painted, the canvas is put back
/// as it was found, and the message comes down on the next turn.
class GuardedPainter extends CustomPainter {
  GuardedPainter(this.session, this.draw, {super.repaint});

  final MessageSession session;
  final void Function(Canvas canvas, Size size) draw;

  @override
  void paint(Canvas canvas, Size size) {
    if (!session.alive) return;
    final saved = canvas.getSaveCount();
    canvas.save();
    Guard.call(GuardSite.paint, session, () => draw(canvas, size));
    // Whatever the drawing left on the canvas (a clip, a transform) ends here, also when it failed half way
    canvas.restoreToCount(saved);
  }

  @override
  bool shouldRepaint(GuardedPainter oldDelegate) => oldDelegate.session != session || oldDelegate.draw != draw;

  /// A drawing takes no touches: what can be tapped has a tap area of its own over it.
  @override
  bool? hitTest(Offset position) => false;
}

/// The two app-wide hooks the framework reports its own errors through, with the add-on's part kept apart.
///
/// The framework catches what a widget's build or a render object's layout or paint throws, reports it to
/// `FlutterError.onError` and, for a build, puts `ErrorWidget.builder`'s widget in its place. An error it
/// catches while it is inside a message's own part of the tree ([Guard.inPass]) is the message's: it is kept
/// from the app's handlers (and its crash reporter), an empty box stands where the widget would have been, and
/// the message comes down. Every other error goes on to the handlers that were there before, untouched: also
/// one from the app's own code that a tap on a message set off.
///
/// Put in place once, the first time a message is about to be drawn, around the handlers that are there then,
/// and never again. An app or a crash reporter that wraps the handler afterwards keeps the add-on's inside its
/// own chain, where it is passed through exactly once. One that replaces the handler takes the add-on's out;
/// that only gives up this second net, because a message's own code is guarded where it runs.
abstract final class ErrorNet {
  static FlutterExceptionHandler? _before;
  static ErrorWidgetBuilder? _builderBefore;
  static bool _installed = false;

  static void install() {
    if (_installed) return;
    _installed = true;
    _before = FlutterError.onError;
    FlutterError.onError = _onError;
    _builderBefore = ErrorWidget.builder;
    ErrorWidget.builder = _build;
  }

  /// Tests only: the hooks as they were, where they are still this one's, and as if never put in.
  static void remove() {
    if (FlutterError.onError == _onError) FlutterError.onError = _before;
    final builder = _builderBefore;
    if (ErrorWidget.builder == _build && builder != null) ErrorWidget.builder = builder;
    _installed = false;
    _before = null;
    _builderBefore = null;
  }

  static void _onError(FlutterErrorDetails details) {
    if (Guard.inPass) {
      Guard.frameworkFault();
      return;
    }
    _before?.call(details);
  }

  static Widget _build(FlutterErrorDetails details) {
    final before = _builderBefore;
    return Guard.inPass || before == null ? const SizedBox.shrink() : before(details);
  }
}

/// Marks a message's own part of the widget tree. While the framework builds, lays out, paints or hit-tests
/// what is under it, an error the framework catches and reports is known to be the message's ([ErrorNet]), the
/// time the pass takes is held to the limit of a frame, and a message that has ended paints nothing and takes
/// no touch.
class GuardScope extends SingleChildRenderObjectWidget {
  const GuardScope({super.key, required this.session, super.child});

  final MessageSession session;

  @override
  SingleChildRenderObjectElement createElement() => _ScopeElement(this);

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderScope(session);

  @override
  void updateRenderObject(BuildContext context, covariant RenderObject renderObject) {
    (renderObject as _RenderScope).session = session;
  }
}

class _ScopeElement extends SingleChildRenderObjectElement {
  _ScopeElement(GuardScope super.widget);

  MessageSession get _session => (widget as GuardScope).session;

  @override
  void mount(Element? parent, Object? newSlot) =>
      Guard.scoped(GuardSite.build, _session, () => super.mount(parent, newSlot));

  @override
  void update(GuardScope newWidget) => Guard.scoped(GuardSite.build, newWidget.session, () => super.update(newWidget));
}

class _RenderScope extends RenderProxyBox {
  _RenderScope(this.session);

  MessageSession session;

  @override
  void performLayout() => Guard.scoped(GuardSite.layout, session, super.performLayout);

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!session.alive) return;
    Guard.scoped(GuardSite.paint, session, () => super.paint(context, offset));
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      session.alive && Guard.scoped(GuardSite.touch, session, () => super.hitTest(result, position: position));
}

/// A layer of its own around a message (a picture can be taken of it alone) that also knows whether the
/// framework put it into the picture of the screen it made last.
///
/// Many parents lay a hidden child out at full size and simply leave it out when they paint: a set of tabs kept
/// alive, an invisible child kept for its state, an offstage one, a page under another. The box's rectangle
/// can't tell, and not all of them say so when asked. What they all have in common is that the child's layer
/// is not in the picture: that is what this reads.
class SeenBoundary extends SingleChildRenderObjectWidget {
  const SeenBoundary({super.key, super.child});

  @override
  RenderSeenBoundary createRenderObject(BuildContext context) => RenderSeenBoundary();
}

class RenderSeenBoundary extends RenderRepaintBoundary {
  /// True when the last picture of the screen holds this box.
  bool get inScene => layer?.attached ?? false;
}

/// A value widgets listen to, which never tells them in the middle of a frame. The value itself changes at
/// once; while the framework is building, laying out or painting, the listeners hear of it when that frame is
/// done, so a message that ends inside a frame never changes the tree under the framework's hands.
class CalmNotifier<T> extends ValueNotifier<T> {
  CalmNotifier(super.value);

  bool _gone = false;

  @override
  void notifyListeners() {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        // It may have been let go while the frame ended
        if (!_gone) super.notifyListeners();
      });
      return;
    }
    super.notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }

  /// Tells the listeners that what the value holds has changed inside (the same message, drawn again).
  void poke() => notifyListeners();
}

/// For the add-on's own widget states: nothing is changed after the widget is gone, and nothing in the middle
/// of a frame.
/// [GuardedState.update]'s checks, compiled once rather than in each state that uses the mixin: true when the
/// change may be made now; inside a frame's build, layout or paint [again] runs when the frame ends.
@pragma('vm:never-inline')
bool _mayUpdate(State<StatefulWidget> state, void Function() again) {
  if (!state.mounted) return false;
  if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.persistentCallbacks) return true;
  SchedulerBinding.instance.addPostFrameCallback((_) => again());
  return false;
}

mixin GuardedState<T extends StatefulWidget> on State<T> {
  /// Runs [body] inside the guard. For everything the framework calls on a state outside a build: the steps of
  /// its life, listeners, callbacks after a frame. An error in it is counted and goes no further.
  void safely(void Function() body, [MessageSession? session]) => Guard.call(GuardSite.state, session, body);

  /// Runs [change] and rebuilds, when the widget is still there. Inside a frame's build, layout or paint it
  /// waits for the frame to end; after `dispose` it does nothing.
  void update(void Function() change) {
    // ignore: invalid_use_of_protected_member
    if (_mayUpdate(this, () => update(change))) setState(change);
  }

  /// A build that can't break the app: when [build] fails, nothing is shown in its place.
  Widget guarded(MessageSession? session, Widget Function() build) =>
      Guard.run<Widget>(GuardSite.build, session, const SizedBox.shrink(), build);
}
