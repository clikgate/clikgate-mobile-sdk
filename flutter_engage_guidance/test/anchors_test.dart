import 'dart:io';

import 'package:clikgate_engage_guidance/clikgate_engage_guidance.dart';
import 'package:clikgate_engage_guidance/src/anchors.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const screen = Size(800, 600);

Widget app(Widget child) => Directionality(textDirection: TextDirection.ltr, child: child);

void main() {
  final anchors = Anchors.instance;

  testWidgets('a marked widget is found by name, at its place in the window, and adds nothing to the layout',
      (tester) async {
    await tester.pumpWidget(app(Stack(children: [
      Positioned(
        left: 10,
        top: 20,
        child: ClikgateAnchor(name: 'deposit_button', child: Container(key: const Key('c'), width: 100, height: 40)),
      ),
    ])));
    expect(anchors.names, {'deposit_button'});
    expect(anchors.frame('deposit_button', screen: screen), const AnchorFrame(Rect.fromLTWH(10, 20, 100, 40), visible: true));
    expect(tester.getRect(find.byKey(const Key('c'))), const Rect.fromLTWH(10, 20, 100, 40));
  });

  testWidgets('leaving the tree removes it; renaming moves it', (tester) async {
    await tester.pumpWidget(app(const ClikgateAnchor(name: 'one', child: SizedBox(width: 10, height: 10))));
    expect(anchors.names, {'one'});
    await tester.pumpWidget(app(const ClikgateAnchor(name: 'two', child: SizedBox(width: 10, height: 10))));
    expect(anchors.names, {'two'});
    await tester.pumpWidget(app(const SizedBox()));
    expect(anchors.names, isEmpty);
    expect(anchors.frame('two', screen: screen), isNull);
  });

  testWidgets('a name of the wrong shape is never an anchor', (tester) async {
    await tester.pumpWidget(app(const Column(children: [
      ClikgateAnchor(name: 'Deposit', child: SizedBox(width: 10, height: 10)),
      ClikgateAnchor(name: '1abc', child: SizedBox(width: 10, height: 10)),
      ClikgateAnchor(name: 'has space', child: SizedBox(width: 10, height: 10)),
      ClikgateAnchor(name: '', child: SizedBox(width: 10, height: 10)),
    ])));
    expect(anchors.names, isEmpty);
    expect(anchorNamePattern.hasMatch('a${'b' * 59}'), isTrue);
    expect(anchorNamePattern.hasMatch('a${'b' * 60}'), isFalse);
  });

  testWidgets('a widget with no size is not found: its place is never guessed', (tester) async {
    await tester.pumpWidget(app(const Center(child: ClikgateAnchor(name: 'empty', child: SizedBox.shrink()))));
    expect(anchors.names, {'empty'});
    expect(anchors.frame('empty', screen: screen), isNull);
  });

  testWidgets('off screen it is found but not visible; a visible twin is preferred', (tester) async {
    await tester.pumpWidget(app(Stack(children: [
      const Positioned(left: 900, top: 0, child: ClikgateAnchor(name: 'card', child: SizedBox(width: 50, height: 50))),
    ])));
    expect(anchors.frame('card', screen: screen)!.visible, isFalse);
    await tester.pumpWidget(app(Stack(children: [
      const Positioned(left: 900, top: 0, child: ClikgateAnchor(name: 'card', child: SizedBox(width: 50, height: 50))),
      const Positioned(left: 5, top: 5, child: ClikgateAnchor(name: 'card', child: SizedBox(width: 50, height: 50))),
    ])));
    expect(anchors.frame('card', screen: screen), const AnchorFrame(Rect.fromLTWH(5, 5, 50, 50), visible: true));
  });

  testWidgets('a scaled widget reports its frame as drawn', (tester) async {
    await tester.pumpWidget(app(Align(
      alignment: Alignment.topLeft,
      child: Transform.scale(
        scale: 2,
        alignment: Alignment.topLeft,
        child: const ClikgateAnchor(name: 'big', child: SizedBox(width: 10, height: 10)),
      ),
    )));
    expect(anchors.frame('big', screen: screen)!.rect, const Rect.fromLTWH(0, 0, 20, 20));
  });

  testWidgets('listeners hear when a name appears or goes, after the frame, not for a second widget of a name',
      (tester) async {
    var heard = 0;
    void listener() => heard++;
    anchors.addListener(listener);
    addTearDown(() => anchors.removeListener(listener));
    await tester.pumpWidget(app(const ClikgateAnchor(name: 'a', child: SizedBox(width: 1, height: 1))));
    await tester.pump();
    expect(heard, 1);
    await tester.pumpWidget(app(const Column(children: [
      ClikgateAnchor(name: 'a', child: SizedBox(width: 1, height: 1)),
      ClikgateAnchor(name: 'a', child: SizedBox(width: 1, height: 1)),
    ])));
    await tester.pump();
    expect(heard, 1);
    await tester.pumpWidget(app(const SizedBox()));
    await tester.pump();
    expect(heard, 2);
  });

  test('the version is the pubspec version and the version of clikgate_engage it needs', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(r'^version: (.+)$', multiLine: true).firstMatch(pubspec)!.group(1);
    expect(version, ClikgateGuidance.version);
    expect(RegExp(r'^  clikgate_engage: (.+)$', multiLine: true).firstMatch(pubspec)!.group(1), version);
    final engage = File('../flutter_engage/pubspec.yaml').readAsStringSync();
    expect(RegExp(r'^version: (.+)$', multiLine: true).firstMatch(engage)!.group(1), version);
  });
}
