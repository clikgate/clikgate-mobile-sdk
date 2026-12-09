import 'dart:async';

/// What the person did on a story.
abstract class StoryTouches {
  /// A finger is held down ([down]) or was let go after holding.
  void hold(bool down);

  /// A tap: [forward] on the side where reading goes on, else on the side it comes from.
  void tap(bool forward);

  /// Pulled down by [dy] logical pixels; 0: back where it was.
  void pull(double dy);

  /// Pulled down far or fast enough, and let go.
  void pulledAway();

  /// A swipe sideways: [forward] to the next story of the row, else to the previous one.
  void side(bool forward);

  /// A swipe in from the screen's own back edge (where the phone has one).
  void back();
}

/// What a touch on a story means. It is told every touch on the story's frame, whoever else also gets it, and
/// says what the person did:
///
/// - **a tap** on the side where reading goes on moves forward, on the first third moves back (mirrored for
///   right-to-left);
/// - **holding** a finger down stops the part's time, letting go starts it again (and is not a tap);
/// - **pulling down** moves the story with the finger; far or fast enough closes it, else it goes back;
/// - **a swipe sideways** goes to the next or the previous story;
/// - where the phone has no Back, **a swipe in from the edge** where a line of text starts closes the story.
///
/// A touch that starts on a button or a tappable block of the part (or on one of the story's own controls) is
/// that control's: it is never also a tap or a hold, but it can still become a pull or a swipe. One finger at a
/// time: a second one changes nothing. No widget is touched here.
class StoryGestures {
  StoryGestures(this._out, this._post);

  final StoryTouches _out;
  final Timer Function(void Function() task, int delayMs) _post;

  /// The frame's size in logical pixels, its direction, and how wide the edge is that a swipe back starts in
  /// (0: the phone has a Back of its own).
  double width = 0;
  double height = 0;
  bool rtl = false;
  double backEdge = 0;

  /// A finger down this long without moving is holding, not tapping.
  static const int holdMs = 200;

  /// How far a finger moves before a touch is a drag, in logical pixels.
  static const double slop = 18;

  /// The share of the width, at the side where a line of text starts, where a tap goes back.
  static const double backShare = 1 / 3;

  /// Pulled down by this share of the height, the story closes.
  static const double closeShare = 0.25;

  /// A swipe sideways counts from this far, or from this speed (logical pixels a second).
  static const double sideDistance = 64;
  static const double flingSpeed = 800;

  static const int _idle = 0;
  static const int _down = 1;
  static const int _holding = 2;
  static const int _pulling = 3;
  static const int _side = 4;
  static const int _lost = 5;

  int _state = _idle;
  int _pointer = -1;
  bool _control = false;
  bool _edge = false;
  double _x = 0;
  double _y = 0;
  int _at = 0;
  Timer? _held;

  /// True while a touch is being followed.
  bool get busy => _state != _idle;

  /// A finger ([pointer]) came down at ([x], [y]) at [atMs]; [onControl]: on something that takes taps itself.
  void down(int pointer, double x, double y, int atMs, bool onControl) {
    if (_state != _idle) return;
    _pointer = pointer;
    _state = _down;
    _control = onControl;
    _x = x;
    _y = y;
    _at = atMs;
    _edge = backEdge > 0 && (rtl ? x >= width - backEdge : x <= backEdge);
    _held?.cancel();
    _held = onControl
        ? null
        : _post(() {
            _held = null;
            if (_state == _down) {
              _state = _holding;
              _out.hold(true);
            }
          }, holdMs);
  }

  /// The finger moved. [canPull]: what is under it isn't scrolled down (a pull down then moves the story, not
  /// its content).
  void move(int pointer, double x, double y, bool canPull) {
    if (pointer != _pointer) return;
    if (_state == _pulling) return _out.pull(y - _y > 0 ? y - _y : 0);
    if (_state != _down) return;
    final dx = x - _x;
    final dy = y - _y;
    if (dx.abs() <= slop && dy.abs() <= slop) return;
    _held?.cancel();
    _held = null;
    if (dy > slop && dy > dx.abs()) {
      _state = canPull ? _pulling : _lost;
    } else if (dx.abs() > dy.abs()) {
      _state = _side;
    } else {
      // Upward: the part's own content scrolls, if it does
      _state = _lost;
    }
    if (_state == _pulling) _out.pull(dy);
  }

  /// The finger was lifted at ([x], [y]) at [atMs].
  void up(int pointer, double x, double y, int atMs) {
    if (pointer != _pointer) return;
    _held?.cancel();
    _held = null;
    final was = _state;
    _state = _idle;
    _pointer = -1;
    final ms = atMs - _at < 1 ? 1 : atMs - _at;
    switch (was) {
      case _down:
        if (!_control) _out.tap(rtl ? x < width * (1 - backShare) : x >= width * backShare);
      case _holding:
        _out.hold(false);
      case _pulling:
        final dy = y - _y;
        final fast = dy > 2 * slop && dy * 1000 / ms > flingSpeed;
        if (fast || dy > height * closeShare) {
          _out.pulledAway();
        } else {
          _out.pull(0);
        }
      case _side:
        final dx = x - _x;
        final fast = dx.abs() > 2 * slop && dx.abs() * 1000 / ms > flingSpeed;
        if (!fast && dx.abs() <= sideDistance) return;
        // Towards where reading goes on is "back" on the row: the finger pulls the next story in
        final forward = rtl ? dx > 0 : dx < 0;
        if (_edge && !forward) {
          _out.back();
        } else {
          _out.side(forward);
        }
    }
  }

  /// The touch was taken away (the system, the story leaving): nothing was tapped.
  void cancel([int? pointer]) {
    if (pointer != null && pointer != _pointer) return;
    _held?.cancel();
    _held = null;
    final was = _state;
    _state = _idle;
    _pointer = -1;
    if (was == _holding) {
      _out.hold(false);
    } else if (was == _pulling) {
      _out.pull(0);
    }
  }
}
