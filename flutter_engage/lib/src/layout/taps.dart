import 'plan.dart';

/// Which boxes of a laid-out frame take a tap, and the area each one answers to. All in frame units, on the frame
/// after right-to-left mirroring; no box ever moves.
///
/// - A frame keeps at most [maxTappable] tappable boxes. Going from the last box to the first, a box stays
///   tappable unless it overlaps one that stayed (so the innermost and the topmost win), then the first four stay.
/// - Every area is at least [minTap] logical pixels on each axis (`44 / scale` frame units), grown evenly.
/// - An area lies inside its frame: moved, never shrunk; one as long as the frame is the frame.
/// - Two areas never overlap: the space between their boxes is split down the middle, on the axis with the bigger
///   gap, worked out from the uncut areas, so the order of the pairs never matters.
abstract final class Taps {
  /// The least tap area, in logical pixels.
  static const double minTap = 44;

  /// Tappable things a frame keeps, buttons included.
  static const int maxTappable = 4;

  /// Two rectangles overlap only when they share more than this on both axes.
  static const double _overlap = 0.01;

  static bool _overlaps(double ax1, double ay1, double ax2, double ay2, double bx1, double by1, double bx2, double by2) =>
      (ax2 < bx2 ? ax2 : bx2) - (ax1 > bx1 ? ax1 : bx1) > _overlap &&
      (ay2 < by2 ? ay2 : by2) - (ay1 > by1 ? ay1 : by1) > _overlap;

  static bool _boxesOverlap(HitArea a, HitArea b) =>
      _overlaps(a.x, a.y, a.x + a.w, a.y + a.h, b.x, b.y, b.x + b.w, b.y + b.h);

  /// The boxes of [candidates] (in box order) that stay tappable, in that order.
  static List<HitArea> resolve(List<HitArea> candidates) {
    final kept = <HitArea>[];
    for (var i = candidates.length - 1; i >= 0; i--) {
      final box = candidates[i];
      if (!kept.any((other) => _boxesOverlap(box, other))) kept.add(box);
    }
    final ordered = kept.reversed.toList();
    return ordered.length > maxTappable ? ordered.sublist(0, maxTappable) : ordered;
  }

  /// On one axis: from [low], [size] long, grown evenly to [least], then moved inside 0 to [extent]. The start
  /// goes into [out] at [at], the end at [at] + 2.
  static void _grow(double low, double size, double least, double extent, List<double> out, int at) {
    var start = low;
    var end = low + size;
    if (size < least) {
      start = low - (least - size) / 2;
      end = start + least;
    }
    if (end - start >= extent) {
      start = 0;
      end = extent > 0 ? extent : 0;
    } else if (start < 0) {
      end -= start;
      start = 0;
    } else if (end > extent) {
      start -= end - extent;
      end = extent;
    }
    out[at] = start;
    out[at + 2] = end;
  }

  /// The area of each of [boxes] (already resolved, in box order) on a frame [width] by [height] frame units,
  /// drawn at [scale] logical pixels a unit.
  static List<HitArea> areas(List<HitArea> boxes, double width, double height, double scale) {
    final least = scale > 0 ? minTap / scale : minTap;
    final grown = <List<double>>[];
    for (final box in boxes) {
      final area = List<double>.filled(4, 0);
      _grow(box.x, box.w, least, width, area, 0);
      _grow(box.y, box.h, least, height, area, 1);
      grown.add(area);
    }
    final cut = [for (final area in grown) List<double>.of(area)];
    for (var i = 0; i < boxes.length; i++) {
      for (var j = i + 1; j < boxes.length; j++) {
        final g = grown[i];
        final o = grown[j];
        if (!_overlaps(g[0], g[1], g[2], g[3], o[0], o[1], o[2], o[3])) continue;
        final a = _edges(boxes[i]);
        final b = _edges(boxes[j]);
        final gapX = b[0] - a[2] > a[0] - b[2] ? b[0] - a[2] : a[0] - b[2];
        final gapY = b[1] - a[3] > a[1] - b[3] ? b[1] - a[3] : a[1] - b[3];
        final axis = gapX >= gapY ? 0 : 1;
        // The box nearer the start of that axis, by its middle (a tie: the one listed first)
        final iFirst = a[axis] + a[axis + 2] <= b[axis] + b[axis + 2];
        final first = iFirst ? i : j;
        final second = iFirst ? j : i;
        final middle = ((iFirst ? a : b)[axis + 2] + (iFirst ? b : a)[axis]) / 2;
        if (middle < cut[first][axis + 2]) cut[first][axis + 2] = middle;
        if (middle > cut[second][axis]) cut[second][axis] = middle;
      }
    }
    return [
      for (var k = 0; k < boxes.length; k++)
        HitArea(boxes[k].id, cut[k][0], cut[k][1], cut[k][2] - cut[k][0], cut[k][3] - cut[k][1]),
    ];
  }

  static List<double> _edges(HitArea box) => [box.x, box.y, box.x + box.w, box.y + box.h];
}
