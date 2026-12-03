import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../layout/engine.dart';
import '../../layout/model.dart' as layout;
import '../../layout/plan.dart';
import '../../safety/clock.dart';
import '../../safety/guard.dart';
import '../painters.dart';
import 'box.dart';

/// Countdowns and progress bars: an optional caption over the box's whole width, then the digits or the bar.
/// Neither has padding. A countdown ticks once a second while it is on screen; a progress bar fills from the
/// start of the line (the right edge for right-to-left).
class GaugePainter implements BlockPainter {
  const GaugePainter();

  @override
  BlockDrawing? prepare(PlacedBlock placed, DrawContext ctx) => _Gauge(placed, ctx);
}

class _Gauge extends BoxDrawing {
  _Gauge(PlacedBlock placed, this.ctx) : super(placed, ctx) {
    final caption = placed.caption;
    if (caption != null) _caption = ctx.lines(caption, ink);
    if (placed.block.kind == layout.BlockKind.countdown && placed.text != null) {
      _ticks = _Ticks(this);
      _tick();
    }
  }

  final DrawContext ctx;
  List<TextPainter> _caption = const [];
  List<TextPainter> _digits = const [];
  String? _shown;
  _Ticks? _ticks;

  @override
  Listenable? get repaint => _ticks;

  @override
  int? get untilMs => placed.block.kind == layout.BlockKind.countdown && placed.text != null ? placed.block.toMs : null;

  /// Milliseconds until the countdown's target, by the phone's date.
  int get _left => placed.block.toMs - MsgClock.wallMs();

  /// Makes the digits for now when they changed. True when they did.
  bool _tick() {
    final text = placed.text;
    final digits = LayoutEngine.countdownText(placed.block.toMs, MsgClock.wallMs());
    if (text == null || digits == _shown) return false;
    final before = _digits;
    _digits = ctx.lines(
        PlacedText([digits], text.widths, text.fontSize, text.fontWeight, text.lineHeight, text.letterSpacing,
            text.shrink, text.overflowed, text.fromRight),
        ink,
        figures: true);
    _shown = digits;
    disposeLines(before);
    return true;
  }

  @override
  void content(Canvas canvas, Size size, RRect shape) {
    final align = placed.lineAlign;
    final caption = placed.caption;
    if (caption != null) drawLines(canvas, _caption, caption.lineHeight, 0, 0, size.width, align);
    final top = placed.gaugeTop;
    final text = placed.text;
    if (placed.block.kind == layout.BlockKind.countdown) {
      if (text == null || _digits.isEmpty) return;
      final line = _digits.first;
      if (line.width <= size.width || line.width <= 0) {
        drawLines(canvas, _digits, text.lineHeight, top, 0, size.width, align);
        return;
      }
      // One line, never wrapped: wider than its box, it is drawn smaller to fit and never cut
      final scale = size.width / line.width;
      canvas.save();
      canvas.translate(0, top + (text.lineHeight - line.height * scale) / 2);
      canvas.scale(scale);
      line.paint(canvas, Offset.zero);
      canvas.restore();
      return;
    }
    const bar = PlacedBlock.progressBar;
    final track = placed.style.track;
    final paint = Paint()..color = Color(track != 0 ? track : faintColor);
    canvas.drawRRect(RRect.fromLTRBR(0, top, size.width, top + bar, const Radius.circular(bar / 2)), paint);
    final total = placed.total;
    final done = math.min(placed.done, total);
    if (total <= 0 || done <= 0) return;
    final part = math.min(size.width, math.max(bar, size.width * done / total));
    final left = ctx.env.rtl ? size.width - part : 0.0;
    canvas.drawRRect(
        RRect.fromLTRBR(left, top, left + part, top + bar, const Radius.circular(bar / 2)), paint..color = Color(ink));
  }

  @override
  void dispose() {
    super.dispose();
    _ticks?.close();
    _ticks = null;
    disposeLines(_caption);
    disposeLines(_digits);
    _caption = const [];
    _digits = const [];
  }
}

/// A countdown's second: it runs only while something listens (the block is on screen) and its message is up,
/// and stops at the countdown's end. Each tick comes just after the digits change, so they keep in step with the
/// clock.
class _Ticks extends ChangeNotifier {
  _Ticks(this.owner);

  final _Gauge owner;
  Timer? _timer;
  bool _closed = false;

  @override
  void addListener(VoidCallback listener) {
    if (_closed) return;
    super.addListener(listener);
    _next();
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) _stop();
  }

  void _next() {
    final left = owner._left;
    if (_timer != null || _closed || !hasListeners || left <= 0) return;
    _timer = Guard.later(() {
      _timer = null;
      if (_closed || !owner.ctx.session.alive) return;
      if (owner._tick()) notifyListeners();
      _next();
    }, Duration(milliseconds: left % 1000 + 1), owner.ctx.session);
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _stop();
    dispose();
  }
}
