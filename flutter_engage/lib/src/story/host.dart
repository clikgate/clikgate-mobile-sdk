import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart' show HitTestResult, PointerEvent;
import 'package:flutter/rendering.dart' show RenderMetaData;
import 'package:flutter/widgets.dart';

import '../host/ambient.dart';
import '../host/visibility.dart';
import '../layout/engine.dart';
import '../layout/model.dart' show Limits;
import '../layout/screens.dart';
import '../runtime/extensions.dart';
import '../runtime/pipeline.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/reasons.dart';
import '../trust/actions.dart';
import '../view/guarded.dart';
import '../view/surface.dart';
import 'clock.dart';
import 'gestures.dart';

/// One part of a story: a full-screen message of its own, and how long it stays.
class StoryPart {
  const StoryPart(this.id, this.build, {this.durationMs = 0});

  final String id;

  /// Milliseconds the part stays; 0 for the usual 5 seconds. Kept between 3 and 15 seconds.
  final int durationMs;

  /// Everything needed to draw the part as things are now (the language, the theme), as a full-screen message
  /// read from the story's own signed text, or null to give the story up. Called again whenever the part is
  /// drawn: once before the story opens, when the part comes up, and after the window, the text size or light
  /// and dark changed.
  final RenderRequest? Function() build;
}

/// One story: a message of its own, of 1 to [Limits.maxParts] parts.
class Story {
  const Story(this.ref, this.parts, {this.seen = false, this.allowed, this.label});

  final MessageRef ref;
  final List<StoryPart> parts;

  /// The person has seen it before: it is not what opens by itself after another story.
  final bool seen;

  /// Asked as the story is about to come up (it has been got ready by then, and the app may have moved on):
  /// false gives it up without a report. Not asked for a story that follows another one of its row.
  final bool Function()? allowed;

  /// What a screen reader calls the story.
  final String? label;
}

/// The stories of one row, in the row's order, and the one to open.
class StoryRequest {
  const StoryRequest(this.stories, {this.start = 0, this.onClosed});

  final List<Story> stories;
  final int start;

  /// Told once, when nothing of the row is up or on its way any more, with the way the last story went:
  /// `close`, `back`, `swipe`, `action`, `end`, `gone`, `failed`, `given_up`.
  final void Function(String reason)? onClosed;
}

/// One part, got ready for a width: its own session holds its pictures.
class _Slot {
  _Slot(this.index, this.session);

  final int index;
  final MessageSession session;
  Prepared? prepared;

  /// The turn ([StoryShowing._turn]) this part is wanted for; -1 for a part made ahead that nobody waits for yet.
  int turn = -1;

  /// Given up by the host itself (replaced, not needed any more): its end means nothing.
  bool dropped = false;
}

/// A story that is up, or on its way up.
class StoryShowing implements StoryTouches, StoryControls {
  StoryShowing._(this._host, this.stories, this.at, this.showId, this.session, this._row)
      : story = stories[at],
        _lean = _host.runtime.memory?.lowMemory ?? true {
    clock = StoryClock(
      () => MsgClock.micros() ~/ 1000,
      (task, ms) => Guard.later(task, Duration(milliseconds: ms), session),
      () => _host._forward(this),
      _told,
    );
    gestures = StoryGestures(this, (task, ms) => Guard.later(task, Duration(milliseconds: ms), session));
  }

  final StoryHost _host;
  final List<Story> stories;
  final int at;
  final int showId;

  /// Owns the story's frame: when it ends, however it ends, the frame goes and the screen is the app's again.
  final MessageSession session;
  final _Row _row;
  final Story story;
  late final StoryClock clock;
  late final StoryGestures gestures;

  /// Its frame on the screen, and the layer around the part that is up (for a picture of it).
  final GlobalKey<State<StatefulWidget>> frame = GlobalKey<State<StatefulWidget>>();
  final GlobalKey boundary = GlobalKey();

  /// Told when the part that is up changed, so the frame draws it; how far the story is pulled down; and how
  /// the story is getting on, for whoever draws its progress.
  final CalmNotifier<int> changes = CalmNotifier<int>(0);
  final CalmNotifier<double> pulled = CalmNotifier<double>(0);
  final CalmNotifier<StoryProgress> progress = CalmNotifier<StoryProgress>(const StoryProgress(0, 1, 0, 0, false, false));

  /// Where parts are planned for: the column's width and what the phone's settings say.
  Surroundings _around = const Surroundings(0, 1, 1, false);

  /// The part that is up (-1 before the first), and its slot.
  int part = -1;
  _Slot? _current;

  /// A part being got ready, or ready and not up: the one wanted, or the one made ahead.
  _Slot? _ahead;

  /// The part to bring up, while [_arriving], and where its time starts.
  int _wanted = 0;
  bool _arriving = false;
  int _startAt = 0;

  /// Counts the times a part was asked for: only the part asked for last comes up.
  int _turn = 0;

  /// Its frame is on the screen.
  bool up = false;
  int _reached = -1;
  bool _watched = false;

  /// No part is made ahead: a phone with little memory.
  final bool _lean;

  /// The widgets around the story say that nothing should move by itself.
  bool _still = false;
  bool leaving = false;
  String reason = StoryHost.gone;

  /// The story of the same row that is up and makes way once this one is; and whether this one was gone back to.
  StoryShowing? _replacing;
  bool _backward = false;

  /// Parts don't move on by themselves.
  bool assist = false;

  /// The part that is up is whole in the window: nothing of it has to be scrolled to.
  bool fits = true;
  ViewWatch? _watch;

  /// The part that is up, ready to draw; null before the first one.
  Prepared? get prepared => _current?.prepared;

  /// What marks the part that is up, for the widgets that keep something for it (how far it is scrolled).
  Object? get partKey => _current;

  /// The part the person is at: the one coming up, else the one that is up.
  int get here => _arriving ? _wanted : part;

  /// A tap on a button or a tappable block of the part that is up.
  void act(String? blockId) => _host._act(this, blockId);

  void _told() {
    if (part < 0) return;
    progress.value = StoryProgress(part, story.parts.length, clock.durationMs, clock.elapsedMs, clock.running, assist);
  }

  // What the person did (see [StoryGestures])

  @override
  void hold(bool down) => down ? clock.pause(Pause.hold) : clock.resume(Pause.hold | Pause.action);

  @override
  void tap(bool forward) {
    clock.resume(Pause.action);
    forward ? _host._forward(this) : _host._backward(this);
  }

  @override
  void pull(double dy) {
    pulled.value = dy;
    dy > 0 ? clock.pause(Pause.drag) : clock.resume(Pause.drag);
  }

  @override
  void pulledAway() => _host.dismiss(StoryHost.swipe);

  @override
  void side(bool forward) => _host._side(this, forward);

  @override
  void back() => _host.dismiss(StoryHost.backed);

  // The story's own controls

  @override
  void next() => tap(true);

  @override
  void previous() => tap(false);

  @override
  void close() => _host.dismiss(StoryHost.closed);
}

/// What the stories of one row share while the row is open.
class _Row {
  _Row(this.onClosed);

  final void Function(String reason)? onClosed;

  /// The keys of the stories opened since the row was opened.
  final Set<String> seenNow = {};

  /// How the story of the row that was up last went.
  String? last;
}

/// The story player: shows one story at a time over the app, part after part, and takes it away again without
/// leaving anything behind.
///
/// - **Where:** in the host widget's own overlay, like a pop-up message, and never as a page of the app's
///   navigator. A story and a pop-up are never up together.
/// - **All or nothing:** a story opens only when every one of its parts can be drawn as things are: each is
///   checked, its buttons pass the action check and its pictures are on the phone. The switches that stop every
///   message stop a story too, at every part.
/// - **Time:** a part stays for its time, then the next one comes up. The time stands still while a finger is
///   held on the story, while it is pulled, after a tap on a button (until the next touch on the story), while
///   the app is not in front, while the keyboard is up, and while a part is being got ready or drawn again.
///   With animations off on the phone, or a screen reader in use, parts never move on by themselves.
/// - **After the last part** the next story of the row that the person hasn't seen opens; when there is none,
///   the story closes. A swipe sideways goes to the next or the previous story of the row.
/// - **Memory:** only the part that is up and the one after it hold decoded pictures, each decoded at the size
///   it is shown and counted against the same limits as any message. A part's pictures are given back as soon
///   as it is replaced. On a phone with little memory, and for a while after the phone said memory is short,
///   no part is made ahead; when memory is short the story goes, like every message.
/// - **The window changes** (the phone turns, split screen, a resized window, the text size, light or dark):
///   the part that is up is planned again and swapped in, its time kept. It is the same showing.
/// - **A part that fails** ends the story (reported once, with its reason): nothing is shown half.
class StoryHost {
  StoryHost(this.runtime);

  final MessagesRuntime runtime;

  static const String closed = 'close';
  static const String backed = 'back';
  static const String action = 'action';
  static const String swipe = 'swipe';

  /// The last part of the last story ran out, or the person went on past it.
  static const String end = 'end';

  /// The story made way for the next, or the previous, story of its row.
  static const String next = 'next';
  static const String previous = 'previous';

  /// The host widget went, an off switch, or the story failed.
  static const String gone = 'gone';

  /// The story that is up.
  final CalmNotifier<StoryShowing?> shown = CalmNotifier<StoryShowing?>(null);
  StoryShowing? _preparing;

  /// True while a story is up or about to be.
  bool get showing => shown.value != null || _preparing != null;

  /// True while a story's frame is on the screen.
  bool get covering => shown.value != null;

  /// The story that is up and not on its way out.
  MessageRef? get current {
    final p = shown.value;
    return p == null || p.leaving ? null : p.story.ref;
  }

  /// How many parts hold decoded pictures right now (never more than two for the story that is up).
  int get partsHeld {
    var held = 0;
    for (final p in [shown.value, _preparing]) {
      if (p == null) continue;
      if (p._current?.prepared != null) held++;
      if (p._ahead?.prepared != null) held++;
    }
    return held;
  }

  /// True when a story could open right now: a host widget is in the tree, nothing else is over the app or on
  /// its way, the app is in front, messages may show, and the keyboard is down.
  bool canShow() => !showing && runtime.overlay.canShow();

  /// Opens [request]'s story over the app. False when it can't open now ([canShow]); a story that has nowhere
  /// to go because the app has no host widget is reported once.
  bool show(StoryRequest request) => Guard.run(GuardSite.present, null, false, () {
        if (request.start < 0 || request.start >= request.stories.length) return false;
        if (runtime.overlay.host == null) {
          Safety.note(request.stories[request.start].ref, SkipReason.hostUnavailable);
          return false;
        }
        if (!canShow()) return false;
        return _open(request.stories, request.start, null, _Row(request.onClosed));
      });

  /// Closes the story that is up ([reason] goes to whoever listens). One on its way is given up.
  void dismiss(String reason) {
    final p = shown.value;
    if (p != null && !p.leaving) {
      p.leaving = true;
      p.reason = reason;
      p.session.close();
    }
    final coming = _preparing;
    if (coming != null) {
      coming.reason = 'given_up';
      coming.session.close();
    }
  }

  /// The host widget left the tree: the story goes with it, on the next turn (this is called while the tree is
  /// taken apart).
  void hostGone() {
    if (showing) Guard.always(() => dismiss(gone));
  }

  // ------------------------------------------------------------------------------------------- opening

  /// [replace]: the story of the same row that is up and makes way once this one is.
  bool _open(List<Story> all, int at, StoryShowing? replace, _Row row, {bool backward = false}) {
    final state = runtime.overlay.host;
    final window = state?.window;
    final story = all[at];
    if (state == null || window == null) return false;
    if (story.parts.isEmpty || story.parts.length > Limits.maxParts) {
      Safety.note(story.ref, SkipReason.limitExceeded);
      return false;
    }
    final session = MessageSession(story.ref);
    final p = StoryShowing._(this, all, at, runtime.nextShowId(), session, row)
      .._around = runtime.around(state.context, columnOf(window.width))
      .._replacing = replace
      .._backward = backward;
    session.onHide = () => _remove(p);
    _preparing = p;
    unawaited(Guard.async<void>(GuardSite.plan, session, () => _vet(p)));
    return true;
  }

  /// The width a story's parts are planned for in a window [windowWidth] wide: a column in its middle, 600 at
  /// most.
  static double columnOf(double windowWidth) => math.max(1, math.min(windowWidth, LayoutEngine.columnMaxWidth));

  /// Only a story that can be shown whole starts: every part is looked at as it would be drawn now.
  Future<void> _vet(StoryShowing p) async {
    for (final part in p.story.parts) {
      final request = Guard.run<RenderRequest?>(GuardSite.callback, p.session, null, part.build);
      if (request == null || !await runtime.pipeline.vet(p.session, request, p._around) || _preparing != p) {
        // (A part that can't be drawn has ended the session with its reason)
        return p.session.close();
      }
    }
    _go(p, 0);
  }

  // ------------------------------------------------------------------------------------------- parts

  /// Brings part [index] up: now when it is ready, else as soon as it is. Its time starts at [elapsed].
  void _go(StoryShowing p, int index, [int elapsed = 0]) {
    if (p.leaving || !p.session.alive) return;
    p
      .._wanted = index
      .._arriving = true
      .._turn += 1
      .._startAt = elapsed;
    p.clock.pause(Pause.loading);
    final made = p._ahead;
    if (made != null && made.index == index && made.turn < 0) {
      // Made ahead: up at once when it is ready, else as soon as it is
      made.turn = p._turn;
      // It was set aside with nothing of it being drawn: noted as being drawn again before it goes up
      if (made.prepared != null) {
        unawaited(runtime.pipeline.wake(made.session).then((ok) {
          if (ok && !made.dropped) Guard.call(GuardSite.present, made.session, () => _arrive(p, made));
        }));
      }
      return;
    }
    _drop(p, made);
    _load(p, index, p._turn);
  }

  /// Gets part [index] ready: planned for the width now, its pictures decoded for the size they are shown.
  void _load(StoryShowing p, int index, int turn) {
    final slot = _Slot(index, MessageSession(p.story.ref))..turn = turn;
    slot.session.onHide = () => _lost(p, slot);
    p._ahead = slot;
    final request = Guard.run<RenderRequest?>(GuardSite.callback, slot.session, null, p.story.parts[index].build);
    if (request == null) return slot.session.close();
    unawaited(runtime.pipeline.prepare(slot.session, request, p._around).then((prepared) {
      Guard.call(GuardSite.present, slot.session, () {
        if (prepared == null) return slot.session.close();
        slot.prepared = prepared;
        if (identical(p._ahead, slot) && p._arriving && slot.turn == p._turn) return _arrive(p, slot);
        // Made ahead: nothing of it is drawn until the story gets to it
        runtime.pipeline.rest(slot.session);
      });
    }));
  }

  void _arrive(StoryShowing p, _Slot slot) {
    if (p.leaving || !p.session.alive || !p._arriving || slot.turn != p._turn) return _drop(p, slot);
    if (!p.up && !_put(p)) return _drop(p, slot);
    if (identical(p._ahead, slot)) p._ahead = null;
    final old = p._current;
    p
      .._current = slot
      ..part = slot.index
      .._arriving = false
      ..fits = true;
    // The part that was up is no longer drawn, so its pictures go back
    if (!identical(old, slot)) _drop(p, old);
    runtime.pipeline.shown(slot.session);
    final first = slot.index > p._reached;
    if (first) p._reached = slot.index;
    final each = p.story.parts[slot.index];
    runtime.tell(
        (listener) => listener.onStoryPart(p.story.ref, p.showId, each.id, slot.index, p.story.parts.length, first));
    _assist(p);
    p.clock.start(StoryClock.duration(each.durationMs), p._startAt);
    p._startAt = 0;
    p.clock.resume(Pause.loading);
    p.changes.value++;
    _preload(p);
  }

  /// Parts move on by themselves only when the phone's settings let things move by themselves.
  void _assist(StoryShowing p, [bool? still]) {
    if (still != null) p._still = still;
    final assist = p._still || Ambient.stillness || Ambient.screenReader;
    final changed = assist != p.assist;
    p.assist = assist;
    p.clock.auto = !assist;
    if (changed) p._told();
  }

  /// Gets the part after the one that is up ready ahead of time, when memory allows.
  void _preload(StoryShowing p) {
    if (p._lean || p._ahead != null || p.leaving) return;
    // For a while after the phone said memory is short, nothing is made ahead
    if (runtime.memory?.tight ?? true) return;
    final index = p.part + 1;
    if (index < p.story.parts.length) _load(p, index, -1);
  }

  /// Gives [slot] up: its pictures go back to the image memory.
  void _drop(StoryShowing p, _Slot? slot) {
    if (slot == null) return;
    slot.dropped = true;
    if (identical(p._ahead, slot)) p._ahead = null;
    slot.session.close();
  }

  /// [slot]'s session ended. Not by the host's own doing: it failed, or everything was taken down.
  void _lost(StoryShowing p, _Slot slot) {
    if (slot.dropped) return;
    final wanted = p._arriving && slot.turn == p._turn;
    if (identical(p._ahead, slot)) p._ahead = null;
    // The part that is up, or the one the story is waiting for: the story can't go on. A part made ahead that
    // failed ends the story when the story gets to it (it is not tried twice)
    if (identical(p._current, slot) || wanted) _end(p);
  }

  void _end(StoryShowing p) {
    if (!p.session.alive) return;
    p.reason = p.up ? gone : 'failed';
    p.session.close();
  }

  // ------------------------------------------------------------------------------------------- moving on

  void _forward(StoryShowing p) {
    if (!identical(p, shown.value) || p.leaving) return;
    final index = p.here + 1;
    if (index < p.story.parts.length) return _go(p, index);
    p._watched = true;
    // The next story of the row that the person hasn't seen; when there is none, the story closes
    var following = p.at + 1;
    while (following < p.stories.length &&
        (p.stories[following].seen || p._row.seenNow.contains(p.stories[following].ref.key))) {
      following++;
    }
    following < p.stories.length ? _switch(p, following, next) : dismiss(end);
  }

  void _backward(StoryShowing p) {
    if (!identical(p, shown.value) || p.leaving) return;
    final index = p.here - 1;
    if (index >= 0) return _go(p, index);
    // The first part of the first story starts again
    p.at > 0 ? _switch(p, p.at - 1, previous) : _go(p, 0);
  }

  void _side(StoryShowing p, bool forward) {
    if (!identical(p, shown.value) || p.leaving) return;
    if (!forward) {
      if (p.at > 0) _switch(p, p.at - 1, previous);
    } else if (p.at + 1 < p.stories.length) {
      _switch(p, p.at + 1, next);
    } else {
      dismiss(end);
    }
  }

  /// Opens story [at] of the row in place of [p]: [p] stays up, its time standing still, until the other is.
  void _switch(StoryShowing p, int at, String reason) {
    if (p.leaving || _preparing != null) return;
    p.clock.pause(Pause.loading);
    p.reason = reason;
    if (_open(p.stories, at, p, p._row, backward: reason == previous)) return;
    // A story of the row that can't be opened: going on, the row has ended; going back, this one stays
    reason == previous ? p.clock.resume(Pause.loading) : dismiss(end);
  }

  void _act(StoryShowing p, String? blockId) {
    final prepared = p.prepared;
    if (!identical(p, shown.value) || p.leaving || prepared == null || blockId == null) return;
    // A tap on a button stops the part's time, until the next touch on the story
    p.clock.pause(Pause.action);
    final closes = prepared.frames.first.actions[blockId]?.kind == ActionKind.close;
    final acted = runtime.act(prepared, 0, blockId, p.showId, () => dismiss(closes ? closed : action),
        partId: p.story.parts[p.part].id);
    if (!acted) p.clock.resume(Pause.action);
  }

  // ------------------------------------------------------------------------------------------- the frame

  /// Puts [p]'s frame on the screen, as its first part is ready. False when it can't go up (the story has
  /// ended).
  bool _put(StoryShowing p) {
    final state = runtime.overlay.host;
    final old = p._replacing;
    final allowed = p.story.allowed;
    // The last moment to say no: the app may have moved on while the story was got ready, and a story that
    // follows another of its row is asked like the first
    if (state == null ||
        !state.mounted ||
        runtime.overlay.busy ||
        !runtime.gate.mayShow ||
        !runtime.ambient.inFront ||
        (old == null && state.keyboardUp) ||
        (allowed != null && !Guard.run<bool>(GuardSite.callback, p.session, false, allowed))) {
      if (p.session.alive) {
        p.reason = 'given_up';
        p.session.close();
      }
      return false;
    }
    if (!p.session.alive) return false;
    ErrorNet.install();
    p.up = true;
    if (identical(_preparing, p)) _preparing = null;
    p._row.seenNow.add(p.story.ref.key);
    final first = shown.value == null;
    shown.value = p;
    // The story this one follows goes only now that this one is in
    p._replacing = null;
    old?.session.close();
    if (first) {
      runtime.overlay.covering.value = true;
      runtime.overlay.holdBack();
      runtime.ambient
        ..unlisten(_ambient)
        ..listen(_ambient);
    }
    runtime.showings[p.showId] = ShownHandle(p.boundary, () => !p.leaving, () => p.fits, () {
      final prepared = p.prepared;
      return prepared == null ? const [] : [prepared];
    });
    runtime.tell((listener) => listener.onShown(p.story.ref, p.showId));
    final watch = p._watch = ViewWatch(runtime, p.story.ref, p.showId, () => p.up ? 1 : 0, popup: true);
    Guard.later(watch.look, const Duration(milliseconds: 80), p.session);
    return p.session.alive;
  }

  /// Takes [p]'s frame away and gives the screen back. Runs when its session ends, however it ends: first what
  /// makes it gone for the screen and the app (nothing here can fail), then what is told about it.
  void _remove(StoryShowing p) {
    p.clock.stop();
    p.gestures.cancel();
    final part = p.part;
    _drop(p, p._current);
    _drop(p, p._ahead);
    p._current = null;
    final wasUp = p.up;
    p.up = false;
    if (identical(shown.value, p)) shown.value = null;
    if (identical(_preparing, p)) _preparing = null;
    p._watch?.stop();
    runtime.showings.remove(p.showId);
    final old = p._replacing;
    p._replacing = null;
    if (shown.value == null) {
      runtime.ambient.unlisten(_ambient);
      if (!runtime.overlay.busy) {
        runtime.overlay.covering.value = false;
        runtime.overlay.giveBack();
      }
    }
    // (The frame may still be listening for a moment: its notifiers are let go once it has gone)
    Guard.always(() {
      p.changes.dispose();
      p.pulled.dispose();
      p.progress.dispose();
    });
    if (wasUp) {
      p._row.last = p.reason;
      final id = part >= 0 && part < p.story.parts.length ? p.story.parts[part].id : null;
      runtime.tell((listener) => listener.onStoryLeft(p.story.ref, p.showId, id, part, p.reason, p._watched));
      runtime.tell((listener) => listener.onHidden(p.story.ref, p.showId, p.reason));
    }
    if (old != null && identical(shown.value, old) && !old.leaving) {
      // A story that was to follow another and never came up. Going on, the row has ended, so the one still up
      // closes too; going back, the one that is up stays
      if (p._backward) {
        old.clock.resume(Pause.loading);
      } else {
        old
          ..leaving = true
          ..reason = end;
        old.session.close();
      }
      return;
    }
    if (!showing) {
      final told = p._row.onClosed;
      final reason = p._row.last ?? (p.reason == gone ? 'failed' : p.reason);
      if (told != null) Guard.call(GuardSite.callback, null, () => told(reason));
    }
  }

  // ------------------------------------------------------------------------------------------- the window

  /// What the frame found when it was built: the column's width and the phone's settings as they are now,
  /// whether the keyboard is up, and whether things may move by themselves.
  void _seen(StoryShowing p, Surroundings around, bool keyboard, bool still) {
    if (!identical(shown.value, p) || p.leaving) return;
    keyboard ? p.clock.pause(Pause.keyboard) : p.clock.resume(Pause.keyboard);
    _assist(p, still);
    if (around.stamp == p._around.stamp) return;
    // The window, the text size or light and dark changed: the part is drawn again as it is built now, its time
    // kept. What was made ahead was made for how things were
    p._around = around;
    if (p.part < 0) return;
    _drop(p, p._ahead);
    p._arriving ? _go(p, p._wanted, p._startAt) : _go(p, p.part, p.clock.elapsedMs);
  }

  /// The app came to the front or left it, or the phone's settings for motion and screen readers changed.
  void _ambient() {
    final p = shown.value;
    if (p == null) return;
    if (runtime.ambient.inFront) {
      _assist(p);
      p.clock.resume(Pause.away);
      p._watch?.look();
    } else {
      p.clock.pause(Pause.away);
      p.gestures.cancel();
    }
  }
}

/// Wraps what takes a tap of its own over a story (the close button, next and back): a touch that starts on it
/// is never read as a tap or a hold on the story.
class StoryControl extends StatelessWidget {
  const StoryControl({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => MetaData(metaData: tapMarker, child: child);
}

/// The one frame that covers the screen while a story is up; the parts are swapped inside it, so a finger that
/// is down, the story's own controls and a screen reader's place stay across parts.
class StoryFrame extends StatefulWidget {
  const StoryFrame({super.key, required this.host, required this.showing});

  final StoryHost host;
  final StoryShowing showing;

  @override
  State<StoryFrame> createState() => _StoryFrameState();
}

class _StoryFrameState extends State<StoryFrame> with GuardedState<StoryFrame> {
  final ScrollController _scroll = ScrollController();
  final FocusScopeNode _scope = FocusScopeNode(debugLabel: 'clikgate story');
  FocusNode? _before;
  bool _telling = false;

  /// A swipe in from this far inside the edge closes the story, where the phone has no Back of its own.
  static const double _backEdge = 20;

  StoryShowing get _p => widget.showing;

  @override
  void initState() {
    super.initState();
    _before = FocusManager.instance.primaryFocus;
    WidgetsBinding.instance.addPostFrameCallback((_) => safely(() {
          if (mounted) _scope.requestFocus();
        }));
  }

  @override
  void dispose() {
    _scroll.dispose();
    _scope.dispose();
    Guard.release(() {
      final before = _before;
      // Focus goes back where it was, when that is still on the screen
      if (before != null && before.context != null) (before.enclosingScope ?? before).requestFocus();
    });
    super.dispose();
  }

  /// Tells the host what this build found, once the frame is done (never from inside it).
  void _tell(Surroundings around, bool keyboard, bool still) {
    if (_telling) return;
    _telling = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _telling = false;
      if (mounted) safely(() => widget.host._seen(_p, around, keyboard, still), _p.session);
    });
  }

  bool _onControl(PointerEvent event) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, event.position, event.viewId);
    for (final entry in result.path) {
      final target = entry.target;
      if (target is RenderMetaData && identical(target.metaData, tapMarker)) return true;
    }
    return false;
  }

  void _touch(void Function() body) {
    if (_p.leaving || !_p.up) return;
    Guard.call(GuardSite.touch, _p.session, body);
  }

  @override
  Widget build(BuildContext context) {
    final p = _p;
    return guarded(p.session, () {
      final runtime = widget.host.runtime;
      final media = MediaQuery.maybeOf(context);
      final pad = media?.padding ?? EdgeInsets.zero;
      final keyboard = media?.viewInsets.bottom ?? 0;
      final still = (media?.disableAnimations ?? false) || (media?.accessibleNavigation ?? false);
      return LayoutBuilder(
        builder: (context, constraints) => guarded(p.session, () {
          final screen = constraints.biggest;
          // The window's own space, inside the system's bars and cut-outs: never the device's size
          final column = StoryHost.columnOf(screen.width - pad.left - pad.right);
          final under = math.max(pad.bottom, keyboard);
          final room = math.max(0.0, screen.height - pad.top - under);
          _tell(runtime.around(context, column), keyboard > 0, still);
          final inside = EdgeInsets.only(left: pad.left, top: pad.top, right: pad.right, bottom: under);
          final gestures = p.gestures
            ..width = screen.width
            ..height = screen.height
            ..backEdge = defaultTargetPlatform == TargetPlatform.iOS ? _backEdge : 0;
          final chrome = runtime.storyChrome;
          final content = ValueListenableBuilder<int>(
            valueListenable: p.changes,
            builder: (context, _, __) => guarded(p.session, () => _part(context, p, column, room, inside)),
          );
          return Semantics(
            scopesRoute: true,
            namesRoute: true,
            explicitChildNodes: true,
            label: p.story.label ?? runtime.words['story'] ?? 'Story',
            child: FocusScope(
              node: _scope,
              // Every touch on the story is the story's: nothing reaches the app underneath
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (event) => _touch(() => gestures.down(event.pointer, event.localPosition.dx,
                    event.localPosition.dy, event.timeStamp.inMilliseconds, _onControl(event))),
                onPointerMove: (event) => _touch(() => gestures.move(event.pointer, event.localPosition.dx,
                    event.localPosition.dy, !_scroll.hasClients || _scroll.offset <= 0)),
                onPointerUp: (event) => _touch(() => gestures.up(
                    event.pointer, event.localPosition.dx, event.localPosition.dy, event.timeStamp.inMilliseconds)),
                onPointerCancel: (event) => _touch(() => gestures.cancel(event.pointer)),
                child: ValueListenableBuilder<double>(
                  valueListenable: p.pulled,
                  // Pulled down, the story follows the finger
                  builder: (_, dy, child) => dy == 0 ? child! : Transform.translate(offset: Offset(0, dy), child: child),
                  child: Stack(children: [
                    Positioned.fill(child: content),
                    if (chrome != null)
                      Positioned.fill(
                        child: Padding(
                          padding: inside,
                          child: Align(
                            alignment: Alignment.topCenter,
                            child: SizedBox(
                              width: column,
                              height: room,
                              child: guarded(p.session, () => chrome.build(context, StoryView(p.story.ref, p.progress, p))),
                            ),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
            ),
          );
        }),
      );
    });
  }

  /// The part that is up: its colour over the whole window, and its frame at the top of a column in the middle,
  /// scrolling when it is taller than the window.
  Widget _part(BuildContext context, StoryShowing p, double column, double room, EdgeInsets inside) {
    final prepared = p.prepared;
    if (prepared == null) return const SizedBox.expand();
    final plan = prepared.frames.first.plan;
    final marker = p.partKey;
    // The sides of a tap follow the story's own language
    p.gestures.rtl = prepared.request.rtl;
    Widget part = SeenBoundary(
      key: p.boundary,
      child: MessageSurface(
          key: ObjectKey(marker),
          prepared: prepared,
          frame: 0,
          onTap: p.act,
          onHold: (held) => held ? p.clock.pause(Pause.answer) : p.clock.resume(Pause.answer)),
    );
    // As wide as it was planned, a design frame never wider than its widest. Drawn for another width for a
    // moment (the new plan is on its way), it is scaled to the width it has now
    final planned = prepared.around.width;
    final own = math.min(planned, plan.width);
    final wide = planned > 0 ? own * column / planned : own;
    p.fits = (own > 0 ? plan.height * wide / own : plan.height) <= room + Placement.scrollTolerance;
    part = SizedBox(width: wide, child: FittedBox(fit: BoxFit.fitWidth, alignment: Alignment.topCenter, child: part));
    if (!p.fits) {
      // Taller than the window: it scrolls inside it, from its top
      part = SizedBox(
        width: wide,
        height: room,
        child: ScrollConfiguration(
          behavior: const ScrollBehavior().copyWith(overscroll: false, scrollbars: false),
          child: ListView(
            key: ObjectKey(marker),
            controller: _scroll,
            physics: const ClampingScrollPhysics(),
            padding: EdgeInsets.zero,
            primary: false,
            children: [part],
          ),
        ),
      );
    }
    return Stack(children: [
      Positioned.fill(child: ExcludeSemantics(child: ColoredBox(color: Color(plan.fill)))),
      Positioned.fill(child: Padding(padding: inside, child: Align(alignment: Alignment.topCenter, child: part))),
    ]);
  }
}
