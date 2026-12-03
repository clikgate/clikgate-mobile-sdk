import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/semantics.dart' show SemanticsService;
import 'package:flutter/widgets.dart';

import '../host/ambient.dart';
import '../host/visibility.dart';
import '../layout/model.dart' show CarouselSettings;
import '../runtime/pipeline.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../view/guarded.dart';
import '../view/surface.dart';

/// One slide: a frame of a prepared message.
class CarouselPage {
  const CarouselPage(this.prepared, this.frame);

  final Prepared prepared;
  final int frame;

  String? get slideId => prepared.frames[frame].plan.slideId;
}

/// The carousel: slides people swipe through, which also move by themselves.
///
/// The framework's own pager does the swiping, so it feels as every pager in a Flutter app does. Every slide
/// has the height of the tallest one, so the place never changes height between slides; only the slides near
/// the one in front exist as widgets.
///
/// One timer moves the slides, and only while every one of these holds: the carousel moves by itself, it has
/// more than one slide, at least half of it is on screen, its page is the one in front, the app is in front, no
/// pop-up is open, animations aren't switched off, no screen reader is on, no keyboard, switch or screen reader
/// focus is inside it, and nobody is touching it (it starts again five seconds after a touch). When any of them stops holding the timer is cancelled, not left to run.
class MessageCarousel extends StatefulWidget {
  const MessageCarousel({
    super.key,
    required this.runtime,
    required this.pages,
    required this.settings,
    required this.rotating,
    required this.showId,
    required this.close,
  });

  final MessagesRuntime runtime;
  final List<CarouselPage> pages;
  final CarouselSettings settings;

  /// The slides are separate messages of a place that rotates them (each is counted by itself).
  final bool rotating;
  final int showId;
  final void Function() close;

  /// The height of the indicator under the slides.
  static const double indicatorHeight = 20;

  @override
  State<MessageCarousel> createState() => CarouselState();
}

class CarouselState extends State<MessageCarousel> with GuardedState<MessageCarousel> {
  late PageController _pages;
  final ValueNotifier<int> _front = ValueNotifier<int>(0);
  final List<ViewWatch> _watches = [];
  final List<ScrollPosition> _scrolls = [];
  Timer? _timer;

  /// Looks again by itself while the carousel is hidden by something that won't say when it shows it again.
  Timer? _idle;

  /// The page of the app's the carousel sits on; null when it sits on none.
  ModalRoute<dynamic>? _route;
  bool _touching = false;
  int _released = -1;

  /// Keyboard (or switch) focus is inside the carousel; a screen reader's focus is on one of its parts.
  bool _focusInside = false;
  int _readerFocus = 0;

  static const int _afterTouchSeconds = 5;
  static const int _spread = 1000;

  int get _count => widget.pages.length;
  bool get _loops => widget.settings.loop && _count > 1;

  /// The slide in front (the one with at least half of itself in view).
  int get front => _front.value;

  double get _placeWidth => widget.pages.first.prepared.around.width;
  double get _slideWidth => widget.pages.first.prepared.plan.slideWidth;

  /// The space between two slides: the setting, or less where the slide is at its narrowest (half the place).
  double get _gap => math.min(widget.settings.gap, (_placeWidth - _slideWidth) / (widget.settings.centred ? 2 : 1));

  /// With "peek" the slide in front sits at the start: the pager reaches this far past the start, out of sight,
  /// so it centres the slide in front there and still leaves an empty edge after the last slide when it doesn't
  /// loop.
  double get _behind => widget.settings.centred ? 0 : _placeWidth - _slideWidth;

  /// Every slide takes the tallest one's height.
  double get _height {
    var most = 0.0;
    for (final page in widget.pages) {
      most = math.max(most, page.prepared.plan.height);
    }
    return most;
  }

  bool get _hasIndicator => widget.settings.indicator != 3 && _count > 1;

  @override
  void initState() {
    super.initState();
    _pages = _controller(0);
    widget.runtime.ambient.listen(look);
    widget.runtime.overlay.covering.addListener(look);
    safely(() {
      _watch();
      _told(0);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => look());
  }

  /// True when [old] showed the very same slides the same way.
  bool _same(MessageCarousel old) {
    final was = old.pages;
    final now = widget.pages;
    if (was.length != now.length || old.showId != widget.showId || old.rotating != widget.rotating) return false;
    for (var i = 0; i < now.length; i++) {
      if (!identical(was[i].prepared, now[i].prepared) || was[i].frame != now[i].frame) return false;
    }
    final a = old.settings;
    final b = widget.settings;
    return identical(a, b) ||
        (a.peek == b.peek &&
            a.centred == b.centred &&
            a.gap == b.gap &&
            a.inset == b.inset &&
            a.radius == b.radius &&
            a.autoSwipe == b.autoSwipe &&
            a.intervalSeconds == b.intervalSeconds &&
            a.loop == b.loop &&
            a.indicator == b.indicator);
  }

  PageController _controller(int page) => PageController(
        initialPage: _loops ? _count * _spread + page : page,
        viewportFraction: _placeWidth > 0 ? ((_slideWidth + _gap) / (_placeWidth + _behind)).clamp(0.1, 1.0) : 1,
      );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    safely(() {
      _route = ModalRoute.of(context);
      _hook();
    });
    // Its page may have come back to the front, or gone behind another
    WidgetsBinding.instance.addPostFrameCallback((_) => look());
  }

  @override
  void didUpdateWidget(MessageCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Built again with what it already shows (its parent was rebuilt): nothing starts again, and no slide's
    // second on screen is lost
    if (_same(oldWidget)) return;
    // Drawn again (another width, language or theme): it stays on its slide
    safely(() {
      final page = front < _count ? front : 0;
      final old = _pages;
      _pages = _controller(page);
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      _front.value = page;
      _watch();
    });
    look();
  }

  @override
  void dispose() {
    // What the carousel holds is given back whatever else goes wrong
    Guard.release(() {
      _timer?.cancel();
      _idle?.cancel();
      widget.runtime.ambient.unlisten(look);
      widget.runtime.overlay.covering.removeListener(look);
      for (final position in _scrolls) {
        position.removeListener(_scrolled);
      }
      for (final watch in _watches) {
        watch.stop();
      }
    });
    _pages.dispose();
    _front.dispose();
    super.dispose();
  }

  /// Listens to every scrolling area the carousel sits in, so it knows when it leaves the screen without
  /// asking again and again.
  void _hook() {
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
  }

  /// Something the carousel sits in scrolled: looked at now, and again once the frame that follows is laid out.
  void _scrolled() {
    look();
    if (_lookAfterFrame) return;
    _lookAfterFrame = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _lookAfterFrame = false;
      look();
    });
  }

  bool _lookAfterFrame = false;

  /// A slide's own time on screen, and for a place that rotates several messages each message's own view: each
  /// counted only while it is the slide in front.
  void _watch() {
    for (final watch in _watches) {
      watch.stop();
    }
    _watches.clear();
    for (var i = 0; i < _count; i++) {
      final page = widget.pages[i];
      _watches.add(ViewWatch(
        widget.runtime,
        page.prepared.session.ref,
        widget.showId,
        _fraction,
        slideId: widget.rotating ? null : page.slideId ?? '$i',
        inFront: () => front == i,
        hidden: _hidden,
      ));
    }
  }

  bool get _onItsPage => mounted && TickerMode.of(context) && (_route?.isCurrent ?? true);

  double _fraction() => _onItsPage ? visibleFraction(context.findRenderObject() as RenderBox?) : 0;

  /// It lies where the screen is on the page in front, and can't be seen: in a tab that isn't shown, a panel
  /// that is closed.
  bool _hidden() => _onItsPage && withinScreen(context.findRenderObject() as RenderBox?);

  void _told(int index) {
    final page = widget.pages[index];
    widget.runtime.tell((listener) => listener.onSlide(page.prepared.session.ref, widget.showId, page.slideId, index));
  }

  /// Everything that lets the carousel move by itself, but for whether it can be seen.
  bool get _free =>
      mounted &&
      widget.settings.autoSwipe &&
      _count > 1 &&
      !_touching &&
      !_focusInside &&
      _readerFocus <= 0 &&
      widget.runtime.ambient.inFront &&
      !widget.runtime.overlay.covering.value &&
      !Ambient.stillness &&
      !Ambient.screenReader &&
      (_loops || front < _count - 1);

  bool get _mayMove => _free && _fraction() >= 0.5;

  /// Something that decides whether the carousel may move, or what can be seen of it, may have changed.
  void look() {
    if (!mounted) return;
    Guard.call(GuardSite.state, null, () {
      for (final watch in _watches) {
        watch.look();
      }
      _idle?.cancel();
      _idle = null;
      if (!_mayMove) {
        _timer?.cancel();
        _timer = null;
        // Hidden where nothing says when it is shown again: it looks again by itself, slowly, and moves on from
        // there once it can be seen
        if (_free && _hidden()) _idle = Guard.later(look, const Duration(milliseconds: 500));
      } else if (_timer == null) {
        var wait = widget.settings.intervalSeconds * 1000 * 1000;
        if (_released >= 0) {
          // After a touch it starts again five seconds after they let go
          wait = math.max(wait, _released + _afterTouchSeconds * 1000 * 1000 - MsgClock.micros());
          wait = math.min(wait, math.max(widget.settings.intervalSeconds, _afterTouchSeconds) * 1000 * 1000);
        }
        _timer = Guard.later(_advance, Duration(microseconds: wait));
      }
    });
  }

  void _advance() {
    _timer = null;
    _released = -1;
    if (!_mayMove || !_pages.hasClients) return look();
    _pages.nextPage(duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic);
    look();
  }

  /// For screen readers and the indicator: the next slide, the one before, or the slide [index].
  void next() => show(front + 1);

  void previous() => show(front - 1);

  void show(int index) => Guard.call(GuardSite.touch, null, () {
        if (!mounted || !_pages.hasClients || _count < 2) return;
        final to = _loops ? (index % _count + _count) % _count : index.clamp(0, _count - 1);
        final page = _pages.page?.round() ?? 0;
        final target = page + (to - front);
        if (Ambient.stillness) {
          _pages.jumpToPage(target);
        } else {
          _pages.animateToPage(target, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
        }
      });

  void _onPage(int page) => Guard.call(GuardSite.state, null, () {
        final index = page % _count;
        if (index == front) return;
        _front.value = index;
        _told(index);
        _timer?.cancel();
        _timer = null;
        look();
      });

  /// Focus came inside the carousel or left it: it stands still while it is there, and the timer starts anew
  /// once it has gone.
  void _focused(bool keyboard, bool inside) => Guard.call(GuardSite.state, null, () {
        if (keyboard) {
          _focusInside = inside;
        } else {
          // One part gains it before the one it came from has lost it
          _readerFocus = math.max(0, _readerFocus + (inside ? 1 : -1));
        }
        _timer?.cancel();
        _timer = null;
        look();
      });

  void _touch(bool down) => Guard.call(GuardSite.touch, null, () {
        _touching = down;
        if (!down) _released = MsgClock.micros();
        _timer?.cancel();
        _timer = null;
        look();
      });

  @override
  Widget build(BuildContext context) => guarded(null, () {
        final height = _height;
        final rtl = widget.pages.first.prepared.request.rtl;
        final radius = widget.settings.radius;
        // Each page is a slide and the gap after it, half on each side; the page in front is centred in the pager,
        // which the stack clips to the place
        Widget pager = SizedBox(
          width: _placeWidth,
          height: height,
          child: Stack(children: [
            PositionedDirectional(
              start: -_behind,
              width: _placeWidth + _behind,
              height: height,
              child: PageView.builder(
                controller: _pages,
                itemCount: _loops ? null : _count,
                onPageChanged: _onPage,
                itemBuilder: (context, page) => Guard.run<Widget>(GuardSite.build, null, const SizedBox.shrink(), () {
                  final index = page % _count;
                  final item = widget.pages[index];
                  // A design frame is never wider than its widest: in a wider slide it sits in the middle
                  Widget slide = Align(
                    alignment: Alignment.topCenter,
                    child: MessageSurface(
                      prepared: item.prepared,
                      frame: item.frame,
                      height: height,
                      onFocus: (inside) => _focused(false, inside),
                      onTap: (blockId) =>
                          widget.runtime.act(item.prepared, item.frame, blockId, widget.showId, widget.close),
                    ),
                  );
                  // The corner radius clips the whole slide, its background too
                  if (radius > 0) {
                    slide = ClipPath(
                        clipper: ShapeBorderClipper(
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius))),
                        child: slide);
                  }
                  // A screen reader reads only the slide in front, never the neighbours at the edges
                  return Padding(
                    padding: EdgeInsets.symmetric(horizontal: _gap / 2),
                    child: ListenableBuilder(
                      listenable: _front,
                      builder: (_, child) => ExcludeSemantics(excluding: index != front, child: child),
                      child: slide,
                    ),
                  );
                }),
              ),
            ),
          ]),
        );
        pager = Listener(
          onPointerDown: (_) => _touch(true),
          onPointerUp: (_) => _touch(false),
          onPointerCancel: (_) => _touch(false),
          child: pager,
        );
        // Keyboard or switch focus on one of the slides' buttons
        pager = Focus(
          canRequestFocus: false,
          skipTraversal: true,
          includeSemantics: false,
          onFocusChange: (inside) => _focused(true, inside),
          child: pager,
        );
        if (_hasIndicator) {
          pager = Column(mainAxisSize: MainAxisSize.min, children: [
            pager,
            SizedBox(
              width: _placeWidth,
              height: MessageCarousel.indicatorHeight,
              child: _Position(
                  this,
                  CustomPaint(
                      painter: _Indicator(
                          _front, _count, widget.settings.indicator, rtl, widget.pages.first.prepared.around.dark)),
                  dots: true),
            ),
          ]);
        }
        // Its name, the slide in front, and next and previous without swiping
        return _Position(
            this, Directionality(textDirection: rtl ? TextDirection.rtl : TextDirection.ltr, child: pager));
      });
}

/// What a screen reader hears of the carousel: its name and the slide in front ("Slide 2 of 4"), next and
/// previous without swiping, and the slide it moved to when that happened another way (a swipe). With [dots],
/// the dots under the slides, which say the same.
class _Position extends StatefulWidget {
  const _Position(this.carousel, this.child, {this.dots = false});

  final CarouselState carousel;
  final Widget child;
  final bool dots;

  @override
  State<_Position> createState() => _PositionState();
}

class _PositionState extends State<_Position> with GuardedState<_Position> {
  ValueNotifier<int>? _front;

  /// The slide a screen reader moved to itself: it reads the new value already, so it isn't announced again.
  int _asked = -1;

  CarouselState get _carousel => widget.carousel;

  @override
  void initState() {
    super.initState();
    safely(_hook);
  }

  @override
  void didUpdateWidget(_Position oldWidget) {
    super.didUpdateWidget(oldWidget);
    safely(_hook);
  }

  @override
  void dispose() {
    Guard.release(() => _front?.removeListener(_moved));
    super.dispose();
  }

  void _hook() {
    final front = _carousel._front;
    if (identical(front, _front)) return;
    _front?.removeListener(_moved);
    _front = front..addListener(_moved);
  }

  void _moved() => safely(() {
        update(() {});
        final at = _carousel.front;
        final asked = _asked == at;
        _asked = -1;
        if (widget.dots || asked || !Ambient.screenReader) return;
        final side = _carousel.widget.pages.first.prepared.request.rtl ? TextDirection.rtl : TextDirection.ltr;
        Guard.async(GuardSite.callback, null, () => SemanticsService.announce(_say(at), side));
      });

  /// "Slide 2 of 4", in the words the app gave the add-on.
  String _say(int at) => (_carousel.widget.runtime.words['slide_of'] ?? 'Slide {n} of {m}')
      .replaceAll('{n}', '${at + 1}')
      .replaceAll('{m}', '${_carousel._count}');

  void _go(int step) {
    final count = _carousel._count;
    _asked = ((_carousel.front + step) % count + count) % count;
    step > 0 ? _carousel.next() : _carousel.previous();
  }

  @override
  Widget build(BuildContext context) => guarded(null, () {
        final at = _carousel.front;
        final count = _carousel._count;
        if (widget.dots) return Semantics(container: true, value: _say(at), child: widget.child);
        final forth = _carousel._loops || at < count - 1;
        final back = _carousel._loops || at > 0;
        return Semantics(
          container: true,
          explicitChildNodes: true,
          label: _carousel.widget.runtime.words['carousel'] ?? 'Carousel',
          value: _say(at),
          increasedValue: forth ? _say((at + 1) % count) : null,
          decreasedValue: back ? _say((at - 1 + count) % count) : null,
          onIncrease: forth ? () => _go(1) : null,
          onDecrease: back ? () => _go(-1) : null,
          child: widget.child,
        );
      });
}

/// The dots under the slides: the one for the slide in front stretched into a pill, or plain, or "2 / 4".
class _Indicator extends CustomPainter {
  _Indicator(this.front, this.count, this.kind, this.rtl, this.dark) : super(repaint: front);

  /// The indicator's colour on a light screen and on a dark one (it sits on the app's own background).
  static const int lightInk = 0xFF6B7280;
  static const int darkInk = 0xFFD1D5DB;

  final ValueNotifier<int> front;
  final int count;

  /// pill, dots, counter (0, 1, 2).
  final int kind;
  final bool rtl;

  /// The message was planned for dark mode.
  final bool dark;

  int get _ink => dark ? darkInk : lightInk;

  @override
  void paint(Canvas canvas, Size size) => Guard.call(GuardSite.paint, null, () {
        final at = front.value;
        if (kind == 2) {
          final text = TextPainter(
            text: TextSpan(text: '${at + 1} / $count', style: TextStyle(color: Color(_ink), fontSize: 12)),
            textDirection: TextDirection.ltr,
            textScaler: TextScaler.noScaling,
          )..layout();
          text.paint(canvas, Offset((size.width - text.width) / 2, (size.height - text.height) / 2));
          text.dispose();
          return;
        }
        const dot = 6.0;
        const gap = 6.0;
        final long = kind == 0 ? 16.0 : dot;
        final total = (count - 1) * (dot + gap) + long;
        var x = (size.width - total) / 2;
        final y = (size.height - dot) / 2;
        for (var i = 0; i < count; i++) {
          final index = rtl ? count - 1 - i : i;
          final width = index == at ? long : dot;
          canvas.drawRRect(
            RRect.fromRectAndRadius(Rect.fromLTWH(x, y, width, dot), const Radius.circular(dot / 2)),
            Paint()..color = Color(index == at ? _ink : (_ink & 0x00FFFFFF) | 0x66000000),
          );
          x += width + gap;
        }
      });

  @override
  bool shouldRepaint(_Indicator oldDelegate) =>
      oldDelegate.count != count || oldDelegate.kind != kind || oldDelegate.dark != dark;
}
