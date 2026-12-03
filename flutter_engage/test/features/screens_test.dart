import 'dart:async';

import 'package:clikgate_engage/src/features/screens.dart';
import 'package:clikgate_engage/src/host/back.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support.dart';

/// An app whose pages are named by the routes pushed, followed by [watch].
Widget app(RouteWatch watch) => MaterialApp(
      navigatorObservers: [watch],
      onGenerateRoute: (settings) =>
          MaterialPageRoute<void>(settings: settings, builder: (_) => Text('${settings.name}')),
    );

NavigatorState navigator(WidgetTester tester) => tester.state<NavigatorState>(find.byType(Navigator));

/// Pushes the page named [name] and lets it arrive.
Future<void> open(WidgetTester tester, String name) async {
  unawaited(navigator(tester).pushNamed(name));
  await tester.pumpAndSettle();
}

/// Pushes a page without a name.
void pushUnnamed(WidgetTester tester) =>
    navigator(tester).push(MaterialPageRoute<void>(builder: (_) => const Text('unnamed')));

void main() {
  late RouteWatch watch;
  late ScreensFeature screens;
  late List<String> told;
  late int changes;

  setUp(() {
    freshStart();
    watch = RouteWatch();
    screens = ScreensFeature();
    told = [];
    changes = 0;
    screens
      ..onScreen = told.add
      ..onNew = () => changes++;
  });

  testWidgets('the page on top names the screen; each other screen in front is told once', (tester) async {
    screens.attach(watch);
    await tester.pumpWidget(app(watch));
    expect(screens.screen, '/');
    expect(screens.frontUnnamed, isFalse);
    await open(tester, '/wallet');
    expect(screens.screen, '/wallet');
    await open(tester, '/wallet/fund');
    navigator(tester).pop();
    await tester.pumpAndSettle();
    expect(screens.screen, '/wallet');
    navigator(tester).pop();
    await tester.pumpAndSettle();
    expect(told, ['/', '/wallet', '/wallet/fund', '/wallet', '/']);
    expect(screens.seen, ['/', '/wallet', '/wallet/fund']);
  });

  testWidgets('a page without a name in an app that names its pages is in front unnamed: pop-ups wait', (tester) async {
    screens.attach(watch);
    await tester.pumpWidget(app(watch));
    await open(tester, '/wallet');
    pushUnnamed(tester);
    await tester.pumpAndSettle();
    expect(screens.screen, isNull);
    expect(screens.frontUnnamed, isTrue);
    var fronts = 0;
    screens.onFront = () => fronts++;
    navigator(tester).pop();
    await tester.pumpAndSettle();
    expect(screens.screen, '/wallet');
    expect(screens.frontUnnamed, isFalse);
    expect(told, ['/', '/wallet'], reason: 'back on the same screen after a page of its own is not another screen');
    expect(fronts, 1, reason: 'but the page on top changed, and pop-ups that waited may come');
  });

  testWidgets('an app that names none of its pages (only the first one is "/") is never in front unnamed',
      (tester) async {
    screens.attach(watch);
    await tester.pumpWidget(app(watch));
    pushUnnamed(tester);
    await tester.pumpAndSettle();
    expect(screens.screen, isNull);
    expect(screens.frontUnnamed, isFalse);
  });

  testWidgets('setScreen wins while it is the newest word, and stays with its page', (tester) async {
    screens.attach(watch);
    await tester.pumpWidget(app(watch));
    screens.setScreen('home');
    expect(screens.screen, 'home');
    await open(tester, '/wallet');
    expect(screens.screen, '/wallet', reason: 'a page pushed later is newer');
    screens.setScreen('wallet');
    pushUnnamed(tester);
    await tester.pumpAndSettle();
    expect(screens.frontUnnamed, isTrue);
    screens.setScreen('kyc');
    expect(screens.screen, 'kyc');
    expect(screens.frontUnnamed, isFalse);
    navigator(tester).pop();
    await tester.pumpAndSettle();
    expect(screens.screen, 'wallet', reason: 'its page keeps the name the app gave it');
    navigator(tester).pop();
    await tester.pumpAndSettle();
    expect(screens.screen, 'home');
    // Null takes the app's word back: the route's own name is the screen again
    screens.setScreen(null);
    expect(screens.screen, '/');
    expect(told, ['/', 'home', '/wallet', 'wallet', 'kyc', 'wallet', 'home', '/']);
  });

  testWidgets('a name before the add-on follows the navigator goes to the page on top then', (tester) async {
    await tester.pumpWidget(app(watch));
    await open(tester, '/wallet');
    screens.setScreen('wallet');
    expect(screens.screen, 'wallet');
    expect(screens.frontUnnamed, isFalse);
    screens.attach(watch);
    expect(screens.screen, 'wallet');
    await open(tester, '/shop');
    navigator(tester).pop();
    await tester.pumpAndSettle();
    expect(screens.screen, 'wallet');
  });

  testWidgets('a name is the app\'s own word: never a value after ? or #, at most 100 characters', (tester) async {
    screens.attach(watch);
    await tester.pumpWidget(app(watch));
    await open(tester, '/reset?token=s3cret');
    expect(screens.screen, '/reset');
    await open(tester, '/offer#code=ABC');
    expect(screens.screen, '/offer');
    await open(tester, '/${'a' * 100}');
    expect(screens.screen, isNull);
    expect(screens.frontUnnamed, isTrue);
    for (final bad in ['', '   ', 'x' * 101]) {
      screens.setScreen(bad);
      expect(screens.screen, isNull, reason: bad);
    }
    screens.setScreen('  checkout  ');
    expect(screens.screen, 'checkout');
    expect(screens.seen.join(), isNot(anyOf(contains('s3cret'), contains('ABC'))));
  });

  test('the screens seen, at most 500, and the screen each place was first seen on, at most 200', () {
    screens.placeSeen('home_top');
    expect(screens.places, {'home_top': ''});
    screens.setScreen('home');
    screens.placeSeen('home_top');
    screens.placeSeen('home_mid');
    screens.setScreen('wallet');
    screens.placeSeen('home_mid');
    expect(screens.places, {'home_top': '', 'home_mid': 'home'});
    expect(changes, 4);
    for (var i = 0; i < 700; i++) {
      screens.setScreen('s$i');
      screens.placeSeen('p$i');
    }
    expect(screens.seen.length, ScreensFeature.maxSeen);
    expect(screens.seen.first, 'home');
    expect(screens.places.length, ScreensFeature.maxPlaces);
    expect(told.length, 702, reason: 'every other screen is still told');
    expect(() => screens.places['x'] = 'y', throwsUnsupportedError);
  });

  testWidgets('a listener that throws changes nothing for the app or for the screens', (tester) async {
    screens.onScreen = (_) => throw StateError('listener');
    screens.onNew = () => throw StateError('listener');
    screens.attach(watch);
    await tester.pumpWidget(app(watch));
    await open(tester, '/wallet');
    screens.placeSeen('home_top');
    expect(screens.screen, '/wallet');
    expect(screens.places, {'home_top': '/wallet'});
    expect(tester.takeException(), isNull);
  });
}
