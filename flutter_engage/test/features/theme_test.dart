import 'dart:math' as math;

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/features/theme.dart';
import 'package:clikgate_engage/src/gate/host.dart';
import 'package:clikgate_engage/src/layout/model.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/styles.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/runtime/runtime.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../plain_painter.dart';

import '../kit.dart';
import '../view/blocks_support.dart' show everyKind, everyText, custom;

/// The fields Clikgate reads in a theme report, and nothing else.
const Set<String> themeFields = {'font_family', 'system_font', 'weights', 'colors', 'corner_radius', 'mode'};

/// A font manifest as Flutter writes it into an app's assets.
const String manifest = '''[
  {"family": "MaterialIcons", "fonts": [{"asset": "fonts/MaterialIcons-Regular.otf"}]},
  {"family": "Inter", "fonts": [
    {"asset": "fonts/Inter-Regular.ttf"},
    {"asset": "fonts/Inter-SemiBold.ttf", "weight": 600},
    {"asset": "fonts/Inter-Bold.ttf", "weight": 700},
    {"asset": "fonts/Inter-Italic.ttf", "style": "italic", "weight": 300}
  ]},
  {"family": "packages/cupertino_icons/CupertinoIcons", "fonts": [{"asset": "packages/cupertino_icons/assets/CupertinoIcons.ttf"}]}
]''';

Future<String> Function() answers(String text) => () async => text;

/// Checks [report] has exactly the shape the backend reads, with every value in its allowed range.
void expectReportShape(Map<String, Object?> report) {
  expect(report.keys.toSet(), themeFields);
  final family = report['font_family'];
  expect(family == null || (family is String && family.length <= 100), isTrue);
  expect(report['system_font'], isA<bool>());
  final weights = report['weights']! as List<int>;
  expect(weights.length, lessThanOrEqualTo(9));
  for (final weight in weights) {
    expect(weight % 100 == 0 && weight >= 100 && weight <= 900, isTrue);
  }
  final colors = report['colors']! as Map<String, String>;
  for (final entry in colors.entries) {
    expect(ColorValue.tokens, contains(entry.key));
    expect(entry.value, matches(RegExp(r'^#[0-9A-F]{6}$')));
  }
  final radius = report['corner_radius']! as double;
  expect(radius >= 0 && radius <= 64, isTrue);
  expect(['light', 'dark', 'system'], contains(report['mode']));
}

void main() {
  setUp(freshStart);

  group('the theme', () {
    test('without one, the neutral palette, light or dark as the phone is, and the phone\'s font', () {
      final feature = ThemeFeature(fontManifest: answers('[]'));
      expect(feature.tokens.light, MessageTheme.lightDefaults);
      expect(feature.tokens.dark, MessageTheme.darkDefaults);
      expect(feature.tokens.cornerRadius, 12);
      expect(feature.appearance, 0);
      final report = feature.report();
      expectReportShape(report);
      expect(report, {
        'font_family': null,
        'system_font': true,
        'weights': <int>[],
        'colors': <String, String>{},
        'corner_radius': 12.0,
        'mode': 'system',
      });
    });

    test('colours by token, for light and dark; brand colours serve dark mode unless dark ones are given', () {
      final feature = ThemeFeature(
        theme: const ClikgateMessageTheme(
          light: ClikgateMessageColors(
            primary: Color(0xFF0B5FFF),
            accent: Color(0xFFFF8800),
            surface: Color(0xFFFAFAFA),
            text: Color(0xFF111111),
            muted: Color(0x80999999),
          ),
          dark: ClikgateMessageColors(accent: Color(0xFFFFAA00), surface: Color(0xFF121212)),
        ),
        fontManifest: answers('[]'),
      );
      final tokens = feature.tokens;
      expect(tokens.light, [0xFF0B5FFF, 0xFF0F766E, 0xFFFAFAFA, 0xFF111111, 0xFFFF8800, 0xFFFFFFFF, 0x80999999]);
      // The primary carries into dark, and the text on it with it
      expect(tokens.dark, [0xFF0B5FFF, 0xFF2DD4BF, 0xFF121212, 0xFFF9FAFB, 0xFFFFAA00, 0xFFFFFFFF, 0xFF9CA3AF]);
      final report = feature.report();
      expectReportShape(report);
      expect(report['colors'], {
        'primary': '#0B5FFF',
        'surface': '#FAFAFA',
        'text': '#111111',
        'accent': '#FF8800',
        'muted': '#999999',
      });
    });

    test('in dark mode the text on a badge and on a filled button is the one that reads on the fill actually used', () {
      double ratio(int a, int b) {
        double glow(int argb) {
          double part(int shift) {
            final c = ((argb >> shift) & 0xFF) / 255;
            return c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
          }

          return 0.2126 * part(16) + 0.7152 * part(8) + 0.0722 * part(0) + 0.05;
        }

        final la = glow(a), lb = glow(b);
        return math.max(la, lb) / math.min(la, lb);
      }

      final blocks = LayoutParser.parse(
          'inline_card',
          cardLayout(mode: 'match_app', children: [
            {'id': 'badge', 'type': 'badge', 'text': 't_title'},
            {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
            {'id': 'named', 'type': 'badge', 'text': 't_title', 'style': {'color': 'text', 'background': 'surface'}},
          ])).frames.first.root.children;
      // The fill and the text of the badge and of the button, as they are drawn
      List<int> drawn(ClikgateMessageTheme theme, {bool dark = true}) {
        final tokens = ThemeFeature(theme: theme, fontManifest: answers('[]')).tokens;
        final badge = Styles.resolve(blocks[0], DesignMode.matchApp, false, dark, tokens);
        final button = Styles.resolve(blocks[1], DesignMode.matchApp, false, dark, tokens);
        return [badge.background, badge.color, button.background, button.color];
      }

      const dusk = MessageTheme.darkDefaults;
      // Only a light primary: the badge is on the dark default accent, where white can't be read
      var c = drawn(const ClikgateMessageTheme(light: ClikgateMessageColors(primary: Color(0xFF0A7D4F))));
      expect(c, [dusk[4], dusk[5], 0xFF0A7D4F, 0xFFFFFFFF]);
      expect(ratio(c[0], c[1]), greaterThanOrEqualTo(4.5), reason: 'the badge');
      expect(ratio(c[2], c[3]), greaterThanOrEqualTo(4.5), reason: 'the button');
      // A dark primary of its own, deep, and no on_primary for dark: the dark default text can't be read on it
      c = drawn(const ClikgateMessageTheme(
          light: ClikgateMessageColors(primary: Color(0xFF0A7D4F)), dark: ClikgateMessageColors(primary: Color(0xFF1E3A8A))));
      expect(c.sublist(2), [0xFF1E3A8A, 0xFFFFFFFF]);
      expect(ratio(c[2], c[3]), greaterThanOrEqualTo(4.5));
      // The app's own light on_primary is the one weighed against the dark default, on each fill
      c = drawn(const ClikgateMessageTheme(
          light: ClikgateMessageColors(primary: Color(0xFF7C2D12), accent: Color(0xFFFFD54F), onPrimary: Color(0xFFFFF7ED))));
      expect(c, [0xFFFFD54F, dusk[5], 0xFF7C2D12, 0xFFFFF7ED]);
      expect(ratio(c[0], c[1]), greaterThanOrEqualTo(4.5));
      expect(ratio(c[2], c[3]), greaterThanOrEqualTo(4.5));
      // An on_primary given for dark is used as given, wherever it sits
      c = drawn(const ClikgateMessageTheme(
          light: ClikgateMessageColors(primary: Color(0xFF0A7D4F)), dark: ClikgateMessageColors(onPrimary: Color(0xFFF0FFF4))));
      expect([c[1], c[3]], [0xFFF0FFF4, 0xFFF0FFF4]);
      // Light mode is as it was: the on_primary, on both
      c = drawn(const ClikgateMessageTheme(light: ClikgateMessageColors(primary: Color(0xFF0A7D4F))), dark: false);
      expect(c, [MessageTheme.lightDefaults[4], 0xFFFFFFFF, 0xFF0A7D4F, 0xFFFFFFFF]);
      // A colour the layout names is the layout's
      final tokens = ThemeFeature(theme: const ClikgateMessageTheme(), fontManifest: answers('[]')).tokens;
      final named = Styles.resolve(blocks[2], DesignMode.matchApp, false, true, tokens);
      expect([named.background, named.color], [dusk[2], dusk[3]]);
    });

    test('the dark-mode text on a badge and a button follows the same cases as every other platform', () {
      double ratio(int a, int b) {
        double glow(int argb) {
          double part(int shift) {
            final c = ((argb >> shift) & 0xFF) / 255;
            return c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
          }

          return 0.2126 * part(16) + 0.7152 * part(8) + 0.0722 * part(0) + 0.05;
        }

        final la = glow(a), lb = glow(b);
        return math.max(la, lb) / math.min(la, lb);
      }

      final blocks = LayoutParser.parse(
          'inline_card',
          cardLayout(mode: 'match_app', children: [
            {'id': 'badge', 'type': 'badge', 'text': 't_title'},
            {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
          ])).frames.first.root.children;
      // The fill and the text of the badge, then of the button, as they are drawn
      List<int> drawn(ClikgateMessageTheme theme, {bool dark = true}) {
        final tokens = ThemeFeature(theme: theme, fontManifest: answers('[]')).tokens;
        final badge = Styles.resolve(blocks[0], DesignMode.matchApp, false, dark, tokens);
        final button = Styles.resolve(blocks[1], DesignMode.matchApp, false, dark, tokens);
        return [badge.background, badge.color, button.background, button.color];
      }

      const green = Color(0xFF0A7D4F), mint = Color(0xFF6EE7B7);
      // An app that gives its primary alone: a badge sits on the accent, which keeps its dark default
      var c = drawn(const ClikgateMessageTheme(light: ClikgateMessageColors(primary: green)));
      expect(c, [0xFFFBBF24, 0xFF0B1220, 0xFF0A7D4F, 0xFFFFFFFF]);
      expect(ratio(c[0], c[1]), greaterThanOrEqualTo(4.5));
      expect(ratio(c[2], c[3]), greaterThanOrEqualTo(4.5));
      // A primary with a dark version that is still a dark colour, and the app's plain white on it
      c = drawn(const ClikgateMessageTheme(
          light: ClikgateMessageColors(primary: Color(0xFF1E3A8A), onPrimary: Color(0xFFFFFFFF)),
          dark: ClikgateMessageColors(primary: Color(0xFF1E40AF))));
      expect(c.sublist(2), [0xFF1E40AF, 0xFFFFFFFF], reason: 'not the dark default, which can\'t be read on it');
      expect(ratio(c[2], c[3]), greaterThanOrEqualTo(4.5));
      // A pale dark primary takes the dark default
      c = drawn(const ClikgateMessageTheme(
          light: ClikgateMessageColors(primary: green), dark: ClikgateMessageColors(primary: mint)));
      expect(c[3], 0xFF0B1220);
      // The app's own on_primary for dark mode is used as given, on a badge too
      c = drawn(const ClikgateMessageTheme(
          light: ClikgateMessageColors(primary: green),
          dark: ClikgateMessageColors(primary: mint, onPrimary: Color(0xFFF0FFF4))));
      expect([c[1], c[3]], [0xFFF0FFF4, 0xFFF0FFF4]);
      // Light mode is the app's on_primary, whatever it sits on
      c = drawn(const ClikgateMessageTheme(light: ClikgateMessageColors(primary: green)), dark: false);
      expect([c[1], c[3]], [0xFFFFFFFF, 0xFFFFFFFF]);
      // Untouched: the neutral defaults in dark mode
      c = drawn(const ClikgateMessageTheme());
      expect([c[1], c[3]], [0xFF0B1220, 0xFF0B1220]);
    });

    test('a light-only brand primary carries into dark with the text on it, readable at 4.5:1 at least', () {
      // The contrast ratio of two opaque colours (WCAG 2)
      double ratio(int a, int b) {
        double luminance(int argb) {
          double channel(int shift) {
            final c = ((argb >> shift) & 0xFF) / 255;
            return c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
          }

          return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0);
        }

        final la = luminance(a), lb = luminance(b);
        return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
      }

      MessageTheme tokensOf(ClikgateMessageTheme theme) => ThemeFeature(theme: theme, fontManifest: answers('[]')).tokens;

      // The primary alone: dark mode has it, with the light (neutral) on_primary, never the dark default
      var tokens = tokensOf(const ClikgateMessageTheme(light: ClikgateMessageColors(primary: Color(0xFF0A7D4F))));
      expect([tokens.dark[0], tokens.dark[5]], [0xFF0A7D4F, 0xFFFFFFFF]);
      expect(ratio(tokens.dark[0], tokens.dark[5]), greaterThanOrEqualTo(4.5));
      expect(ratio(0xFF0A7D4F, MessageTheme.darkDefaults[5]), lessThan(4.5), reason: 'what the dark default gave');
      // The app's own on_primary carries the same way
      tokens = tokensOf(const ClikgateMessageTheme(
          light: ClikgateMessageColors(primary: Color(0xFFFFD54F), onPrimary: Color(0xFF1A1A1A))));
      expect([tokens.dark[0], tokens.dark[5]], [0xFFFFD54F, 0xFF1A1A1A]);
      expect(ratio(tokens.dark[0], tokens.dark[5]), greaterThanOrEqualTo(4.5));
      // A dark primary of its own keeps the dark on_primary made for it, unless that is given too
      tokens = tokensOf(const ClikgateMessageTheme(
          light: ClikgateMessageColors(primary: Color(0xFF0A7D4F)), dark: ClikgateMessageColors(primary: Color(0xFF6EE7B7))));
      expect([tokens.dark[0], tokens.dark[5]], [0xFF6EE7B7, MessageTheme.darkDefaults[5]]);
      expect(ratio(tokens.dark[0], tokens.dark[5]), greaterThanOrEqualTo(4.5));
      tokens = tokensOf(const ClikgateMessageTheme(
          light: ClikgateMessageColors(primary: Color(0xFF0A7D4F)),
          dark: ClikgateMessageColors(onPrimary: Color(0xFFF0FFF4))));
      expect([tokens.dark[0], tokens.dark[5]], [0xFF0A7D4F, 0xFFF0FFF4]);
      // The light palette is never touched by any of this
      expect(tokens.light[5], MessageTheme.lightDefaults[5]);
    });

    test('the corner radius is kept from 0 to 64; light, dark or as the phone is', () {
      double radius(double given) =>
          ThemeFeature(theme: ClikgateMessageTheme(cornerRadius: given), fontManifest: answers('[]')).tokens.cornerRadius;
      expect(radius(100), 64);
      expect(radius(-4), 0);
      expect(radius(double.nan), 12);
      expect(radius(double.infinity), 12);
      expect(radius(20), 20);
      for (final appearance in ClikgateAppearance.values) {
        final feature = ThemeFeature(theme: ClikgateMessageTheme(appearance: appearance), fontManifest: answers('[]'));
        expect(feature.appearance, appearance.index);
        expect(feature.report()['mode'], appearance.name);
      }
    });

    test('a new theme changes the stamp and tells once; the same theme again changes nothing', () {
      final feature = ThemeFeature(fontManifest: answers('[]'));
      var told = 0;
      feature.onChanged = () => told++;
      final first = feature.stamp;
      feature.setTheme(const ClikgateMessageTheme(light: ClikgateMessageColors(primary: Color(0xFF123456))));
      expect(feature.stamp, isNot(first));
      expect(told, 1);
      final second = feature.stamp;
      final tokens = feature.tokens;
      // Given again, as an app that sets it on every screen does
      feature.setTheme(const ClikgateMessageTheme(light: ClikgateMessageColors(primary: Color(0xFF123456))));
      expect(feature.stamp, second);
      expect(feature.tokens, same(tokens));
      expect(told, 1);
      for (final change in const [
        ClikgateMessageTheme(light: ClikgateMessageColors(primary: Color(0xFF123457))),
        ClikgateMessageTheme(light: ClikgateMessageColors(primary: Color(0xFF123457)), cornerRadius: 4),
        ClikgateMessageTheme(
            light: ClikgateMessageColors(primary: Color(0xFF123457)), cornerRadius: 4, appearance: ClikgateAppearance.dark),
        ClikgateMessageTheme(
            light: ClikgateMessageColors(primary: Color(0xFF123457)),
            cornerRadius: 4,
            appearance: ClikgateAppearance.dark,
            fontFamily: 'Inter'),
        ClikgateMessageTheme(
            light: ClikgateMessageColors(primary: Color(0xFF123457)),
            cornerRadius: 4,
            appearance: ClikgateAppearance.dark,
            fontFamily: 'Inter',
            fontWeights: [400]),
      ]) {
        final before = feature.stamp;
        feature.setTheme(change);
        expect(feature.stamp, isNot(before));
      }
      expect(told, 6);
      // Back to none: the neutral palette again
      feature.setTheme(null);
      expect(feature.tokens.light, MessageTheme.lightDefaults);
      expect(told, 7);
    });

    test('a theme replaces the one before it whole: colours it leaves out go back to the neutral ones', () {
      final feature = ThemeFeature(
          theme: const ClikgateMessageTheme(light: ClikgateMessageColors(secondary: Color(0xFF00AA00))),
          fontManifest: answers('[]'));
      feature.setTheme(const ClikgateMessageTheme(light: ClikgateMessageColors(primary: Color(0xFF0000AA))));
      expect(feature.tokens.light[1], MessageTheme.lightDefaults[1]);
      expect(feature.tokens.dark[1], MessageTheme.darkDefaults[1]);
      expect(feature.report()['colors'], {'primary': '#0000AA'});
    });

    test('a listener that throws is kept from the app', () {
      final feature = ThemeFeature(fontManifest: answers('[]'))..onChanged = () => throw StateError('the app broke');
      feature.setTheme(const ClikgateMessageTheme(cornerRadius: 2));
      expect(feature.tokens.cornerRadius, 2);
    });

    test('the font named by the app wins, and so do the weights it gives', () {
      final feature = ThemeFeature(
          theme: const ClikgateMessageTheme(fontFamily: '  Brand Sans ', fontWeights: [700, 400, 450, 1000, 400, 0]),
          fontManifest: answers('[]'));
      expect(feature.fontFamily, 'Brand Sans');
      expect(feature.weights, [400, 700]);
      final report = feature.report();
      expectReportShape(report);
      expect(report['font_family'], 'Brand Sans');
      expect(report['system_font'], isFalse);
      expect(report['weights'], [400, 700]);
      // A name longer than Clikgate keeps is cut, never refused
      feature.setTheme(ClikgateMessageTheme(fontFamily: 'F' * 140));
      expectReportShape(feature.report());
    });

    test('a font manifest is read: families with the weights of their upright files', () {
      expect(ThemeFeature.fontFamilies(manifest), {
        'MaterialIcons': [400],
        'Inter': [400, 600, 700],
        'packages/cupertino_icons/CupertinoIcons': [400],
      });
      expect(ThemeFeature.fontFamilies('{}'), isEmpty);
      expect(ThemeFeature.fontFamilies('[1, {"family": 2}, {"family": "A", "fonts": [{"weight": "bold"}, 5]}]'), {'A': <int>[]});
    });
  });

  group('installed', () {
    messageTest('puts the painters, the font and its weights and light or dark into the core', (tester, kit) async {
      final feature = ThemeFeature(
          theme: const ClikgateMessageTheme(appearance: ClikgateAppearance.dark), fontManifest: answers(manifest));
      var told = 0;
      feature.onChanged = () => told++;
      feature.install(kit.runtime);
      for (final kind in BlockKind.values) {
        expect(kit.runtime.painters.of(kind), isNot(isA<PlainPainter>()), reason: kind.name);
      }
      expect(kit.runtime.appearance, 2);
      await tester.pump();
      // The one family the app registered that isn't icons is its font
      expect(kit.runtime.meter.family, 'Inter');
      expect(kit.runtime.meter.weights, [400, 600, 700]);
      // Once when the phone's font was known, once when the app's was found
      expect(told, 2);
      final report = feature.report();
      expectReportShape(report);
      expect(report['font_family'], 'Inter');
      expect(report['weights'], [400, 600, 700]);
      // The app's own weights win over the files
      feature.setTheme(const ClikgateMessageTheme(fontWeights: [400, 800]));
      expect(kit.runtime.meter.weights, [400, 800]);
      expect(kit.runtime.appearance, 0);
      expect(kit.reports, isEmpty);
    });

    messageTest('with two fonts of its own and none named, the phone\'s font: nine weights from Android 12', (tester, kit) async {
      final feature = ThemeFeature(
          fontManifest: answers('[{"family": "Inter", "fonts": [{"asset": "a"}]}, {"family": "Logo", "fonts": [{"asset": "b"}]}]'));
      feature.install(kit.runtime);
      await tester.pump();
      expect(kit.runtime.meter.family, isNull);
      expect(kit.runtime.meter.weights, [100, 200, 300, 400, 500, 600, 700, 800, 900]);
      final report = feature.report();
      expectReportShape(report);
      expect(report['system_font'], isTrue);
      expect(report['font_family'], isNull);
      // Named, one of them is the font, with the weights of its files
      feature.setTheme(const ClikgateMessageTheme(fontFamily: 'Logo'));
      expect(kit.runtime.meter.family, 'Logo');
      expect(kit.runtime.meter.weights, [400]);
    });

    messageTest('before Android 12 the phone\'s font has six weights; on iOS, nine', (tester, kit) async {
      for (final (platform, system, weights) in [
        ('android', '11', [100, 300, 400, 500, 700, 900]),
        ('android', '8.1.0', [100, 300, 400, 500, 700, 900]),
        ('ios', '17.4', [100, 200, 300, 400, 500, 600, 700, 800, 900]),
      ]) {
        kit.host.answer = HostFacts(platform: platform, identifier: 'com.example.app', durable: '/durable', cache: '/cache', system: system);
        final runtime = MessagesRuntime(core: kit.core, host: kit.host, files: kit.files, transport: () => kit.transport);
        runtime.attach(const ['cgpk_test_key'], later: false);
        await tester.pump();
        expect(runtime.gate.current, isNotNull);
        ThemeFeature(fontManifest: answers('[]')).install(runtime);
        expect(runtime.meter.weights, weights, reason: '$platform $system');
        runtime.ambient.stop();
      }
    }, awake: false);

    messageTest('an app without a font manifest gets the phone\'s font, and nothing counts as a failure', (tester, kit) async {
      final feature = ThemeFeature(fontManifest: () async => throw StateError('no manifest'));
      feature.install(kit.runtime);
      await tester.pump();
      expect(kit.runtime.meter.family, isNull);
      expect(kit.reports, isEmpty);
      expect(Safety.tripped, isFalse);
      // And the app's own bundle can be read without anything going wrong
      ThemeFeature().install(kit.runtime);
      await tester.pump();
      expect(kit.reports, isEmpty);
    });

    for (final (name, exact, rtl, dark) in [
      ('exact design, light', true, false, false),
      ('exact design, dark, right to left', true, true, true),
      ('Match my app, light, right to left', false, true, false),
      ('Match my app, dark', false, false, true),
    ]) {
      messageTest('messages are drawn with the finished look: every kind, $name', (tester, kit) async {
        final feature = ThemeFeature(fontManifest: answers('[]'));
        feature.install(kit.runtime);
        tester.platformDispatcher.platformBrightnessTestValue = dark ? Brightness.dark : Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        // A tall phone: the whole message on screen, for the screen reader
        tester.view.physicalSize = const Size(1200, 9000);
        addTearDown(tester.view.reset);
        final assets = await storedPicture(kit);
        RenderRequest request(String id, Map<String, Object?> layout) => RenderRequest(
              ref: MessageRef(id, 1),
              message: LayoutParser.parse('inline_card', layout),
              texts: everyText,
              policy: const ActionPolicy(),
              assets: assets,
              theme: feature.tokens,
              rtl: rtl,
              look: feature.stamp,
            );
        final matching = {
          'schema_version': 1,
          'design_mode': 'match_app',
          'root': {'id': 'root', 'type': 'container', 'children': everyKind(exact: false)},
        };
        kit.source.places['a'] = one(request('iam_every', exact ? custom(everyKind()) : matching));
        await tester.pumpWidget(kit.app(const [ClikgatePlace('a')]));
        await settleReal(tester, kit);
        expect(kit.reports, isEmpty);
        expect(find.byType(MessageSurface), findsOneWidget);
        // The countdowns tick
        await tester.pump(const Duration(seconds: 3));
        expectNothingEscaped(tester);
        expect(kit.reports, isEmpty);
        final heard = spoken(tester);
        expect(heard, containsAll(['Welcome', 'A red square', 'Got it', 'Later', 'NEW', 'Ends in', 'Steps done']));
        await tester.pumpWidget(const SizedBox());
        await kit.settle(const Duration(seconds: 6));
        expectNothingEscaped(tester);
      });
    }
  });
}
