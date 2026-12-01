import 'package:flutter/painting.dart';

import '../layout/text.dart';
import '../safety/clock.dart';
import '../safety/reasons.dart';

/// Measures text with the framework's own text engine, in the app's font: what is measured is what is drawn.
///
/// Text can only be measured on the screen's isolate, so measuring is done in slices: once a slice's share of
/// the frame is used, the next new measurement gives the frame back ([SliceEnd]) and the plan is made again
/// from the start in a later turn. Every width measured is remembered, so each pass gets further than the one
/// before, and the pass that finishes measures nothing new at all.
class FrameworkMeter implements TextMeter {
  /// The app's font; null for the framework's default.
  String? family;

  @override
  List<int> weights = const [];

  final Map<String, double> _widths = {};
  int _sliceEnd = 0;
  bool _measured = false;

  /// The size text is measured at: widths grow exactly with the size, so one measurement serves every size.
  static const double _size = 100;

  /// Starts a slice: at least one new measurement is made in it, however little time is left.
  void beginSlice() {
    _sliceEnd = MsgClock.micros() + MainBudget.sliceMicros;
    _measured = false;
    if (_widths.length > 4000) _widths.clear();
  }

  @override
  double advance(String text, int weight) {
    final key = '$weight\n$text';
    final known = _widths[key];
    if (known != null) return known;
    if (_measured && MsgClock.micros() >= _sliceEnd) throw const SliceEnd();
    Faults.at(GuardSite.measure);
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: family,
          fontSize: _size,
          fontWeight: FontWeight.values[(weight ~/ 100 - 1).clamp(0, 8)],
          letterSpacing: 0,
        ),
      ),
      // A line is as wide set from the right as from the left, so every text is measured from the left
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      maxLines: 1,
    )..layout();
    final width = painter.width / _size;
    painter.dispose();
    _measured = true;
    return _widths[key] = width;
  }

  /// The app's font changed: nothing measured before holds.
  void clear() => _widths.clear();
}
