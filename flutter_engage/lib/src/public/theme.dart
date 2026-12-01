import 'dart:ui' show Color;

import 'package:flutter/foundation.dart' show immutable;

/// Light or dark: as the phone is set, or always one of them.
enum ClikgateAppearance {
  /// Light or dark as the phone is set (the default).
  system,
  light,
  dark,
}

/// The seven colours of your app that "Match my app" messages are drawn with, for light or for dark. A colour
/// you leave out keeps a neutral default.
@immutable
class ClikgateMessageColors {
  const ClikgateMessageColors({
    this.primary,
    this.secondary,
    this.surface,
    this.text,
    this.accent,
    this.onPrimary,
    this.muted,
  });

  /// Primary buttons, links and progress bars.
  final Color? primary;
  final Color? secondary;

  /// The message's background.
  final Color? surface;

  /// Headings and text.
  final Color? text;

  /// Badges and icons.
  final Color? accent;

  /// Text and icons on the primary colour.
  final Color? onPrimary;

  /// Quiet text, dividers and the empty part of progress bars.
  final Color? muted;
}

/// Your app's look, given once: every "Match my app" message is drawn in its colours and corners, and every
/// message, whatever its design, in its font.
///
/// The add-on brings no Material library into your app, so it doesn't read your `ThemeData` itself. If your
/// app uses one, fill this in from it:
///
/// ```dart
/// ClikgateMessageTheme themeOf(ThemeData light, ThemeData dark) {
///   ClikgateMessageColors colorsOf(ColorScheme scheme) => ClikgateMessageColors(
///         primary: scheme.primary,
///         secondary: scheme.secondary,
///         surface: scheme.surface,
///         text: scheme.onSurface,
///         accent: scheme.tertiary,
///         onPrimary: scheme.onPrimary,
///         muted: scheme.onSurfaceVariant,
///       );
///   return ClikgateMessageTheme(
///     light: colorsOf(light.colorScheme),
///     dark: colorsOf(dark.colorScheme),
///     cornerRadius: 16,
///     fontFamily: light.textTheme.bodyMedium?.fontFamily,
///   );
/// }
/// ```
///
/// The font: when you name no [fontFamily], the add-on looks at the fonts your app registered (the `fonts:`
/// section of your `pubspec.yaml`). If there is exactly one family there that isn't a set of icons, that is
/// taken as your app's font; otherwise messages use the phone's own font. A font your app loads while it runs
/// (for example from a fonts package that downloads it) isn't registered: name it in [fontFamily], with its
/// [fontWeights].
@immutable
class ClikgateMessageTheme {
  const ClikgateMessageTheme({
    this.light = const ClikgateMessageColors(),
    this.dark = const ClikgateMessageColors(),
    this.cornerRadius = 12,
    this.appearance = ClikgateAppearance.system,
    this.fontFamily,
    this.fontWeights,
  });

  /// Your colours in light mode.
  final ClikgateMessageColors light;

  /// Your colours in dark mode. Your primary, secondary and accent colours are used in dark mode too unless you
  /// give them here; surface, text, on-primary and muted keep a neutral dark default.
  final ClikgateMessageColors dark;

  /// In logical pixels, 0 to 64.
  final double cornerRadius;

  /// Light or dark as the phone is set, or always one of them.
  final ClikgateAppearance appearance;

  /// The name of your app's font family, as your app uses it (the `family` in your `pubspec.yaml`, or what you
  /// give `TextStyle.fontFamily`). Null: the one your app registered, if it registered one (see above), else
  /// the phone's own font.
  final String? fontFamily;

  /// The weights your font really includes (100 to 900, in hundreds). Only these are drawn: a message that asks
  /// for another weight gets the nearest one of them, never a made-up bold. Null: the weights of the files
  /// your app registered for the font.
  final List<int>? fontWeights;
}
