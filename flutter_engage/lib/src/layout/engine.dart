import '../safety/clock.dart';
import '../safety/reasons.dart';
import 'blocks.dart';
import 'model.dart';
import 'plan.dart';
import 'styles.dart';
import 'taps.dart';
import 'text.dart';

/// The layout engine: from a checked layout to every block's exact box, as plain arithmetic within a time limit.
/// The widgets then only draw at those boxes; they never measure a message, so a layout can't hold up a frame
/// however it is written.
///
/// The rules are the published layout rules every platform's renderer follows:
/// - a vertical container stacks its children with `spacing` between and `padding` around; a horizontal one gives
///   buttons, badges, icons, spacers, dividers and anything with a `width` their own width (each an equal share
///   at most when together they are too wide, the share of the narrow ones going once to the others) and shares
///   the rest equally among the others, or places them by `justify` when none shares; a layered one puts each
///   child at its `position` and is as tall as its lowest child;
/// - text is cleaned ([cleanText]), fills its width, breaks as [TextBreaker] says, and each line is exactly font
///   size times line height tall; a badge or a button is as wide as its widest line plus padding, never wider
///   than its space;
/// - text in a box of a fixed height that doesn't fit shrinks in steps of 1% down to 85% (when the layout says
///   so), then the box grows: text is never cut;
/// - Custom design and Image banners are laid out on a frame 360 units wide and scaled evenly to the width the
///   message gets (never past [designMaxWidth]), so positions, proportions and line breaks are the same on every
///   screen; "Match my app" is laid out at the width itself;
/// - font sizes grow with the phone's text size, each design mode by its own amount; padding, spacing and
///   positions don't;
/// - a carousel's slides (and the messages of a rotating place) are all as tall as the tallest: an Image banner
///   slide is centred in that height, every other slide's root takes it;
/// - right-to-left languages mirror every box; each paragraph of a text is set from its own first strong
///   character whatever the language ([Paragraphs]), which moves no box.
///
/// A message is refused (nothing is shown, [Refused] with the reason) before layout for a picture with a side of
/// 0 or less ([SkipReason.imageSize]) or a block's text longer than [Limits.maxBlockText] code points
/// ([SkipReason.textTooLong]), in every root of the message whether it is shown or not; and after layout for a
/// block of more than [Limits.maxLines] lines ([SkipReason.tooManyLines]), a frame taller than
/// [Limits.maxFrameHeight] ([SkipReason.frameTooTall]) or a box edge outside [Limits.boxMin] to [Limits.boxMax]
/// ([SkipReason.boxOutOfBounds]). A time limit is checked at every block and every word.
abstract final class LayoutEngine {
  /// What a "peek" carousel with the default settings keeps of its place's width for the edge of the next slide
  /// (32) and the gap before it (8), in logical pixels.
  static const double peek = 40;

  /// A Custom design frame is never drawn wider than this (logical pixels, one and a half times its 360 units),
  /// and an Image banner never wider than [imageBannerMaxWidth]: on a wider space it is centred.
  static const double designMaxWidth = 540;
  static const double imageBannerMaxWidth = 600;

  /// The widest an inline banner or card, a carousel slide, and the column of a full-screen message or a story
  /// part are drawn; a bottom sheet's widest; a dialog's widest.
  static const double columnMaxWidth = 600;
  static const double sheetMaxWidth = 640;
  static const double dialogMaxWidth = 480;

  /// The margin of an inline message on each side when its place reports no usable width, and a dialog's margin
  /// on every side.
  static const double inlineMargin = 16;
  static const double dialogMargin = 24;

  /// A bottom sheet is never taller than this share of the window.
  static const double sheetMaxHeightShare = 0.9;

  /// The most messages a rotating place shows.
  static const int maxRotation = 5;

  /// Where the slides of a carousel with [settings] sit in a place [placeWidth] wide that shows [slides] slides.
  ///
  /// "Full" is the place's width (no gap, no inset). "Peek" is the place less the inset and the gap, at the start;
  /// "centered_peek" the place less both on each side, in the middle. A slide is never narrower than half the
  /// place (the inset shrinks before the gap does), and never wider than [columnMaxWidth], which comes last: on a
  /// wider place more of the next slide shows, and "full" sits at the start like "peek", with the carousel's gap.
  /// One slide shown is the place's width, [columnMaxWidth] at most, in the middle. Rounded to 4 decimals.
  static CarouselTrack track(double placeWidth, CarouselSettings? settings, [int slides = 2]) {
    if (slides < 2) {
      final slide = _four(_min(placeWidth, columnMaxWidth));
      return CarouselTrack(slide, 0, 0, _four((placeWidth - slide) / 2), slide);
    }
    var sides = settings == null || !settings.peek ? 0 : (settings.centred ? 2 : 1);
    final double wanted;
    if (sides == 0) {
      if (placeWidth <= columnMaxWidth) return CarouselTrack(_four(placeWidth), 0, 0, 0, _four(placeWidth));
      sides = 1;
      wanted = columnMaxWidth;
    } else {
      wanted = placeWidth - sides * (settings!.inset + settings.gap);
    }
    final slide = _four(_min(_max(wanted, placeWidth / 2), columnMaxWidth));
    final side = _four((placeWidth - slide) / sides);
    final gap = _four(_min(settings?.gap ?? 8, side));
    return CarouselTrack(slide, gap, _four(side - gap), sides == 2 ? _four((placeWidth - slide) / 2) : 0, _four(slide + gap));
  }

  /// The width of each slide of a carousel with [settings] in a place [placeWidth] wide that shows [slides]
  /// slides ([track]).
  static double slideWidth(double placeWidth, CarouselSettings? settings, [int slides = 2]) =>
      track(placeWidth, settings, slides).slide;

  /// The width of what a message of [format] draws in a window [screenWidth] wide: an inline message's place
  /// ([placeRatio] of the window when the app reported one from 0.2 to 1.0, the window less [inlineMargin] on each
  /// side otherwise); a bottom sheet, the window up to [sheetMaxWidth]; a dialog, the window less [dialogMargin]
  /// on each side up to [dialogMaxWidth]; a full-screen message, the whole window (its colour fills it). Rounded
  /// to 4 decimals.
  static double surfaceWidth(MessageFormat format, double screenWidth, [double? placeRatio]) {
    final double width;
    if (!format.overlay) {
      width = placeRatio != null && placeRatio >= 0.2 && placeRatio <= 1.0
          ? screenWidth * placeRatio
          : screenWidth - 2 * inlineMargin;
    } else if (format == MessageFormat.dialog) {
      width = _max(0, _min(screenWidth - 2 * dialogMargin, dialogMaxWidth));
    } else if (format == MessageFormat.bottomSheet) {
      width = _min(screenWidth, sheetMaxWidth);
    } else {
      width = screenWidth;
    }
    return _four(width);
  }

  /// The width a message of [format] is laid out at (its column) in a window [screenWidth] wide, in logical
  /// pixels: what it draws ([surfaceWidth]), and for an inline banner or card and for a full-screen message
  /// [columnMaxWidth] at most. A carousel gets its place (each slide is [columnMaxWidth] at most, [track]).
  static double availableWidth(MessageFormat format, double screenWidth, [double? placeRatio]) {
    final surface = surfaceWidth(format, screenWidth, placeRatio);
    return format == MessageFormat.inlineCarousel || format == MessageFormat.bottomSheet || format == MessageFormat.dialog
        ? surface
        : _four(_min(surface, columnMaxWidth));
  }

  /// Logical pixels per unit of a design frame in [mode] given [available] logical pixels: at most
  /// [designMaxWidth] / 360 for a Custom design, [imageBannerMaxWidth] / 360 for an Image banner.
  static double designScale(double available, [DesignMode mode = DesignMode.custom]) =>
      _min(available, mode == DesignMode.imageBanner ? imageBannerMaxWidth : designMaxWidth) / Limits.frameWidth;

  /// Plans [input]. Throws [Refused] (the message isn't shown, with the reason), [BudgetExceeded] when
  /// [deadline] runs out, or whatever the meter throws to give the frame back ([SliceEnd]): planning again then
  /// gives the same plan, because nothing is kept between calls. A carousel whose slides are all hidden for now
  /// (dates, goals reached, pictures still downloading) gives a plan with no frames; with one slide left it is
  /// one frame at its own height.
  static MessagePlan plan(RenderInput input, Deadline deadline) {
    Faults.at(GuardSite.plan);
    MessagePlan one(String? state, int at) {
      final message = _Message(input, deadline, state, at)..lay();
      if (message.carousel) _share(message.passes);
      return message.finish();
    }

    // A message with an optional block is laid out in every state of the block, and must fit in each
    return MessageBlocks.installed?.plan(input, one) ?? one(null, 0);
  }

  /// Plans the messages of a place that rotates them (inline banners and cards, in the order shown; at most
  /// [maxRotation], the rest are left out): each is planned on its own, with its own texts, mode and overflow
  /// rule, and a message refused on its own is left out while the others still show. Those shown share the
  /// tallest one's height, as the slides of a carousel do. Throws [Refused] only when the shared height breaks a
  /// limit for all of them, and [BudgetExceeded] or [SliceEnd] as [plan] does.
  static RotationPlan planRotation(List<RenderInput> inputs, Deadline deadline) {
    Faults.at(GuardSite.plan);
    final count = inputs.length < maxRotation ? inputs.length : maxRotation;
    final plans = List<MessagePlan?>.filled(count, null);
    final refused = List<Refused?>.filled(count, null);
    final kept = <int, _Message>{};
    for (var i = 0; i < count; i++) {
      try {
        final message = _Message(inputs[i], deadline)..lay();
        if (message.carousel || message.passes.length != 1) throw const Refused(SkipReason.invalidLayout);
        // A Question or a Reveal is drawn in its states, which a rotation doesn't plan: such a message is left out of
        // one, reported, and shows where it is the only message
        if (MessageBlocks.installed != null && inputs[i].message.frames.first.blocks.any((block) => block.extra != null)) {
          throw const Refused(SkipReason.blockNotDrawn);
        }
        // Its own limits at its own height first, then laid out again to share the height
        message.finish();
        message.passes.single.relay(double.nan);
        kept[i] = message;
      } on Refused catch (reason) {
        refused[i] = reason;
      }
    }
    _share([for (final message in kept.values) message.passes.single]);
    for (final entry in kept.entries) {
      plans[entry.key] = entry.value.finish();
    }
    return RotationPlan(plans, refused);
  }

  /// The frames of [passes] share the tallest one's height, compared in logical pixels (frames of different modes
  /// have different scales). An Image banner is centred in that height; every other root is laid out again with
  /// it as a height its parent fixed. A difference below a billionth of a unit is the same height, so the noise
  /// of converting between units never lays a frame out again.
  static void _share(List<LayoutPass> passes) {
    var tallest = 0.0;
    for (final pass in passes) {
      tallest = _max(tallest, pass.top.h * pass.scale);
    }
    for (final pass in passes) {
      var shared = tallest / pass.scale;
      final own = pass.top.h;
      if ((shared - own).abs() <= 1e-9) {
        shared = own;
      } else if (pass.mode == DesignMode.imageBanner) {
        pass.offset = (shared - own) / 2;
      } else {
        pass.relay(shared);
      }
      pass.frameHeight = shared;
    }
  }

  /// `1d 02:03:04`: days, then hours, minutes and whole seconds left from [nowMs] to [toMs], rounded down (all
  /// zero once it has ended).
  static String countdownText(int toMs, int nowMs) {
    var left = (toMs - nowMs) ~/ 1000;
    if (left < 0) left = 0;
    return '${left ~/ 86400}d ${_two(left % 86400 ~/ 3600)}:${_two(left % 3600 ~/ 60)}:${_two(left % 60)}';
  }

  /// Whether a countdown to [toMs] that hides at its end ([hideAtEnd]) still shows at [nowMs]: it goes at its
  /// end, with no box and no gap.
  static bool countdownShown(int toMs, bool hideAtEnd, int nowMs) => !(hideAtEnd && toMs <= nowMs);

  @pragma('vm:never-inline')
  static String _two(int n) => n < 10 ? '0$n' : '$n';
}

/// One message being planned: its checks, then one pass for the message or for each slide shown.
final class _Message {
  _Message(this.input, this.deadline, [this.state, this.at = 0])
      : carousel = input.message.format == MessageFormat.inlineCarousel;

  final RenderInput input;
  final Deadline deadline;
  final bool carousel;

  /// The state its optional block is laid out in (null: its first), and that state's place among the block's
  /// states: its frames are numbered from there, so the pictures of two states never share a name.
  final String? state;
  final int at;

  /// The width of each frame: the available width, or a carousel's slide width once the slides shown are known.
  double width = 0;
  final List<LayoutPass> passes = [];
  bool waiting = false;

  /// Text id to its words, cleaned for layout.
  final Map<String, String> words = {};

  void lay() {
    final env = input.env;
    final message = input.message;
    if (!(env.availableWidth >= 1 && env.availableWidth <= Limits.maxUnits) ||
        !_usable(env.textScaleFixed) ||
        !_usable(env.textScaleMatch)) {
      throw const Refused(SkipReason.layoutFailed);
    }
    // Every root of the message, shown or not (a dark design in light mode too, every slide), before anything is
    // laid out: one bad slide refuses the whole carousel
    for (final frame in message.frames) {
      for (final block in frame.blocks) {
        deadline.check();
        if (block.kind == BlockKind.image) {
          final size = input.images[input.pictureOf(block)];
          if (size != null && size.known && !(size.width > 0 && size.height > 0)) {
            throw const Refused(SkipReason.imageSize);
          }
        }
        _clean(block.textId);
        _clean(block.labelId);
      }
    }
    final shown = <ParsedFrame>[];
    for (final frame in message.frames) {
      deadline.check();
      if (carousel &&
          ((frame.startsAtMs > 0 && env.clockMs < frame.startsAtMs) ||
              (frame.endsAtMs > 0 && env.clockMs >= frame.endsAtMs) ||
              env.goalsDone.contains(frame.hideWhenGoal) ||
              input.leaveOut.contains(frame.slideId))) {
        continue;
      }
      if (!_ready(_root(frame))) {
        // A slide whose picture isn't on the phone yet is left out; a single message waits whole
        if (!carousel) throw const Refused(SkipReason.assetMissing);
        waiting = true;
        continue;
      }
      shown.add(frame);
    }
    // A carousel's slide (with one slide shown, the place's width); an inline banner or card is never wider
    // than its column; a pop-up is laid out at the width its host worked out
    width = carousel
        ? LayoutEngine.slideWidth(env.availableWidth, message.carousel, shown.length)
        : (message.format.overlay ? env.availableWidth : _min(env.availableWidth, LayoutEngine.columnMaxWidth));
    for (final frame in shown) {
      passes.add(LayoutPass._(this, frame, _root(frame), width)..lay());
    }
  }

  Block _root(ParsedFrame frame) => input.env.dark ? frame.darkRoot ?? frame.root : frame.root;

  /// Cleans the words of text [id] once and checks their length (in code points, as every platform counts).
  void _clean(String? id) {
    if (id == null || words.containsKey(id)) return;
    final raw = input.texts[id];
    if (raw == null) return;
    final clean = cleanText(raw);
    if (clean.length > Limits.maxBlockText && clean.runes.length > Limits.maxBlockText) {
      throw const Refused(SkipReason.textTooLong);
    }
    words[id] = clean;
  }

  MessagePlan finish() {
    final frames = <FramePlan>[];
    for (final pass in passes) {
      frames.add(pass.finish(frames.length + at));
    }
    return MessagePlan(input.message.format, frames, input.message.dismiss, input.message.carousel, input.env, width,
        waiting,
        changesAtMs: _changesAt());
  }

  /// The next moment the plan changes: a countdown laid out that hides at its end, a slide's start or end.
  int _changesAt() {
    final now = input.env.clockMs;
    var next = 0;
    void at(int ms) {
      if (ms > now && (next == 0 || ms < next)) next = ms;
    }

    if (carousel) {
      for (final frame in input.message.frames) {
        at(frame.startsAtMs);
        at(frame.endsAtMs);
      }
    }
    for (final pass in passes) {
      for (final block in pass.laidRoot) {
        if (block.kind == BlockKind.countdown && block.hideAtEnd) at(block.toMs);
      }
    }
    return next;
  }

  static bool _usable(double textScale) => textScale >= 0.5 && textScale <= 4;

  /// Every picture [block] and the blocks inside it draw is on the phone.
  bool _ready(Block block) {
    final asset = input.pictureOf(block);
    final fill = input.fillOf(block);
    final images = input.images;
    if ((asset != null && !images.containsKey(asset)) || (fill != null && !images.containsKey(fill))) return false;
    for (final child in block.children) {
      if (!_ready(child)) return false;
    }
    return true;
  }
}

/// Where the slides of a carousel sit in their place, in logical pixels: a slide's width, the space between two,
/// how much of a neighbour shows at a side, the left edge of the slide in front (left to right; right to left
/// mirrors it), and the step from slide to slide.
final class CarouselTrack {
  const CarouselTrack(this.slide, this.gap, this.inset, this.x, this.pitch);

  final double slide;
  final double gap;
  final double inset;
  final double x;
  final double pitch;
}

const double _eps = TextBreaker.epsilon;

double _max(double a, double b) => a > b ? a : b;

double _min(double a, double b) => a < b ? a : b;

double _four(double value) => (value * 10000).roundToDouble() / 10000;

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

/// The layout of one frame. The blocks add-on lays its blocks out with it.
final class LayoutPass {
  LayoutPass._(this._owner, this.frame, this.root, double width)
      : input = _owner.input,
        deadline = _owner.deadline,
        mode = frame.mode,
        frameWidth = frame.mode.fixedFrame ? Limits.frameWidth : width,
        scale = frame.mode.fixedFrame ? LayoutEngine.designScale(width, frame.mode) : 1.0,
        textScale = frame.mode.fixedFrame
            ? _clamp(_owner.input.env.textScaleFixed, RenderEnvironment.maxTextScale)
            : _clamp(_owner.input.env.textScaleMatch, RenderEnvironment.maxMatchTextScale),
        theme = _owner.input.theme ?? _neutral;

  static final MessageTheme _neutral = MessageTheme();

  /// The state the message's optional block is laid out in; null: its first.
  String? get state => _owner.state;

  /// [value] from 1 to [top].
  static double _clamp(double value, double top) => value < 1 ? 1 : (value > top ? top : value);

  final _Message _owner;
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

  /// The frame's height in its own units, and how far down the root sits in it (an Image banner slide centred in
  /// a carousel's height).
  double frameHeight = 0;
  double offset = 0;

  void lay() {
    _checkTexts(root);
    relay(double.nan);
  }

  /// Lays the root out (again), with [fixedH] as a height its parent fixed (NaN for none).
  void relay(double fixedH) {
    top = layBlock(root, frameWidth, Direction.vertical, double.nan, fixedH, true);
    frameHeight = top.h;
    offset = 0;
    deadline.check();
  }

  /// Every block of the root laid out (a countdown that has ended and hides included: it changes nothing).
  Iterable<Block> get laidRoot sync* {
    final stack = [root];
    while (stack.isNotEmpty) {
      final block = stack.removeLast();
      yield block;
      stack.addAll(block.children);
    }
  }

  /// The style the design gives [block] on this frame.
  ResolvedStyle style(Block block) => Styles.resolve(block, mode, false, input.env.dark, theme);

  /// The one-line width of the words of text [id] at [size] (already scaled) and [weight].
  double width(String? id, double size, int weight) => _measure(_words(id), size, 0, _weight(weight));

  // ------------------------------------------------------------------------------------------------ texts

  /// What is drawn must have its words in the language chosen. A caption whose text has no words is an empty
  /// caption (it still takes its gap); an image's description isn't drawn, so an image may go without one.
  void _checkTexts(Block block) {
    if (block.textId != null && !input.texts.containsKey(block.textId)) throw const Refused(SkipReason.textMissing);
    for (final child in block.children) {
      _checkTexts(child);
    }
  }

  /// The words of text [id], cleaned; empty for none.
  String _words(String? id) => _owner.words[id] ?? '';

  /// The width of [text] on one line at [size]: its advance, plus [spacing] once for every cluster; never below
  /// zero.
  double _measure(String text, double size, double spacing, int weight) {
    if (text.isEmpty) return 0;
    final width = input.meter.advance(text, weight) * size + (spacing == 0 ? 0 : spacing * letters(text));
    if (!width.isFinite) throw const Refused(SkipReason.layoutFailed);
    return width > 0 ? width : 0;
  }

  TextLines _lines(String words, double width, double size, double spacing, int weight) =>
      TextBreaker.breakLines(words, width, deadline, (line) => _measure(line, size, spacing, weight));

  double _natural(String words, double size, double spacing, int weight) =>
      TextBreaker.naturalWidth(words, (line) => _measure(line, size, spacing, weight));

  int _weight(int wanted) => pickWeight(wanted, input.meter.weights);

  // ------------------------------------------------------------------------------------------------ blocks

  /// [block] laid out in [maxW], in a container going [parent]'s way; [fixedW] and [fixedH] are sizes its parent
  /// fixed (NaN: none), and [isRoot] says it is the frame's outermost container (or a state's design).
  PlacedBlock layBlock(Block block, double maxW, Direction parent, double fixedW, double fixedH, bool isRoot) {
    deadline.check();
    Faults.at(GuardSite.style);
    final style = block.look ?? Styles.resolve(block, mode, isRoot, input.env.dark, theme);
    final kind = block.kind;
    // A block of the blocks add-on: its box is the add-on's
    final made = block.extra == null ? null : MessageBlocks.installed?.lay(block, this, style, maxW, fixedW, fixedH);
    // Text with a height of its own sits in a box of that height
    if (fixedH.isNaN && (kind.isText || kind.isLabel)) fixedH = style.height;
    // The width it is told to take, else its own, else all it may have
    final width = !fixedW.isNaN ? fixedW : (style.width.isNaN ? maxW : _min(style.width, maxW));
    final PlacedBlock out;
    if (made != null) {
      out = made;
    } else if (kind == BlockKind.container) {
      out = container(block, style, width, fixedH);
    } else {
      Faults.at(GuardSite.measure);
      final across = parent == Direction.horizontal;
      switch (kind) {
        case BlockKind.heading:
        case BlockKind.text:
          final words = _words(block.textId);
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
          final words = _words(block.textId);
          var size = style.fontSize * textScale;
          final weight = _weight(style.fontWeight);
          final given = !fixedW.isNaN ? fixedW : (style.width.isNaN ? double.nan : _min(style.width, maxW));
          final pad = style.padLeft + style.padRight;
          final room = _max(0, (given.isNaN ? maxW : given) - pad);
          var factor = 1.0;
          // As wide as its widest line, each without the break spaces at its ends
          var natural = _natural(words, size, style.letterSpacing, weight);
          if (natural > room + _eps && input.message.shrinkText) {
            for (var percent = 99; percent >= 85; percent--) {
              factor = percent / 100;
              if (_natural(words, size * factor, style.letterSpacing, weight) <= room + _eps) break;
            }
            size *= factor;
            natural = _natural(words, size, style.letterSpacing, weight);
          }
          final laid = _lines(words, room, size, style.letterSpacing, weight);
          // As wide as its label, unless it is told a width or its label takes more than a line
          final own = !given.isNaN ? given : (laid.lines.length <= 1 ? _min(maxW, natural + pad) : maxW);
          out = _textBox(block, style, own, laid, size, weight, factor, fixedH, _max(style.minHeight, _set(fixedH)));
        case BlockKind.image:
          // Its own shape, else the picture's (kept from 1:10 to 10:1), else 16 to 9
          var aspect = block.aspect;
          if (!(aspect > 0)) {
            final size = input.images[input.pictureOf(block)];
            aspect = size != null && size.known && size.width > 0 && size.height > 0
                ? _min(_max(size.width / size.height, _aspectMin), _aspectMax)
                : 16 / 9;
          }
          out = PlacedBlock(block, style, width, !fixedH.isNaN ? fixedH : _given(style.height, width / aspect));
        case BlockKind.icon:
          out = PlacedBlock(block, style, !fixedW.isNaN ? fixedW : _min(_given(style.width, style.iconSize), maxW),
              !fixedH.isNaN ? fixedH : _given(style.height, style.iconSize));
        case BlockKind.divider:
          // In a row a divider stands upright, within its space, and is stretched to the row's height
          out = across
              ? PlacedBlock(block, style, _min(_given(style.width, 1), maxW), 0)
              : PlacedBlock(block, style, width, !fixedH.isNaN ? fixedH : _given(style.height, 1));
        case BlockKind.spacer:
          final size = Styles.spacers[block.size];
          out = across
              ? PlacedBlock(block, style, _min(size, maxW), 0)
              : PlacedBlock(block, style, !fixedW.isNaN ? fixedW : maxW, !fixedH.isNaN ? fixedH : size);
        default:
          out = _gauge(block, style, width, _set(fixedH));
      }
    }
    // Every size is a real number and never below zero; how large it may be is checked once it is placed
    if (!(out.w >= 0 && out.w < double.infinity && out.h >= 0 && out.h < double.infinity)) {
      throw const Refused(SkipReason.layoutFailed);
    }
    return out;
  }

  static const double _aspectMin = 0.1;
  static const double _aspectMax = 10;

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
      final laid = _lines(_words(label), width, size, 0, weight);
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

  /// A container with [style], [width] wide and at least [fixedH] tall (NaN: no least height).
  PlacedBlock container(Block block, ResolvedStyle style, double width, double fixedH) {
    final inner = _max(0, width - style.padLeft - style.padRight);
    final clock = input.env.clockMs;
    final kids = [
      for (final child in block.children)
        // A countdown that has ended and hides at its end takes no space
        if (child.kind != BlockKind.countdown || LayoutEngine.countdownShown(child.toMs, child.hideAtEnd, clock)) child,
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
          // A child without a place of its own fills the container from its corner; one with a place but no
          // width reaches the container's right edge. (Places belong to the design frame; "Match my app" has
          // none)
          final at = kid.style;
          final own = at.positioned && mode != DesignMode.matchApp;
          final w = !own ? width : (!at.positionW.isNaN ? at.positionW : _max(0, width - at.positionX));
          final item = layBlock(kid, w, Direction.layered, w, own ? at.positionH : double.nan, false);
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
          final item = layBlock(kids[i], inner, Direction.vertical, double.nan, double.nan, false);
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

  /// A row. The children that keep their own width are laid out first with the whole width as their space; when
  /// together they are too wide, each gets an equal share at most, and what the narrower ones leave of their
  /// share goes once, equally, to the others. The children that share then split what is left equally. When none
  /// shares and space is left over, `justify` places them. Returns the height inside the padding.
  double _row(List<Block> kids, ResolvedStyle style, double inner, double leastH, List<PlacedBlock> placed) {
    final count = kids.length;
    final gaps = style.spacing * (count > 1 ? count - 1 : 0);
    final items = List<PlacedBlock?>.filled(count, null);
    var fixed = 0;
    var used = 0.0;
    for (var i = 0; i < count; i++) {
      if (_shares(kids[i])) continue;
      fixed++;
      used += (items[i] = layBlock(kids[i], inner, Direction.horizontal, double.nan, double.nan, false)).w;
    }
    if (fixed > 0 && used + gaps > inner + _eps) {
      // Too wide together: each gets an equal share at most
      final cap = _max(0, (inner - gaps) / fixed);
      final narrow = List<bool>.filled(count, false);
      var narrowCount = 0;
      var narrowWidth = 0.0;
      for (var i = 0; i < count; i++) {
        if (items[i] == null) continue;
        final item = items[i] = layBlock(kids[i], cap, Direction.horizontal, double.nan, double.nan, false);
        if (item.w < cap - _eps) {
          narrow[i] = true;
          narrowCount++;
          narrowWidth += item.w;
        }
      }
      if (narrowCount > 0 && narrowCount < fixed) {
        // What the narrow ones leave goes to the others, once
        final cap2 = _max(0, (inner - gaps - narrowWidth) / (fixed - narrowCount));
        for (var i = 0; i < count; i++) {
          if (items[i] == null || narrow[i]) continue;
          items[i] = layBlock(kids[i], cap2, Direction.horizontal, double.nan, double.nan, false);
        }
      }
      used = 0;
      for (final item in items) {
        if (item != null) used += item.w;
      }
    }
    final flexible = count - fixed;
    final share = flexible == 0 ? 0.0 : _max(0, inner - gaps - used) / flexible;
    var content = 0.0;
    for (var i = 0; i < count; i++) {
      final item = items[i] ??= layBlock(kids[i], share, Direction.horizontal, share, double.nan, false);
      placed.add(item);
      if (!_stretches(item)) content = _max(content, item.h);
    }
    final height = _max(content, leastH);
    // Justify: only when no child shares the space and some is left over
    final slack = flexible == 0 ? inner - gaps - used : 0.0;
    var start = 0.0;
    var extra = 0.0;
    if (slack > _eps) {
      switch (style.justify) {
        case Justify.center:
          start = slack / 2;
        case Justify.end:
          start = slack;
        case Justify.between:
          if (count > 1) extra = slack / (count - 1);
        case Justify.start:
          break;
      }
    }
    var x = style.padLeft + start;
    for (var i = 0; i < count; i++) {
      final item = placed[placed.length - count + i];
      item.x = x;
      item.y = style.padTop;
      if (_stretches(item)) {
        item.h = height;
      } else {
        item.y += _offset(item.style.align ?? style.align ?? Align.center, height, item.h);
      }
      x += item.w + (i < count - 1 ? style.spacing + extra : 0);
    }
    return height;
  }

  /// Dividers and spacers take a row's height.
  static bool _stretches(PlacedBlock item) =>
      item.block.kind == BlockKind.divider || item.block.kind == BlockKind.spacer;

  // ------------------------------------------------------------------------------------------------ placing

  /// The frame's boxes in painting order, mirrored for right-to-left, at [frameHeight] (a carousel's shared
  /// height, else the root's), with every size limit checked: the frame's height first, then each box in order,
  /// its lines and then its edges.
  FramePlan finish(int index) {
    if (!(frameHeight <= Limits.maxFrameHeight)) throw const Refused(SkipReason.frameTooTall);
    if (!(frameHeight >= 0 && top.w > 0 && scale > 0)) throw const Refused(SkipReason.layoutFailed);
    final blocks = <PlacedBlock>[];
    _flatten(top, 0, offset, 0, 1, null, false, blocks);
    // Of the boxes that take a tap, the ones that keep it, and where each answers to one
    var candidates = <HitArea>[
      for (final item in blocks)
        if (item.block.kind == BlockKind.button || (item.block.tapAction != null && !input.noTap.contains(item.block)))
          HitArea(item.block.id, item.x, item.y, item.w, item.h),
    ];
    // An optional block has taps of its own, and decides what else takes one around it
    final own = MessageBlocks.installed?.taps(blocks, candidates);
    if (own != null) candidates = own.$1;
    final kept = Taps.resolve(own?.$2 ?? candidates);
    return FramePlan(index, frame.slideId, mode, root.id, frameWidth, frameHeight, scale, blocks, frame.tapAction,
        frame.background, frame.banner,
        swaps: input.swaps,
        textScale: textScale,
        hitAreas: Taps.areas(own?.$3(kept) ?? kept, frameWidth, frameHeight, scale),
        tapDropped: kept.length == candidates.length
            ? const []
            : [
                for (final box in candidates)
                  if (!kept.contains(box)) box.id,
              ],
        dimmed: own?.$4 ?? const [],
        fill: _fill(),
        tapLabelId: frame.tapLabelId);
  }

  /// The colour around the frame: the slide's or story part's own, else the root's one plain colour, else the
  /// theme's surface for a pop-up and nothing for a message in a place. A root filled with a gradient or a
  /// picture has no one colour: as the shared suite has it, the theme's surface is around it.
  int _fill() {
    if (frame.background != 0) return frame.background;
    final own = top.style.background;
    if (own != 0) return own;
    return input.message.format.overlay ? (input.env.dark ? theme.dark : theme.light)[2] : 0;
  }

  /// Puts [item] and everything inside it on the frame's list, in painting order, at its place on the frame.
  /// [x] and [y] are its corner before any mirroring. [parentAlign] is its container's `align`, and [inRow] says
  /// whether that container is a row.
  void _flatten(PlacedBlock item, double x, double y, int depth, double opacity, Align? parentAlign, bool inRow,
      List<PlacedBlock> out) {
    // (The parts the blocks add-on makes are boxes of their own, not blocks)
    if (out.length >= Limits.maxBlocks && MessageBlocks.installed == null) throw const Refused(SkipReason.limitExceeded);
    final style = item.style;
    final rtl = input.env.rtl;
    item.x = rtl ? frameWidth - x - item.w : x;
    item.y = y;
    // The last line of defence before a widget ever sees these numbers
    final lines = item.text?.lines.length ?? 0;
    final captionLines = item.caption?.lines.length ?? 0;
    if (lines > Limits.maxLines || captionLines > Limits.maxLines) throw const Refused(SkipReason.tooManyLines);
    if (!_inside(item.x) || !_inside(item.y) || !_inside(item.x + item.w) || !_inside(item.y + item.h)) {
      throw const Refused(SkipReason.boxOutOfBounds);
    }
    item.depth = depth;
    item.opacity = opacity * style.opacity;
    // In a row `align` places a block up and down, never its text
    final side = style.textAlign ??
        (item.block.kind.isLabel ? Align.center : null) ??
        (inRow ? null : style.align ?? parentAlign) ??
        Align.start;
    item.textAlign = item.lineAlign = _side(side, rtl);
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
    final row = item.block.direction == Direction.horizontal;
    for (final child in children) {
      // (Until it is put on the list a child's x and y are its place inside this block)
      _flatten(child, x + child.x, y + child.y, depth + 1, item.opacity, style.align, row, out);
    }
  }

  static bool _inside(double edge) => edge >= Limits.boxMin && edge <= Limits.boxMax;
}
