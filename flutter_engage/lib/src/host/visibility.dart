import 'dart:async';

import 'package:flutter/rendering.dart';

import '../runtime/runtime.dart';
import '../view/guarded.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';

/// How much of [box] can be seen, from 0 to 1: what is left of it inside everything that clips it (scrolling
/// areas, clips, a panel that is closed) and inside the screen. Zero when it isn't on the screen at all, and
/// zero when something above it left it out of the picture: a tab that is kept alive but not shown, an
/// offstage or invisible child, a child kept for its state only. Such parents lay their hidden children out at
/// full size, so the box's own rectangle says nothing about them; the message's own layer does
/// ([RenderSeenBoundary]).
double visibleFraction(RenderBox? box) {
  if (box == null || !box.attached || !box.hasSize) return 0;
  final size = box.size;
  if (!(size.width * size.height > 0)) return 0;
  if (box is RenderSeenBoundary && !box.inScene) return 0;
  var seen = MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & size);
  final whole = seen.width * seen.height;
  RenderObject child = box;
  RenderObject? parent = box.parent;
  RenderBox? outermost;
  while (parent != null) {
    if (!parent.paintsChild(child) || (parent is RenderSeenBoundary && !parent.inScene)) return 0;
    final clip = parent.describeApproximatePaintClip(child);
    if (clip != null) seen = seen.intersect(MatrixUtils.transformRect(parent.getTransformTo(null), clip));
    if (parent is RenderBox && parent.hasSize) outermost = parent;
    child = parent;
    parent = parent.parent;
  }
  if (outermost != null) {
    seen = seen.intersect(MatrixUtils.transformRect(outermost.getTransformTo(null), Offset.zero & outermost.size));
  }
  if (seen.width <= 0 || seen.height <= 0 || !(whole > 0)) return 0;
  final fraction = seen.width * seen.height / whole;
  return fraction > 1 ? 1 : fraction;
}

/// True when [box] lies where the screen is, whatever hides or clips it. A box that does and still can't be
/// seen is hidden by something that tells nobody when it shows it again (a tab switched to, a panel opened).
bool withinScreen(RenderBox? box) {
  if (box == null || !box.attached || !box.hasSize) return false;
  RenderBox outermost = box;
  for (RenderObject? node = box.parent; node != null; node = node.parent) {
    if (node is RenderBox && node.hasSize) outermost = node;
  }
  final own = MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size);
  final screen = MatrixUtils.transformRect(outermost.getTransformTo(null), Offset.zero & outermost.size);
  return !identical(outermost, box) && screen.overlaps(own);
}

/// Counts one view of one showing: the message at least half visible, in front, not under a pop-up, for a full
/// second measured by the clock.
///
/// Nothing is added up from samples. The second starts at the first look that finds the message there and is
/// over at a later look at least 1,000 ms after it; any look in between that doesn't find it there starts the
/// second again. A timer makes the closing look, so nothing polls while the message can't be seen. A view is
/// told once per showing and slide, however often the message is drawn again.
class ViewWatch {
  ViewWatch(this.runtime, this.ref, this.showId, this._fraction,
      {this.slideId, this.popup = false, this.inFront, this.hidden});

  final MessagesRuntime runtime;
  final MessageRef ref;
  final int showId;
  final String? slideId;

  /// The message is itself a pop-up (a pop-up never hides itself).
  final bool popup;
  final double Function() _fraction;

  /// For a slide, or a message of a place that rotates several: true while it is the one in front.
  final bool Function()? inFront;

  /// True when the message lies where the screen is and still can't be seen: nothing will say when it can be
  /// again, so it is looked at again by itself, slowly, for as long as that lasts.
  final bool Function()? hidden;

  int _since = -1;
  Timer? _timer;
  bool _stopped = false;

  static const int _second = 1000 * 1000;
  static const Duration _slow = Duration(milliseconds: 500);

  String get _key => '$showId/${slideId ?? ''}/${ref.messageId}';

  /// Looks whether the message can be seen now. Call it whenever that may have changed: after a layout, a
  /// scroll, a page change, when a pop-up comes or goes, when the app comes to the front or leaves it.
  void look() {
    // A draft on a preview phone is never counted, whoever listens
    if (_stopped || ref.preview || runtime.counted.contains(_key)) return;
    final fraction = _fraction();
    final front = runtime.ambient.inFront;
    final there = fraction >= 0.5 &&
        front &&
        (popup || !runtime.overlay.covering.value) &&
        (inFront?.call() ?? true);
    _timer?.cancel();
    _timer = null;
    if (!there) {
      _since = -1;
      if (front && (hidden?.call() ?? false)) _timer = Guard.later(look, _slow);
      return;
    }
    final now = MsgClock.micros();
    if (_since < 0) _since = now;
    final elapsed = now - _since;
    if (elapsed >= _second) {
      runtime.counted.add(_key);
      runtime.tell((listener) => listener.onViewed(ref, showId, slideId, elapsed ~/ 1000, (fraction * 100).round()));
      return;
    }
    _timer = Guard.later(look, Duration(microseconds: _second - elapsed));
  }

  void stop() {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
  }
}
