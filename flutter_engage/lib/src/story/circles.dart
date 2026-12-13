import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../layout/plan.dart' show ImageNeed;
import '../layout/styles.dart' show MessageTheme;
import '../image/decoder.dart';
import '../runtime/extensions.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/reasons.dart';
import '../view/guarded.dart';

/// A place's row of story circles: up to [StoryRow.most], sliding sideways when they don't all fit, from the
/// right in a language written from the right. A ring in the theme's primary colour marks a story not seen yet,
/// a grey one a story seen. Each circle is one button for a screen reader ("Story: Offers, not seen"), 76 wide
/// and taller than 44, reached by a keyboard too, with its label under it. Showing the row is no view of any
/// story: only opening one is.
///
/// Everything is drawn inside the guard of the row's own session: an error in it empties the place. Pictures
/// are decoded off the screen's isolate at the circle's size, counted against the add-on's image memory, and
/// given back with the session; one that doesn't fit leaves the label's first letter in its place.
class StoryCircles extends StatefulWidget {
  const StoryCircles({super.key, required this.runtime, required this.row, required this.session});

  final MessagesRuntime runtime;
  final StoryRow row;
  final MessageSession session;

  /// A circle's cell and its ring, the gap between cells and the room at the row's ends, in logical pixels.
  static const double cell = 76;
  static const double ring = 68;
  static const double gap = 4;
  static const double side = 12;
  static const double label = 12;
  static const double _ringWidth = 2.5;
  static const double _ringGap = 2;

  /// The ring of a story seen before, and the words under it.
  static const Color seenRing = Color(0xFFBDBDBD);

  /// The height of the row for labels [labelSize] high.
  static double heightFor(double labelSize) => side / 2 + ring + gap + (labelSize * 1.4).ceilToDouble() + side / 2;

  @override
  State<StoryCircles> createState() => _StoryCirclesState();
}

class _StoryCirclesState extends State<StoryCircles> with GuardedState<StoryCircles> {
  final Map<int, ui.Image> _pictures = {};
  MessageSession? _loaded;
  int _pressed = -1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    safely(_load, widget.session);
  }

  @override
  void didUpdateWidget(StoryCircles oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) safely(_load, widget.session);
  }

  /// Decodes the circles' pictures once for each session (the session holds them, and gives them back).
  void _load() {
    final session = widget.session;
    if (identical(_loaded, session)) return;
    _loaded = session;
    _pictures.clear();
    final ratio = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    final px = ((StoryCircles.ring - 2 * (StoryCircles._ringWidth + StoryCircles._ringGap)) * ratio).ceil();
    final circles = widget.row.circles;
    for (var i = 0; i < circles.length; i++) {
      final need = circles[i].picture;
      if (need == null) continue;
      final index = i;
      unawaited(Guard.async(GuardSite.decode, session, () async {
        final store = widget.runtime.store;
        final memory = widget.runtime.memory;
        if (store == null || memory == null || !session.alive) return;
        try {
          final bytes = await store.load(need.sha256, need.bytes);
          final picture = await MessageImages(session, memory)
              .load(ImageNeed('story_circle_$index', need.assetId, px, px, true), bytes, sha256: need.sha256);
          if (session.alive && identical(_loaded, session)) update(() => _pictures[index] = picture);
        } on Refused {
          // No room for it, or the file went: the label's first letter stays
        }
      }));
    }
  }

  void _open(int index) => Guard.call(GuardSite.touch, widget.session, () => widget.row.open(index));

  void _press(int index) => update(() => _pressed = index);

  @override
  Widget build(BuildContext context) => guarded(widget.session, () {
        final row = widget.row;
        final runtime = widget.runtime;
        final dark = runtime.around(context, 0).dark;
        final theme = row.theme ?? MessageTheme();
        final palette = dark ? theme.dark : theme.light;
        final accent = Color(palette[0]);
        // The labels grow with the phone's text size, up to the organisation's cap
        final scaler = MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
        final grown = (scaler.scale(StoryCircles.label) / StoryCircles.label).clamp(1.0, row.textScaleCap);
        final size = StoryCircles.label * grown;
        final tall = StoryCircles.heightFor(size);
        final words = runtime.words;
        return GuardScope(
          session: widget.session,
          child: Directionality(
            textDirection: row.rtl ? TextDirection.rtl : TextDirection.ltr,
            child: SizedBox(
              height: tall,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: StoryCircles.side),
                itemCount: row.circles.length,
                separatorBuilder: (_, __) => const SizedBox(width: StoryCircles.gap),
                itemBuilder: (context, index) {
                  final circle = row.circles[index];
                  void open() => _open(index);
                  final said = (words[circle.seen ? 'story_seen' : 'story_new'] ?? '').replaceAll('{label}', circle.label);
                  return Semantics(
                    container: true,
                    button: true,
                    label: said,
                    onTap: open,
                    excludeSemantics: true,
                    child: Focus(
                      includeSemantics: false,
                      onKeyEvent: (_, event) {
                        if (event is! KeyDownEvent || !_keys.contains(event.logicalKey)) return KeyEventResult.ignored;
                        open();
                        return KeyEventResult.handled;
                      },
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        excludeFromSemantics: true,
                        onTapDown: (_) => _press(index),
                        onTapUp: (_) => _press(-1),
                        onTapCancel: () => _press(-1),
                        onTap: open,
                        child: Opacity(
                          opacity: _pressed == index ? 0.6 : 1,
                          child: SizedBox(
                            width: StoryCircles.cell,
                            height: tall,
                            child: Column(children: [
                              SizedBox(
                                width: StoryCircles.cell,
                                height: StoryCircles.side / 2 + StoryCircles.ring + StoryCircles.gap,
                                child: CustomPaint(
                                  painter: GuardedPainter(
                                      widget.session, (canvas, size) => _ring(canvas, size, circle, accent, _pictures[index])),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 2),
                                child: Text(
                                  circle.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  textScaler: TextScaler.noScaling,
                                  style: TextStyle(
                                    inherit: false,
                                    fontFamily: runtime.meter.family,
                                    fontSize: size,
                                    height: 1.3,
                                    fontWeight: circle.seen ? FontWeight.w400 : FontWeight.w600,
                                    color: Color(circle.seen ? palette[6] : palette[3]),
                                  ),
                                ),
                              ),
                            ]),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
      });

  /// The ring, and inside it the picture (filling the circle) or the label's first letter on the accent.
  static void _ring(Canvas canvas, Size size, StoryCircle circle, Color accent, ui.Image? picture) {
    const r = StoryCircles.ring / 2;
    final centre = Offset(size.width / 2, StoryCircles.side / 2 + r);
    canvas.drawCircle(
      centre,
      r - StoryCircles._ringWidth / 2,
      Paint()
        ..isAntiAlias = true
        ..style = PaintingStyle.stroke
        ..strokeWidth = StoryCircles._ringWidth
        ..color = circle.seen ? StoryCircles.seenRing : accent,
    );
    const inner = r - StoryCircles._ringWidth - StoryCircles._ringGap;
    final box = Rect.fromCircle(center: centre, radius: inner);
    if (picture != null) {
      canvas.save();
      canvas.clipPath(Path()..addOval(box));
      paintImage(canvas: canvas, rect: box, image: picture, fit: BoxFit.cover, filterQuality: FilterQuality.medium);
      canvas.restore();
      return;
    }
    canvas.drawCircle(centre, inner, Paint()..color = accent);
    final letter = String.fromCharCodes(circle.label.trim().runes.take(1));
    if (letter.isEmpty) return;
    final text = TextPainter(
      text: TextSpan(
        text: letter,
        style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: inner, fontWeight: FontWeight.w700),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    text.paint(canvas, centre - Offset(text.width / 2, text.height / 2));
    text.dispose();
  }

  static final Set<LogicalKeyboardKey> _keys = {
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.select,
  };
}
