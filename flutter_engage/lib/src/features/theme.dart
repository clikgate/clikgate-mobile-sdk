import 'dart:convert';
import 'dart:ui' show Color;

import 'package:flutter/services.dart' show rootBundle;

import '../layout/model.dart';
import '../layout/styles.dart';
import '../public/theme.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/log.dart';
import '../view/blocks/blocks.dart';
import 'contracts.dart';

/// The app's look: the theme it gave, the font it uses and the weights that font really has, and the finished
/// drawing of every kind of block.
///
/// What the app gives always wins. What it leaves out is found where Flutter allows: the fonts the app
/// registered are listed in its font manifest, with the weight of each file. With no font of its own, messages
/// use the phone's, whose weights are known by system.
class ThemeFeature implements ThemePart {
  /// [fontManifest] reads the app's font manifest (tests give their own).
  ThemeFeature({ClikgateMessageTheme? theme, Future<String> Function()? fontManifest})
      : _given = theme,
        _manifest = fontManifest ?? _bundleManifest {
    _settle();
  }

  ClikgateMessageTheme? _given;
  final Future<String> Function() _manifest;
  MessagesRuntime? _runtime;
  void Function()? _onChanged;

  /// The font families the app registered, each with the weights of its upright files; null until read.
  Map<String, List<int>>? _families;
  bool _reading = false;

  MessageTheme _tokens = MessageTheme();
  int _appearance = 0;
  String? _family;
  List<int> _weights = const [];
  String _key = '';
  int _version = 0;

  /// The theme the app gave last; null when it gave none.
  ClikgateMessageTheme? get theme => _given;

  @override
  MessageTheme get tokens => _tokens;

  @override
  int get appearance => _appearance;

  @override
  String get stamp => 'theme$_version';

  /// The font messages are drawn in; null for the phone's own.
  String? get fontFamily => _family;

  /// The weights of that font, for picking (100 to 900). Empty: not known, every weight is asked for as it is.
  List<int> get weights => _weights;

  @override
  set onChanged(void Function()? listener) => _onChanged = listener;

  /// The app gave its theme (null: back to the neutral one). Giving the same theme again changes nothing.
  void setTheme(ClikgateMessageTheme? theme) => Guard.call(GuardSite.callback, null, () {
        _given = theme;
        _settle();
      });

  @override
  void install(MessagesRuntime runtime) {
    _runtime = runtime;
    registerBlockPainters(runtime.painters);
    // The phone is known now, and with it the weights of its own font
    _settle();
    _apply();
    if (_reading) return;
    _reading = true;
    Guard.async<void>(GuardSite.background, null, () async {
      var found = const <String, List<int>>{};
      try {
        found = fontFamilies(await _manifest());
      } catch (_) {
        // No manifest (an app without fonts of its own may have none), or one that can't be read: no fonts
      }
      _families = found;
      if (MsgLog.on) MsgLog.d('theme: ${found.length} font families registered');
      _settle();
    });
  }

  @override
  Map<String, Object?> report() {
    final colors = <String, String>{};
    final given = _given;
    if (given != null) {
      final light = argbOf(given.light);
      for (var i = 0; i < light.length; i++) {
        final argb = light[i];
        if (argb != null) colors[ColorValue.tokens[i]] = '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
      }
    }
    final family = _family;
    return {
      'font_family': family == null || family.length <= 100 ? family : family.substring(0, 100),
      'system_font': family == null,
      'weights': List<int>.of(_weights),
      'colors': colors,
      'corner_radius': _tokens.cornerRadius,
      'mode': const ['system', 'light', 'dark'][_appearance],
    };
  }

  /// Works out the colours, light or dark, the font and its weights from what the app gave and what it
  /// registered. When any of it changed, the core gets it, the stamp changes and messages on screen are drawn
  /// again.
  void _settle() {
    final given = _given;
    final family = _familyOf(given);
    final named = cleanWeights(given?.fontWeights);
    final weights = named.isNotEmpty ? named : (family == null ? _systemWeights() : _families?[family] ?? const <int>[]);
    final tokens = tokensOf(given);
    final appearance = given?.appearance.index ?? 0;
    final key = '${tokens.light}${tokens.dark}${tokens.cornerRadius}|$appearance|$family|$weights';
    if (key == _key) return;
    final first = _key.isEmpty;
    _key = key;
    _tokens = tokens;
    _appearance = appearance;
    _family = family;
    _weights = weights;
    _apply();
    if (first) return;
    _version++;
    final told = _onChanged;
    if (told != null) Guard.call(GuardSite.callback, null, told);
  }

  /// The font, the weights and light or dark, into the core.
  void _apply() {
    final runtime = _runtime;
    if (runtime == null) return;
    runtime.appearance = _appearance;
    final meter = runtime.meter;
    if (meter.family != _family) {
      meter.family = _family;
      // Nothing measured in another font holds
      meter.clear();
    }
    meter.weights = _weights;
  }

  /// The family the app named; else the one family it registered that isn't a set of icons; else none (the
  /// phone's own font).
  String? _familyOf(ClikgateMessageTheme? given) {
    final named = given?.fontFamily?.trim();
    if (named != null && named.isNotEmpty) return named;
    final own = [
      for (final family in _families?.keys ?? const <String>[])
        if (!family.startsWith('packages/') && !family.toLowerCase().contains('icon')) family,
    ];
    return own.length == 1 ? own.single : null;
  }

  /// The weights the phone's own font is drawn in: every one on iOS and from Android 12, where the system font
  /// is variable; before that the six of its files.
  List<int> _systemWeights() {
    final facts = _runtime?.gate.current?.facts;
    if (facts == null) return const [];
    if (facts.platform == 'android' && (int.tryParse(facts.system.split('.').first) ?? 12) < 12) {
      return const [100, 300, 400, 500, 700, 900];
    }
    return const [100, 200, 300, 400, 500, 600, 700, 800, 900];
  }

  static Future<String> _bundleManifest() => rootBundle.loadString('FontManifest.json', cache: false);

  /// The weights in [weights] a font can have (100 to 900, in hundreds), each once, in order.
  static List<int> cleanWeights(Iterable<Object?>? weights) => {
        for (final weight in weights ?? const <Object?>[])
          if (weight is int && weight >= 100 && weight <= 900 && weight % 100 == 0) weight,
      }.toList()
        ..sort();

  /// The families of a font manifest, each with the weights of its upright files (a file without a weight is
  /// 400).
  static Map<String, List<int>> fontFamilies(String manifest) {
    final out = <String, List<int>>{};
    final list = jsonDecode(manifest);
    if (list is! List<Object?>) return out;
    for (final item in list.take(200)) {
      if (item case {'family': final String family, 'fonts': final List<Object?> fonts}) {
        out[family] = cleanWeights([
          for (final font in fonts.take(100))
            if (font is Map<Object?, Object?> && font['style'] != 'italic') font['weight'] ?? 400,
        ]);
      }
    }
    return out;
  }

  /// The colours and corners "Match my app" messages are drawn with: the neutral palette, with every colour the
  /// app gave in its place.
  static MessageTheme tokensOf(ClikgateMessageTheme? given) {
    final radius = given?.cornerRadius ?? 12;
    final tokens = MessageTheme(cornerRadius: radius.isFinite ? radius.clamp(0, 64).toDouble() : 12);
    if (given == null) return tokens;
    final light = argbOf(given.light);
    final dark = argbOf(given.dark);
    for (var i = 0; i < light.length; i++) {
      final day = light[i];
      if (day != null) tokens.setColor(ColorValue.tokens[i], day);
      final night = dark[i];
      if (night != null) tokens.dark[i] = night;
    }
    // A primary that serves dark mode too takes the text on it along (the dark default on_primary is made for
    // the dark default primary, and on a brand colour it can be unreadable), unless dark mode has its own
    if (light[0] != null && dark[0] == null && dark[5] == null) tokens.dark[5] = tokens.light[5];
    tokens.darkOnPrimary = dark[5] != null;
    return tokens;
  }

  /// The colours as ARGB, in the order of [ColorValue.tokens].
  static List<int?> argbOf(ClikgateMessageColors colors) => [
        for (final color in [
          colors.primary,
          colors.secondary,
          colors.surface,
          colors.text,
          colors.accent,
          colors.onPrimary,
          colors.muted,
        ])
          _argb(color),
      ];

  static int? _argb(Color? color) =>
      // The one accessor every supported Flutter version has
      // ignore: deprecated_member_use
      color?.value;
}
