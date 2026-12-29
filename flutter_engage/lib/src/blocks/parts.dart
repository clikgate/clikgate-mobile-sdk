import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../layout/model.dart' as layout;
import '../layout/plan.dart';
import '../layout/styles.dart';
import '../runtime/runtime.dart';
import '../view/guarded.dart';
import 'board.dart';
import 'pieces.dart';

const int _ink = 0xFF1A1A1A;

/// A colour that shows on [color].
int _on(int color) =>
    ((color >> 16 & 255) * 299 + (color >> 8 & 255) * 587 + (color & 255) * 114) ~/ 1000 > 150 ? _ink : 0xFFFFFFFF;

TextStyle _text(double size, int weight, int color) => TextStyle(
      color: Color(color),
      fontFamily: MessagesRuntime.instance.meter.family,
      fontSize: size,
      fontWeight: FontWeight.values[(weight ~/ 100 - 1).clamp(0, 8)],
    );

/// What the add-on draws itself: an option's mark, and the stars and faces of a rating.
class Marks extends StatelessWidget {
  const Marks(this.board, this.placed, this.piece, {super.key});

  final Board board;
  final PlacedBlock placed;
  final Piece piece;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: GuardedPainter(board.session, _draw, repaint: board.changed), size: Size.infinite);

  void _draw(Canvas c, Size size) {
    final ask = piece.ask;
    if (ask == null) return;
    final w = size.width;
    final h = size.height;
    final m = math.min(w, h);
    final cx = w / 2;
    final cy = h / 2;
    final bits = board.live.chosen[piece.at];
    final type = piece.type;
    final chosen = type == 'star' ? piece.n < bits : (type == 'face' ? piece.n + 1 == bits : bits >> piece.n & 1 == 1);
    final colour = placed.style.color != 0 ? placed.style.color : _ink;
    final line = math.max(1.0, m / 12);
    final paint = Paint()
      ..color = Color(colour)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = line
      ..style = chosen ? PaintingStyle.fill : PaintingStyle.stroke;
    switch (type) {
      case 'mark':
        // A ring for a single choice, a square for several; filled, with a tick, when chosen
        final corner = ask.kind == 0 ? m / 2 : m / 5;
        c.drawRRect(RRect.fromRectAndRadius((Offset.zero & size).deflate(line), Radius.circular(math.max(0, corner - line))), paint);
        if (!chosen) return;
        c.drawPath(
            Path()
              ..moveTo(w * 0.27, h * 0.52)
              ..lineTo(w * 0.43, h * 0.68)
              ..lineTo(w * 0.74, h * 0.33),
            Paint()
              ..color = Color(_on(colour))
              ..style = PaintingStyle.stroke
              ..strokeCap = StrokeCap.round
              ..strokeJoin = StrokeJoin.round
              ..strokeWidth = line * 1.2);
      case 'star':
        final path = Path();
        for (var k = 0; k < 10; k++) {
          final angle = -math.pi / 2 + k * math.pi / 5;
          final far = m * (k.isEven ? 0.38 : 0.16);
          final x = cx + math.cos(angle) * far;
          final y = cy + m * 0.02 + math.sin(angle) * far;
          k == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
        }
        c.drawPath(path..close(), paint..strokeWidth = line * 0.6);
      default:
        // Of the faces only the chosen one is marked
        c.drawCircle(Offset(cx, cy), m * 0.36, paint..strokeWidth = line * 0.6);
        final eyes = Paint()..color = Color(chosen ? _on(colour) : colour);
        for (final x in [cx - m * 0.13, cx + m * 0.13]) {
          c.drawCircle(Offset(x, cy - m * 0.09), m * 0.035, eyes);
        }
        // From the worst to the best: the mouth turns from down to up
        final turn = (piece.n - 2) / 2;
        final y = cy + m * 0.12 - turn * m * 0.04;
        c.drawPath(
            Path()
              ..moveTo(cx - m * 0.15, y)
              ..quadraticBezierTo(cx, cy + m * 0.12 + turn * m * 0.16, cx + m * 0.15, y),
            eyes
              ..style = PaintingStyle.stroke
              ..strokeCap = StrokeCap.round
              ..strokeWidth = line * 0.6);
    }
  }
}

/// An option's box as it is drawn while chosen: its fill and border over the box it was made with.
class ChosenBox extends StatelessWidget {
  const ChosenBox(this.board, this.placed, this.style, {super.key});

  final Board board;
  final PlacedBlock placed;
  final ResolvedStyle style;

  @override
  Widget build(BuildContext context) => CustomPaint(painter: GuardedPainter(board.session, _draw), size: Size.infinite);

  void _draw(Canvas c, Size size) {
    final s = style;
    final half = math.min(size.width, size.height) / 2;
    final shape = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(s.pill ? size.height / 2 : math.min(s.cornerRadius, half)));
    if (s.background != 0) c.drawRRect(shape, Paint()..color = Color(s.background));
    if (s.borderWidth > 0 && s.borderColor != 0) {
      final width = math.min(s.borderWidth, half);
      c.drawRRect(
          shape.deflate(width / 2),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = width
            ..color = Color(s.borderColor));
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
  Widget build(BuildContext context) =>
      CustomPaint(painter: GuardedPainter(board.session, _draw, repaint: board.changed), size: Size.infinite);

  void _draw(Canvas c, Size size) {
    final words = board.text(board.copiedShown ? piece.copiedId : piece.copyId);
    if (words == null) return;
    final text = TextPainter(
      text: TextSpan(text: words, style: _text(13 * piece.scale, 600, placed.style.color != 0 ? placed.style.color : _ink)),
      textDirection: board.view.direction,
      textScaler: TextScaler.noScaling,
      maxLines: 1,
    )..layout();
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
    _value = TextEditingValue(text: typed, selection: TextSelection.collapsed(offset: typed.length));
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
        update(() {});
      }, board.session);

  /// Closes the keyboard.
  void close() {
    _connection?.close();
    _connection = null;
  }

  @override
  TextEditingValue? get currentTextEditingValue => _value;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) => safely(() {
        // A line break becomes a space; at most the limit, in characters (code points): more is cut at the limit
        var text = value.text.replaceAll('\r\n', ' ').replaceAll('\n', ' ').replaceAll('\r', ' ');
        final most = widget.piece.ask?.most ?? 0;
        if (text.runes.length > most) text = String.fromCharCodes(text.runes.take(most));
        var next = value;
        if (text != value.text) {
          next = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
          _connection?.setEditingState(next);
        }
        _value = next;
        board.live.typed[widget.piece.at] = text;
        board
          ..hold()
          ..poke();
        update(() {});
      }, board.session);

  @override
  void performAction(TextInputAction action) => safely(() => board.submit(widget.piece), board.session);

  @override
  void connectionClosed() => safely(() {
        _connection = null;
        update(() {});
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
            CustomPaint(painter: GuardedPainter(board.session, _draw), size: Size.infinite),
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
    final text = TextPainter(
      text: TextSpan(
          text: words, style: _text(scaled, s.fontWeight, hint ? (ink & 0xFFFFFF) | 0x99000000 : ink).copyWith(height: s.lineHeight)),
      textDirection: board.view.direction,
      textAlign: switch (widget.placed.textAlign) {
        layout.Align.center => TextAlign.center,
        layout.Align.end => TextAlign.end,
        layout.Align.start => TextAlign.start,
      },
      textScaler: TextScaler.noScaling,
    )..layout(maxWidth: math.max(0, inner.width));
    c.clipRect(inner);
    // Taller than the field: its last lines show
    final top = inner.top + math.min(0, inner.height - text.height);
    text.paint(c, Offset(inner.left, top));
    if (isOpen) {
      final at = hint ? Offset.zero : text.getOffsetForCaret(TextPosition(offset: typed.length), Rect.zero);
      c.drawRect(Rect.fromLTWH(inner.left + at.dx, top + at.dy, 1.5, scaled * s.lineHeight), Paint()..color = Color(ink));
    }
    text.dispose();
  }
}

/// Clips to everything but [rect].
class Outside extends CustomClipper<Path> {
  Outside(this.rect);

  final Rect rect;

  @override
  Path getClip(Size size) => Path()
    ..fillType = PathFillType.evenOdd
    ..addRect(Offset.zero & size)
    ..addRect(rect);

  @override
  bool shouldReclip(Outside oldClipper) => oldClipper.rect != rect;
}

/// Clips to [shape].
class _Inside extends CustomClipper<RRect> {
  _Inside(this.shape);

  final RRect shape;

  @override
  RRect getClip(Size size) => shape;

  @override
  bool shouldReclip(_Inside oldClipper) => oldClipper.shape != shape;
}

/// One change of a block drawn over time: a Reveal's animation (or its one fade when the phone reduces motion),
/// or a Question's fade from one step to the next. It only draws: the state that leaves and the one that comes,
/// each the whole frame as Engage draws it, moved, turned or faded inside the block's box. No box moves for good
/// and nothing is laid out.
class Show extends StatelessWidget {
  const Show(this.view, this.motion, this.kind, this.confetti, this.now, this.before, this.holder, this.plan, {super.key});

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
      ClipPath(clipper: Outside(rect), child: now),
      Positioned.fill(
        child: IgnorePointer(
          child: ExcludeSemantics(
            child: AnimatedBuilder(animation: motion, builder: (_, __) => _frame(view.elapsed, shape, colors)),
          ),
        ),
      ),
    ]);
  }

  Widget _frame(double ms, RRect shape, List<int> colors) {
    final length = Times.lengths[kind].toDouble();
    final rect = shape.outerRect;
    final w = rect.width;
    final h = rect.height;
    final rtl = view.direction == TextDirection.rtl ? -1.0 : 1.0;
    final session = view.board.session;
    Widget clip(Widget surface, [RRect? to]) => ClipRRect(clipper: _Inside(to ?? shape), child: surface);
    Widget turned(Widget child, double angle, Offset origin) => Transform(
          transform: Matrix4.identity()
            ..setEntry(3, 2, 1 / 600)
            ..rotateY(angle),
          origin: origin,
          child: child,
        );
    Widget faded(Widget child, double opacity) => Opacity(opacity: opacity.clamp(0.0, 1.0), child: child);
    final children = <Widget>[];
    if (ms >= length) {
      children.add(clip(now));
    } else {
      switch (kind) {
        case Times.flip:
          // The cover for the first half of the turn, the reward for the second, never mirrored
          final half = length / 2;
          if (ms < half) {
            children.add(turned(clip(before), rtl * math.pi / 2 * Curves.easeIn.transform(ms / half), rect.center));
          } else {
            final e = Curves.easeOut.transform((ms - half) / half);
            children.add(turned(clip(now), -rtl * math.pi / 2 * (1 - e), rect.center));
          }
        case Times.open:
          // The reward underneath; the cover's halves swing out about their outer edges, gone in the last 200 ms
          children.add(clip(now));
          final e = Curves.easeInOut.transform(ms / length);
          final fade = ms > length - 200 ? 1 - (ms - (length - 200)) / 200 : 1.0;
          final left = RRect.fromRectAndCorners(Rect.fromLTWH(rect.left, rect.top, w / 2, h),
              topLeft: shape.tlRadius, bottomLeft: shape.blRadius);
          final right = RRect.fromRectAndCorners(Rect.fromLTWH(rect.left + w / 2, rect.top, w / 2, h),
              topRight: shape.trRadius, bottomRight: shape.brRadius);
          children
            ..add(faded(turned(clip(before, left), -math.pi / 2 * e, Offset(rect.left, rect.center.dy)), fade))
            ..add(faded(turned(clip(before, right), math.pi / 2 * e, Offset(rect.right, rect.center.dy)), fade));
        case Times.shine:
          // A band of light a quarter of the block wide, tilted 20 degrees, from the start side to the end side
          if (ms < 600) {
            children
              ..add(clip(before))
              ..add(clip(CustomPaint(
                  painter: GuardedPainter(session, (c, _) => _band(c, rect, ms / 600, rtl)), size: Size.infinite)));
          } else {
            children
              ..add(clip(now))
              ..add(faded(clip(before), 1 - (ms - 600) / (length - 600)));
          }
        case Times.burst:
          // The cover swells, then is gone: its pieces fly out and fade while the reward grows in
          if (ms < 200) {
            final grow = 1 + 0.06 * ms / 200;
            children.add(Transform(transform: _scaled(grow), origin: rect.center, child: clip(before)));
          } else {
            final t = math.min(1.0, (ms - 200) / 300);
            children
              ..add(faded(Transform(transform: _scaled(0.9 + 0.1 * t), origin: rect.center, child: clip(now)), t))
              ..add(CustomPaint(
                  painter: GuardedPainter(session,
                      (c, size) => _pieces(c, size, colors, 18, rect.center, math.max(w, h) * 0.6, (ms - 200) / (length - 200), false)),
                  size: Size.infinite));
          }
        default:
          children
            ..add(clip(now))
            ..add(faded(clip(before), 1 - ms / length));
      }
    }
    // Confetti from the moment the reward appears, gone 1.5 s after the tap at the latest
    final from = appears(kind);
    if (confetti && ms >= from && ms < Times.confetti) {
      children.add(CustomPaint(
          painter: GuardedPainter(session, (c, size) => _pieces(c, size, colors, 36, Offset.zero, 0, (ms - from) / (Times.confetti - from), true)),
          size: Size.infinite));
    }
    return Stack(fit: StackFit.expand, children: children);
  }

  static Matrix4 _scaled(double by) => Matrix4.diagonal3Values(by, by, 1);

  static void _band(Canvas c, Rect rect, double t, double rtl) {
    final w = rect.width;
    final h = rect.height;
    final from = rtl > 0 ? -w / 8 : w + w / 8;
    final to = rtl > 0 ? w + w / 8 : -w / 8;
    final x = rect.left + from + (to - from) * t;
    final band = Rect.fromCenter(center: Offset.zero, width: w / 4, height: h + 2 * w);
    c
      ..save()
      ..translate(x, rect.center.dy)
      ..rotate(math.pi / 9)
      ..drawRect(
          band,
          Paint()
            ..shader = ui.Gradient.linear(band.centerLeft, band.centerRight,
                const [Color(0x00FFFFFF), Color(0x99FFFFFF), Color(0x00FFFFFF)], const [0, 0.5, 1]))
      ..restore();
  }

  /// Small pieces that fly out from [centre] as far as [reach] and fade, or fall over the whole of [size], [t] of
  /// the way. The same pieces every time: each one's share of the way comes from its number.
  static void _pieces(Canvas c, Size size, List<int> colors, int count, Offset centre, double reach, double t, bool falling) {
    if (t < 0 || t > 1) return;
    for (var i = 0; i < count; i++) {
      final a = i * 7919 % 97 / 97;
      final e = i * 104729 % 89 / 89;
      final Offset start;
      final Offset end;
      if (falling) {
        start = Offset(size.width * a, -10);
        end = Offset(size.width * a + 12 * math.sin(e * 6), (size.height + 20) * (0.7 + 0.6 * e) - 10);
      } else {
        final angle = (i / count + a * 0.05) * 2 * math.pi;
        final far = reach * (0.35 + 0.65 * e);
        start = centre;
        end = Offset(centre.dx + math.cos(angle) * far, centre.dy + math.sin(angle) * far);
      }
      final along = falling ? t : Curves.easeOut.transform(t);
      final at = Offset.lerp(start, end, along)!;
      final opacity = falling ? (t < 0.75 ? 1.0 : 1 - (t - 0.75) / 0.25) : 1 - t;
      final colour = colors.isEmpty ? _ink : colors[i % colors.length];
      c
        ..save()
        ..translate(at.dx, at.dy)
        ..rotate(a * 2 * math.pi + 3 * math.pi * (e - 0.5) * t)
        ..drawRect(const Rect.fromLTWH(-3, -2, 6, 4),
            Paint()..color = Color(colour).withValues(alpha: Color(colour).a * opacity.clamp(0.0, 1.0)))
        ..restore();
    }
  }
}
