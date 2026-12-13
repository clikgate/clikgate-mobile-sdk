import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../layout/engine.dart';
import '../layout/model.dart' show MessageFormat;
import '../layout/screens.dart';
import '../layout/styles.dart' show MessageTheme;
import '../place/body.dart';
import '../runtime/extensions.dart';
import '../runtime/pipeline.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/reasons.dart';
import '../story/host.dart';
import '../view/guarded.dart';
import 'ambient.dart';
import 'back.dart';
import 'visibility.dart';

/// How a pop-up sits on the screen.
enum Presentation {
  /// Stands on the bottom edge, at most 640 wide and nine tenths of the window high; swiped down to close.
  sheet,

  /// In the middle, at most 480 wide, with a margin on every side.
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
/// one button that shows it here. The words are given by whoever asks for it; [theme] is the app's colours
/// (none: the neutral ones). [here]: the place is on the screen in front, so the message is there already and
/// the note stays only briefly.
class PreviewNote {
  const PreviewNote(this.text, this.action, this.onAction, [this.theme, this.here = false]);

  final String text;
  final String action;
  final void Function() onAction;
  final MessageTheme? theme;
  final bool here;
}

/// A question the add-on itself asks the person, over the app: one or two lines and two answers. It is not a
/// message: nothing of it comes from Clikgate or from a manifest. The words are given by whoever asks.
class Question {
  const Question(this.title, this.text, this.yes, this.no, this.onAnswer, {this.onGone, this.more, this.onMore});

  final String title;
  final String text;
  final String yes;
  final String no;

  /// Told once: true for yes; false for no and for Back.
  final void Function(bool yes) onAnswer;

  /// A second way to say yes ("Pair and show my values"), told to [onMore] in place of [onAnswer]; none when null.
  final String? more;
  final void Function()? onMore;

  /// Told instead when the question went away without an answer (the host widget left the screen under it).
  /// Without it, that counts as no.
  final void Function()? onGone;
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

  /// Waits for the moment what is drawn changes by the clock alone (a countdown that leaves at its end).
  Timer? change;

  /// Around the message itself, for a picture of it.
  final GlobalKey boundary = GlobalKey();

  /// Its frame on the screen: what brings it in and takes it out.
  final GlobalKey<State<StatefulWidget>> frame = GlobalKey<State<StatefulWidget>>();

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
///
/// What is up is held in [shown], and the host widget draws exactly what that holds: the moment it holds
/// nothing, nothing is drawn and nothing takes a touch, whatever else may have gone wrong on the way out.
class OverlayHost {
  OverlayHost(this.runtime);

  final MessagesRuntime runtime;

  /// A pop-up that was up while the app was away is looked at again when the app is back. Listened to only
  /// while one is up.
  void _relook() => up?.watch?.look();
  MessagesHostState? _state;
  MessageSession? _pending;
  Timer? _noteTimer;
  BackEntry? _back;
  ModalRoute<dynamic>? _backRoute;
  bool _rearming = false;

  /// The pop-up that is up, and the note that is up.
  final CalmNotifier<Showing?> shown = CalmNotifier<Showing?>(null);
  final CalmNotifier<PreviewNote?> noted = CalmNotifier<PreviewNote?>(null);

  /// The question that is up.
  final CalmNotifier<Question?> asked = CalmNotifier<Question?>(null);

  /// True while a pop-up is on the screen: messages in places count no time on screen under it, and carousels
  /// stand still.
  final CalmNotifier<bool> covering = CalmNotifier<bool>(false);

  static const Duration enter = Duration(milliseconds: 220);
  static const Duration leave = Duration(milliseconds: 160);
  static const Duration _margin = Duration(milliseconds: 240);

  Showing? get up => shown.value;
  PreviewNote? get note => noted.value;

  /// The host widget that is in the tree; null when the app has none there now.
  MessagesHostState? get host => _state;

  /// True while a pop-up or a question is up or a pop-up is on its way: nothing else goes over the app.
  bool get busy => up != null || asked.value != null || _pending != null;

  /// Something else that covers the screen (a story) takes the phone's Back while it is up, and gives it back.
  void holdBack() => _arm();
  void giveBack() => Guard.release(_disarm);

  /// True when a pop-up could be shown now: a host widget is in the tree, nothing is up or on its way, the app
  /// is in front, messages may show, and the keyboard is down.
  bool canShow() {
    final state = _state;
    return state != null &&
        state.mounted &&
        up == null &&
        asked.value == null &&
        _pending == null &&
        !runtime.stories.showing &&
        runtime.gate.mayShow &&
        !Safety.tripped &&
        runtime.ambient.inFront &&
        state.screen != null &&
        !state.keyboardUp;
  }

  /// Gets [asked] ready and shows it. False when it can't be shown now (ask [canShow] first); a message that
  /// has nowhere to go because the app has no host widget is reported once.
  bool show(OverlayRequest asked) => Guard.run(GuardSite.present, null, false, () {
        final state = _state;
        if (state == null) {
          Safety.note(asked.request.ref, SkipReason.hostUnavailable);
          return false;
        }
        if (!canShow()) return false;
        final around = runtime.around(state.context, widthOf(asked.shape, state.window!.width));
        final session = _pending = MessageSession(asked.request.ref);
        // However it ends (also by a time limit, with its preparation still on its way), nothing waits behind it
        session.hold(() {
          if (_pending == session) _pending = null;
        });
        runtime.pipeline.prepare(session, asked.request, around).then((prepared) {
          // Whatever happens next, this message is no longer on its way
          final mine = _pending == session;
          if (mine) _pending = null;
          final went = Guard.call(GuardSite.present, session, () {
            // Given up meanwhile
            if (!mine) return session.close();
            if (prepared == null) return _told(asked, 'failed');
            _mount(asked, prepared);
          });
          // It failed before it was up: whoever asked hears of it (one that was up is told as it leaves)
          if (!went && up?.session != session) _told(asked, 'failed');
        });
        return true;
      });

  void _mount(OverlayRequest asked, Prepared prepared) {
    final state = _state;
    final allowed = asked.allowed;
    // The app may have moved on while the message was got ready (it went to the background, the keyboard came
    // up, a quiet screen is in front): the message is given up, and whoever asked keeps its reason to show it
    if (state == null ||
        !state.mounted ||
        up != null ||
        this.asked.value != null ||
        runtime.stories.showing ||
        !runtime.gate.mayShow ||
        !runtime.ambient.inFront ||
        state.keyboardUp ||
        (allowed != null && !allowed())) {
      prepared.session.close();
      return _told(asked, 'given_up');
    }
    ErrorNet.install();
    final ref = prepared.session.ref;
    final showing = Showing(asked, prepared, runtime.nextShowId());
    // From here on, however the message ends, everything below is undone
    prepared.session.onHide = () => _gone(showing);
    shown.value = showing;
    covering.value = true;
    runtime.ambient
      ..unlisten(_relook)
      ..listen(_relook);
    hideNote();
    _arm();
    runtime.pipeline.shown(prepared.session);
    runtime.showings[showing.showId] =
        ShownHandle(showing.boundary, () => !showing.leaving, () => showing.fits, () => [showing.prepared]);
    runtime.tell((listener) => listener.onShown(ref, showing.showId));
    _waitForChange(showing);
    final watch = showing.watch = ViewWatch(runtime, ref, showing.showId, () => _fraction(showing), popup: true);
    // The second on screen starts once the message has arrived
    Guard.later(watch.look, enter + const Duration(milliseconds: 80));
  }

  /// What is drawn may change by the clock alone: at that moment the pop-up is drawn again as it is then (the
  /// same showing).
  void _waitForChange(Showing showing) {
    showing.change?.cancel();
    showing.change = null;
    final at = showing.prepared.plan.changesAtMs;
    if (at <= 0) return;
    final wait = (at - MsgClock.wallMs()).clamp(0, 3600 * 1000) + 20;
    showing.change = Guard.later(() {
      showing.change = null;
      if (up == showing && !showing.leaving) redraw();
    }, Duration(milliseconds: wait));
  }

  /// How much of the pop-up's message can be seen. One taller than its room fills the room and scrolls inside
  /// it: it is seen when any of it is.
  double _fraction(Showing showing) {
    final seen = visibleFraction(showing.boundary.currentContext?.findRenderObject() as RenderBox?);
    return showing.fits || seen <= 0 ? seen : 1;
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
  /// or a little after it should have ended, whichever comes first: nothing waits on an animation, and the
  /// timer that closes it is one that nothing can skip.
  void dismiss(String reason) {
    final showing = up;
    if (showing == null || showing.leaving) return;
    showing.leaving = true;
    showing.reason = reason;
    showing.closer = Guard.always(() => finish(showing), leave + _margin);
    Guard.call(GuardSite.present, showing.session, () {
      final frame = showing.frame.currentState;
      if (frame is _FrameState) {
        frame.leave();
      } else {
        // Not drawn yet: there is nothing to animate
        finish(showing);
      }
    });
  }

  /// The pop-up has left, or is taken out now.
  void finish(Showing showing) {
    if (up != showing) return;
    showing.reason ??= 'gone';
    showing.session.close();
  }

  /// The pop-up's message ended, however it did. First what makes it gone for the screen and the app (nothing
  /// here can fail), then what is told about it.
  void _gone(Showing showing) {
    if (up != showing) return;
    shown.value = null;
    covering.value = false;
    runtime.ambient.unlisten(_relook);
    showing.closer?.cancel();
    showing.change?.cancel();
    showing.watch?.stop();
    runtime.showings.remove(showing.showId);
    Guard.release(_disarm);
    final reason = showing.reason ?? 'failed';
    runtime.tell((listener) => listener.onHidden(showing.session.ref, showing.showId, reason));
    _told(showing.asked, reason);
  }

  void _told(OverlayRequest asked, String reason) {
    final closed = asked.onClosed;
    if (closed != null) Guard.call(GuardSite.callback, null, () => closed(reason));
  }

  /// Draws the pop-up that is up again as [request] now says (another language, another theme) or, without one,
  /// as it is for the width it has now. The same showing: nothing is hidden and nothing new is shown. A message
  /// that can't be drawn again closes.
  void redraw([RenderRequest? request]) => Guard.call(GuardSite.present, null, () {
        final showing = up;
        final state = _state;
        if (showing == null || showing.leaving || state == null || state.screen == null) return;
        final next = request ?? showing.prepared.request;
        final around = runtime.around(state.context, widthOf(showing.asked.shape, state.window!.width));
        final session = MessageSession(next.ref);
        runtime.pipeline.prepare(session, next, around).then((prepared) {
          final drawn = Guard.call(GuardSite.present, session, () {
            if (up != showing || showing.leaving) return session.close();
            if (prepared == null) return dismiss('failed');
            final old = showing.prepared.session;
            prepared.session.onHide = () => _gone(showing);
            showing.prepared = prepared;
            old.onHide = null;
            old.close();
            shown.poke();
            _waitForChange(showing);
            runtime.pipeline.shown(prepared.session);
            runtime.tell((listener) => listener.onRedrawn(prepared.session.ref, showing.showId));
          });
          if (!drawn) dismiss('failed');
        });
      });

  /// The phone's Back. True when a pop-up or a question took it.
  bool back() {
    if (asked.value != null) {
      answer(false);
      return true;
    }
    if (runtime.stories.covering) {
      runtime.stories.dismiss('back');
      return true;
    }
    if (up == null) return false;
    dismiss('back');
    return true;
  }

  /// Asks the person [question]. False when it can't be asked now: no host widget, a pop-up or another
  /// question is up, or the app isn't in front.
  bool ask(Question question) => Guard.run(GuardSite.present, null, false, () {
        final state = _state;
        if (state == null ||
            !state.mounted ||
            up != null ||
            asked.value != null ||
            runtime.stories.showing ||
            !runtime.ambient.inFront) {
          return false;
        }
        asked.value = question;
        covering.value = true;
        _arm();
        return true;
      });

  /// The question that is up was answered, or ([gone]) goes away without an answer. [more]: its second yes.
  void answer(bool yes, {bool gone = false, bool more = false}) {
    final question = asked.value;
    if (question == null) return;
    asked.value = null;
    if (up == null) {
      covering.value = false;
      Guard.release(_disarm);
    }
    final left = gone ? question.onGone : null;
    final also = more && !gone ? question.onMore : null;
    Guard.call(GuardSite.callback, null, () {
      if (left != null) return left();
      also != null ? also() : question.onAnswer(yes);
    });
  }

  /// Shows the note for a message made for a place on a paired preview phone, for 8 seconds (4 when its place
  /// is in front). With a screen reader on it stays until it is answered or dismissed.
  void showNote(PreviewNote note) {
    if (!runtime.gate.isPaired || up != null) return;
    noted.value = note;
    _noteTimer?.cancel();
    if (Ambient.screenReader) return;
    _noteTimer = Guard.later(hideNote, Duration(seconds: note.here ? 4 : 8));
  }

  void hideNote() {
    if (noted.value == null) return;
    noted.value = null;
    _noteTimer?.cancel();
  }

  /// The page on top of the app's navigator is asked not to leave while the pop-up is up, so Back (also the
  /// predictive back gesture) closes the pop-up. Without a navigator to ask, the host widget hears Back itself.
  ///
  /// A page goes through what it was asked when Back comes, and what it was asked must not change under it. So
  /// nothing is ever put on a page or taken off it from inside a call the framework makes (Back itself, another
  /// page coming on top): that is done on a turn of the add-on's own.
  void _arm() {
    runtime.routes.onChanged = _topChanged;
    final route = runtime.routes.top;
    if (route is! ModalRoute<dynamic>) return;
    final entry = _back = BackEntry(back);
    _backRoute = route;
    route.registerPopEntry(entry);
  }

  void _topChanged() {
    if (_rearming) return;
    _rearming = true;
    Guard.always(() {
      _rearming = false;
      if (up == null && asked.value == null && !runtime.stories.covering) return;
      _disarm();
      _arm();
    });
  }

  void _disarm() {
    runtime.routes.onChanged = null;
    final entry = _back;
    final route = _backRoute;
    _back = null;
    _backRoute = null;
    if (entry == null) return;
    // From this moment the page may leave again and Back is no longer the pop-up's; the entry itself is taken
    // off the page on the next turn
    entry.done();
    Guard.always(() {
      route?.unregisterPopEntry(entry);
      entry.canPopNotifier.dispose();
    });
  }

  /// Told when a host widget has had its first frame: a pop-up that waited for somewhere to go may come now.
  void Function()? onHost;

  void _attach(MessagesHostState state) {
    _state = state;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final listener = onHost;
      if (_state == state && listener != null) Guard.call(GuardSite.callback, null, listener);
    });
  }

  void _detach(MessagesHostState state) {
    if (_state != state) return;
    _state = null;
    cancelPending();
    answer(false, gone: true);
    runtime.stories.hostGone();
    final showing = up;
    // Its screen is gone: it goes with it, on the next turn (this is called while the tree is taken apart)
    if (showing != null) Guard.always(() => finish(showing));
  }

  /// The width a pop-up of [shape] is planned for in a window [screenWidth] wide (the space the app's window
  /// has inside the system's bars and cut-outs, never the device's screen): a sheet gets the window's width up to
  /// 640, a dialog the window less a margin up to 480, a full-screen message a column up to 600 in the middle of
  /// the window, and a message made for a place (shown in a sheet on a preview phone) what a place gets when the
  /// app says nothing of its width, up to 600.
  static double widthOf(Presentation shape, double screenWidth) => math.max(
      1,
      LayoutEngine.availableWidth(
        switch (shape) {
          Presentation.sheet => MessageFormat.bottomSheet,
          Presentation.dialog => MessageFormat.dialog,
          Presentation.fullScreen => MessageFormat.fullScreen,
          Presentation.previewSheet => MessageFormat.inlineCard,
        },
        screenWidth,
      ));

  /// The width of what a pop-up of [shape] draws in a window [screenWidth] wide: the sheet, the dialog, or for a
  /// full-screen message the window (its colour fills it).
  static double surfaceOf(Presentation shape, double screenWidth) => LayoutEngine.surfaceWidth(
      switch (shape) {
        Presentation.dialog => MessageFormat.dialog,
        Presentation.fullScreen => MessageFormat.fullScreen,
        _ => MessageFormat.bottomSheet,
      },
      screenWidth);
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

  /// The app; over it the story that is up; the pop-up that is up; over that the preview note. The two upper ones are always there
  /// and draw nothing while there is nothing to draw (an empty one takes no touch and is read by no screen
  /// reader): nothing is ever put into the overlay or taken out of it while the app runs.
  late final List<OverlayEntry> _entries = [
    OverlayEntry(
      maintainState: true,
      builder: (_) => ValueListenableBuilder<bool>(
        valueListenable: runtime.overlay.covering,
        // The app under a pop-up is not read out, and is there again the moment the pop-up has gone
        builder: (_, covering, child) => ExcludeSemantics(excluding: covering, child: child),
        child: widget.child,
      ),
    ),
    OverlayEntry(
      builder: (_) => ValueListenableBuilder<StoryShowing?>(
        valueListenable: runtime.stories.shown,
        builder: (_, now, __) =>
            now == null ? const SizedBox.shrink() : StoryFrame(key: now.frame, host: runtime.stories, showing: now),
      ),
    ),
    OverlayEntry(
      builder: (_) => ValueListenableBuilder<Showing?>(
        valueListenable: runtime.overlay.shown,
        builder: (_, now, __) =>
            now == null ? const SizedBox.shrink() : _Frame(key: now.frame, host: runtime.overlay, showing: now),
      ),
    ),
    OverlayEntry(
      builder: (_) => ValueListenableBuilder<PreviewNote?>(
        valueListenable: runtime.overlay.noted,
        builder: (_, note, __) => note == null ? const SizedBox.shrink() : _Note(host: runtime.overlay, note: note),
      ),
    ),
    OverlayEntry(
      builder: (_) => ValueListenableBuilder<Question?>(
        valueListenable: runtime.overlay.asked,
        builder: (_, question, __) =>
            question == null ? const SizedBox.shrink() : _Ask(host: runtime.overlay, question: question),
      ),
    ),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    runtime.overlay._attach(this);
  }

  @override
  void didUpdateWidget(MessagesHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    _entries.first.markNeedsBuild();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Guard.release(() => runtime.overlay._detach(this));
    // An entry is taken out of its overlay before it is let go (the overlay itself is already gone here)
    Guard.release(() {
      for (final entry in _entries) {
        entry.remove();
        entry.dispose();
      }
    });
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

  /// The space the app's window has for a message: [screen] less what the system's bars and cut-outs take at
  /// its sides. Split screen, a foldable and a resized window give what they have.
  Size? get window {
    final size = screen;
    if (size == null) return null;
    final pad = MediaQuery.maybePaddingOf(context) ?? EdgeInsets.zero;
    return Size(math.max(1, size.width - pad.left - pad.right), size.height);
  }

  bool get keyboardUp => (View.maybeOf(context)?.viewInsets.bottom ?? 0) > 0;

  @override
  Widget build(BuildContext context) => Directionality(
        textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
        child: Overlay(initialEntries: _entries),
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

  // How a sheet comes up and a dialog grows, made once: they hold nothing that has to be given back
  late final Animation<Offset> _slide = _in.drive(
      Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero).chain(CurveTween(curve: Curves.easeOutCubic)));
  late final Animation<double> _grow = _in.drive(Tween<double>(begin: 0.94, end: 1));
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
    WidgetsBinding.instance.addPostFrameCallback((_) => safely(() {
          if (mounted) _scope.requestFocus();
        }));
  }

  @override
  void dispose() {
    _in.dispose();
    _scope.dispose();
    Guard.release(() {
      final before = _before;
      // Focus goes back where it was, when that is still on the screen: to the scope it was in, which hands it
      // to the same field without opening a keyboard that was closed
      if (before != null && before.context != null) (before.enclosingScope ?? before).requestFocus();
    });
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
        // The window's own space, inside the system's bars and cut-outs: never the device's size
        final safeWidth = math.max(1.0, screen.width - pad.left - pad.right);
        final width = OverlayHost.widthOf(shape, safeWidth);
        // The screen turned or changed size: the same showing, planned again for the new width
        if ((width - prepared.around.width).abs() > 0.5 && !showing.leaving && _asked != width) {
          _asked = width;
          Guard.later(host.redraw);
        }
        final under = math.max(pad.bottom, keyboard);
        final safeHeight = math.max(0.0, screen.height - pad.top - under);
        // The most of the window a message takes before it scrolls: a full-screen message all of it, a sheet
        // nine tenths, a dialog all but its margins
        final room = full
            ? safeHeight
            : (sheet
                ? LayoutEngine.sheetMaxHeightShare * safeHeight
                : math.max(0.0, safeHeight - 2 * LayoutEngine.dialogMargin));
        final height = plan.height;
        showing.fits = height <= room + Placement.scrollTolerance;
        // What is around the frame where its space is wider or taller than it is: the message's own colour
        final frame = prepared.frames.first.plan;
        final fill = frame.fill;
        final colour = fill == 0 ? null : Color(fill);
        // A full-screen message fills the screen with one colour of its own (its own background, or its root's
        // one plain colour); without one (none, a gradient, a picture) the dimmed app stays around its column,
        // which takes the theme's surface
        final root = frame.blocks.isEmpty ? null : frame.blocks.first.style;
        final plain = frame.background != 0
            ? frame.background
            : root != null && root.gradient == null && root.backgroundImage == null ? root.background : 0;

        Widget message = SeenBoundary(
          key: showing.boundary,
          child: MessageBody(runtime: runtime, items: [prepared], showId: showing.showId, close: () => host.dismiss('action')),
        );
        // As wide as it was planned: a design frame is never wider than its widest, however wide the screen is
        // (it sits in the middle then, never stretched); a carousel takes the width it was planned for. Drawn
        // for another width for a moment (the new plan is on its way), it is scaled to the width it has now
        final planned = prepared.around.width;
        final own = prepared.frames.length == 1 ? math.min(planned, prepared.frames.first.plan.width) : planned;
        final wide = planned > 0 ? own * width / planned : own;
        message = SizedBox(width: wide, child: FittedBox(fit: BoxFit.fitWidth, alignment: Alignment.topCenter, child: message));
        if (!showing.fits) {
          // Taller than its room: it scrolls inside it and paints nothing outside it
          message = SizedBox(
            width: wide,
            height: room,
            child: ListView(padding: EdgeInsets.zero, primary: false, children: [message]),
          );
        }
        // A sheet and a dialog are as wide as their kind is in this window, the frame in the middle of them on
        // the message's own colour
        final surface = math.max(wide, full ? width : OverlayHost.surfaceOf(shape, safeWidth));
        if (surface > wide + 0.01) {
          message = SizedBox(width: surface, child: Align(alignment: Alignment.topCenter, heightFactor: 1, child: message));
          if (colour != null) message = ColoredBox(color: colour, child: message);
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
        Widget panel = Stack(clipBehavior: Clip.none, children: controls);
        if (sheet) {
          // What continues a sheet down to the edge of the screen, in the message's own colour
          panel = Column(mainAxisSize: MainAxisSize.min, children: [
            panel,
            SizedBox(width: surface, height: under, child: colour == null ? null : ColoredBox(color: colour)),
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
          panel = Padding(
            padding: EdgeInsets.only(left: pad.left, right: pad.right),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: SlideTransition(
                position: _slide,
                child: Transform.translate(offset: Offset(0, _drag), child: panel),
              ),
            ),
          );
        } else if (full) {
          panel = Padding(
            padding: EdgeInsets.only(left: pad.left, top: pad.top, right: pad.right, bottom: under),
            child: Align(alignment: Alignment.topCenter, child: panel),
          );
          panel = FadeTransition(opacity: _in, child: panel);
        } else {
          panel = Padding(
            padding: EdgeInsets.only(left: pad.left, top: pad.top, right: pad.right, bottom: under),
            child: Center(child: panel),
          );
          panel = FadeTransition(
            opacity: _in,
            child: ScaleTransition(scale: _grow, child: panel),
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
                    child: ExcludeSemantics(child: ColoredBox(color: full && plain != 0 ? Color(plain) : _dim)),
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

/// The note for a message made for a place: one line and one button, in a small card at the bottom of the
/// screen, inside its safe area. It dims nothing and takes no touch outside the card. It is drawn in the app's
/// colours and font as the add-on knows them, light or dark, with a text style of its own: it never takes the
/// one around the host (in a MaterialApp that is the framework's error style, underlined in yellow).
class _Note extends StatelessWidget {
  const _Note({required this.host, required this.note});

  final OverlayHost host;
  final PreviewNote note;

  @override
  Widget build(BuildContext context) {
    final runtime = host.runtime;
    final pad = MediaQuery.maybeOf(context)?.padding ?? EdgeInsets.zero;
    final scaler = ownTextScaler(context);
    final theme = note.theme ?? MessageTheme();
    final colours = runtime.around(context, 0).dark ? theme.dark : theme.light;
    void act() => Guard.call(GuardSite.touch, null, () {
          host.hideNote();
          note.onAction();
        });
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(pad.left + 12, 0, pad.right + 12, pad.bottom + 12),
        child: Semantics(
          container: true,
          liveRegion: true,
          onDismiss: host.hideNote,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Color(colours[2]),
              borderRadius: const BorderRadius.all(Radius.circular(12)),
              boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 12, offset: Offset(0, 4))],
            ),
            child: DefaultTextStyle(
              style: TextStyle(
                  inherit: false, color: Color(colours[3]), fontFamily: runtime.meter.family, fontSize: 14, height: 1.3),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(child: Text(note.text, textScaler: scaler)),
                  Semantics(
                    container: true,
                    button: true,
                    onTap: act,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      // The tap is the button's own (above): one node, read as the button with its words
                      excludeFromSemantics: true,
                      onTap: act,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                        child: Center(
                          widthFactor: 1,
                          heightFactor: 1,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Text(note.action,
                                style: TextStyle(color: Color(colours[0]), fontWeight: FontWeight.w700),
                                textScaler: scaler),
                          ),
                        ),
                      ),
                    ),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The largest text size the add-on's own words (the question, the preview note) take from the phone's setting.
const double ownTextScaleCap = 2.0;

/// The phone's text size for the add-on's own words, up to [ownTextScaleCap].
TextScaler ownTextScaler(BuildContext context) =>
    (MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling).clamp(maxScaleFactor: ownTextScaleCap);

/// The add-on's own question, in the middle of the screen over a dimmed app. It takes every touch, so nothing
/// behind it is reached; a touch beside it answers nothing. Its words are in the app's font and a text style of
/// their own, and each answer is one node for a screen reader, read as a button with its words.
class _Ask extends StatelessWidget {
  const _Ask({required this.host, required this.question});

  final OverlayHost host;
  final Question question;

  @override
  Widget build(BuildContext context) {
    final scaler = ownTextScaler(context);
    Widget button(String label, bool yes, {bool more = false}) {
      void tap() => Guard.call(GuardSite.touch, null, () => host.answer(yes, more: more));
      return Semantics(
        container: true,
        button: true,
        onTap: tap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // The tap is the button's own (above): one node, read as the button with its words
          excludeFromSemantics: true,
          onTap: tap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 64, minHeight: 44),
            child: Center(
              widthFactor: 1,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Text(label,
                    textScaler: scaler,
                    style: TextStyle(
                        fontWeight: FontWeight.w700, color: yes ? const Color(0xFF2563EB) : const Color(0xFF6B7280))),
              ),
            ),
          ),
        ),
      );
    }

    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: question.title,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        child: ColoredBox(
          color: const Color(0x73000000),
          // Taller than the screen with large text: it scrolls
          child: Center(
            child: SingleChildScrollView(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: DecoratedBox(
                    decoration:
                        const BoxDecoration(color: Color(0xFFFFFFFF), borderRadius: BorderRadius.all(Radius.circular(14))),
                    // A text style of its own: never the one around the host (a MaterialApp's is its error style)
                    child: DefaultTextStyle(
                      style: TextStyle(
                          inherit: false,
                          color: const Color(0xFF111827),
                          fontFamily: host.runtime.meter.family,
                          fontSize: 14,
                          height: 1.35),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 20, 12, 8),
                        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(question.title,
                              textScaler: scaler,
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                          const SizedBox(height: 8),
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: Text(question.text, textScaler: scaler),
                          ),
                          const SizedBox(height: 8),
                          Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: Wrap(alignment: WrapAlignment.end, children: [
                              button(question.no, false),
                              if (question.more case final String more) button(more, true, more: true),
                              button(question.yes, true),
                            ]),
                          ),
                        ]),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
