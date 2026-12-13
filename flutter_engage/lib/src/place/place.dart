import 'dart:async';

import 'package:flutter/widgets.dart';

import '../host/ambient.dart';
import '../host/visibility.dart';
import '../layout/model.dart' show CarouselSettings;
import '../runtime/extensions.dart';
import '../runtime/pipeline.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/log.dart';
import '../story/circles.dart';
import '../view/guarded.dart';
import 'body.dart';

/// A named place in one of the app's screens where a message made for it appears.
///
/// Empty, it takes no space at all: no height, no gap, no placeholder. A message is got ready for the place's
/// width first (off the screen, with every picture decoded), and only then does the place open to the
/// message's final height, in one step or one short animation, so nothing ever shows half-loaded and what is
/// below never jumps twice. The same message is drawn again where it is, as the same showing, when the width,
/// the language, the theme, light or dark or the text size changes. A result that arrives after the place has
/// left its screen is dropped.
class MessagePlace extends StatefulWidget {
  const MessagePlace(this.placeKey, {super.key});

  final String placeKey;

  @override
  State<MessagePlace> createState() => PlaceState();
}

class PlaceState extends State<MessagePlace>
    with SingleTickerProviderStateMixin, GuardedState<MessagePlace>
    implements PlaceHandle {
  final MessagesRuntime runtime = MessagesRuntime.instance;
  late final AnimationController _open;
  final GlobalKey _boundary = GlobalKey();
  final List<ScrollPosition> _scrolls = [];
  final List<MessageSession> _pending = [];

  /// The width the place has, in logical pixels; zero until its first layout.
  double _width = 0;

  /// What is drawn, and what it was drawn for.
  List<Prepared> _items = const [];

  /// What was withdrawn while it was on show, fading out.
  List<Prepared> _leaving = const [];
  CarouselSettings? _rotation;
  String _drawn = '';
  String _keys = '';
  int _showId = 0;
  ViewWatch? _watch;

  /// Waits for the moment what is drawn changes by the clock (a countdown that leaves at its end, a slide that
  /// starts or ends); [_ticks] counts those moments, so the same messages are drawn again after one.
  Timer? _change;
  int _ticks = 0;

  /// The page of the app's the place sits on; null when it sits on none.
  ModalRoute<dynamic>? _route;

  /// The circles of the place's stories, while it shows them, and the session that draws them (no message's
  /// showing: nobody is told they are up, and they are counted as no view).
  StoryRow? _row;
  MessageSession? _rowSession;
  int _generation = 0;
  bool _asking = false;
  bool _again = false;
  bool _warned = false;

  @override
  String get placeKey => widget.placeKey;

  /// The message has arrived: the place is open at its final height (a picture can be taken of it).
  bool get settled => _items.isNotEmpty && _open.isCompleted;

  @override
  void initState() {
    super.initState();
    // Made here, not when first used: a place that stayed empty must not make it while it is taken apart
    _open = AnimationController(vsync: this, duration: const Duration(milliseconds: 200))
      // The second on screen starts once the place is open (while it opens, most of the message is still cut
      // off): looked at when the frame that shows it open has been laid out
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _look();
        });
      });
    runtime.places.add(this);
    runtime.ambient.listen(_look);
    runtime.overlay.covering.addListener(_look);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    safely(() {
      // Told again whenever that page comes to the front or another covers it (a dialog or a sheet of the app's
      // own too): a place counts only while its page is the one in front
      _route = ModalRoute.of(context);
      for (final position in _scrolls) {
        position.removeListener(_scrolled);
      }
      _scrolls.clear();
      BuildContext? at = context;
      for (var i = 0; i < 4 && at != null; i++) {
        final scrollable = Scrollable.maybeOf(at);
        if (scrollable == null) break;
        _scrolls.add(scrollable.position..addListener(_scrolled));
        at = scrollable.context;
      }
      // Light or dark, the text size or the direction may have changed: drawn again if it would look different.
      // Or its page came back to the front: what can be seen is looked at again
      if (_width > 0) _soon(refresh);
      _soon(_look);
    });
  }

  @override
  void didUpdateWidget(MessagePlace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.placeKey != widget.placeKey) _soon(refresh);
  }

  @override
  void dispose() {
    _generation++;
    // What the place holds is given back whatever else goes wrong
    Guard.release(() {
      runtime.places.remove(this);
      _change?.cancel();
      runtime.ambient.unlisten(_look);
      runtime.overlay.covering.removeListener(_look);
      for (final position in _scrolls) {
        position.removeListener(_scrolled);
      }
      for (final session in _pending) {
        session.close();
      }
      _dropRow();
      if (_items.isNotEmpty) {
        // Its screen may only be rebuilt (a rotation, a list row scrolled away): the place that comes back
        // with the same messages takes this showing up again
        runtime.keepShowing(placeKey, _keys, _showId);
        _hide(_items, 'gone');
      }
    });
    _open.dispose();
    super.dispose();
  }

  void _soon(void Function() task) => Guard.later(() {
        if (mounted) task();
      });

  /// Asks again what to show. One question at a time; one that comes while another is on its way is asked
  /// right after it.
  @override
  void refresh() {
    if (!mounted) return;
    if (_asking) {
      _again = true;
      return;
    }
    _asking = true;
    Guard.async(GuardSite.callback, null, _refresh).whenComplete(() {
      _asking = false;
      if (_again && mounted) {
        _again = false;
        refresh();
      }
    });
  }

  Future<void> _refresh() async {
    if (_width <= 0) return;
    final generation = ++_generation;
    final source = runtime.source;
    PlaceContent? content;
    if (source != null && runtime.gate.mayShow && !Safety.tripped) content = await source.forPlace(placeKey);
    if (!mounted || generation != _generation) return;
    final row = content?.stories;
    if (row != null && row.circles.isNotEmpty) return _circles(row);
    if (_row != null) update(_dropRow);
    if (content == null || content.requests.isEmpty) return _empty('gone');
    final around = runtime.around(context, _width);
    final signature =
        '${[for (final request in content.requests) _lookOf(request)].join(';')}|${around.stamp}|$_ticks';
    if (signature == _drawn) return;
    final ready = <Prepared>[];
    if (content.requests.length > 1) {
      // The messages a place rotates are got ready together: they share the tallest one's height
      final sessions = [for (final request in content.requests) MessageSession(request.ref)];
      _pending.addAll(sessions);
      final prepared = await runtime.pipeline.prepareSeveral(sessions, content.requests, around);
      sessions.forEach(_pending.remove);
      if (!mounted || generation != _generation) {
        for (final session in sessions) {
          session.close();
        }
        return;
      }
      ready.addAll(prepared);
    } else {
      final request = content.requests.single;
      final session = MessageSession(request.ref);
      _pending.add(session);
      final prepared = await runtime.pipeline.prepare(session, request, around);
      _pending.remove(session);
      if (!mounted || generation != _generation) return session.close();
      if (prepared != null) ready.add(prepared);
    }
    // It can't be drawn (again): the place empties
    if (ready.isEmpty) return _empty('failed');
    _show(ready, content.rotation, signature);
  }

  /// Shows the circles of [row] in place of whatever the place showed. The same row again changes nothing.
  void _circles(StoryRow row) {
    final session = _rowSession;
    if (session != null && session.alive && _row?.key == row.key) return;
    if (_items.isNotEmpty) {
      _hide(_items, 'replaced');
      _closed();
      update(() => _items = const []);
    }
    _dropRow();
    // An error while the row is drawn ends its session, which empties the place
    final next = MessageSession(row.circles.first.ref);
    next.onHide = () {
      if (mounted && identical(_rowSession, next)) update(_dropRow);
    };
    update(() {
      _row = row;
      _rowSession = next;
    });
    _open.value = 1;
  }

  /// The circles go (the session that drew them gives their pictures back).
  void _dropRow() {
    final session = _rowSession;
    _row = null;
    _rowSession = null;
    if (session == null) return;
    session.onHide = null;
    session.close();
  }

  /// Everything that decides how a request is drawn, as one text: the message and its version, what its source
  /// names ([RenderRequest.look]), and what the request itself shows (words, direction, goals).
  static String _lookOf(RenderRequest request) => '${request.ref.key}|${request.look}|${request.rtl}|'
      '${Object.hashAll(request.texts.keys)}|${Object.hashAll(request.texts.values)}|${Object.hashAll(request.goalsDone)}|'
      '${Object.hashAll(request.images.keys)}|${Object.hashAll(request.images.values)}';

  void _show(List<Prepared> ready, CarouselSettings? rotation, String signature) {
    ErrorNet.install();
    final keys = [for (final item in ready) item.session.ref.key].join(',');
    final old = _items;
    final same = keys == _keys && old.isNotEmpty;
    for (final item in ready) {
      item.session.onHide = () => _lost(item);
      runtime.pipeline.shown(item.session);
    }
    if (same) {
      // Drawn again where it is: the same showing. Nothing is hidden and nothing new is shown
      update(() {
        _items = ready;
        _rotation = rotation;
        _drawn = signature;
      });
      _release(old);
      for (final item in ready) {
        runtime.tell((listener) => listener.onRedrawn(item.session.ref, _showId));
      }
    } else {
      final empty = old.isEmpty;
      if (!empty) _hide(old, 'replaced');
      final kept = runtime.takeShowing(placeKey, keys);
      _showId = kept ?? runtime.nextShowId();
      update(() {
        _items = ready;
        _rotation = rotation;
        _drawn = signature;
        _keys = keys;
      });
      // One step, or one short animation: never for a place that only came back, never with animations off
      if (empty && kept == null && !Ambient.stillness) {
        _open.forward(from: 0);
      } else {
        _open.value = 1;
      }
      for (final item in ready) {
        runtime.tell((listener) => listener.onShown(item.session.ref, _showId));
      }
      runtime.showings[_showId] = ShownHandle(_boundary, () => settled, _fits, () => _items);
      // A carousel message is one view however many slides are seen; the messages of a rotating place are
      // each counted by the carousel, while their slide is in front
      _watch = ready.length == 1
          ? ViewWatch(runtime, ready.first.session.ref, _showId, _fraction, hidden: _hidden)
          : null;
    }
    _waitForChange();
    // The second on screen starts once the message has arrived
    Guard.later(_look, const Duration(milliseconds: 280));
  }

  /// What is drawn may change by the clock alone: at that moment the place asks again and draws it as it is
  /// then (the same showing).
  void _waitForChange() {
    _change?.cancel();
    _change = null;
    var next = 0;
    for (final item in _items) {
      final at = item.plan.changesAtMs;
      if (at > 0 && (next == 0 || at < next)) next = at;
    }
    if (next == 0) return;
    final wait = (next - MsgClock.wallMs()).clamp(0, 3600 * 1000) + 20;
    _change = Guard.later(() {
      _change = null;
      if (!mounted) return;
      _ticks++;
      refresh();
    }, Duration(milliseconds: wait));
  }

  /// One of the messages on show ended by itself (it failed): it is taken out, and the place closes when
  /// nothing is left.
  void _lost(Prepared item) {
    if (!mounted || !_items.contains(item)) return;
    final left = [
      for (final other in _items)
        if (other != item) other,
    ];
    runtime.tell((listener) => listener.onHidden(item.session.ref, _showId, 'failed'));
    update(() => _items = left);
    if (left.isEmpty) _closed();
  }

  void _empty(String reason) {
    final items = _items;
    if (items.isEmpty) return;
    // A message withdrawn while it is on show fades out, unless animations are off or something went wrong; one
    // whose time ended goes at once
    final fade = reason == 'gone' &&
        _open.isCompleted &&
        !Ambient.stillness &&
        runtime.gate.mayShow &&
        !Safety.tripped &&
        items.every((item) => runtime.withdrawn.contains(item.session.ref.messageId));
    _hide(items, reason, release: !fade);
    update(() {
      _items = const [];
      if (fade) _leaving = items;
    });
    _closed(fade: fade);
    if (!fade) return;
    _open.reverse().whenCompleteOrCancel(() {
      _release(items);
      if (mounted && _leaving == items) update(() => _leaving = const []);
    });
  }

  void _closed({bool fade = false}) {
    _keys = '';
    _drawn = '';
    _change?.cancel();
    _change = null;
    if (!fade) _open.value = 0;
    _watch?.stop();
    _watch = null;
    runtime.showings.remove(_showId);
  }

  void _hide(List<Prepared> items, String reason, {bool release = true}) {
    final showId = _showId;
    for (final item in items) {
      runtime.tell((listener) => listener.onHidden(item.session.ref, showId, reason));
    }
    if (release) _release(items);
    _watch?.stop();
    _watch = null;
    runtime.showings.remove(_showId);
  }

  void _release(List<Prepared> items) {
    for (final item in items) {
      item.session.onHide = null;
      item.session.close();
    }
  }

  void _look() => safely(() => _watch?.look());

  /// Something scrolled. What can be seen is looked at now and again once the frame that follows has been laid
  /// out: only then are things where the scroll put them.
  void _scrolled() {
    _look();
    if (_lookAfterFrame) return;
    _lookAfterFrame = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _lookAfterFrame = false;
      if (mounted) _look();
    });
  }

  bool _lookAfterFrame = false;

  double _fraction() => mounted && TickerMode.of(context) && (_route?.isCurrent ?? true)
      ? visibleFraction(_boundary.currentContext?.findRenderObject() as RenderBox?)
      : 0;

  /// It lies where the screen is on the page in front, and can't be seen: in a tab that isn't shown, a panel
  /// that is closed.
  bool _hidden() =>
      mounted &&
      TickerMode.of(context) &&
      (_route?.isCurrent ?? true) &&
      withinScreen(_boundary.currentContext?.findRenderObject() as RenderBox?);

  /// The place holds all of its message: the app gave it the height.
  bool _fits() {
    final box = _boundary.currentContext?.findRenderObject();
    final own = context.findRenderObject();
    if (box is! RenderBox || own is! RenderBox || !box.hasSize || !own.hasSize) return false;
    return own.size.height + 0.5 >= box.size.height && own.size.width + 0.5 >= box.size.width;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) => guarded(null, () {
          final width = constraints.maxWidth;
          if (!width.isFinite || width <= 0) {
            // A parent that gives it no width (a row without a size for it): it can't know how wide to be
            if (!_warned) {
              _warned = true;
              if (MsgLog.on) MsgLog.d('place ${widget.placeKey}: no width to draw in');
            }
            return const SizedBox.shrink();
          }
          if ((width - _width).abs() > 0.5) {
            _width = width;
            _soon(refresh);
          }
          final row = _row;
          final rowSession = _rowSession;
          if (row != null && rowSession != null && rowSession.alive) {
            return StoryCircles(runtime: runtime, row: row, session: rowSession);
          }
          final leaving = _items.isEmpty;
          if (leaving && _leaving.isEmpty) return const SizedBox.shrink();
          final items = leaving ? _leaving : _items;
          Widget body = SeenBoundary(
            key: _boundary,
            child: MessageBody(
              runtime: runtime,
              items: items,
              rotation: _rotation,
              showId: _showId,
              // A message in a place stays after an action; only its own Close removes it
              close: () {},
            ),
          );
          // A banner or a card is drawn in a column 600 wide at most, in the middle of a wider place. A design
          // frame narrower than that column sits in the middle of it, on the message's own colour; beside the
          // column nothing is drawn (the app's screen shows)
          final first = items.first;
          if (items.length == 1 && first.frames.length == 1 && first.plan.carousel == null) {
            final frame = first.frames.first.plan;
            if (frame.fill != 0 && first.plan.slideWidth > frame.width + 0.01) {
              body = ColoredBox(
                color: Color(frame.fill),
                child: SizedBox(
                  width: first.plan.slideWidth,
                  child: Align(alignment: Alignment.topCenter, heightFactor: 1, child: body),
                ),
              );
            }
          }
          final shown = SizeTransition(
            sizeFactor: _open,
            axisAlignment: -1,
            child: Align(alignment: Alignment.topCenter, heightFactor: 1, child: body),
          );
          return leaving ? IgnorePointer(child: FadeTransition(opacity: _open, child: shown)) : shown;
        }),
      );
}
