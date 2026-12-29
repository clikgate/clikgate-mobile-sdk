import 'dart:typed_data';

import 'styles.dart' show ResolvedStyle;

/// The six formats.
enum MessageFormat {
  inlineBanner('inline_banner'),
  inlineCard('inline_card'),
  inlineCarousel('inline_carousel'),
  bottomSheet('bottom_sheet'),
  dialog('dialog'),
  fullScreen('full_screen');

  const MessageFormat(this.wire);

  /// The format's name in a message.
  final String wire;

  /// A pop-up over the screen (a sheet, a dialog, a full-screen message), not a message in a place.
  bool get overlay => index >= bottomSheet.index;

  static MessageFormat? of(Object? wire) {
    for (final format in values) {
      if (format.wire == wire) return format;
    }
    return null;
  }
}

enum DesignMode {
  matchApp,
  custom,
  imageBanner;

  /// The modes' names in a layout, in the order of the values.
  static const List<String> wires = ['match_app', 'custom', 'image_banner'];

  String get wire => wires[index];

  /// Custom design and Image banners are laid out on the fixed 360-unit frame and scaled evenly to the width
  /// they get; "Match my app" is laid out at the width itself.
  bool get fixedFrame => this != matchApp;
}

/// The block types of layout schema version 1.
enum BlockKind {
  container,
  heading,
  text,
  image,
  button,
  badge,
  icon,
  divider,
  spacer,
  countdown,
  progress;

  /// The types' names in a layout, in the order of the values.
  static const List<String> wires = [
    'container', 'heading', 'text', 'image', 'button', 'badge', 'icon', 'divider', 'spacer', 'countdown', 'progress', //
  ];

  String get wire => wires[index];

  /// Headings and running text: they fill their width and break into lines.
  bool get isText => this == heading || this == text;

  /// Badges and buttons: as wide as their label.
  bool get isLabel => this == badge || this == button;
}

enum Direction { vertical, horizontal, layered }

enum Align { start, center, end }

/// Where the children of a row go when they leave space over (and none of them shares the space): at the start, in
/// the middle, at the end, or spread out with the space shared between the gaps.
enum Justify { start, center, end, between }

/// A colour as a layout writes it, in one number: an exact colour is its ARGB value (zero or more); a theme token
/// ("Match my app") is [token] of its place in [ColorValue.tokens]; [none] is "not set".
abstract final class ColorValue {
  static const int none = -100;

  /// The theme's colours by name, in the order a [MessageTheme] keeps them.
  static const List<String> tokens = ['primary', 'secondary', 'surface', 'text', 'accent', 'on_primary', 'muted'];

  static int token(int index) => -1 - index;

  /// The token's place in [tokens], or -1 when [value] is an exact colour or [none].
  static int tokenOf(int value) => value < 0 && value > none ? -1 - value : -1;
}

/// A colour stop of a gradient: ARGB at an offset from 0 to 1.
final class GradientStop {
  const GradientStop(this.argb, this.at);

  final int argb;
  final double at;
}

/// A linear gradient as every renderer draws it: the CSS angle in degrees (0 upwards, 90 to the right; 180, top
/// to bottom, when the design sets none) and its stops in order.
final class Gradient {
  const Gradient(this.angle, this.stops);

  final double angle;
  final List<GradientStop> stops;
}

/// A block's style exactly as the layout wrote it, every value already checked against its allowed range. A
/// value that isn't set is NaN (numbers), -1 (choices), [ColorValue.none] (colours) or null.
final class RawStyle {
  /// Every number of a style, by place: font_size, line_height, letter_spacing, spacing, corner_radius, opacity,
  /// width, height; the padding (top, right, bottom, left); the border's width; the shadow's x, y, blur and
  /// spread; the position's x, y, w and h.
  final Float64List numbers = Float64List(21)..fillRange(0, 21, double.nan);

  /// align, text_align (0 start, 1 center, 2 end), size (0 small, 1 medium, 2 large), emphasis (0 low, 1 normal,
  /// 2 high), corner (0 square, 1 rounded, 2 pill), justify (0 start, 1 center, 2 end, 3 between).
  final Int8List choices = Int8List(6)..fillRange(0, 6, -1);

  int color = ColorValue.none;
  int background = ColorValue.none;
  Gradient? gradient;

  /// The asset id of an image fill.
  String? backgroundImage;
  int fontWeight = 0;
  int borderColor = ColorValue.none;

  /// [ColorValue.none] when the design names no colour for its shadow.
  int shadowColor = ColorValue.none;

  /// The block has a place of its own inside a layered container: [positionX] and the rest say where.
  bool positioned = false;

  /// The order among the children of a layered container.
  int z = 0;

  double get fontSize => numbers[0];
  double get lineHeight => numbers[1];
  double get letterSpacing => numbers[2];
  double get spacing => numbers[3];
  double get cornerRadius => numbers[4];
  double get opacity => numbers[5];
  double get width => numbers[6];
  double get height => numbers[7];

  /// Where the padding, the border's width, the shadow and the position start in [numbers].
  static const int padding = 8;
  static const int border = 12;
  static const int shadow = 13;
  static const int position = 17;

  /// From the layered container's top-left corner, in design units.
  double get positionX => numbers[position];
  double get positionY => numbers[position + 1];

  /// NaN: from [positionX] to the container's right edge.
  double get positionW => numbers[position + 2];

  /// NaN: as tall as the block needs.
  double get positionH => numbers[position + 3];

  Align? get align => _align(choices[0]);
  Align? get textAlign => _align(choices[1]);
  int get size => choices[2];
  int get emphasis => choices[3];
  int get corner => choices[4];
  Justify get justify => choices[5] < 0 ? Justify.start : Justify.values[choices[5]];

  static Align? _align(int choice) => choice < 0 ? null : Align.values[choice];

  /// The style of a block that has none.
  static final RawStyle empty = RawStyle();
}

/// One block of a layout, checked. Fields a block type doesn't have keep their defaults.
final class Block {
  Block(this.id, this.kind, this.style);

  final String id;
  final BlockKind kind;
  final RawStyle style;

  // container
  Direction direction = Direction.vertical;
  List<Block> children = const [];

  // heading, text, badge, button: the text id (its words are in the message's translations)
  String? textId;

  /// One of the app's own text keys to use instead, when the app has words for it.
  String? translationKey;

  // image
  String? assetId;

  /// The text id of the image's description for screen readers.
  String? altId;
  bool cover = true;

  /// Width over height; NaN: the image file's own shape.
  double aspect = double.nan;

  // button
  /// primary, secondary, text (0, 1, 2).
  int variant = 0;

  /// The button's action as written. It is only ever carried out in its checked form.
  Map<String, Object?>? action;

  // icon
  String? icon;

  // spacer: small, medium, large
  int size = 1;

  // countdown
  /// The moment counted down to, in milliseconds since 1970 (UTC).
  int toMs = 0;
  bool hideAtEnd = true;

  // countdown, progress: the text id of the caption
  String? labelId;

  // progress
  List<String> goalKeys = const [];

  // any block but a button, a divider or a spacer (schema version 2)
  /// A tap on the block, as written. Like a button's action, it is only ever carried out in its checked form.
  Map<String, Object?>? tapAction;

  /// The text id of what a screen reader calls the tappable block.
  String? tapLabelId;

  /// The block is drawn fainter while a finger is on it; `press_effect: none` turns that off.
  bool pressEffect = true;

  /// A `tap` was written and couldn't be read whole: the block is drawn without it, and the message still shows.
  bool tapIgnored = false;

  /// What makes the block one the blocks add-on draws (a Question, a Reveal, one of their parts); null for Engage's
  /// own.
  Object? extra;

  /// A part an add-on made: its style, already decided.
  ResolvedStyle? look;
}

/// How a pop-up message can be closed.
final class Dismiss {
  const Dismiss(this.closeButton, this.tapOutside, this.swipe);

  final bool closeButton;
  final bool tapOutside;
  final bool swipe;
}

/// Carousel settings, with the defaults filled in.
final class CarouselSettings {
  const CarouselSettings(this.peek, this.autoSwipe, this.intervalSeconds, this.loop, this.indicator, this.byPriority,
      [this.centred = false, this.gap = 8, this.inset = 32, this.radius = 0]);

  /// A neighbouring slide shows: the next one at the end ("peek"), or with [centred] ("centered_peek") the slide
  /// in front is in the middle with a neighbour on each side.
  final bool peek;
  final bool centred;

  /// The space between two slides, how much of a neighbour shows, and the corner radius each slide is clipped to
  /// (drawing only), in logical pixels: the same for every slide.
  final double gap;
  final double inset;
  final double radius;
  final bool autoSwipe;
  final int intervalSeconds;
  final bool loop;

  /// Its place in [indicators].
  final int indicator;
  final bool byPriority;

  static const List<String> indicators = ['pill', 'dots', 'counter', 'none'];
}

/// One frame of a message: the message itself, or one slide of a carousel.
final class ParsedFrame {
  const ParsedFrame(this.slideId, this.mode, this.root, this.darkRoot, this.tapAction, this.banner, this.startsAtMs,
      this.endsAtMs, this.hideWhenGoal, this.background,
      {this.tapLabelId});

  /// The text id of what a screen reader calls a tap on the whole message, when the layout names one.
  final String? tapLabelId;

  final String? slideId;
  final DesignMode mode;
  final Block root;

  /// The separate dark design ("Custom design" with a dark version), else null.
  final Block? darkRoot;

  /// A tap on the whole message or slide, as written.
  final Map<String, Object?>? tapAction;

  /// A slide laid out as a banner (else a card).
  final bool banner;

  /// Milliseconds since 1970; zero for none.
  final int startsAtMs;
  final int endsAtMs;
  final String? hideWhenGoal;

  /// A slide's background colour (ARGB), zero for none.
  final int background;

  /// Every block of this frame's trees (the design, then its dark version if it has one), each tree from its
  /// root down: for whoever checks the actions and gathers the pictures before anything is planned.
  List<Block> get blocks => blocksFor(true);

  /// The same with the tree that is shown last: the dark design's when [dark] and there is one, else the
  /// design's. Where both trees name a block alike, what is gathered by name is then the shown tree's.
  List<Block> blocksFor(bool dark) {
    final out = <Block>[];
    final other = darkRoot;
    if (other == null) {
      _gather(root, out);
    } else {
      _gather(dark ? root : other, out);
      _gather(dark ? other : root, out);
    }
    return out;
  }

  static void _gather(Block block, List<Block> out) {
    out.add(block);
    for (final child in block.children) {
      _gather(child, out);
    }
  }
}

/// A whole layout description, checked against its schema version (1 to 3) and its limits.
final class ParsedMessage {
  const ParsedMessage(this.format, this.frames, this.dismiss, this.shrinkText, this.carousel, {this.version = 1});

  /// The layout's schema version (1 to 3).
  final int version;

  final MessageFormat format;
  final List<ParsedFrame> frames;
  final Dismiss dismiss;

  /// Long text in a fixed box shrinks (down to 85%) before the box grows.
  final bool shrinkText;
  final CarouselSettings? carousel;
}

/// One part of a story: a full-screen layout of its own, how long it stays, and the colour around it.
final class ParsedPart {
  const ParsedPart(this.id, this.message, this.seconds, this.background);

  final String id;

  /// The part as a full-screen message of one frame.
  final ParsedMessage message;

  /// How long the part stays ([Limits.minPartSeconds] to [Limits.maxPartSeconds]).
  final int seconds;

  /// The colour around the part's column (ARGB), zero for none of its own.
  final int background;
}

/// A story's layout, checked: its circle's label and picture, and its parts in order.
final class ParsedStory {
  const ParsedStory(this.labelId, this.thumbnailAsset, this.thumbnailPart, this.parts);

  /// The text id of the circle's label.
  final String labelId;

  /// The circle's picture: an image of its own, or the design of the part with this id; both null: the first
  /// part's design.
  final String? thumbnailAsset;
  final String? thumbnailPart;
  final List<ParsedPart> parts;
}

/// The limits of a layout, the same as the dashboard and the API enforce, and the size limits every renderer
/// shares.
abstract final class Limits {
  static const int schemaVersion = 1;

  /// The layout schema version that added a tap on any block, a name for a tap on the whole message, and stories.
  static const int tapsSchemaVersion = 2;

  /// The newest layout schema version read: version 3 adds the optional Question and Reveal blocks, read only
  /// while the blocks add-on is in use.
  static const int newestSchemaVersion = 3;

  /// A story's parts, and the buttons one part may have.
  static const int maxParts = 10;
  static const int maxPartButtons = 1;

  /// How long a part of a story stays, in seconds: the least, the most, and when nothing is set.
  static const int minPartSeconds = 3;
  static const int maxPartSeconds = 15;
  static const int partSeconds = 5;
  static const int maxBlocks = 30;
  static const int maxDepth = 3;
  static const int maxButtons = 2;
  static const int maxImages = 3;
  static const int maxImagesPerSlide = 1;
  static const int maxTextCharacters = 1000;

  /// The most code points one block's text (or caption) may hold once its placeholders are filled and it is
  /// cleaned; more is refused (`text_too_long`).
  static const int maxBlockText = 2000;

  /// The same number under its earlier name.
  static const int maxTextFilled = maxBlockText;

  /// The most lines one block (or its caption) may break into; more is refused (`too_many_lines`).
  static const int maxLines = 200;
  static const int minSlides = 2;
  static const int maxSlides = 8;
  static const double frameWidth = 360;

  /// A message taller than this many units of its frame isn't drawn (`frame_too_tall`).
  static const double maxFrameHeight = 4000;

  /// Every edge of every box lies within these, in units of its frame, or the message isn't drawn
  /// (`box_out_of_bounds`).
  static const double boxMin = -360;
  static const double boxMax = 4360;

  /// No message is asked to be wider than this.
  static const double maxUnits = 10000;
}

/// Which languages are written from the right.
abstract final class Languages {
  /// The base languages written from the right, when the code names no script.
  static const List<String> rightToLeftLanguages = [
    'ar', 'arc', 'ckb', 'dv', 'fa', 'he', 'ks', 'ku', 'nqo', 'ps', 'sd', 'syr', 'ug', 'ur', 'yi', //
  ];

  /// The scripts written from the right.
  static const List<String> rightToLeftScripts = ['arab', 'hebr', 'thaa', 'syrc', 'nkoo', 'adlm', 'rohg'];

  /// True when the language [code] (`ar`, `ar-EG`, `ku-Latn`, `pa_Arab`) is laid out from the right. A script
  /// subtag (four letters after the language) decides when there is one; otherwise the base language does.
  /// Case doesn't matter, and `_` is read as `-`. The platform's own idea of a language's direction is never used.
  static bool rightToLeft(String code) {
    final parts = [for (final part in code.replaceAll('_', '-').split('-')) if (part.isNotEmpty) part.toLowerCase()];
    if (parts.isEmpty) return false;
    for (final part in parts.skip(1)) {
      if (part.length == 4 && _letters.hasMatch(part)) return rightToLeftScripts.contains(part);
    }
    return rightToLeftLanguages.contains(parts.first);
  }

  static final RegExp _letters = RegExp(r'^[a-z]{4}$');
}
