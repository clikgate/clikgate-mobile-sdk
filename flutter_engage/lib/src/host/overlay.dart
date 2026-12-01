import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../layout/model.dart' show MessageFormat;
import '../place/body.dart';
import '../runtime/extensions.dart';
import '../runtime/pipeline.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/reasons.dart';
import '../view/guarded.dart';
import '../view/painters.dart';
import 'ambient.dart';
import 'back.dart';
import 'visibility.dart';

/// How a pop-up sits on the screen.
enum Presentation {
  /// Stands on the bottom edge, at most 540 wide; swiped down to close.
  sheet,

  /// In the middle, at most 400 wide, with a margin on every side.
  dialog,

  /// Covers the screen. Always has a close button.
  fullScreen,

  /// A message made for a place (a banner, a card, a carousel), shown in a sheet on a paired preview phone.
  previewSheet,
}

/// One pop-up to show.
class OverlayRequest {
  const OverlayRequest(this.request, {this.presentation, this.allowed, this.onClosed});

  final RenderRequest request;

  /// Null: as the message's format says (a format made for a place becomes a preview sheet).
  final Presentation? presentation;

  /// Asked just before a first drawing's widgets go on the screen (the message has been got ready by then, and
  /// the app may have moved on): false gives the message up without a report. For quiet screens.
  final bool Function()? allowed;

  /// Told when the message is no longer up, or never came up, with the way it went: `close`, `outside`,
  /// `swipe`, `back`, `action`, `failed`, `gone`, `given_up`.
  final void Function(String reason)? onClosed;

  Presentation get shape =>
      presentation ??
      switch (request.message.format) {
        MessageFormat.bottomSheet => Presentation.sheet,
        MessageFormat.dialog => Presentation.dialog,
        MessageFormat.fullScreen => Presentation.fullScreen,
        _ => Presentation.previewSheet,
      };
}

/// The small note a paired preview phone shows for a message made for a place: where the message appears, and
/// one button that shows it here. The words are given by whoever asks for it.
class PreviewNote {
  const PreviewNote(this.text, this.action, this.onAction);

  final String text;
  final String action;
  final void Function() onAction;
}

/// A pop-up that is up.
class Showing {
  Showing(this.asked, this.prepared, this.showId);

  final OverlayRequest asked;
  Prepared prepared;
  final int showId;

  /// It is on its way out: it takes every touch and does nothing with it, and nothing can dismiss it twice.
  bool leaving = false;
  String? reason;
  Timer? closer;
  ViewWatch? watch;

  /// Around the message itself, for a picture of it.
  final GlobalKey boundary = GlobalKey();

  /// The message is whole on the screen: nothing of it has to be scrolled to.
  bool fits = true;

  MessageSession get session => prepared.session;
}

/// Bottom sheets, dialogs and full-screen messages. They are drawn in the host widget's own overlay, over
/// everything the app shows, and never as a page of the app's navigator, so the app's own pages, dialogs and
/// routes keep working underneath and are never mixed up with a message.
///
/// One at a time, and never while the keyboard is up. Back closes it; a tap outside and a swipe do as the
/// layout says. Screen readers are kept inside it, and focus returns where it was. When the screen turns or
/// its size changes, the message is planned again for the new width and stays the same showing; one that can't
/// be drawn again closes. Leaving never depends on an animation coming to its end.
class OverlayHost {
  OverlayHost(this.runtime);

  final MessagesRuntime runtime;
  MessagesHostState? _state;
  Showing? _up;
  MessageSession? _pending;
  PreviewNote? _note;
  Timer? _noteTimer;
  BackEntry? _back;
  ModalRoute<dynamic>? _backRoute;

  /// True while a pop-up is on the screen: messages in places count no time on screen under it, and carousels
  /// stand still.
  final ValueNotifier<bool> covering = ValueNotifier<bool>(false);

  static const Duration enter = Duration(milliseconds: 220);
  static const Duration leave = Duration(milliseconds: 160);
  static const Duration _margin = Duration(milliseconds: 240);

  Showing? get up => _up;
  PreviewNote? get note => _note;

  /// True when a pop-up could be shown now: a host widget is in the tree, nothing is up or on its way, the app
  /// is in front, messages may show, and the keyboard is down.
  bool canShow() {
    final state = _state;
    return state != null &&
        state.mounted &&
        _up == null &&
        _pending == null &&
        runtime.gate.mayShow &&
        !Safety.tripped &&
        runtime.ambient.inFront &&
        state.screen != null &&
        !state.keyboardUp;
  }

  /// Gets [asked] ready and shows it. False when it can't be shown now (ask [canShow] first); a message that
  /// has nowhere to go because the app has no host widget is reported once.
  bool show(OverlayRequest asked) {
    final state = _state;
    if (state == null) {
      Safety.note(asked.request.ref, SkipReason.hostUnavailable);
      return false;
    }
    if (!canShow()) return false;
    final session = _pending = MessageSession(asked.request.ref);
    final width = widthOf(asked.shape, state.screen!.width);
    runtime.pipeline.prepare(session, asked.request, runtime.around(state.context, width)).then((prepared) {
      Guard.call(GuardSite.present, session, () {
        // Given up meanwhile
        if (_pending != session) return session.close();
        _pending = null;
        if (prepared == null) return _told(asked, 'failed');
        _mount(asked, prepared);
      });
    });
    return true;
  }

  void _mount(OverlayRequest asked, Prepared prepared) {
    final state = _state;
    final allowed = asked.allowed;
    if (state == null ||
        !state.mounted ||
        _up != null ||
        !runtime.gate.mayShow ||
        state.keyboardUp ||
        (allowed != null && !allowed())) {
      prepared.session.close();
      return _told(asked, 'given_up');
    }
    ErrorNet.install();
    final ref = prepared.session.ref;
    final showing = _up = Showing(asked, prepared, runtime.nextShowId());
    prepared.session.onHide = () => _gone(showing);
    covering.value = true;
    hideNote();
    _arm();
    state.sync();
    runtime.pipeline.shown(prepared.session);
    runtime.showings[showing.showId] =
        ShownHandle(showing.boundary, () => !showing.leaving, () => showing.fits, () => [showing.prepared]);
    runtime.display?.onShown(ref, showing.showId);
    final watch = showing.watch = ViewWatch(runtime, ref, showing.showId, () => state.fraction(showing), popup: true);
    // The second on screen starts once the message has arrived
    Guard.later(watch.look, enter + const Duration(milliseconds: 80));
  }

  /// Gives up a message that is being got ready (the app moved to a quiet screen): nothing was shown, nothing
  /// is reported, and the caller keeps its reason to show it later. A message that is up is left alone.
  MessageRef? cancelPending() {
    final session = _pending;
    if (session == null) return null;
    _pending = null;
    session.close();
    return session.ref;
  }

  /// Closes the pop-up that is up. Its leaving animation is started, and the message is closed when that ends
  /// or a little after it should have ended, whichever comes first: nothing waits on an animation.
  void dismiss(String reason) {
    final showing = _up;
    if (showing == null || showing.leaving) return;
    showing.leaving = true;
    showing.reason = reason;
    showing.closer = Guard.later(() => finish(showing), leave + _margin);
    _state?.leaving(showing);
  }

  /// The pop-up has left, or is taken out now.
  void finish(Showing showing) {
    if (_up != showing) return;
    showing.reason ??= 'gone';
    showing.session.close();
  }

  void _gone(Showing showing) {
    if (_up != showing) return;
    _up = null;
    showing.closer?.cancel();
    showing.watch?.stop();
    runtime.showings.remove(showing.showId);
    covering.value = false;
    _disarm();
    _state?.sync();
    final reason = showing.reason ?? 'failed';
    runtime.display?.onHidden(showing.session.ref, showing.showId, reason);
    _told(showing.asked, reason);
  }

  void _told(OverlayRequest asked, String reason) {
    final closed = asked.onClosed;
    if (closed != null) Guard.call(GuardSite.callback, null, () => closed(reason));
  }

  /// Draws the pop-up that is up again as [request] now says (another language, another theme) or, without one,
  /// as it is for the width it has now. The same showing: nothing is hidden and nothing new is shown. A message
  /// that can't be drawn again closes.
  void redraw([RenderRequest? request]) {
    final showing = _up;
    final state = _state;
    if (showing == null || showing.leaving || state == null || state.screen == null) return;
    final next = request ?? showing.prepared.request;
    final session = MessageSession(next.ref);
    final width = widthOf(showing.asked.shape, state.screen!.width);
    runtime.pipeline.prepare(session, next, runtime.around(state.context, width)).then((prepared) {
      Guard.call(GuardSite.present, session, () {
        if (_up != showing || showing.leaving) return session.close();
        if (prepared == null) return dismiss('failed');
        final old = showing.prepared.session;
        showing.prepared = prepared;
        prepared.session.onHide = () => _gone(showing);
        old.onHide = null;
        old.close();
        _state?.sync();
        runtime.pipeline.shown(prepared.session);
        runtime.display?.onRedrawn(prepared.session.ref, showing.showId);
      });
    });
  }

  /// The phone's Back. True when a pop-up took it.
  bool back() {
    if (_up == null) return false;
    dismiss('back');
    return true;
  }

  /// Shows the note for a message made for a place, for a while, on a paired preview phone.
  void showNote(PreviewNote note) {
    if (!runtime.gate.isPaired || _up != null) return;
    _note = note;
    _noteTimer?.cancel();
    _noteTimer = Guard.later(hideNote, const Duration(seconds: 12));
    _state?.sync();
  }

  void hideNote() {
    if (_note == null) return;
    _note = null;
    _noteTimer?.cancel();
    _state?.sync();
  }

  /// The page on top of the app's navigator is asked not to leave while the pop-up is up, so Back (also the
  /// predictive back gesture) closes the pop-up. Without a navigator to ask, the host widget hears Back itself.
  void _arm() {
    runtime.routes.onChanged = _rearm;
    final route = runtime.routes.top;
    if (route is! ModalRoute<dynamic>) return;
    final entry = _back = BackEntry(back);
    _backRoute = route;
    route.registerPopEntry(entry);
  }

  void _rearm() {
    if (_up == null) return;
    _disarm();
    _arm();
  }

  void _disarm() {
    runtime.routes.onChanged = null;
    final entry = _back;
    if (entry == null) return;
    _backRoute?.unregisterPopEntry(entry);
    entry.canPopNotifier.dispose();
    _back = null;
    _backRoute = null;
  }

  void _attach(MessagesHostState state) => _state = state;

  void _detach(MessagesHostState state) {
    if (_state != state) return;
    _state = null;
    cancelPending();
    final showing = _up;
    // Its screen is gone: it goes with it, on the next turn (this is called while the tree is taken apart)
    if (showing != null) Guard.later(() => finish(showing));
  }

  /// The width a pop-up of [shape] is planned for on a screen [screenWidth] wide.
  static double widthOf(Presentation shape, double screenWidth) => switch (shape) {
        Presentation.sheet => math.min(screenWidth, 540),
        Presentation.dialog => math.min(screenWidth - 48, 400),
        Presentation.fullScreen => screenWidth,
        Presentation.previewSheet => math.min(screenWidth - 32, 508),
      };
}

/// The host widget: goes around the app once, near its root. Pop-up messages are drawn in it, over the app.
class MessagesHost extends StatefulWidget {
  const MessagesHost({super.key, required this.child});

  final Widget child;

  @override
  State<MessagesHost> createState() => MessagesHostState();
}

class MessagesHostState extends State<MessagesHost> with WidgetsBindingObserver, GuardedState<MessagesHost> {
  final MessagesRuntime runtime = MessagesRuntime.instance;
  final GlobalKey<OverlayState> _overlay = GlobalKey<OverlayState>();
  final GlobalKey<_FrameState> _frameKey = GlobalKey<_FrameState>();
  late final OverlayEntry _base = OverlayEntry(
    maintainState: true,
    builder: (_) => ValueListenableBuilder<bool>(
      valueListenable: runtime.overlay.covering,
      // The app under a pop-up is not read out, and is there again the moment the pop-up has gone
      builder: (_, covering, child) => ExcludeSemantics(excluding: covering, child: child),
      child: widget.child,
    ),
  );
  OverlayEntry? _frame;
  OverlayEntry? _noteEntry;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    runtime.overlay._attach(this);
  }

  @override
  void didUpdateWidget(MessagesHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    _base.markNeedsBuild();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    runtime.overlay._detach(this);
    // An entry is taken out of its overlay before it is let go (the overlay itself is already gone here)
    for (final entry in [_frame, _noteEntry, _base]) {
      entry?.remove();
      entry?.dispose();
    }
    super.dispose();
  }

  /// Back, when no page of the app's was asked to pass it on: a pop-up that is up takes it.
  @override
  Future<bool> didPopRoute() async => Guard.run(GuardSite.callback, null, false, runtime.overlay.back);

  /// The size the host has on screen; null before its first layout.
  Size? get screen {
    final box = context.findRenderObject();
    return box is RenderBox && box.hasSize && !box.size.isEmpty ? box.size : null;
  }

  bool get keyboardUp => (View.maybeOf(context)?.viewInsets.bottom ?? 0) > 0;

  /// How much of the pop-up's message can be seen.
  double fraction(Showing showing) => visibleFraction(showing.boundary.currentContext?.findRenderObject() as RenderBox?);

  void leaving(Showing showing) {
    final frame = _frameKey.currentState;
    if (frame == null) return runtime.overlay.finish(showing);
    frame.leave();
  }

  /// Brings the overlay's entries in line with what the host says is up. Never inside a frame.
  void sync() {
    if (!mounted) return;
    if (WidgetsBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => sync());
      return;
    }
    Guard.call(GuardSite.present, null, () {
      final overlay = _overlay.currentState;
      if (overlay == null) return;
      final host = runtime.overlay;
      final showing = host.up;
      if (showing == null) {
        _frame?.remove();
        _frame?.dispose();
        _frame = null;
      } else if (_frame == null) {
        overlay.insert(_frame = OverlayEntry(builder: (_) {
          final now = host.up;
          return now == null ? const SizedBox.shrink() : _Frame(key: _frameKey, host: host, showing: now);
        }));
      } else {
        _frame!.markNeedsBuild();
      }
      final note = host.note;
      if (note == null) {
        _noteEntry?.remove();
        _noteEntry?.dispose();
        _noteEntry = null;
      } else if (_noteEntry == null) {
        overlay.insert(_noteEntry = OverlayEntry(builder: (_) {
          final now = host.note;
          return now == null ? const SizedBox.shrink() : _Note(host: host, note: now);
        }));
      } else {
        _noteEntry!.markNeedsBuild();
      }
    });
  }

  @override
  Widget build(BuildContext context) => Directionality(
        textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
        child: Overlay(key: _overlay, initialEntries: [_base]),
      );
}

/// The pop-up's frame: what is behind the message, the message where its kind of pop-up sits, and its controls.
class _Frame extends StatefulWidget {
  const _Frame({super.key, required this.host, required this.showing});

  final OverlayHost host;
  final Showing showing;

  @override
  State<_Frame> createState() => _FrameState();
}

class _FrameState extends State<_Frame> with SingleTickerProviderStateMixin, GuardedState<_Frame> {
  late final AnimationController _in =
      AnimationController(vsync: this, duration: OverlayHost.enter, reverseDuration: OverlayHost.leave);
  final FocusScopeNode _scope = FocusScopeNode(debugLabel: 'clikgate message');
  FocusNode? _before;
  double _drag = 0;

  /// The width a new plan was last asked for.
  double _asked = 0;

  static const Color _dim = Color(0x73000000);

  @override
  void initState() {
    super.initState();
    // With animations off the message is simply there
    if (Ambient.stillness) {
      _in.value = 1;
    } else {
      _in.forward();
    }
    _before = FocusManager.instance.primaryFocus;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scope.requestFocus();
    });
  }

  @override
  void dispose() {
    _in.dispose();
    _scope.dispose();
    final before = _before;
    // Focus goes back where it was, when that is still on the screen
    if (before != null && before.context != null) before.requestFocus();
    super.dispose();
  }

  /// Starts leaving. The host closes the message when this ends, and anyway a moment after it should have.
  void leave() {
    final showing = widget.showing;
    if (Ambient.stillness) return widget.host.finish(showing);
    update(() {});
    _in.reverse().whenCompleteOrCancel(() => Guard.call(GuardSite.animation, null, () => widget.host.finish(showing)));
  }

  void _dismiss(String reason) => Guard.call(GuardSite.touch, widget.showing.session, () => widget.host.dismiss(reason));

  @override
  Widget build(BuildContext context) {
    final showing = widget.showing;
    return guarded(showing.session, () {
      final host = widget.host;
      final runtime = host.runtime;
      final prepared = showing.prepared;
      final plan = prepared.plan;
      final shape = showing.asked.shape;
      final full = shape == Presentation.fullScreen;
      final sheet = shape == Presentation.sheet || shape == Presentation.previewSheet;
      final media = MediaQuery.maybeOf(context);
      final pad = media?.padding ?? EdgeInsets.zero;
      final keyboard = media?.viewInsets.bottom ?? 0;
      return LayoutBuilder(builder: (context, constraints) => guarded(showing.session, () {
        final screen = constraints.biggest;
        final width = OverlayHost.widthOf(shape, screen.width);
        // The screen turned or changed size: the same showing, planned again for the new width
        if ((width - prepared.around.width).abs() > 0.5 && !showing.leaving && _asked != width) {
          _asked = width;
          Guard.later(host.redraw);
        }
        final under = math.max(pad.bottom, keyboard);
        final room = math.max(0.0, screen.height - pad.top - under - (full ? 0 : 24));
        final height = plan.height;
        showing.fits = height <= room + 0.5;
        final root = prepared.frames.first;
        final style = root.plan.blocks.isEmpty ? null : root.plan.blocks.first.style;
        final colour = style != null && style.plainBackground ? Color(style.background) : null;

        Widget message = RepaintBoundary(
          key: showing.boundary,
          child: MessageBody(runtime: runtime, items: [prepared], showId: showing.showId, close: () => host.dismiss('action')),
        );
        // Drawn for another width for a moment (the new plan is on its way): scaled to the width it has now
        message = SizedBox(width: width, child: FittedBox(fit: BoxFit.fitWidth, alignment: Alignment.topCenter, child: message));
        if (!showing.fits) {
          // Taller than its room: it scrolls inside it and paints nothing outside it
          message = SizedBox(width: width, height: room, child: SingleChildScrollView(clipBehavior: Clip.hardEdge, child: message));
        }
        // A touch on the message itself is the message's: it never counts as a tap outside it
        message = Listener(behavior: HitTestBehavior.opaque, child: message);
        final controls = <Widget>[message];
        if (plan.dismiss.closeButton || full) {
          controls.add(PositionedDirectional(
            top: 0,
            end: 0,
            child: _Control(label: runtime.words['close'] ?? 'Close', onTap: () => _dismiss('close'), paint: _cross),
          ));
        }
        if (prepared.session.ref.preview) {
          controls.add(PositionedDirectional(top: 6, start: 6, child: _Mark(runtime.words['preview'] ?? 'Preview')));
        }
        Widget panel = Stack(clipBehavior: Clip.none, children: controls);
        if (sheet) {
          // What continues a sheet down to the edge of the screen, in the message's own colour
          panel = Column(mainAxisSize: MainAxisSize.min, children: [
            panel,
            SizedBox(width: width, height: under, child: colour == null ? null : ColoredBox(color: colour)),
          ]);
          if (plan.dismiss.swipe && showing.fits) {
            panel = GestureDetector(
              behavior: HitTestBehavior.opaque,
              // The swipe is for a finger; a screen reader closes the sheet by its close button or Back
              excludeFromSemantics: true,
              onVerticalDragUpdate: (details) => update(() => _drag = math.max(0, _drag + details.delta.dy)),
              onVerticalDragEnd: (details) => Guard.call(GuardSite.touch, showing.session, () {
                // A sheet that is leaving has no "settle back"
                if (showing.leaving) return;
                if (_drag > height / 4 || (details.primaryVelocity ?? 0) > 700) {
                  host.dismiss('swipe');
                } else {
                  update(() => _drag = 0);
                }
              }),
              onVerticalDragCancel: () => update(() => _drag = 0),
              child: panel,
            );
          }
          panel = Align(
            alignment: Alignment.bottomCenter,
            child: SlideTransition(
              position: Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero)
                  .animate(CurvedAnimation(parent: _in, curve: Curves.easeOutCubic)),
              child: Transform.translate(offset: Offset(0, _drag), child: panel),
            ),
          );
        } else if (full) {
          panel = Padding(
            padding: EdgeInsets.only(top: pad.top, bottom: under),
            child: Align(alignment: Alignment.topCenter, child: panel),
          );
          panel = FadeTransition(opacity: _in, child: panel);
        } else {
          panel = Padding(
            padding: EdgeInsets.only(top: pad.top, bottom: under),
            child: Center(child: panel),
          );
          panel = FadeTransition(
            opacity: _in,
            child: ScaleTransition(scale: Tween<double>(begin: 0.94, end: 1).animate(_in), child: panel),
          );
        }
        return Semantics(
          scopesRoute: true,
          namesRoute: true,
          explicitChildNodes: true,
          label: runtime.words['message'] ?? 'Message',
          child: FocusScope(
            node: _scope,
            child: Stack(children: [
              // Behind the message: the dimmed app, or the message's own colour when it covers the screen.
              // It takes every touch that the message doesn't, so nothing reaches the app underneath
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: plan.dismiss.tapOutside && !full ? () => _dismiss('outside') : null,
                  child: FadeTransition(
                    opacity: _in,
                    child: ExcludeSemantics(child: ColoredBox(color: full ? colour ?? _dim : _dim)),
                  ),
                ),
              ),
              Positioned.fill(child: AbsorbPointer(absorbing: showing.leaving, child: panel)),
            ]),
          ),
        );
      }));
    });
  }

  static void _cross(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    canvas.drawCircle(centre, 14, Paint()..color = const Color(0x66000000));
    final line = Paint()
      ..color = const Color(0xFFFFFFFF)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(centre - const Offset(5, 5), centre + const Offset(5, 5), line);
    canvas.drawLine(centre - const Offset(5, -5), centre + const Offset(5, -5), line);
  }
}

/// A control of the add-on's own (the close button): a touch target of 44 by 44 with a name for screen readers.
class _Control extends StatelessWidget {
  const _Control({required this.label, required this.onTap, required this.paint});

  final String label;
  final void Function() onTap;
  final void Function(Canvas canvas, Size size) paint;

  @override
  Widget build(BuildContext context) => Semantics(
        container: true,
        button: true,
        label: label,
        onTap: onTap,
        excludeSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(width: 44, height: 44, child: CustomPaint(painter: _Plain(paint))),
        ),
      );
}

class _Plain extends CustomPainter {
  const _Plain(this.draw);

  final void Function(Canvas canvas, Size size) draw;

  @override
  void paint(Canvas canvas, Size size) => Guard.call(GuardSite.paint, null, () => draw(canvas, size));

  @override
  bool shouldRepaint(_Plain oldDelegate) => false;
}

/// The mark on a draft shown on a preview phone. It is the phone's label, not part of the message: it stands
/// outside what a picture of the message takes in.
class _Mark extends StatelessWidget {
  const _Mark(this.word);

  final String word;

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: DecoratedBox(
          decoration: const BoxDecoration(color: Color(0xCC111827), borderRadius: BorderRadius.all(Radius.circular(10))),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Text(word,
                textDirection: TextDirection.ltr,
                textScaler: TextScaler.noScaling,
                style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 11, fontWeight: FontWeight.w600, height: 1.2)),
          ),
        ),
      );
}

/// The note for a message made for a place: one line and one button, at the bottom of the screen. It covers
/// nothing but its own strip and takes no touch outside it.
class _Note extends StatelessWidget {
  const _Note({required this.host, required this.note});

  final OverlayHost host;
  final PreviewNote note;

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.maybeOf(context)?.padding ?? EdgeInsets.zero;
    const style = TextStyle(color: Color(0xFFFFFFFF), fontSize: 13, height: 1.3);
    void act() => Guard.call(GuardSite.touch, null, () {
          host.hideNote();
          note.onAction();
        });
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(12, 0, 12, pad.bottom + 12),
        child: DecoratedBox(
          decoration: const BoxDecoration(color: Color(0xF2111827), borderRadius: BorderRadius.all(Radius.circular(12))),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(child: Text(note.text, style: style, textScaler: TextScaler.noScaling)),
              Semantics(
                container: true,
                button: true,
                onTap: act,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: act,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                    child: Center(
                      widthFactor: 1,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Text(note.action,
                            style: style.copyWith(fontWeight: FontWeight.w700), textScaler: TextScaler.noScaling),
                      ),
                    ),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
