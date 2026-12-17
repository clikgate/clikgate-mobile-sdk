import 'dart:math' show pow;

import 'model.dart';

/// The app's look as "Match my app" messages use it: its colours by token for light and dark, and its corner
/// radius.
///
/// Colours start from a neutral palette (the one the dashboard's previews use); every colour the app gives
/// replaces its token.
final class MessageTheme {
  /// [light] and [dark] are the seven colours (ARGB) in the order of [ColorValue.tokens]; a list of any other
  /// length is not a palette, and the neutral one is used in its place.
  MessageTheme({List<int>? light, List<int>? dark, this.cornerRadius = 12})
      : light = light != null && light.length == lightDefaults.length ? light : List<int>.of(lightDefaults),
        dark = dark != null && dark.length == darkDefaults.length ? dark : List<int>.of(darkDefaults);

  /// The neutral palette (ARGB), in the order of [ColorValue.tokens]: primary, secondary, surface, text, accent,
  /// on_primary, muted.
  static const List<int> lightDefaults = [
    0xFF2563EB, 0xFF0F766E, 0xFFFFFFFF, 0xFF111827, 0xFFF59E0B, 0xFFFFFFFF, 0xFF6B7280, //
  ];
  static const List<int> darkDefaults = [
    0xFF60A5FA, 0xFF2DD4BF, 0xFF1F2937, 0xFFF9FAFB, 0xFFFBBF24, 0xFF0B1220, 0xFF9CA3AF, //
  ];

  /// The colours (ARGB) by token, in the order of [ColorValue.tokens].
  final List<int> light;
  final List<int> dark;
  final double cornerRadius;

  /// The app gave an on_primary for dark mode: it is used as given. Without one, the text on a filled button or
  /// a badge in dark mode is decided by what it sits on ([textOn]).
  bool darkOnPrimary = false;

  /// The text on a button or a badge filled with [fill] (ARGB): the on_primary. In dark mode, unless the app gave
  /// one for dark, it is decided by what it sits on (a badge is on the accent, not the primary; a primary may
  /// have a dark version of its own): of the app's on_primary and the dark default, the one that reads better
  /// there.
  int textOn(int fill, bool isDark) {
    final own = light[5];
    if (!isDark || darkOnPrimary) return isDark ? dark[5] : own;
    // By the contrast ratio of two opaque colours, as WCAG 2 has it: with `a` for the app's colour, 0.0561 for the
    // dark default and `on` for what they sit on, the lighter of the two reads at least as well as the darker
    // exactly when on * on <= a * 0.0561
    final on = _glow(fill), a = _glow(own);
    return (on * on <= a * 0.0561) == (a >= 0.0561) ? own : darkDefaults[5];
  }

  /// A colour's relative luminance, and the 0.05 a contrast ratio adds to it.
  static double _glow(int argb) {
    double part(int shift) {
      final x = ((argb >> shift) & 0xFF) / 255;
      return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4).toDouble();
    }

    return 0.2126 * part(16) + 0.7152 * part(8) + 0.0722 * part(0) + 0.05;
  }

  /// Sets a token's colour. Without [darkArgb], a brand colour (primary, secondary, accent) serves dark mode
  /// too, and the neutral default stays for the others (surface and text must differ in dark mode). A token
  /// that isn't one of [ColorValue.tokens] is ignored.
  void setColor(String token, int lightArgb, [int? darkArgb]) {
    final index = ColorValue.tokens.indexOf(token);
    if (index < 0) return;
    light[index] = lightArgb;
    if (darkArgb != null) {
      dark[index] = darkArgb;
    } else if (index <= 1 || index == 4) {
      dark[index] = lightArgb;
    }
  }
}

/// A block's style with every value decided, in design units; colours are ARGB and zero means none. The design
/// modes fill it in: "Match my app" from the app's theme, Custom design and Image banners from the exact values
/// in the layout over the published defaults.
final class ResolvedStyle {
  double padTop = 0;
  double padRight = 0;
  double padBottom = 0;
  double padLeft = 0;
  double spacing = 0;
  int background = 0;
  Gradient? gradient;

  /// The asset id of an image fill.
  String? backgroundImage;
  double cornerRadius = 0;

  /// Fully rounded ends: the radius is half the height, whatever [cornerRadius] says.
  bool pill = false;
  double borderWidth = 0;
  int borderColor = 0;

  /// The shadow: how far it is moved, its blur, and how much its shape grows (or, below zero, shrinks) on every
  /// side before the blur, as a CSS box shadow does. [shadowColor] zero: no shadow.
  double shadowX = 0;
  double shadowY = 0;
  double shadowBlur = 0;
  double shadowSpread = 0;
  int shadowColor = 0;
  double opacity = 1;

  /// NaN: not set.
  double width = double.nan;
  double height = double.nan;
  Align? align;
  Align? textAlign;

  /// A row's: where its children go when they leave space over.
  Justify justify = Justify.start;

  /// Text, an icon, a countdown's digits and the filled part of a progress bar.
  int color = 0;
  double fontSize = 15;

  /// The weight the design asks for. The weight text is drawn with is the placed text's.
  int fontWeight = 400;

  /// Line height as a multiple of the font size.
  double lineHeight = 1.4;
  double letterSpacing = 0;
  double minHeight = 0;
  double iconSize = 24;

  /// The unfilled part of a progress bar.
  int track = 0;

  @pragma('vm:never-inline')
  void _pad(double top, double right, double bottom, double left) {
    padTop = top;
    padRight = right;
    padBottom = bottom;
    padLeft = left;
  }

  @pragma('vm:never-inline')
  void _font(double size, int weight, double line) {
    fontSize = size;
    fontWeight = weight;
    lineHeight = line;
  }
}

/// Decides every block's style, the same way on every platform.
abstract final class Styles {
  static const int _ink = 0xFF1A1A1A;
  static const int _faint = 0xFFE0E0E0;
  static const int _white = 0xFFFFFFFF;
  static const int _badgeFill = 0xFFF0F0F0;
  static const double _rounded = 12;
  static const List<double> _iconSizes = [16, 24, 32];

  /// By size (small, medium, large): headings, text and buttons, badges, spacing, padding, button heights.
  static const List<double> _headingSizes = [17, 20, 24];
  static const List<double> _textSizes = [13, 15, 17];
  static const List<double> _badgeSizes = [11, 12, 13];
  static const List<double> _spacing = [6, 8, 12];
  static const List<double> _padding = [12, 16, 20];
  static const List<double> _buttonHeights = [36, 44, 52];

  /// The spacer sizes (small, medium, large).
  static const List<double> spacers = [8, 16, 24];

  /// The style of [block] in [mode]. [root] is true for a frame's outermost container; [dark] picks the theme's
  /// dark colours ("Match my app"; an exact design has its own dark tree).
  static ResolvedStyle resolve(Block block, DesignMode mode, bool root, bool dark, MessageTheme theme) =>
      mode == DesignMode.matchApp ? _match(block, root, dark, theme) : _exact(block);

  /// Custom design and Image banners: the published defaults, then every value the layout sets.
  static ResolvedStyle _exact(Block block) {
    final s = ResolvedStyle();
    final raw = block.style;
    switch (block.kind) {
      case BlockKind.heading:
        s._font(22, 700, 1.25);
        s.color = _ink;
      case BlockKind.text:
        s.color = _ink;
      case BlockKind.badge:
        s._font(12, 600, 1.25);
        s.color = _ink;
        s.background = _badgeFill;
        s._pad(4, 8, 4, 8);
        s.pill = true;
      case BlockKind.button:
        s._font(15, 600, 1.25);
        s._pad(12, 20, 12, 20);
        s.minHeight = 44;
        s.cornerRadius = _rounded;
        s.color = _ink;
        if (block.variant == 0) {
          s.background = _ink;
          s.color = _white;
        } else if (block.variant == 1) {
          s.borderWidth = 1;
          s.borderColor = _ink;
        } else {
          s._pad(12, 8, 12, 8);
        }
      case BlockKind.icon:
        s.color = _ink;
        if (raw.size >= 0) s.iconSize = _iconSizes[raw.size];
      case BlockKind.divider:
        s.background = _faint;
      case BlockKind.countdown:
        s._font(28, 700, 1.2);
        s.color = _ink;
      case BlockKind.progress:
        s.color = _ink;
        s.track = _faint;
      default:
        break;
    }
    if (raw.corner == 2) {
      s.pill = true;
    } else if (raw.corner >= 0) {
      s.cornerRadius = raw.corner == 1 ? _rounded : 0;
      s.pill = false;
    }
    if (raw.color >= 0) s.color = raw.color;
    if (raw.background >= 0) s.background = raw.background;
    if (raw.gradient != null || raw.backgroundImage != null) {
      s.background = 0;
      s.gradient = raw.gradient;
      s.backgroundImage = raw.backgroundImage;
    }
    if (!raw.fontSize.isNaN) s.fontSize = raw.fontSize;
    if (raw.fontWeight != 0) s.fontWeight = raw.fontWeight;
    if (!raw.lineHeight.isNaN) s.lineHeight = raw.lineHeight;
    if (!raw.letterSpacing.isNaN) s.letterSpacing = raw.letterSpacing;
    if (!raw.spacing.isNaN) s.spacing = raw.spacing;
    if (!raw.opacity.isNaN) s.opacity = raw.opacity;
    if (!raw.cornerRadius.isNaN) {
      s.cornerRadius = raw.cornerRadius;
      s.pill = false;
    }
    s.width = raw.width;
    s.height = raw.height;
    final n = raw.numbers;
    if (!n[RawStyle.padding].isNaN) s._pad(n[RawStyle.padding], n[RawStyle.padding + 1], n[RawStyle.padding + 2], n[RawStyle.padding + 3]);
    if (!n[RawStyle.border].isNaN) {
      s.borderWidth = n[RawStyle.border];
      s.borderColor = raw.borderColor;
    }
    if (!n[RawStyle.shadow].isNaN) {
      s.shadowX = n[RawStyle.shadow];
      s.shadowY = n[RawStyle.shadow + 1];
      s.shadowBlur = n[RawStyle.shadow + 2];
      s.shadowSpread = n[RawStyle.shadow + 3];
      // A quarter-opaque black when the design names no colour
      s.shadowColor = raw.shadowColor == ColorValue.none ? 0x40000000 : raw.shadowColor;
    }
    s.align = raw.align;
    s.textAlign = raw.textAlign;
    s.justify = raw.justify;
    return s;
  }

  /// "Match my app": every size and colour comes from the app's theme, its light or its [dark] colours.
  static ResolvedStyle _match(Block block, bool root, bool dark, MessageTheme theme) {
    final palette = dark ? theme.dark : theme.light;
    final themeRadius = theme.cornerRadius;
    final raw = block.style;
    final kind = block.kind;
    final step = raw.size < 0 ? 1 : raw.size;
    final emphasis = raw.emphasis < 0 ? 1 : raw.emphasis;
    // The colour and the fill the layout names (tokens), else what the block takes by default
    int color(int fallback) => _named(palette, raw.color, fallback);
    int fill(int fallback) => _named(palette, raw.background, fallback);
    // The text on a fill: the colour the layout names, else the one that reads on that fill
    int on(int back) => ColorValue.tokenOf(raw.color) < 0 ? theme.textOn(back, dark) : color(_onPrimary);
    final s = ResolvedStyle();
    final corner = raw.corner >= 0 ? raw.corner : (root || kind == BlockKind.button ? 1 : 0);
    s.cornerRadius = corner == 1 ? themeRadius : 0;
    s.pill = corner == 2;
    s.align = raw.align;
    s.justify = raw.justify;
    switch (kind) {
      case BlockKind.container:
        s.spacing = _spacing[step];
        if (root) s._pad(_padding[step], _padding[step], _padding[step], _padding[step]);
        if (root || ColorValue.tokenOf(raw.background) >= 0) s.background = fill(_surface);
      case BlockKind.heading:
      case BlockKind.text:
        final heading = kind == BlockKind.heading;
        s._font((heading ? _headingSizes : _textSizes)[step],
            (emphasis == 2 ? 700 : (heading ? 600 : 400)) - (emphasis == 0 ? 100 : 0), heading ? 1.25 : 1.4);
        s.color = color(emphasis == 0 ? _muted : _text);
      case BlockKind.badge:
        s._font(_badgeSizes[step], 600, 1.25);
        s._pad(4, 8, 4, 8);
        s.pill = true;
        s.background = fill(_accent);
        s.color = on(s.background);
      case BlockKind.button:
        s._font(_textSizes[step], 600, 1.25);
        s.minHeight = _buttonHeights[step];
        s.color = color(_primary);
        if (block.variant == 2) {
          s._pad(8, 8, 8, 8);
        } else {
          s._pad(8, 20, 8, 20);
          if (block.variant == 0) {
            s.background = fill(_primary);
            s.color = on(s.background);
          } else {
            s.borderWidth = 1;
            s.borderColor = palette[_primary];
          }
        }
      case BlockKind.icon:
        s.iconSize = _iconSizes[step];
        s.color = color(_accent);
      case BlockKind.divider:
        s.background = palette[_muted];
      case BlockKind.countdown:
        s._font(28, 700, 1.2);
        s.color = color(_text);
      case BlockKind.progress:
        s.color = color(_primary);
        s.track = palette[_muted];
      default:
        break;
    }
    return s;
  }

  /// The colour of [palette] that [value] names, or the one at [fallback] when it names none.
  @pragma('vm:never-inline')
  static int _named(List<int> palette, int value, int fallback) {
    final token = ColorValue.tokenOf(value);
    return palette[token < 0 ? fallback : token];
  }

  // The tokens' places in a palette
  static const int _primary = 0;
  static const int _surface = 2;
  static const int _text = 3;
  static const int _accent = 4;
  static const int _onPrimary = 5;
  static const int _muted = 6;
}
