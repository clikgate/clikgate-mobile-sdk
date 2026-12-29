import '../safety/reasons.dart';
import 'model.dart';
import 'styles.dart';
import 'text.dart';

/// Text as it is drawn: its lines as broken, in design units.
final class PlacedText {
  const PlacedText(this.lines, this.widths, this.fontSize, this.fontWeight, this.lineHeight, this.letterSpacing,
      this.shrink, this.overflowed,
      [this.fromRight]);

  final List<String> lines;

  /// For each line, whether its paragraph is set from the right: a paragraph is set from its own first strong
  /// character, whatever the direction of the message, the app or the phone. Null: every line follows the
  /// frame's direction.
  final List<bool>? fromRight;

  /// Each line's width.
  final List<double> widths;

  /// The font size as drawn: after the phone's text size and any shrinking.
  final double fontSize;

  /// The weight of the font it is drawn with: one the app's font has.
  final int fontWeight;

  /// The height of one line.
  final double lineHeight;
  final double letterSpacing;

  /// 1, or the factor the text was shrunk by to fit a box of a fixed height (never below 0.85).
  final double shrink;

  /// The text needs more height than the fixed box its design gave it, so the box grew. Text is never cut.
  final bool overflowed;

  /// The widest line's width (0 for no lines).
  double get widest {
    var most = 0.0;
    for (final width in widths) {
      if (width > most) most = width;
    }
    return most;
  }
}

/// One block, placed: its box on the frame in design units, already mirrored for right-to-left. The engine fills
/// one in for each block; nothing changes it afterwards.
final class PlacedBlock {
  PlacedBlock(this.block, this.style, this.w, this.h);

  final Block block;
  final ResolvedStyle style;

  /// From the frame's top-left corner.
  double x = 0;
  double y = 0;
  double w;
  double h;

  /// The order among the children of a layered container.
  int z = 0;

  /// 0 for the frame's root.
  int depth = 0;

  /// The block's own opacity times its containers'.
  double opacity = 1;

  /// The side its text lines up on (already swapped for right-to-left), the first of: its own `text_align`; the
  /// middle for a badge or a button; its own `align`, then its container's, unless that container is a row (in a
  /// row `align` places a block up and down, never its text); the start.
  Align textAlign = Align.start;

  /// Where its lines are drawn across the box, inside the padding: the same as [textAlign].
  Align lineAlign = Align.start;

  /// Heading, text, badge, button: its lines. Countdown: one line, the digits (their width isn't measured:
  /// they change every second).
  PlacedText? text;

  /// Countdown, progress: the caption above it.
  PlacedText? caption;

  /// Progress: how many of its goals are reached, and how many it follows.
  int done = 0;
  int total = 0;

  /// The engine's own, while it works: the blocks inside this one, each still placed from this one's corner.
  /// Null in a finished plan.
  List<PlacedBlock>? children;

  /// How far down the box the first line of [text] is drawn: under the top padding, except that a badge's or a
  /// button's lines sit in the middle of its height. Each line is [PlacedText.lineHeight] tall, and its letters
  /// stand in the middle of that height.
  double get textTop {
    final lines = text;
    return lines != null && block.kind.isLabel ? (h - lines.lines.length * lines.lineHeight) / 2 : style.padTop;
  }

  /// Countdown, progress: how far down the box the digits' line or the bar starts: under the caption's lines and
  /// the gap after them, or at the top when there is no caption. Neither has padding: the caption, the digits
  /// and the bar take the box's whole width.
  double get gaugeTop {
    final lines = caption;
    if (lines == null) return 0;
    return lines.lines.length * lines.lineHeight + (block.kind == BlockKind.countdown ? countdownGap : progressGap);
  }

  /// What lies between a caption and a countdown's digits, between a caption and a progress bar, and the height
  /// of the bar (its ends are round, and its filled part is never shorter than it is high).
  static const double countdownGap = 4;
  static const double progressGap = 6;
  static const double progressBar = 8;

  /// The corner radius as drawn: half the height for a pill, never more than half a side.
  double get radius {
    if (style.pill) return h / 2;
    final half = w < h ? w / 2 : h / 2;
    return style.cornerRadius < half ? style.cornerRadius : half;
  }
}

/// One picture a frame draws: which stored image, for which block, and how large it is on the screen.
final class ImageNeed {
  const ImageNeed(this.key, this.assetId, this.width, this.height, this.cover);

  /// What the decoded picture is kept under: the block's id, or the block's id and [fillSuffix] for an image
  /// fill.
  final String key;
  final String assetId;

  /// The box in physical pixels: decode no larger than this.
  final int width;
  final int height;

  /// The picture fills the box (and is cropped); else it is fitted inside it.
  final bool cover;

  static const String fillSuffix = r'$bg';
}

/// A box that takes a tap, or the area where it answers to one: a block's id and a rectangle in frame units.
final class HitArea {
  const HitArea(this.id, this.x, this.y, this.w, this.h);

  final String id;
  final double x;
  final double y;
  final double w;
  final double h;

  bool holds(double px, double py) => px >= x && px < x + w && py >= y && py < y + h;
}

/// One frame, planned: the message, or one carousel slide. Everything the widgets need to draw it without
/// measuring anything again. [blocks] are in painting order.
final class FramePlan {
  const FramePlan(this.index, this.slideId, this.mode, this.rootId, this.widthUnits, this.heightUnits, this.scale,
      this.blocks, this.tapAction, this.background, this.banner,
      {this.swaps = const {},
      this.textScale = 1,
      this.hitAreas = const [],
      this.tapDropped = const [],
      this.fill = 0,
      this.tapLabelId,
      this.dimmed = const []});

  /// The boxes that can't be used yet (the buttons that wait while an optional block asks or is closed), in box
  /// order: drawn at [dimmedOpacity] of their opacity, and a tap on one does nothing.
  final List<String> dimmed;

  static const double dimmedOpacity = 0.4;

  /// Where each tappable box (a button, a tappable block) answers to taps, in frame units and in the order of
  /// [blocks]: at least 44 logical pixels each way where the frame and its neighbours leave the room, inside
  /// the frame, and never overlapping another.
  final List<HitArea> hitAreas;

  /// The ids of the boxes that were written as tappable and aren't: one that overlaps a later one, or the fifth
  /// and later of a frame. They are drawn as they are.
  final List<String> tapDropped;

  /// The colour around the frame where its space is wider or taller than it is (ARGB), zero for none: a slide's
  /// or a story part's own, else its root's one plain colour, else for a pop-up the theme's surface.
  final int fill;

  /// The text id of what a screen reader calls a tap on the whole frame, when the layout names it.
  final String? tapLabelId;

  /// How much this frame's font sizes grew with the phone's text size (its design mode's own amount).
  final double textScale;

  /// Block id to asset id, for the images that differ in the language shown.
  final Map<String, String> swaps;

  final int index;
  final String? slideId;
  final DesignMode mode;
  final String rootId;

  /// The frame in design units: 360 wide for Custom design and Image banners, the width in logical pixels for
  /// "Match my app".
  final double widthUnits;
  final double heightUnits;

  /// Logical pixels per design unit: the whole frame is scaled evenly to the width it gets, never past
  /// `LayoutEngine.designMaxWidth` for a design frame (a wider space centres it). 1 for "Match my app".
  final double scale;
  final List<PlacedBlock> blocks;

  /// A tap on the whole frame, as written (to be checked before it is ever carried out), if any.
  final Map<String, Object?>? tapAction;

  /// A slide's background colour (ARGB), zero for none.
  final int background;

  /// A slide laid out as a banner (else a card).
  final bool banner;

  /// The frame in logical pixels.
  double get width => widthUnits * scale;
  double get height => heightUnits * scale;

  /// The pictures this frame draws (image blocks and image fills), each with its box in physical pixels at
  /// [devicePixelRatio], for decoding at the size shown.
  List<ImageNeed> images(double devicePixelRatio) {
    final out = <ImageNeed>[];
    final px = scale * devicePixelRatio;
    for (final placed in blocks) {
      final other = swaps[placed.block.id];
      final asset = placed.block.assetId == null ? null : other ?? placed.block.assetId;
      final fill = placed.style.backgroundImage == null ? null : other ?? placed.style.backgroundImage;
      final w = (placed.w * px).ceil();
      final h = (placed.h * px).ceil();
      if (asset != null) out.add(ImageNeed(placed.block.id, asset, w, h, placed.block.cover));
      if (fill != null) out.add(ImageNeed(placed.block.id + ImageNeed.fillSuffix, fill, w, h, true));
    }
    return out;
  }
}

/// A whole message, planned.
final class MessagePlan {
  const MessagePlan(this.format, this.frames, this.dismiss, this.carousel, this.env, this.slideWidth, this.slidesWaiting,
      {this.changesAtMs = 0});

  /// The next moment (milliseconds since 1970) this plan stops being right and the message must be planned again:
  /// a countdown that hides at its end ends, or a slide starts or ends. Zero: never.
  final int changesAtMs;

  final MessageFormat format;

  /// One frame, or one for each slide that shows now. Empty: nothing to show now (a carousel whose slides are
  /// all hidden).
  final List<FramePlan> frames;
  final Dismiss dismiss;
  final CarouselSettings? carousel;
  final RenderEnvironment env;

  /// The width each frame gets, in logical pixels: the width the message got, or a carousel's slide width
  /// (`LayoutEngine.slideWidth`). A design frame is drawn at most `LayoutEngine.designMaxWidth` wide, centred in it
  /// ([FramePlan.width]).
  final double slideWidth;

  /// A slide was left out because one of its pictures isn't on the phone yet.
  final bool slidesWaiting;

  /// The height every frame takes, in logical pixels: the tallest (a carousel never changes height between
  /// slides).
  double get height {
    var most = 0.0;
    for (final frame in frames) {
      if (frame.height > most) most = frame.height;
    }
    return most;
  }
}

/// The messages of a place that rotates them, planned together: those shown share one height.
final class RotationPlan {
  const RotationPlan(this.plans, this.refused);

  /// For each message given (the first five), its plan; null where it was left out.
  final List<MessagePlan?> plans;

  /// For each message given (the first five), why it was left out; null where it is shown.
  final List<Refused?> refused;
}

/// The size of a stored image file in pixels.
final class ImageSize {
  const ImageSize(this.width, this.height) : known = true;

  /// A picture whose size isn't known (a preview of an image not measured yet): laid out 16 to 9.
  const ImageSize.unknown()
      : width = 0,
        height = 0,
        known = false;

  final int width;
  final int height;
  final bool known;
}

/// Everything about where and how a message is drawn that isn't in its layout.
final class RenderEnvironment {
  const RenderEnvironment({
    required this.availableWidth,
    this.textScaleFixed = 1,
    this.textScaleMatch = 1,
    this.rtl = false,
    this.dark = false,
    this.clockMs = 0,
    this.goalsDone = const {},
  });

  /// The width the message gets, in logical pixels (a place's width, a dialog's, the screen's).
  final double availableWidth;

  /// How much text grows with the phone's text size, for Custom design and Image banners ([textScale]).
  final double textScaleFixed;

  /// The same for "Match my app" ([matchTextScale]).
  final double textScaleMatch;
  final bool rtl;
  final bool dark;

  /// "Now" for countdowns and slide dates, in milliseconds since 1970.
  final int clockMs;

  /// The goals this person has reached (progress blocks, slides hidden when a goal is reached).
  final Set<String> goalsDone;

  /// How much the text of Custom design and Image banners grows on this phone: the phone's text size setting
  /// ([systemScale]) from 1.0 up to the organisation's [cap]. The cap is kept within [minTextScaleCap] and
  /// [maxTextScale] (and is [maxTextScale] when it isn't a number); a setting below 1.0 is 1.0, and one that isn't
  /// a number is 1.0. Every font size is multiplied by it, evenly; padding, spacing and positions are not.
  static double textScale(double systemScale, double cap) {
    final top = cap.isFinite ? (cap < minTextScaleCap ? minTextScaleCap : (cap > maxTextScale ? maxTextScale : cap)) : maxTextScale;
    return _within(systemScale, top);
  }

  /// The same for "Match my app": the setting from 1.0 to [maxMatchTextScale]. The organisation's cap doesn't
  /// apply: these messages grow with the app's own text.
  static double matchTextScale(double systemScale) => _within(systemScale, maxMatchTextScale);

  /// The text scale of a frame in [mode]: [textScale] or [matchTextScale].
  static double textScaleFor(DesignMode mode, double systemScale, double cap) =>
      mode.fixedFrame ? textScale(systemScale, cap) : matchTextScale(systemScale);

  static double _within(double setting, double top) {
    if (!setting.isFinite || setting < 1) return 1;
    return setting < top ? setting : top;
  }

  static const double maxTextScale = 1.3;
  static const double minTextScaleCap = 1.15;
  static const double maxMatchTextScale = 2;
}

/// Everything needed to plan one message.
final class RenderInput {
  const RenderInput({
    required this.message,
    required this.texts,
    required this.env,
    required this.meter,
    this.images = const {},
    this.theme,
    this.leaveOut = const [],
    this.swaps = const {},
    this.noTap = const {},
  });

  /// The blocks whose tap didn't pass the action check: each is laid out and drawn as it is, and takes no tap
  /// (so the tap areas of the others are worked out without it).
  final Set<Block> noTap;

  /// Block id to asset id, for the images that differ in the language shown: such a block shows that image in
  /// place of its own.
  final Map<String, String> swaps;

  /// The picture [block] shows, and the image its box is filled with: its own, or this language's.
  String? pictureOf(Block block) => block.assetId == null ? null : swaps[block.id] ?? block.assetId;
  String? fillOf(Block block) => block.style.backgroundImage == null ? null : swaps[block.id] ?? block.style.backgroundImage;

  /// The layout, already read and checked.
  final ParsedMessage message;

  /// Text id to words, in the language picked for this person, with the placeholders filled in.
  final Map<String, String> texts;

  /// Asset id to the size of the stored, checked image. An asset that isn't here isn't on the phone yet.
  final Map<String, ImageSize> images;
  final RenderEnvironment env;

  /// The app's colours and corners, for "Match my app". Null: the neutral palette the dashboard previews with.
  final MessageTheme? theme;
  final TextMeter meter;

  /// The ids of carousel slides to leave out whatever their own rules say (a slide whose button this app
  /// version can't open).
  final List<String> leaveOut;
}
