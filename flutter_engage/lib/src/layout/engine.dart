import '../safety/clock.dart';
import '../safety/reasons.dart';
import 'model.dart';
import 'plan.dart';
import 'styles.dart';
import 'text.dart';

/// The layout engine: from a checked layout to every block's exact box, as plain arithmetic within a time limit.
/// The widgets then only draw at those boxes; they never measure a message, so a layout can't hold up a frame
/// however it is written.
///
/// The rules are the design-frame rules every platform's renderer follows:
/// - a vertical container stacks its children with `spacing` between and `padding` around; a horizontal one gives
///   buttons, badges, icons, spacers, dividers and anything with a `width` their own width and shares the rest
///   equally among the others; a layered one puts each child at its `position` and is as tall as its lowest
///   child;
/// - text fills its width, breaks as [TextBreaker] says, and each line is exactly font size times line height
///   tall; a badge or a button is as wide as its label plus padding, never wider than its space;
/// - text in a box of a fixed height that doesn't fit shrinks in steps of 1% down to 85% (when the layout says
///   so), then the box grows: text is never cut;
/// - Custom design and Image banners are laid out on a frame 360 units wide and scaled evenly to the width the
///   message gets, so positions, proportions and line breaks are the same on every screen; "Match my app" is
///   laid out at the width itself;
/// - font sizes grow with the phone's text size (within the cap); padding, spacing and positions don't;
/// - a carousel's slides are all as tall as the tallest, and an Image banner slide is centred in that height;
/// - right-to-left languages mirror every box; each paragraph of a text is set from its own first strong
///   character whatever the language ([Paragraphs]), which moves no box.
///
/// Hard limits on top of the parser's: a block budget, a text budget, a time limit checked at every block and
/// every word, and every number must be a real one within bounds. Anything else throws [Refused].
abstract final class LayoutEngine {
  /// What a "peek" carousel keeps of its place's width for the edge of the next slide and the gap before it, in
  /// logical pixels.
  static const double peek = 40;

  /// The width of one slide in a place [placeWidth] wide.
  static double slideWidth(double placeWidth, bool peeks) => peeks ? _max(1, placeWidth - peek) : placeWidth;

  /// Plans [input]. Throws [Refused] (the message isn't shown, with the reason), [BudgetExceeded] when
  /// [deadline] runs out, or whatever the meter throws to give the frame back ([SliceEnd]): planning again then
  /// gives the same plan, because nothing is kept between calls. A carousel whose slides are all hidden for now
  /// (dates, goals reached, pictures still downloading) gives a plan with no frames.
  static MessagePlan plan(RenderInput input, Deadline deadline) {
    Faults.at(GuardSite.plan);
    final env = input.env;
    final message = input.message;
    if (!(env.availableWidth >= 1 && env.availableWidth <= Limits.maxUnits) ||
        !_usable(env.textScaleFixed) ||
        !_usable(env.textScaleMatch)) {
      throw const Refused(SkipReason.layoutFailed);
    }
    final carousel = message.format == MessageFormat.inlineCarousel;
    final width = slideWidth(env.availableWidth, carousel && (message.carousel?.peek ?? false));
    final passes = <_Pass>[];
    var waiting = false;
    // Compared in logical pixels: slides may be on different frames
    var tallest = 0.0;
    for (final frame in message.frames) {
      deadline.check();
      if (carousel &&
          ((frame.startsAtMs > 0 && env.clockMs < frame.startsAtMs) ||
              (frame.endsAtMs > 0 && env.clockMs >= frame.endsAtMs) ||
              env.goalsDone.contains(frame.hideWhenGoal) ||
              input.leaveOut.contains(frame.slideId))) {
        continue;
      }
      final root = env.dark ? frame.darkRoot ?? frame.root : frame.root;
      if (!_ready(root, input)) {
        // A slide whose picture isn't on the phone yet is left out; a single message waits whole
        if (!carousel) throw const Refused(SkipReason.assetMissing);
        waiting = true;
        continue;
      }
      final pass = _Pass(input, frame, root, width, deadline)..lay();
      tallest = _max(tallest, pass.top.h * pass.scale);
      passes.add(pass);
    }
    final frames = <FramePlan>[];
    for (final pass in passes) {
      frames.add(pass.finish(frames.length, carousel ? tallest / pass.scale : pass.top.h));
    }
    return MessagePlan(message.format, frames, message.dismiss, message.carousel, env, width, waiting);
  }

  /// `1d 02:03:04`: days, then hours, minutes and seconds left from [nowMs] to [toMs] (all zero once it has
  /// ended).
  static String countdownText(int toMs, int nowMs) {
    var left = (toMs - nowMs) ~/ 1000;
    if (left < 0) left = 0;
    return '${left ~/ 86400}d ${_two(left % 86400 ~/ 3600)}:${_two(left % 3600 ~/ 60)}:${_two(left % 60)}';
  }

  @pragma('vm:never-inline')
  static String _two(int n) => n < 10 ? '0$n' : '$n';

  static bool _usable(double textScale) => textScale >= 0.5 && textScale <= 4;

  /// Every picture [block] and the blocks inside it draw is on the phone.
  static bool _ready(Block block, RenderInput input) {
    final asset = input.pictureOf(block);
    final fill = input.fillOf(block);
    final images = input.images;
    if ((asset != null && !images.containsKey(asset)) || (fill != null && !images.containsKey(fill))) return false;
    for (final child in block.children) {
      if (!_ready(child, input)) return false;
    }
    return true;
  }
}

const double _eps = TextBreaker.epsilon;

double _max(double a, double b) => a > b ? a : b;

double _min(double a, double b) => a < b ? a : b;

/// [value], or zero when it isn't set.
double _set(double value) => value.isNaN ? 0 : value;

/// [value] when it is set and isn't zero, else [other].
double _given(double value, double other) => value > 0 || value < 0 ? value : other;

double _offset(Align align, double space, double size) => switch (align) {
      Align.center => (space - size) / 2,
      Align.end => space - size,
      Align.start => 0.0,
    };

/// [align] as it is on the screen: start and end change sides in a right-to-left language.
Align _side(Align align, bool rtl) => rtl && align != Align.center ? (align == Align.start ? Align.end : Align.start) : align;

/// The layout of one frame.
final class _Pass {
  _Pass(this.input, this.frame, this.root, double width, this.deadline)
      : mode = frame.mode,
        frameWidth = frame.mode.fixedFrame ? Limits.frameWidth : width,
        scale = frame.mode.fixedFrame ? width / Limits.frameWidth : 1.0,
        textScale = frame.mode.fixedFrame ? input.env.textScaleFixed : input.env.textScaleMatch,
        theme = input.theme ?? _neutral;

  static final MessageTheme _neutral = MessageTheme();

  final RenderInput input;
  final ParsedFrame frame;
  final Block root;
  final Deadline deadline;
  final DesignMode mode;

  /// Design units across the frame, and logical pixels per unit.
  final double frameWidth;
  final double scale;

  /// Font sizes are multiplied by this; padding, spacing and positions are not.
  final double textScale;
  final MessageTheme theme;
  late PlacedBlock top;
  int _characters = 0;

  void lay() {
    _checkTexts(root);
    top = _lay(root, frameWidth, Direction.vertical, double.nan, double.nan, true);
    deadline.check();
  }

  // ------------------------------------------------------------------------------------------------ texts

  /// What is drawn must have its words in the language chosen, and a frame holds only so much text.
  void _checkTexts(Block block) {
    _count(block.textId, true);
    _count(block.labelId, true);
    // An image's description isn't drawn: without one the image is shown and a screen reader passes it by
    _count(block.altId, false);
    for (final child in block.children) {
      _checkTexts(child);
    }
  }

  void _count(String? id, bool needed) {
    if (id == null) return;
    final words = input.texts[id];
    if (words == null) {
      if (needed) throw const Refused(SkipReason.textMissing);
      return;
    }
    _characters += words.length;
    if (_characters > Limits.maxTextFilled) throw const Refused(SkipReason.limitExceeded);
  }

  /// The width of [text] on one line at [size]: its advance, plus [spacing] once for every letter.
  double _measure(String text, double size, double spacing, int weight) {
    if (text.isEmpty) return 0;
    final width = input.meter.advance(text, weight) * size + (spacing == 0 ? 0 : spacing * letters(text));
    if (!(width >= 0 && width < double.infinity)) throw const Refused(SkipReason.layoutFailed);
    return width;
  }

  TextLines _lines(String words, double width, double size, double spacing, int weight) =>
      TextBreaker.breakLines(words, width, deadline, (line) => _measure(line, size, spacing, weight));

  int _weight(int wanted) => pickWeight(wanted, input.meter.weights);

  // ------------------------------------------------------------------------------------------------ blocks

  PlacedBlock _lay(Block block, double maxW, Direction parent, double fixedW, double fixedH, bool isRoot) {
    deadline.check();
    Faults.at(GuardSite.style);
    final style = Styles.resolve(block, mode, isRoot, input.env.dark, theme);
    final kind = block.kind;
    // Text with a height of its own sits in a box of that height
    if (fixedH.isNaN && (kind.isText || kind.isLabel)) fixedH = style.height;
    // The width it is told to take, else its own, else all it may have
    final width = !fixedW.isNaN ? fixedW : (style.width.isNaN ? maxW : _min(style.width, maxW));
    final PlacedBlock out;
    if (kind == BlockKind.container) {
      out = _container(block, style, width, fixedH);
    } else {
      Faults.at(GuardSite.measure);
      final across = parent == Direction.horizontal;
      switch (kind) {
        case BlockKind.heading:
        case BlockKind.text:
          final words = input.texts[block.textId] ?? '';
          final size = style.fontSize * textScale;
          final inner = _max(0, width - style.padLeft - style.padRight);
          final room = fixedH - style.padTop - style.padBottom;
          final weight = _weight(style.fontWeight);
          var factor = 1.0;
          var laid = _lines(words, inner, size, style.letterSpacing, weight);
          if (input.message.shrinkText && laid.lines.length * size * style.lineHeight > room + _eps) {
            for (var percent = 99; percent >= 85; percent--) {
              factor = percent / 100;
              laid = _lines(words, inner, size * factor, style.letterSpacing, weight);
              if (laid.lines.length * size * factor * style.lineHeight <= room + _eps) break;
            }
          }
          out = _textBox(block, style, width, laid, size * factor, weight, factor, fixedH, _set(fixedH));
        case BlockKind.badge:
        case BlockKind.button:
          final words = input.texts[block.textId] ?? '';
          var size = style.fontSize * textScale;
          final weight = _weight(style.fontWeight);
          final given = !fixedW.isNaN ? fixedW : (style.width.isNaN ? double.nan : _min(style.width, maxW));
          final pad = style.padLeft + style.padRight;
          final room = _max(0, (given.isNaN ? maxW : given) - pad);
          var factor = 1.0;
          var natural = _measure(words, size, style.letterSpacing, weight);
          if (natural > room + _eps && input.message.shrinkText) {
            for (var percent = 99; percent >= 85; percent--) {
              factor = percent / 100;
              if (_measure(words, size * factor, style.letterSpacing, weight) <= room + _eps) break;
            }
            size *= factor;
            natural = _measure(words, size, style.letterSpacing, weight);
          }
          final laid = _lines(words, room, size, style.letterSpacing, weight);
          // As wide as its label, unless it is told a width or its label takes more than a line
          final own = !given.isNaN ? given : (laid.lines.length <= 1 ? _min(maxW, natural + pad) : maxW);
          out = _textBox(block, style, own, laid, size, weight, factor, fixedH, _max(style.minHeight, _set(fixedH)));
        case BlockKind.image:
          // Its own shape, else the file's, else 16 to 9
          var aspect = block.aspect;
          if (!(aspect > 0)) {
            final size = input.images[input.pictureOf(block)];
            aspect = size != null && size.width > 0 && size.height > 0 ? size.width / size.height : 16 / 9;
          }
          out = PlacedBlock(block, style, width, !fixedH.isNaN ? fixedH : _given(style.height, width / aspect));
        case BlockKind.icon:
          out = PlacedBlock(block, style, !fixedW.isNaN ? fixedW : _min(_given(style.width, style.iconSize), maxW),
              !fixedH.isNaN ? fixedH : _given(style.height, style.iconSize));
        case BlockKind.divider:
          // In a row a divider stands upright and is stretched to the row's height
          out = across
              ? PlacedBlock(block, style, _given(style.width, 1), 0)
              : PlacedBlock(block, style, width, !fixedH.isNaN ? fixedH : _given(style.height, 1));
        case BlockKind.spacer:
          final size = Styles.spacers[block.size];
          out = across
              ? PlacedBlock(block, style, size, 0)
              : PlacedBlock(block, style, !fixedW.isNaN ? fixedW : maxW, !fixedH.isNaN ? fixedH : size);
        default:
          out = _gauge(block, style, width, _set(fixedH));
      }
    }
    if (!(out.w >= 0 && out.w <= Limits.maxUnits && out.h >= 0 && out.h <= Limits.maxUnits)) {
      throw const Refused(SkipReason.layoutFailed);
    }
    return out;
  }

  /// A box of text: its lines, each exactly font size times line height tall, inside the padding. [fixedH] is
  /// the height its design gave the box (NaN for none); the box is at least [least] tall.
  PlacedBlock _textBox(Block block, ResolvedStyle style, double width, TextLines laid, double size, int weight,
      double factor, double fixedH, double least) {
    final line = size * style.lineHeight;
    final needed = laid.lines.length * line + style.padTop + style.padBottom;
    return PlacedBlock(block, style, width, _max(needed, least))
      ..text = PlacedText(laid.lines, laid.widths, size, weight, line, style.letterSpacing, factor, needed > fixedH + _eps,
          laid.fromRight);
  }

  /// A countdown or a progress bar: an optional caption, then the digits or the bar.
  PlacedBlock _gauge(Block block, ResolvedStyle style, double width, double least) {
    final out = PlacedBlock(block, style, width, 0);
    var height = 0.0;
    final label = block.labelId;
    final countdown = block.kind == BlockKind.countdown;
    if (label != null) {
      final size = _captionSize * textScale;
      final weight = _weight(400);
      final laid = _lines(input.texts[label] ?? '', width, size, 0, weight);
      out.caption = PlacedText(laid.lines, laid.widths, size, weight, size * _captionLine, 0, 1, false, laid.fromRight);
      height = laid.lines.length * size * _captionLine + (countdown ? PlacedBlock.countdownGap : PlacedBlock.progressGap);
    }
    if (countdown) {
      final size = style.fontSize * textScale;
      final line = size * style.lineHeight;
      out.text = PlacedText([LayoutEngine.countdownText(block.toMs, input.env.clockMs)], const [0], size,
          _weight(style.fontWeight), line, style.letterSpacing, 1, false);
      height += line;
    } else {
      out.total = block.goalKeys.length;
      for (final goal in block.goalKeys) {
        if (input.env.goalsDone.contains(goal)) out.done++;
      }
      height += PlacedBlock.progressBar;
    }
    out.h = _max(height, least);
    return out;
  }

  static const double _captionSize = 13;
  static const double _captionLine = 1.4;

  // ------------------------------------------------------------------------------------------------ containers

  PlacedBlock _container(Block block, ResolvedStyle style, double width, double fixedH) {
    final inner = _max(0, width - style.padLeft - style.padRight);
    final clock = input.env.clockMs;
    final kids = [
      for (final child in block.children)
        // A countdown that has ended and hides at its end takes no space
        if (!(child.kind == BlockKind.countdown && child.hideAtEnd && child.toMs <= clock)) child,
    ];
    final least = _max(_set(style.height), _set(fixedH));
    final rows = style.padTop + style.padBottom;
    final out = PlacedBlock(block, style, width, 0);
    final placed = <PlacedBlock>[];
    out.children = placed;
    switch (block.direction) {
      case Direction.layered:
        var lowest = 0.0;
        for (final kid in kids) {
          // A child without a place of its own fills the container from its corner. (Places belong to the
          // design frame; "Match my app" has none)
          final at = kid.style;
          final own = at.positioned && mode != DesignMode.matchApp;
          final w = own && !at.positionW.isNaN ? at.positionW : width;
          final item = _lay(kid, w, Direction.layered, w, own ? at.positionH : double.nan, false);
          if (own) {
            item.x = at.positionX;
            item.y = at.positionY;
            item.z = at.z;
          }
          placed.add(item);
          lowest = _max(lowest, item.y + item.h);
        }
        out.h = _max(lowest, least);
      case Direction.horizontal:
        out.h = _max(_row(kids, style, inner, _max(0, least - rows), placed) + rows, least);
      case Direction.vertical:
        var y = style.padTop;
        for (var i = 0; i < kids.length; i++) {
          final item = _lay(kids[i], inner, Direction.vertical, double.nan, double.nan, false);
          item.x = style.padLeft + _offset(item.style.align ?? style.align ?? Align.start, inner, item.w);
          item.y = y;
          placed.add(item);
          y += item.h + (i < kids.length - 1 ? style.spacing : 0);
        }
        out.h = _max(y + style.padBottom, least);
    }
    return out;
  }

  /// In a row, text, images, containers, countdowns and progress bars without a width of their own share the
  /// space; the rest keep their width.
  static bool _shares(Block block) {
    final kind = block.kind;
    return block.style.width.isNaN &&
        (kind.isText ||
            kind == BlockKind.container ||
            kind == BlockKind.image ||
            kind == BlockKind.countdown ||
            kind == BlockKind.progress);
  }

  /// A row: the children that keep their own width first, then the others share what is left equally. Returns
  /// the height inside the padding.
  double _row(List<Block> kids, ResolvedStyle style, double inner, double leastH, List<PlacedBlock> placed) {
    final count = kids.length;
    final gaps = style.spacing * (count > 1 ? count - 1 : 0);
    final items = List<PlacedBlock?>.filled(count, null);
    var fixed = 0;
    var used = 0.0;
    var cap = inner;
    for (var round = 0;; round++) {
      fixed = 0;
      used = 0;
      for (var i = 0; i < count; i++) {
        if (_shares(kids[i])) continue;
        fixed++;
        final item = _lay(kids[i], cap, Direction.horizontal, double.nan, double.nan, false);
        items[i] = item;
        used += item.w;
      }
      if (round > 0 || fixed == 0 || !(used + gaps > inner + _eps)) break;
      // Too wide together: each gets an equal share at most
      cap = _max(0, (inner - gaps) / fixed);
    }
    final share = fixed == count ? 0.0 : _max(0, inner - gaps - used) / (count - fixed);
    var content = 0.0;
    for (var i = 0; i < count; i++) {
      final item = items[i] ??= _lay(kids[i], share, Direction.horizontal, share, double.nan, false);
      placed.add(item);
      if (!_stretches(item)) content = _max(content, item.h);
    }
    final height = _max(content, leastH);
    var x = style.padLeft;
    for (var i = 0; i < count; i++) {
      final item = placed[i];
      item.x = x;
      item.y = style.padTop;
      if (_stretches(item)) {
        item.h = height;
      } else {
        item.y += _offset(item.style.align ?? style.align ?? Align.center, height, item.h);
      }
      x += item.w + (i < count - 1 ? style.spacing : 0);
    }
    return height;
  }

  /// Dividers and spacers take a row's height.
  static bool _stretches(PlacedBlock item) =>
      item.block.kind == BlockKind.divider || item.block.kind == BlockKind.spacer;

  // ------------------------------------------------------------------------------------------------ placing

  /// The frame's boxes in painting order, mirrored for right-to-left.
  FramePlan finish(int index, double frameHeight) {
    if (!(frameHeight >= 0 && frameHeight <= Limits.maxFrameHeight && top.w > 0 && scale > 0)) {
      throw const Refused(SkipReason.layoutFailed);
    }
    final blocks = <PlacedBlock>[];
    // An Image banner slide shorter than the tallest slide is centred in the carousel's height
    _flatten(top, 0, mode == DesignMode.imageBanner ? (frameHeight - top.h) / 2 : 0, 0, 1, null, blocks);
    return FramePlan(index, frame.slideId, mode, root.id, frameWidth, frameHeight, scale, blocks, frame.tapAction,
        frame.background, frame.banner,
        swaps: input.swaps);
  }

  /// Puts [item] and everything inside it on the frame's list, in painting order, at its place on the frame.
  /// [x] and [y] are its corner before any mirroring.
  void _flatten(PlacedBlock item, double x, double y, int depth, double opacity, Align? parentAlign, List<PlacedBlock> out) {
    if (out.length >= Limits.maxBlocks) throw const Refused(SkipReason.limitExceeded);
    final style = item.style;
    final rtl = input.env.rtl;
    item.x = rtl ? frameWidth - x - item.w : x;
    item.y = y;
    // The last line of defence before a widget ever sees these numbers
    if (!(item.x.abs() <= Limits.maxUnits && y.abs() <= Limits.maxUnits)) throw const Refused(SkipReason.layoutFailed);
    item.depth = depth;
    item.opacity = opacity * style.opacity;
    item.textAlign = _side(style.textAlign ?? style.align ?? parentAlign ?? Align.start, rtl);
    item.lineAlign = item.block.kind.isLabel ? _side(style.textAlign ?? Align.center, rtl) : item.textAlign;
    out.add(item);
    final children = item.children;
    if (children == null) return;
    item.children = null;
    if (item.block.direction == Direction.layered) {
      // Painted by z, in the layout's own order where z is equal
      for (var place = 1; place < children.length; place++) {
        final moved = children[place];
        var at = place;
        while (at > 0 && children[at - 1].z > moved.z) {
          children[at] = children[at - 1];
          at--;
        }
        children[at] = moved;
      }
    }
    for (final child in children) {
      // (Until it is put on the list a child's x and y are its place inside this block)
      _flatten(child, x + child.x, y + child.y, depth + 1, item.opacity, style.align, out);
    }
  }
}
