// The shared signed guidance fixtures (shared/guidance-fixtures, made by the Clikgate API's own code) through the
// whole add-on on Engage's test hub: the server's answers as they were sent, Engage's verifier with the shared test
// keys, the add-on's choice of what to show, and the bubbles on the screen.
// ignore_for_file: implementation_imports, avoid_relative_lib_imports
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clikgate_engage/src/assets/transport.dart' show HttpAnswer;
import 'package:clikgate_engage/src/features/contracts.dart' show MessageEvent;
import 'package:clikgate_engage/src/safety/clock.dart' show MsgClock;
import 'package:clikgate_engage_guidance/clikgate_engage_guidance.dart';
import 'package:clikgate_engage_guidance/src/guidance_runtime.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../flutter_engage/test/features/hub_kit.dart';

final Map<String, Object?> fixtures =
    (jsonDecode(File('../shared/guidance-fixtures/index.json').readAsStringSync()) as Map).cast<String, Object?>();

Map<String, Object?> _map(Object? value) => (value! as Map).cast<String, Object?>();

/// One kind of message in the fixtures: its id, screen and anchors, as index.json lists them.
Map<String, Object?> kind(String name) => _map(_map(fixtures['messages'])[name]);

/// The manifest as served, with only the messages of [kinds] (each entry, its signed text and signatures as sent).
String manifestOf(List<String> kinds) {
  final body = _map(jsonDecode(_map(fixtures['manifest'])['body_text']! as String));
  final ids = {for (final name in kinds) kind(name)['id']};
  body['messages'] = [
    for (final entry in body['messages']! as List<Object?>)
      if (ids.contains(_map(entry)['id'])) entry,
  ];
  return jsonEncode(body);
}

/// The signed message of [name], read from the manifest.
Map<String, Object?> signedMessage(String name) {
  final body = _map(jsonDecode(_map(fixtures['manifest'])['body_text']! as String));
  final entry = (body['messages']! as List<Object?>).map(_map).firstWhere((e) => e['id'] == kind(name)['id']);
  return _map(_map(jsonDecode(entry['signed']! as String))['message']);
}

/// The words of [root]'s text blocks in the message's default language.
List<String> wordsOf(Map<String, Object?> message, Map<String, Object?> root) {
  final texts = _map(_map(message['translations'])[message['default_language']]);
  final out = <String>[];
  void walk(Map<String, Object?> block) {
    final id = block['text'];
    if (id is String && texts[id] is String) out.add(texts[id]! as String);
    for (final child in (block['children'] as List<Object?>? ?? const [])) {
      walk(_map(child));
    }
  }

  walk(root);
  return out;
}

HttpAnswer _text(String body, {int status = 200, String? etag}) =>
    HttpAnswer(status, Uint8List.fromList(utf8.encode(body)), etag);

class Fixture {
  Fixture(this.kit, this.guidance, this.events, this.guide);

  final HubKit kit;
  final GuidanceRuntime guidance;
  final List<MessageEvent> events;
  final GuideAnswers guide;

  List<String> reasons() => [
        for (final event in events)
          if (event.type == MessageEvent.dismiss) event.reason ?? '',
      ];
}

/// What the server answers for the guidance list, and how often it was asked.
class GuideAnswers {
  String body = '';
  int calls = 0;
}

/// The app on the `wallet` screen with the widgets [anchors] names, the fixtures' keys and clock, and the guidance
/// list holding the messages of [kinds]. Engage's own list keeps its settings and leaves out its one pop-up, which
/// would otherwise take the session's only pop-up slot.
Future<Fixture> start(WidgetTester tester, List<String> kinds, List<String> anchors) async {
  final kit = HubKit.make(tester);
  final guide = GuideAnswers()..body = manifestOf(kinds);
  final manifest = _map(fixtures['manifest']);
  final etag = manifest['etag'] as String?;
  final engage = _map(jsonDecode(_map(fixtures['engage_manifest'])['body_text']! as String))
    ..['messages'] = <Object?>[];
  kit.server.routes['manifest'] = (request) {
    if (!request.address.path.endsWith('/guidance/manifest')) return _text(jsonEncode(engage));
    guide.calls++;
    if (etag != null && request.headers['If-None-Match'] == etag && guide.body == manifestOf(kinds)) {
      return _text('', status: manifest['not_modified_status']! as int, etag: etag);
    }
    return _text(guide.body, status: 200, etag: guide.body == manifestOf(kinds) ? etag : null);
  };
  await kit.launch(configure: false);
  // The fixtures' own time
  final began = tester.binding.clock.now();
  final now = (fixtures['generated_at']! as int) * 1000;
  MsgClock.wallMs = () => now + tester.binding.clock.now().difference(began).inMilliseconds;
  final keys = _map(fixtures['public_keys']);
  kit.runtime.attach([keys['live']! as String, keys['backup']! as String], later: false);
  await tester.pump();
  final guidance = GuidanceRuntime(kit.runtime);
  final events = <MessageEvent>[];
  final send = guidance.record;
  guidance.record = (event) {
    events.add(event);
    send(event);
  };
  guidance.start();
  addTearDown(guidance.stop);
  await tester.pumpWidget(page(kit, anchors));
  await kit.settle(const Duration(seconds: 3));
  return Fixture(kit, guidance, events, guide);
}

Widget page(HubKit kit, List<String> anchors, {String route = 'wallet'}) => kit.app([
      for (final name in anchors) ...[
        const SizedBox(height: 60),
        Center(child: ClikgateAnchor(name: name, child: const SizedBox(width: 160, height: 56))),
      ],
    ], routeName: route);

List<String> anchorsOf(String name) => [for (final a in kind(name)['anchors']! as List<Object?>) a! as String];

Future<void> finish(Fixture f) async {
  f.guidance.stop();
  await f.kit.end();
}

void main() {
  test('the fixtures list every kind the add-on shows, on one screen', () {
    for (final name in ['tooltip', 'tooltip_auto', 'spotlight', 'coach_marks']) {
      expect(kind(name)['screen'], 'wallet');
      expect(anchorsOf(name), isNotEmpty);
    }
  });

  testWidgets('a signed tooltip is shown with its words, and a tap outside closes it as tap_outside', (tester) async {
    final f = await start(tester, ['tooltip'], anchorsOf('tooltip'));
    expect(f.guidance.entries.single.entry.ref.messageId, kind('tooltip')['id']);
    expect(f.guidance.up, isNotNull);
    final message = signedMessage('tooltip');
    expect(spoken(tester), containsAll(wordsOf(message, _map(_map(message['content'])['root']))));
    await tester.tapAt(const Offset(4, 590));
    await f.kit.settle();
    expect(f.guidance.up, isNull);
    expect(f.reasons(), ['tap_outside']);
    await finish(f);
  });

  testWidgets('a tooltip with its own time closes by itself as auto', (tester) async {
    final f = await start(tester, ['tooltip_auto'], anchorsOf('tooltip_auto'));
    expect(f.guidance.up, isNotNull);
    await f.kit.settle(const Duration(seconds: 6));
    expect(f.guidance.up, isNull);
    expect(f.reasons(), ['auto']);
    await finish(f);
  });

  testWidgets('a signed spotlight closes with its close button as close_button', (tester) async {
    final f = await start(tester, ['spotlight'], anchorsOf('spotlight'));
    expect(f.guidance.up, isNotNull);
    final message = signedMessage('spotlight');
    expect(spoken(tester), containsAll(wordsOf(message, _map(_map(message['content'])['root']))));
    await tester.tap(find.bySemanticsLabel('Close'));
    await f.kit.settle();
    expect(f.reasons(), ['close_button']);
    await finish(f);
  });

  testWidgets('signed coach marks show every step with its words and controls, and Done closes them as done',
      (tester) async {
    final f = await start(tester, ['coach_marks'], anchorsOf('coach_marks'));
    expect(f.guidance.up, isNotNull);
    final message = signedMessage('coach_marks');
    final content = _map(message['content']);
    final steps = [for (final step in content['steps']! as List<Object?>) _map(_map(step)['root'])];
    final words = _map(_map(message['translations'])[message['default_language']]);
    final controls = _map(content['controls']);
    String control(String name) => words[controls[name]]! as String;
    for (var i = 0; i < steps.length; i++) {
      expect(spoken(tester), containsAll(wordsOf(message, steps[i])), reason: 'step ${i + 1}');
      final last = i == steps.length - 1;
      expect(find.text(control(last ? 'done' : 'next')), findsOneWidget);
      if (i > 0) expect(find.text(control('back')), findsOneWidget);
      if (!last) expect(find.text(control('skip')), findsOneWidget);
      await tester.tap(find.text(control(last ? 'done' : 'next')));
      await f.kit.settle(const Duration(seconds: 2));
    }
    expect(f.guidance.up, isNull);
    expect(f.reasons(), ['done']);
    await finish(f);
  });

  testWidgets('Skip closes coach marks as skip', (tester) async {
    final f = await start(tester, ['coach_marks'], anchorsOf('coach_marks'));
    final message = signedMessage('coach_marks');
    final words = _map(_map(message['translations'])[message['default_language']]);
    await tester.tap(find.text(words[_map(_map(message['content'])['controls'])['skip']]! as String));
    await f.kit.settle();
    expect(f.reasons(), ['skip']);
    await finish(f);
  });

  testWidgets('Back closes a bubble as back', (tester) async {
    final f = await start(tester, ['tooltip'], anchorsOf('tooltip'));
    expect(f.guidance.up, isNotNull);
    await tester.binding.handlePopRoute();
    await f.kit.settle();
    expect(f.reasons(), ['back']);
    await finish(f);
  });

  testWidgets('a bubble that leaves without the person (another screen) sends no dismissal', (tester) async {
    final f = await start(tester, ['tooltip'], anchorsOf('tooltip'));
    expect(f.guidance.up, isNotNull);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigator.push(MaterialPageRoute<void>(
        settings: const RouteSettings(name: 'settings'), builder: (_) => const Scaffold(body: Text('settings')))));
    await f.kit.settle(const Duration(seconds: 2));
    expect(f.guidance.up, isNull);
    expect(f.reasons(), isEmpty);
    // Back on its screen, it doesn't come again in this run of the app
    navigator.pop();
    await f.kit.settle(const Duration(seconds: 3));
    expect(f.guidance.up, isNull);
    await finish(f);
  });

  testWidgets('the not-modified answer keeps what is held; switching guidance off takes it away', (tester) async {
    final f = await start(tester, ['tooltip'], anchorsOf('tooltip'));
    expect(f.guidance.entries, hasLength(1));
    final before = f.guide.calls;
    final sent = f.kit.server.transport.sent.length;
    await f.guidance.fetch();
    await f.kit.settle();
    expect(f.guide.calls, before + 1);
    final asked = f.kit.server.transport.sent.skip(sent).firstWhere((r) => r.address.path.endsWith('/guidance/manifest'));
    expect(asked.headers['If-None-Match'], _map(fixtures['manifest'])['etag']);
    expect(f.guidance.entries, hasLength(1), reason: 'not modified');
    f.guide.body = _map(fixtures['switch_off'])['body_text']! as String;
    await f.guidance.fetch();
    await f.kit.settle();
    expect(f.guide.calls, before + 2);
    expect(f.guidance.entries, isEmpty);
    expect(f.guidance.up, isNull);
    await finish(f);
  });
}
