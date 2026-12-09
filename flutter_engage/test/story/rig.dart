import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/story/host.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

/// One part of the story [story]: a heading that says which part it is, and what else [children] holds.
StoryPart partOf(
  String story,
  int number, {
  int ms = 0,
  List<Map<String, Object?>> children = const [],
  Map<String, String> texts = const {},
  Map<String, Object?>? assets,
  ActionPolicy policy = const ActionPolicy(),
  bool rtl = false,
  String mode = 'custom',
  int version = 1,
  List<int>? built,
}) =>
    StoryPart('p$number', () {
      built?.add(number);
      final request = requestOf(
        story,
        format: 'full_screen',
        layout: cardLayout(mode: mode, extra: {
          'schema_version': 2
        }, children: [
          {'id': 'title', 'type': 'heading', 'text': 't_title'},
          ...children,
        ]),
        texts: {'t_title': '$story part $number', ...texts},
        policy: policy,
        rtl: rtl,
        version: version,
      );
      return assets == null
          ? request
          : RenderRequest(
              ref: request.ref, message: request.message, texts: request.texts, policy: policy, assets: assets, rtl: rtl);
    }, durationMs: ms);

/// A story of [parts] plain parts.
Story storyOf(String id, int parts, {bool seen = false, bool Function()? allowed, int ms = 0, bool rtl = false}) => Story(
      MessageRef(id, 1),
      [for (var i = 1; i <= parts; i++) partOf(id, i, ms: ms, rtl: rtl)],
      seen: seen,
      allowed: allowed,
      label: 'Story $id',
    );

/// What a test draws over a story: the three controls, each named for a screen reader, and what it was told.
class TestChrome implements StoryChrome {
  final List<StoryProgress> told = [];
  StoryView? view;

  StoryProgress? get last => view?.progress.value;

  @override
  Widget build(BuildContext context, StoryView view) {
    this.view = view;
    Widget control(String label, void Function() onTap, Alignment at) => Align(
          alignment: at,
          child: StoryControl(
            child: Semantics(
              container: true,
              button: true,
              label: label,
              onTap: onTap,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: onTap,
                child: const SizedBox(width: 44, height: 44),
              ),
            ),
          ),
        );
    return ValueListenableBuilder<StoryProgress>(
      valueListenable: view.progress,
      builder: (_, progress, __) {
        told.add(progress);
        return Stack(children: [
          control('Close story', view.controls.close, Alignment.topRight),
          if (progress.assist) control('Next part', view.controls.next, Alignment.centerRight),
          if (progress.assist) control('Previous part', view.controls.previous, Alignment.centerLeft),
        ]);
      },
    );
  }
}

/// Opens [stories] at [start] and lets the first part come up.
Future<List<String>> open(WidgetTester tester, Kit kit, List<Story> stories, {int start = 0, bool settle = true}) async {
  final closed = <String>[];
  expect(kit.runtime.stories.show(StoryRequest(stories, start: start, onClosed: closed.add)), isTrue);
  if (settle) await arrive(tester);
  return closed;
}

/// Lets what is on its way arrive without letting a part's time pass: a few short frames.
Future<void> arrive(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
}

/// The heading of the part that is up.
String? partUp(WidgetTester tester) {
  for (final label in spoken(tester)) {
    if (label.contains(' part ')) return label;
  }
  return null;
}

/// A tap on the story at [x] of its width (0 to 1), half way down, away from every control.
Future<void> tapStory(WidgetTester tester, double x) async {
  final size = tester.view.physicalSize / tester.view.devicePixelRatio;
  await tester.tapAt(Offset(size.width * x, size.height * 0.75));
  await arrive(tester);
}

/// A [messageTest] that ends with nothing of a story left: when its body is done, no story is up or on its way,
/// and what the add-on itself still waits for (the note that a part was being drawn) has run out.
void storyTest(String description, Future<void> Function(WidgetTester tester, Kit kit) body) {
  messageTest(description, (tester, kit) async {
    await body(tester, kit);
    expect(kit.runtime.stories.showing, isFalse, reason: 'the test closes its story');
    await kit.settle(const Duration(seconds: 4));
    expect(Safety.live, isEmpty);
  });
}
