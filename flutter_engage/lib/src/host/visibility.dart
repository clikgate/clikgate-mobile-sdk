import 'dart:async';

import 'package:flutter/rendering.dart';

import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';

/// How much of [box] can be seen, from 0 to 1: what is left of it inside every scrolling area it sits in and
/// inside the screen. Zero when it isn't on the screen at all.
double visibleFraction(RenderBox? box) {
  if (box == null || !box.attached || !box.hasSize) return 0;
  final size = box.size;
  final area = size.width * size.height;
  if (!(area > 0)) return 0;
  var seen = MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & size);
  final whole = seen.width * seen.height;
  RenderObject? node = box.parent;
  RenderBox? outermost;
  while (node != null) {
    if (node is RenderBox && node.hasSize) {
      outermost = node;
      if (node is RenderAbstractViewport) {
        seen = seen.intersect(MatrixUtils.transformRect(node.getTransformTo(null), Offset.zero & node.size));
      }
    }
    node = node.parent;
  }
  if (outermost != null) {
    seen = seen.intersect(MatrixUtils.transformRect(outermost.getTransformTo(null), Offset.zero & outermost.size));
  }
  if (seen.width <= 0 || seen.height <= 0 || !(whole > 0)) return 0;
  final fraction = seen.width * seen.height / whole;
  return fraction > 1 ? 1 : fraction;
}

/// Counts one view of one showing: the message at least half visible, in front, not under a pop-up, for a full
/// second measured by the clock.
///
/// Nothing is added up from samples. The second starts at the first look that finds the message there and is
/// over at a later look at least 1,000 ms after it; any look in between that doesn't find it there starts the
/// second again. A timer makes the closing look, so nothing polls while the message can't be seen. A view is
/// told once per showing and slide, however often the message is drawn again.
class ViewWatch {
  ViewWatch(this.runtime, this.ref, this.showId, this._fraction, {this.slideId, this.popup = false, this.inFront});

  final MessagesRuntime runtime;
  final MessageRef ref;
  final int showId;
  final String? slideId;

  /// The message is itself a pop-up (a pop-up never hides itself).
  final bool popup;
  final double Function() _fraction;

  /// For a slide, or a message of a place that rotates several: true while it is the one in front.
  final bool Function()? inFront;

  int _since = -1;
  Timer? _timer;
  bool _stopped = false;

  static const int _second = 1000 * 1000;

  String get _key => '$showId/${slideId ?? ''}/${ref.messageId}';

  /// Looks whether the message can be seen now. Call it whenever that may have changed: after a layout, a
  /// scroll, a page change, when a pop-up comes or goes, when the app comes to the front or leaves it.
  void look() {
    if (_stopped || runtime.counted.contains(_key)) return;
    final fraction = _fraction();
    final there = fraction >= 0.5 &&
        runtime.ambient.inFront &&
        (popup || !runtime.overlay.covering.value) &&
        (inFront?.call() ?? true);
    if (!there) {
      _since = -1;
      _timer?.cancel();
      _timer = null;
      return;
    }
    final now = MsgClock.micros();
    if (_since < 0) _since = now;
    final elapsed = now - _since;
    if (elapsed >= _second) {
      runtime.counted.add(_key);
      _timer?.cancel();
      runtime.tell((listener) => listener.onViewed(ref, showId, slideId, elapsed ~/ 1000, (fraction * 100).round()));
      return;
    }
    _timer ??= Guard.later(() {
      _timer = null;
      look();
    }, Duration(microseconds: _second - elapsed));
  }

  void stop() {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
  }
}
