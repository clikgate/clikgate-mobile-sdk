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
/// catches while it is inside a message's own part of the tree ([Guard.inside]) is the message's: it is kept
/// from the app's handlers (and its crash reporter), an empty box stands where the widget would have been, and
/// the message comes down. Every other error goes on to the handlers that were there before, untouched.
///
/// Put in place each time a message is about to be drawn (around whatever handler is there at that moment, so
/// one the app set later is kept and still called), and never taken out again: taking it out later could
/// remove a handler the app set in the meantime.
abstract final class ErrorNet {
  static FlutterExceptionHandler? _before;
  static ErrorWidgetBuilder? _builderBefore;

  static void install() {
    if (FlutterError.onError != _onError) {
      _before = FlutterError.onError;
      FlutterError.onError = _onError;
    }
    if (ErrorWidget.builder != _build) {
      _builderBefore = ErrorWidget.builder;
      ErrorWidget.builder = _build;
    }
  }

  /// Tests only: the hooks as they were, where they are still this one's.
  static void remove() {
    if (FlutterError.onError == _onError) FlutterError.onError = _before;
    final builder = _builderBefore;
    if (ErrorWidget.builder == _build && builder != null) ErrorWidget.builder = builder;
  }

  static void _onError(FlutterErrorDetails details) {
    if (Guard.inside) {
      Guard.frameworkFault();
      return;
    }
    _before?.call(details);
  }

  static Widget _build(FlutterErrorDetails details) {
    final before = _builderBefore;
    return Guard.inside || before == null ? const SizedBox.shrink() : before(details);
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

/// A value widgets listen to, which never tells them in the middle of a frame. The value itself changes at
/// once; while the framework is building, laying out or painting, the listeners hear of it when that frame is
/// done, so a message that ends inside a frame never changes the tree under the framework's hands.
class CalmNotifier<T> extends ValueNotifier<T> {
  CalmNotifier(super.value);

  @override
  void notifyListeners() {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => super.notifyListeners());
      return;
    }
    super.notifyListeners();
  }

  /// Tells the listeners that what the value holds has changed inside (the same message, drawn again).
  void poke() => notifyListeners();
}

/// For the add-on's own widget states: nothing is changed after the widget is gone, and nothing in the middle
/// of a frame.
mixin GuardedState<T extends StatefulWidget> on State<T> {
  /// Runs [body] inside the guard. For everything the framework calls on a state outside a build: the steps of
  /// its life, listeners, callbacks after a frame. An error in it is counted and goes no further.
  void safely(void Function() body, [MessageSession? session]) => Guard.call(GuardSite.state, session, body);

  /// Runs [change] and rebuilds, when the widget is still there. Inside a frame's build, layout or paint it
  /// waits for the frame to end; after `dispose` it does nothing.
  void update(void Function() change) {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => update(change));
      return;
    }
    // ignore: invalid_use_of_protected_member
    setState(change);
  }

  /// A build that can't break the app: when [build] fails, nothing is shown in its place.
  Widget guarded(MessageSession? session, Widget Function() build) =>
      Guard.run<Widget>(GuardSite.build, session, const SizedBox.shrink(), build);
}
