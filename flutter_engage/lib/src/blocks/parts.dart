import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../layout/plan.dart';
import '../layout/styles.dart';
import '../runtime/runtime.dart';
import '../safety/guard.dart';
import '../view/guarded.dart';
import 'board.dart';
import 'pieces.dart';

const int _ink = 0xFF1A1A1A;

/// A colour that shows on [color].
int _on(int color) =>
    ((color >> 16 & 255) * 299 + (color >> 8 & 255) * 587 + (color & 255) * 114) ~/ 1000 > 150 ? _ink : 0xFFFFFFFF;

/// [words] laid out in the app's font, at least [least] and at most [width] wide; one line when [lines] is 1.
TextPainter _text(String words, double size, int weight, int color, double? height, TextDirection direction,
        TextAlign align, double least, double width, int? lines) =>
    TextPainter(
      text: TextSpan(
        text: words,
        style: TextStyle(
          color: Color(color),
          fontFamily: MessagesRuntime.instance.meter.family,
          fontSize: size,
          fontWeight: FontWeight.values[(weight ~/ 100 - 1).clamp(0, 8)],
          height: height,
        ),
      ),
      textDirection: direction,
      textAlign: align,
      textScaler: TextScaler.noScaling,
      maxLines: lines,
    )..layout(minWidth: least, maxWidth: width);

/// A drawing as large as its box, made by [draw] inside the guard, again whenever [repaint] tells.
@pragma('vm:never-inline')
Widget _drawn(Board board, void Function(Canvas c, Size size) draw, Listenable? repaint) =>
    CustomPaint(painter: GuardedPainter(board.session, draw, repaint: repaint), size: Size.infinite);

/// What the add-on draws itself: an option's mark, and the stars and faces of a rating.
class Marks extends StatelessWidget {
  const Marks(this.board, this.placed, this.piece, {super.key});

  final Board board;
  final PlacedBlock placed;
  final Piece piece;

  @override
  Widget build(BuildContext context) => _drawn(board, _draw, board.changed);

  void _draw(Canvas c, Size size) {
    if (piece.ask == null) return;
    final w = size.width;
    final h = size.height;
    final m = math.min(w, h);
    final cx = w / 2;
    final cy = h / 2;
    final bits = board.live.chosen[piece.at];
    final n = piece.n;
    final star = piece.type == 'star';
    final face = piece.type == 'face';
    final chosen = star ? n < bits : (face ? n + 1 == bits : bits >> n & 1 == 1);
    final colour = placed.style.color != 0 ? placed.style.color : _ink;
    final line = math.max(1.0, m / 12);
    final paint = Paint()
      ..color = Color(colour)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = star || face ? line * 0.6 : line
      ..style = chosen ? PaintingStyle.fill : PaintingStyle.stroke;
    final path = Path();
    if (star) {
      // Back to the first point: with round ends and corners the outline is drawn as if closed
      for (var k = 0; k < 11; k++) {
        final angle = -math.pi / 2 + k * math.pi / 5;
        final far = m * (k.isEven ? 0.38 : 0.16);
        _to(path, k, cx + math.cos(angle) * far, cy + m * 0.02 + math.sin(angle) * far);
      }
    } else if (face) {
      // Of the faces only the chosen one is marked
      path.addOval(Rect.fromLTRB(cx - m * 0.36, cy - m * 0.36, cx + m * 0.36, cy + m * 0.36));
    } else {
      // A ring for a single choice, a square for several; filled, with a tick, when chosen
      final corner = piece.ask!.kind == 0 ? m / 2 : m / 5;
      path.addRRect(
          RRect.fromRectAndRadius((Offset.zero & size).deflate(line), Radius.circular(math.max(0, corner - line))));
    }
    _drawPath(c, path, paint);
    if (star || !face && !chosen) return;
    paint.color = Color(chosen ? _on(colour) : colour);
    final detail = Path();
    if (face) {
      paint.style = PaintingStyle.fill;
      for (var side = -1; side < 2; side += 2) {
        c.drawCircle(Offset(cx + side * m * 0.13, cy - m * 0.09), m * 0.035, paint);
      }
      // From the worst to the best: the mouth turns from down to up
      final turn = (n - 2) / 2;
      final y = cy + m * 0.12 - turn * m * 0.04;
      _to(detail, 0, cx - m * 0.15, y);
      detail.quadraticBezierTo(cx, cy + m * 0.12 + turn * m * 0.16, cx + m * 0.15, y);
    } else {
      paint.strokeWidth = line * 1.2;
      for (var k = 0; k < 3; k++) {
        _to(detail, k, w * _tick[2 * k], h * _tick[2 * k + 1]);
      }
    }
    _drawPath(c, detail, paint..style = PaintingStyle.stroke);
  }

  /// A tick's corners, as shares of the box.
  static const List<double> _tick = [0.27, 0.52, 0.43, 0.68, 0.74, 0.33];

  @pragma('vm:never-inline')
  static void _drawPath(Canvas c, Path path, Paint paint) => c.drawPath(path, paint);

  /// Starts [path] at the point ([k] 0) or draws a line to it.
  @pragma('vm:never-inline')
  static void _to(Path path, int k, double x, double y) => k == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
}

/// An option's box as it is drawn while chosen: its fill and border over the box it was made with.
class ChosenBox extends StatelessWidget {
  const ChosenBox(this.board, this.placed, this.style, {super.key});

  final Board board;
  final PlacedBlock placed;
  final ResolvedStyle style;

  @override
  Widget build(BuildContext context) => _drawn(board, _draw, null);

  void _draw(Canvas c, Size size) {
    final s = style;
    final half = math.min(size.width, size.height) / 2;
    final shape = RRect.fromRectAndRadius(
        Offset.zero & size, Radius.circular(s.pill ? size.height / 2 : math.min(s.cornerRadius, half)));
    // The fill, then the border over it
    for (var border = 0; border < 2; border++) {
      final width = border == 0 ? 0.0 : math.min(s.borderWidth, half);
      final colour = border == 0 ? s.background : (s.borderWidth > 0 ? s.borderColor : 0);
      if (colour != 0) {
        c.drawRRect(
            shape.deflate(width / 2),
            Paint()
              ..style = border == 0 ? PaintingStyle.fill : PaintingStyle.stroke
              ..strokeWidth = width
              ..color = Color(colour));
      }
    }
  }
}

/// A code's control: "Copy", and "Copied" for two seconds after a tap.
class CopyWord extends StatelessWidget {
  const CopyWord(this.board, this.placed, this.piece, {super.key});

  final Board board;
  final PlacedBlock placed;
  final Piece piece;

  @override
  Widget build(BuildContext context) => _drawn(board, _draw, board.changed);

  void _draw(Canvas c, Size size) {
    final words = board.text(board.copiedShown ? piece.copiedId : piece.copyId);
    if (words == null) return;
    final text = _text(words, 13 * piece.scale, 600, placed.style.color != 0 ? placed.style.color : _ink, null,
        board.view.direction, TextAlign.start, 0, double.infinity, 1);
    text.paint(c, Offset((size.width - text.width) / 2, (size.height - text.height) / 2));
    text.dispose();
  }
}

/// A short answer's field: the planned box, three lines tall, with what is typed drawn inside it (it scrolls to
/// the last line). It says nothing about what is typed into it (no autofill, no kind of content), Return does what
/// Submit does and never adds a line, a pasted line break becomes a space, and no more than the question's limit
/// of characters gets in. What is typed stays in the field and in the message's answers until the final Submit,
/// and is never written anywhere else.
class FieldBox extends StatefulWidget {
  const FieldBox(this.board, this.placed, this.piece, this.leaf, {super.key});

  final Board board;
  final PlacedBlock placed;
  final Piece piece;
  final Widget leaf;

  @override
  State<FieldBox> createState() => FieldState();
}

class FieldState extends State<FieldBox> with GuardedState<FieldBox> implements TextInputClient {
  TextInputConnection? _connection;
  late TextEditingValue _value;

  Board get board => widget.board;

  bool get isOpen => _connection?.attached ?? false;

  @override
  void initState() {
    super.initState();
    final typed = board.live.typed[widget.piece.at] ?? '';
    _value = _ended(typed);
    board.fields[widget.piece.at] = this;
  }

  @override
  void dispose() {
    close();
    if (identical(board.fields[widget.piece.at], this)) board.fields.remove(widget.piece.at);
    super.dispose();
  }

  /// Opens the keyboard for the field.
  void open() => safely(() {
        board.hold();
        _phone(() {
          final open = _connection;
          if (open != null && open.attached) {
            open.show();
            return;
          }
          _connection = TextInput.attach(
              this,
              const TextInputConfiguration(
                inputAction: TextInputAction.done,
                textCapitalization: TextCapitalization.sentences,
                autofillConfiguration: AutofillConfiguration.disabled,
              ))
            ..show()
            ..setEditingState(_value);
        });
        _redraw();
      }, board.session);

  static void _nothing() {}

  /// A call to the phone's keyboard: what it throws, now or later, is the phone's and never the message's.
  static void _phone(void Function() call) => unawaited(Guard.quiet(call));

  /// Draws the field again: what is typed, and the caret while the keyboard is open.
  void _redraw() {
    board.poke();
    update(_nothing);
  }

  /// [text] with the cursor at its end.
  static TextEditingValue _ended(String text) =>
      TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));

  /// Closes the keyboard.
  void close() {
    final open = _connection;
    _connection = null;
    if (open != null) _phone(open.close);
  }

  @override
  TextEditingValue? get currentTextEditingValue => _value;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) => safely(() {
        // A line break becomes a space; at most the limit, in characters (code points): more is cut at the limit
        var text = value.text;
        for (final end in const ['\r\n', '\n', '\r']) {
          text = text.replaceAll(end, ' ');
        }
        final most = widget.piece.ask?.most ?? 0;
        if (text.runes.length > most) text = String.fromCharCodes(text.runes, 0, most);
        var next = value;
        if (text != value.text) {
          next = _ended(text);
          _phone(() => _connection?.setEditingState(next));
        }
        _value = next;
        board.live.typed[widget.piece.at] = text;
        board.hold();
        _redraw();
      }, board.session);

  @override
  void performAction(TextInputAction action) => safely(() => board.submit(widget.piece), board.session);

  @override
  void connectionClosed() => safely(() {
        _connection = null;
        _redraw();
      }, board.session);

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void insertTextPlaceholder(Size size) {}

  @override
  void removeTextPlaceholder() {}

  @override
  void showToolbar() {}

  @override
  void didChangeInputControl(TextInputControl? oldControl, TextInputControl? newControl) {}

  @override
  void performSelector(String selectorName) {}

  @override
  void insertContent(KeyboardInsertedContent content) {}

  @override
  Widget build(BuildContext context) => guarded(board.session, () {
        final ask = widget.piece.ask;
        final label = [
          board.text(ask?.textId),
          board.text(ask?.hintId),
          fill(board.words[3], [ask?.most ?? 0]),
        ].whereType<String>().join(', ');
        return Semantics(
          container: true,
          textField: true,
          focused: isOpen,
          label: label,
          value: _value.text,
          onTap: open,
          excludeSemantics: true,
          child: Stack(fit: StackFit.expand, children: [
            widget.leaf,
            _drawn(board, _draw, board.changed),
          ]),
        );
      });

  void _draw(Canvas c, Size size) {
    final s = widget.placed.style;
    final typed = _value.text;
    final hint = typed.isEmpty;
    final words = hint ? board.text(widget.piece.ask?.hintId) ?? '' : typed;
    final ink = s.color != 0 ? s.color : _ink;
    final scaled = s.fontSize * widget.piece.scale;
    final inner = Rect.fromLTRB(s.padLeft, s.padTop, size.width - s.padRight, size.height - s.padBottom);
    final text = _text(
        words,
        scaled,
        s.fontWeight,
        hint ? (ink & 0xFFFFFF) | 0x99000000 : ink,
        s.lineHeight,
        board.view.direction,
        // The plan's sides are already the screen's: start is the left
        const [TextAlign.left, TextAlign.center, TextAlign.right][widget.placed.textAlign.index],
        // As wide as the field, so the lines take its alignment and its direction
        math.max(0, inner.width),
        math.max(0, inner.width),
        null);
    c.clipRect(inner);
    // Taller than the field: its last lines show
    final top = inner.top + math.min(0, inner.height - text.height);
    text.paint(c, Offset(inner.left, top));
    if (isOpen) {
      // The caret, at the end of what is typed: the end side of the last line's runs; in an empty field where its
      // lines line up. From the right it stands to the left of that point, and always inside the field
      final rtl = board.view.direction == TextDirection.rtl;
      var x = const [0.0, 0.5, 1.0][widget.placed.textAlign.index] * text.width;
      var y = -1.0;
      if (!hint) {
        for (final box in text.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: typed.length),
            boxHeightStyle: ui.BoxHeightStyle.max)) {
          final edge = rtl ? box.left : box.right;
          if (box.top > y + 0.5 || box.top > y - 0.5 && (rtl ? edge < x : edge > x)) {
            x = edge;
            y = box.top;
          }
        }
      }
      c.drawRect(
          Rect.fromLTWH(inner.left + (rtl ? x - 1.5 : x).clamp(0, math.max(0, text.width - 1.5)), top + math.max(0, y),
              1.5, scaled * s.lineHeight),
          Paint()..color = Color(ink));
    }
    text.dispose();
  }
}

/// Clips to [shape], or to everything but it.
class _Clip extends CustomClipper<Path> {
  _Clip(this.shape, this.outside);

  final RRect shape;
  final bool outside;

  @override
  Path getClip(Size size) {
    final path = Path()..fillType = PathFillType.evenOdd;
    if (outside) path.addRect(Offset.zero & size);
    return path..addRRect(shape);
  }

  @override
  bool shouldReclip(_Clip oldClipper) => oldClipper.shape != shape || oldClipper.outside != outside;
}

/// One change of a block drawn over time: a Reveal's animation (or its one fade when the phone reduces motion),
/// or a Question's fade from one step to the next. It only draws: the state that leaves and the one that comes,
/// each the whole frame as Engage draws it, moved, turned or faded inside the block's box. No box moves for good
/// and nothing is laid out.
class Show extends StatelessWidget {
  const Show(this.view, this.motion, this.kind, this.confetti, this.now, this.before, this.holder, this.plan,
      {super.key});

  final BoardViewState view;
  final Animation<double> motion;
  final int kind;
  final bool confetti;
  final Widget now;
  final Widget before;
  final PlacedBlock holder;
  final FramePlan plan;

  /// When the reward is first seen, in milliseconds from the tap.
  static int appears(int kind) => switch (kind) {
        Times.flip => 300,
        Times.shine => 600,
        Times.burst => 200,
        _ => 0,
      };

  @override
  Widget build(BuildContext context) {
    // Inside the guard, with the session read from the message itself: a fault here ends the message
    final session = view.widget.shown.prepared.session;
    return view.guarded(session, () => _build(session));
  }

  Widget _build(MessageSession session) {
    final scale = plan.widthUnits > 0 ? plan.width / plan.widthUnits : 1.0;
    final rect = Rect.fromLTWH(holder.x * scale, holder.y * scale, holder.w * scale, holder.h * scale);
    final shape = RRect.fromRectAndRadius(rect, Radius.circular(holder.radius * scale));
    // The cover's colours, for pieces that fly
    final colors = <int>[
      for (final placed in plan.blocks)
        if (placed.depth > holder.depth && placed.y >= holder.y && placed.y < holder.y + holder.h)
          for (final value in [placed.style.background, placed.style.color])
            if (value >> 24 != 0) value,
    ];
    return Stack(children: [
      ClipPath(clipper: _Clip(RRect.fromRectAndRadius(rect, Radius.zero), true), child: now),
      Positioned.fill(
        child: IgnorePointer(
          child: ExcludeSemantics(
            child: AnimatedBuilder(
                animation: motion,
                builder: (_, __) => view.guarded(session, () => _frame(view.elapsed, shape, colors))),
          ),
        ),
      ),
    ]);
  }

  Widget _frame(double ms, RRect shape, List<int> colors) {
    final length = Times.lengths[kind].toDouble();
    final rect = shape.outerRect;
    final mid = rect.center;
    final rtl = view.direction == TextDirection.rtl ? -1.0 : 1.0;
    final t = ms / length;
    final layers = <Widget>[];
    if (ms >= length) {
      _layer(layers, now, shape, 0, mid, 1, 1);
    } else if (kind == Times.flip) {
      // The cover for the first half of the turn, the reward for the second, never mirrored
      final first = t < 0.5;
      final turn = first ? Curves.easeIn.transform(2 * t) : Curves.easeOut.transform(2 * t - 1) - 1;
      _layer(layers, first ? before : now, shape, rtl * math.pi / 2 * turn, mid, 1, 1);
    } else if (kind == Times.open) {
      // The reward underneath; the cover's halves swing out about their outer edges, gone in the last 200 ms
      final turn = Curves.easeInOut.transform(t) * math.pi / 2;
      final fade = (length - ms) / 200;
      _layer(layers, now, shape, 0, mid, 1, 1);
      for (var side = -1.0; side < 2; side += 2) {
        final left = side < 0;
        final half = RRect.fromRectAndCorners(
            Rect.fromLTRB(left ? rect.left : mid.dx, rect.top, left ? mid.dx : rect.right, rect.bottom),
            topLeft: left ? shape.tlRadius : Radius.zero,
            bottomLeft: left ? shape.blRadius : Radius.zero,
            topRight: left ? Radius.zero : shape.trRadius,
            bottomRight: left ? Radius.zero : shape.brRadius);
        _layer(layers, before, half, side * turn, left ? rect.centerLeft : rect.centerRight, 1, fade);
      }
    } else if (kind == Times.burst) {
      // The cover swells, then is gone: its pieces fly out and fade while the reward grows in
      final grow = math.min(1.0, (ms - 200) / 300);
      if (ms < 200) {
        _layer(layers, before, shape, 0, mid, 1 + 0.06 * ms / 200, 1);
      } else {
        _layer(layers, now, shape, 0, mid, 0.9 + 0.1 * grow, grow);
      }
    } else {
      // The cover fades into the reward; a Shine first sweeps a band of light over the cover for 600 ms
      final from = kind == Times.shine ? 600.0 : 0.0;
      _layer(layers, ms < from ? before : now, shape, 0, mid, 1, 1);
      if (ms >= from) _layer(layers, before, shape, 0, mid, 1, 1 - (ms - from) / (length - from));
    }
    // Over it all, drawn: the band of light, the cover's pieces, and confetti from the moment the reward appears,
    // gone 1.5 s after the tap at the latest
    final band = kind == Times.shine && ms < 600;
    final burst = kind == Times.burst && ms >= 200 && ms < length;
    final from = appears(kind);
    final falling = confetti && ms >= from && ms < Times.confetti;
    if (band || burst || falling) {
      layers.add(CustomPaint(
          painter: GuardedPainter(view.board.session, (c, size) {
            if (band) _band(c, shape, ms / 600, rtl);
            if (burst) _pieces(c, size, colors, rect, (ms - 200) / (length - 200), false);
            if (falling) _pieces(c, size, colors, rect, (ms - from) / (Times.confetti - from), true);
          }),
          size: Size.infinite));
    }
    return Stack(fit: StackFit.expand, children: layers);
  }

  /// One state's whole frame, clipped to [to], turned by [angle] about the upright line through [origin] (seen
  /// from 600 away), grown by [grow] about [origin] and faded to [opacity].
  static void _layer(
      List<Widget> layers, Widget surface, RRect to, double angle, Offset origin, double grow, double opacity) {
    final cos = math.cos(angle);
    final sin = math.sin(angle);
    layers.add(Opacity(
      opacity: opacity.clamp(0.0, 1.0),
      child: Transform(
        transform: Matrix4.diagonal3Values(grow * cos, grow, cos)
          ..[2] = -sin
          ..[3] = -sin / 600
          ..[8] = sin
          ..[11] = cos / 600,
        origin: origin,
        child: ClipPath(clipper: _Clip(to, false), child: surface),
      ),
    ));
  }

  /// A band of light a quarter of the block wide, tilted 20 degrees, [t] of the way from the start side to the
  /// end side.
  static void _band(Canvas c, RRect shape, double t, double rtl) {
    final rect = shape.outerRect;
    final w = rect.width;
    final band = Rect.fromCenter(center: Offset.zero, width: w / 4, height: rect.height + 2 * w);
    _turned(
        c,
        shape,
        rect.center.dx + rtl * w * 1.25 * (t - 0.5),
        rect.center.dy,
        math.pi / 9,
        band,
        Paint()
          ..shader = ui.Gradient.linear(band.centerLeft, band.centerRight,
              const [Color(0x00FFFFFF), Color(0x99FFFFFF), Color(0x00FFFFFF)], const [0, 0.5, 1]));
  }

  /// Draws [rect] moved to ([x], [y]) and turned by [angle], inside [clip] when there is one.
  @pragma('vm:never-inline')
  static void _turned(Canvas c, RRect? clip, double x, double y, double angle, Rect rect, Paint paint) {
    c.save();
    if (clip != null) c.clipRRect(clip);
    c
      ..translate(x, y)
      ..rotate(angle)
      ..drawRect(rect, paint)
      ..restore();
  }

  /// Small pieces that fly out from the middle of [rect] and fade, or fall over the whole of [size], [t] of the
  /// way. The same pieces every time: each one's share of the way comes from its number.
  static void _pieces(Canvas c, Size size, List<int> colors, Rect rect, double t, bool falling) {
    final count = falling ? 36 : 18;
    final along = falling ? t : Curves.easeOut.transform(t);
    final fade = falling ? math.min(1.0, 4 - 4 * t) : 1 - t;
    final paint = Paint();
    for (var i = 0; i < count; i++) {
      final a = i * 7919 % 97 / 97;
      final e = i * 104729 % 89 / 89;
      final angle = (i / count + a * 0.05) * 2 * math.pi;
      final far = rect.longestSide * 0.6 * (0.35 + 0.65 * e) * along;
      final colour = colors.isEmpty ? _ink : colors[i % colors.length];
      _turned(
          c,
          null,
          falling ? size.width * a + 12 * math.sin(e * 6) * t : rect.center.dx + math.cos(angle) * far,
          falling ? (size.height + 20) * (0.7 + 0.6 * e) * t - 10 : rect.center.dy + math.sin(angle) * far,
          a * 2 * math.pi + 3 * math.pi * (e - 0.5) * t,
          const Rect.fromLTWH(-3, -2, 6, 4),
          paint..color = Color(colour).withValues(alpha: Color(colour).a * fade));
    }
  }
}
