import 'dart:ui' as ui;

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/layout/model.dart' show BlockKind;
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/view/guarded.dart';
import 'package:clikgate_engage/src/view/painters.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

/// A message that ends inside a pass of the framework over the screen (a build, a layout, a paint, a touch)
/// must not change the tree in the middle of that pass: it is dead at once and leaves on the next turn.
void main() {
  // The app's own widgets around and over the message: they must come through every frame untouched
  const appAfter = [
    Positioned(left: 0, bottom: 0, child: SizedBox(key: Key('app-over'), width: 60, height: 40, child: ColoredBox(color: Color(0xFF00FF00)))),
  ];

  Future<BreakablePainter> breakable(Kit kit) async {
    final painter = BreakablePainter(kit);
    kit.runtime.painters.register(BlockKind.heading, painter);
    return painter;
  }

  for (final where in ['place', 'bottom_sheet', 'dialog']) {
    for (final kind in ['an error', 'a call of 130 ms']) {
      messageTest('$kind while a message in a $where is painted: nothing escapes, the app is untouched, the message leaves',
          (tester, kit) async {
        final painter = await breakable(kit);
        if (where == 'place') {
          kit.source.places['home_top'] = one(requestOf('iam_bad'));
        }
        await tester.pumpWidget(kit.app(
          const [SizedBox(key: Key('above'), height: 30), ClikgatePlace('home_top'), SizedBox(key: Key('below'), height: 30)],
          after: appAfter,
        ));
        if (where != 'place') kit.runtime.overlay.show(OverlayRequest(requestOf('iam_bad', format: where)));
        await kit.settle();
        expect(find.byType(MessageSurface), findsOneWidget);
        final over = tester.getRect(find.byKey(const Key('app-over')));

        if (kind == 'an error') {
          painter.throwInPaint = StateError('in paint');
        } else {
          painter.slowPaint = const Duration(milliseconds: 130);
        }
        // Something makes the screen paint again
        tester.renderObject(find.byType(MessageSurface)).markNeedsPaint();
        for (final leaf in tester.renderObjectList(find.descendant(of: find.byType(MessageSurface), matching: find.byType(CustomPaint)))) {
          leaf.markNeedsPaint();
        }
        await tester.pump();
        // Inside that frame nothing was taken out of the tree
        expect(find.byType(MessageSurface), findsOneWidget);
        expect(tester.getRect(find.byKey(const Key('app-over'))), over);
        expectNothingEscaped(tester);
        painter
          ..throwInPaint = null
          ..slowPaint = null;
        // The next turn takes it out
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump();
        expect(find.byType(MessageSurface), findsNothing);
        expect(tester.getRect(find.byKey(const Key('app-over'))), over);
        expect(tester.getSize(find.byKey(const Key('below'))).height, 30);
        expect(reasonsFor(kit, 'iam_bad'), [kind == 'an error' ? 'render_failed' : 'render_timeout']);
        expect(kit.heard.events.last, startsWith('hidden iam_bad #1 failed'));
        expect(kit.runtime.overlay.covering.value, isFalse);
        expect(Safety.live, isEmpty);
        await kit.settle();
        expectNothingEscaped(tester);
      });
    }
  }

  messageTest('the breaker opening inside a frame takes everything down on the next turn, not in the frame', (tester, kit) async {
    final painter = await breakable(kit);
    for (final key in ['a', 'b', 'c', 'd']) {
      kit.source.places[key] = one(requestOf('iam_$key', layout: cardLayout(children: [
        {'id': 'title', 'type': 'heading', 'text': 't_title'},
      ])));
    }
    await tester.pumpWidget(kit.app(const [ClikgatePlace('a'), ClikgatePlace('b'), ClikgatePlace('c'), ClikgatePlace('d')]));
    await kit.settle();
    expect(find.byType(MessageSurface), findsNWidgets(4));
    // The fourth message is fine: its own painter never fails
    painter.throwInPaint = StateError('in paint');
    for (final leaf in tester.renderObjectList(find.byType(CustomPaint))) {
      leaf.markNeedsPaint();
    }
    await tester.pump();
    expect(Safety.tripped, isTrue);
    expect(find.byType(MessageSurface), findsNWidgets(4), reason: 'nothing leaves inside the frame that failed');
    expectNothingEscaped(tester);
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(Safety.live, isEmpty);
    expect(kit.runtime.gate.isActive, isFalse, reason: 'nothing more is drawn until the next launch');
    expectNothingEscaped(tester);
  });

  messageTest('a failing drawing leaves the canvas as it found it', (tester, kit) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final session = MessageSession(const MessageRef('iam_x', 1));
    canvas.save();
    final before = canvas.getSaveCount();
    GuardedPainter(session, (canvas, size) {
      canvas.save();
      canvas.clipRect(const Rect.fromLTWH(0, 0, 1, 1));
      canvas.save();
      throw StateError('half way');
    }).paint(canvas, const Size(10, 10));
    expect(canvas.getSaveCount(), before);
    expect(session.failure, SkipReason.renderFailed);
    // And one whose message has ended paints nothing at all
    var painted = 0;
    GuardedPainter(session, (canvas, size) => painted++).paint(canvas, const Size(10, 10));
    expect(painted, 0);
    recorder.endRecording().dispose();
    await kit.settle();
  });

  messageTest('an error the framework catches by itself inside a message is the message\'s: kept from the app, message down',
      (tester, kit) async {
    final painter = await breakable(kit);
    kit.source.places['home_top'] = one(requestOf('iam_bad'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    // What the framework does when a child's layout or paint throws: it reports, and goes on
    painter.throwInPaint = null;
    final scope = tester.renderObject(find.byType(GuardScope));
    Faults.hook = null;
    var reported = false;
    kit.runtime.painters.register(BlockKind.text, _Reporting(() => reported = true));
    kit.source.places['home_top'] = one(requestOf('iam_bad', look: 'again'));
    kit.runtime.invalidate();
    await kit.settle();
    expect(reported, isTrue);
    expect(scope.attached, isFalse);
    expect(find.byType(MessageSurface), findsNothing);
    expect(reasonsFor(kit, 'iam_bad'), ['render_failed']);
    expectNothingEscaped(tester);
  });

  messageTest('errors that are not a message\'s still reach the app\'s own handlers, and its own error widget', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_fine'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    FlutterError.reportError(FlutterErrorDetails(exception: StateError('the app\'s own')));
    expect(tester.takeException(), isStateError);
    final widget = ErrorWidget.builder(FlutterErrorDetails(exception: StateError('a build of the app\'s')));
    expect(widget, isA<ErrorWidget>());
    // Inside a message's own pass the same two are the message's
    final session = MessageSession(const MessageRef('iam_y', 1));
    final inside = Guard.scoped(GuardSite.build, session, () {
      FlutterError.reportError(FlutterErrorDetails(exception: StateError('under a message')));
      return ErrorWidget.builder(FlutterErrorDetails(exception: StateError('under a message')));
    });
    expect(inside, isA<SizedBox>());
    expect(session.failure, SkipReason.renderFailed);
    expect(tester.takeException(), isNull);
    expect(find.byType(MessageSurface), findsOneWidget);
    await kit.settle();
  });

  messageTest('an app or a crash reporter that wraps the error handler after the first message is passed through once',
      (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_fine'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    // The usual way: keep the handler that is there (the add-on's) and call it after one's own
    final reported = <Object>[];
    final original = FlutterError.onError;
    FlutterError.onError = (details) {
      reported.add(details.exception);
      original?.call(details);
    };
    final builder = ErrorWidget.builder;
    var built = 0;
    ErrorWidget.builder = (details) {
      built++;
      return builder(details);
    };
    // More messages are drawn: the add-on's net is never put around the app's wrapper again
    for (final id in ['iam_other', 'iam_third']) {
      kit.source.places['home_top'] = one(requestOf(id));
      kit.runtime.invalidate();
      await kit.settle();
    }
    expect(FlutterError.onError, isNot(original), reason: 'the app\'s wrapper is still the handler');
    // An ordinary error of the app's own: reported to the app once, and on to the handler under it once
    FlutterError.reportError(FlutterErrorDetails(exception: 'the app\'s', silent: true));
    expect(reported, ['the app\'s']);
    final box = ErrorWidget.builder(FlutterErrorDetails(exception: 'a broken widget of the app\'s', silent: true));
    expect(box, isA<Widget>());
    expect(built, 1);
    // What the test framework's own handler heard at the end of the chain is put aside, and everything is put
    // back in the order it was put in
    tester.takeException();
    FlutterError.onError = original;
    ErrorWidget.builder = builder;
    ErrorNet.remove();
  });

  messageTest('an error of the app\'s own that a tap on a message sets off reaches the app\'s handlers', (tester, kit) async {
    // The app's own handler is there before the first message: the add-on's net goes around it
    final reported = <Object>[];
    final before = FlutterError.onError;
    FlutterError.onError = (details) => reported.add(details.exception);
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    // The app's own code, run by the tap: one of its listeners throws, which the framework reports by itself
    final state = ValueNotifier<int>(0)..addListener(() => throw StateError('a bug in the app'));
    addTearDown(state.dispose);
    kit.runtime.actions = _Does(() => state.value++);
    await tester.tap(find.bySemanticsLabel('Got it'));
    await tester.pump();
    ErrorNet.remove();
    FlutterError.onError = before;
    expect(reported.single, isStateError, reason: 'the app\'s crash reporter hears of its own bug');
    expect(find.byType(MessageSurface), findsOneWidget, reason: 'and the message is none the worse for it');
    expect(kit.reports, isEmpty);
    await kit.settle();
  });

  messageTest('a handler the app sets in place of the add-on\'s is the app\'s: it is called, and never wrapped again',
      (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_fine'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    final heard = <Object>[];
    final before = FlutterError.onError;
    FlutterError.onError = (details) => heard.add(details.exception);
    // Another message is drawn: the handler stays the app's
    kit.source.places['home_top'] = one(requestOf('iam_other'));
    kit.runtime.invalidate();
    await kit.settle();
    FlutterError.reportError(FlutterErrorDetails(exception: 'the app\'s'));
    expect(heard, ['the app\'s']);
    ErrorNet.remove();
    FlutterError.onError = before;
  });
}

class _Reporting implements BlockPainter {
  _Reporting(this.onPaint);

  final void Function() onPaint;

  @override
  BlockDrawing? prepare(PlacedBlock placed, DrawContext ctx) => _ReportingDrawing(onPaint);
}

class _ReportingDrawing extends BlockDrawing {
  _ReportingDrawing(this.onPaint);

  final void Function() onPaint;

  @override
  void paint(Canvas canvas, Size size) {
    onPaint();
    FlutterError.reportError(FlutterErrorDetails(exception: StateError('caught by the framework')));
  }
}

/// A performer that runs the app's own code at a tap.
class _Does implements ActionPerformer {
  _Does(this.what);

  final void Function() what;

  @override
  bool perform(SafeAction action, Map<String, String> values, ActionSource source) {
    what();
    return false;
  }
}
