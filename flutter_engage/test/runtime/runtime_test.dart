import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/assets/http.dart';
import 'package:clikgate_engage/src/assets/store.dart';
import 'package:clikgate_engage/src/gate/compatibility.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/layout/model.dart' show BlockKind;
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/runtime/runtime.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:clikgate_engage/src/assets/gate.dart';
import 'package:clikgate_engage/src/assets/transport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

void main() {
  group('what is checked before a message is drawn', () {
    final cases = <String, (Map<String, Object?>, String)>{
      'a button that opens another app\'s scheme': ({'type': 'deep_link', 'path': 'otherapp://steal'}, 'action_unsafe'),
      'a plain http page': ({'type': 'web', 'url': 'http://example.com/a'}, 'action_unsafe'),
      'a script address': ({'type': 'web', 'url': 'javascript:alert(1)'}, 'action_unsafe'),
      'a raw IP address': ({'type': 'web', 'url': 'https://192.168.1.1/a'}, 'action_unsafe'),
      'an action type this version doesn\'t know': ({'type': 'open_camera'}, 'unknown_action'),
      'a field an action doesn\'t have': ({'type': 'close', 'url': 'https://example.com'}, 'unknown_field'),
      'a custom action the app didn\'t register': ({'type': 'custom', 'key': 'open_kyc'}, 'action_unavailable'),
      'a Clikgate link that wasn\'t signed with the message': (
        {'type': 'clikgate_link', 'link_id': 'lnk_01JE0000000000000000000000'},
        'action_unavailable'
      ),
    };
    cases.forEach((name, expected) {
      messageTest('$name: the message is never shown, and says why', (tester, kit) async {
        final (action, reason) = expected;
        kit.source.places['home_top'] = one(requestOf('iam_bad', layout: cardLayout(children: [
          {'id': 'go', 'type': 'button', 'text': 't_go', 'action': action},
        ])));
        await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
        await kit.settle();
        expect(find.byType(MessageSurface), findsNothing);
        expect(reasonsFor(kit, 'iam_bad'), [reason]);
        expect(kit.heard.events, isEmpty);
        expect(kit.host.opened, isEmpty);
        expect(Safety.tripped, isFalse);
        expectNothingEscaped(tester);
      });
    });

    messageTest('a custom action the app registered and a page on its own scheme pass, checked', (tester, kit) async {
      kit.performer.closes = false;
      kit.source.places['home_top'] = one(requestOf(
        'iam_ok',
        policy: const ActionPolicy(appSchemes: ['example'], customKeys: ['open_kyc']),
        layout: cardLayout(children: [
          {'id': 'a', 'type': 'button', 'text': 't_go', 'action': {'type': 'custom', 'key': 'open_kyc'}},
          {'id': 'b', 'type': 'button', 'text': 't_title', 'action': {'type': 'deep_link', 'path': '/wallet/fund'}},
        ]),
      ));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      await tester.tap(find.bySemanticsLabel('Got it'));
      await tester.tap(find.bySemanticsLabel('Welcome'));
      await kit.settle();
      expect(kit.performer.done, ['custom open_kyc', 'appPath /wallet/fund']);
    });

    messageTest('a carousel slide whose button this app can\'t open is left out; the others show', (tester, kit) async {
      final layout = carouselLayout(3, carousel: {'movement': 'swipe'});
      final root = ((layout['slides']! as List<Object?>)[1]! as Map<String, Object?>)['root']! as Map<String, Object?>;
      (root['children']! as List<Object?>).add({
        'id': 'go',
        'type': 'button',
        'text': 't_s1',
        'action': {'type': 'custom', 'key': 'not_registered'},
      });
      kit.source.places['home_top'] = one(requestOf('iam_car', format: 'inline_carousel', layout: layout, texts: carouselTexts(3)));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      expect(kit.heard.of('shown'), ['shown iam_car #1']);
      expect(spoken(tester), isNot(contains('Slide 1')));
      expect(kit.reports, isEmpty);
    });
  });

  group('pictures', () {
    messageTest('a message with a picture shows once the picture is stored and checked, decoded at the size shown',
        (tester, kit) async {
      final assets = await storedPicture(kit);
      kit.source.places['home_top'] = PlaceContent([
        RenderRequest(
          ref: const MessageRef('iam_pic', 1),
          message: requestOf('x', layout: pictureLayout()).message,
          texts: const {'t_title': 'Welcome', 't_alt': 'A picture of a square'},
          policy: const ActionPolicy(),
          assets: assets,
        ),
      ]);
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await settleReal(tester, kit);
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(spoken(tester), containsAllInOrder(<String>['A picture of a square', 'Welcome']));
      final memory = kit.runtime.memory!;
      expect(memory.count, 1);
      // 120 by 120 at four bytes a pixel: the file's own size, never more
      expect(memory.used, lessThanOrEqualTo(120 * 120 * 4));
      expect(kit.transport.sent.length, 1, reason: 'downloaded once, by its checksum');
      expect(kit.transport.sent.single.address.path, startsWith('/v1/sdk/inapp/assets/'));

      // The message leaves: its picture goes back at once
      kit.source.places['home_top'] = null;
      kit.runtime.invalidate();
      await settleReal(tester, kit);
      expect(memory.used, 0);
      expect(memory.count, 0);
      expectNothingEscaped(tester);
    });

    messageTest('a picture that isn\'t on the phone: the message doesn\'t show, nothing is fetched at that moment, it waits',
        (tester, kit) async {
      final sha = 'a' * 64;
      kit.transport.answer = (_) => HttpAnswer(503, Uint8List(0));
      kit.source.places['home_top'] = PlaceContent([
        RenderRequest(
          ref: const MessageRef('iam_pic', 1),
          message: requestOf('x', layout: pictureLayout()).message,
          texts: const {'t_title': 'Welcome', 't_alt': 'A picture'},
          policy: const ActionPolicy(),
          assets: {
            'ias_01JFIXTURESQUARE0000000000': {
              'variants': {
                '1x': {'sha256': sha, 'bytes': 518, 'width': 120, 'height': 120},
              },
            },
          },
        ),
      ]);
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      expect(find.byType(MessageSurface), findsNothing);
      expect(reasonsFor(kit, 'iam_pic'), ['asset_missing']);
      // Not kept away for the whole launch: tried again a few minutes later
      expect(Safety.mayShow(const MessageRef('iam_pic', 1)), isFalse);
      await tester.pump(const Duration(minutes: 5, seconds: 1));
      expect(Safety.mayShow(const MessageRef('iam_pic', 1)), isTrue);
      kit.runtime.assets!.stop();
    });

    messageTest('a picture larger than a message image may be: the message is refused before anything is fetched',
        (tester, kit) async {
      kit.source.places['home_top'] = PlaceContent([
        RenderRequest(
          ref: const MessageRef('iam_big', 1),
          message: requestOf('x', layout: pictureLayout()).message,
          texts: const {'t_title': 'Welcome', 't_alt': 'A picture'},
          policy: const ActionPolicy(),
          assets: {
            'ias_01JFIXTURESQUARE0000000000': {
              'variants': {
                '1x': {'sha256': 'b' * 64, 'bytes': 600 * 1024, 'width': 5000, 'height': 5000},
              },
            },
          },
        ),
      ]);
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      expect(reasonsFor(kit, 'iam_big'), ['image_too_large']);
      expect(kit.transport.sent, isEmpty);
    });
  });

  group('the gate and the rest', () {
    messageTest('waking makes the stores; sleeping stops downloads; a change of key drops the stored images', (tester, kit) async {
      final runtime = kit.runtime;
      expect(runtime.store, isNotNull);
      expect(runtime.assets, isNotNull);
      await storedPicture(kit);
      final folder = AssetStore.folderIn('/cache');
      expect((await kit.files.list(folder)).keys.where(AssetStore.isSha), hasLength(1));
      runtime.gate.setEnabled(false);
      await kit.settle();
      expect(runtime.assets, isNull);
      // Another SDK key: what was stored belongs to the other one
      kit.core.sdkKey = 'cg_sdk_test_other';
      runtime.gate.setEnabled(true);
      await kit.settle();
      expect(runtime.gate.current!.mode, 'test');
      expect((await kit.files.list(folder)).keys.where(AssetStore.isSha), isEmpty);
    });

    messageTest('with a Clikgate SDK too old for it the add-on sends one report naming the versions, and nothing else',
        published: false, awake: false, (tester, kit) async {
      kit.core
        ..on = true
        ..version = '2.0.0';
      kit.runtime.attach(const ['cgpk_test_key'], later: false);
      await kit.settle();
      unawaited(kit.runtime.gate.evaluate());
      await kit.settle();
      expect(kit.runtime.gate.isActive, isFalse);
      expect(kit.transport.sent, hasLength(1));
      final sent = kit.transport.sent.single;
      expect(sent.method, 'POST');
      expect(sent.address.path, '/v1/sdk/inapp/report');
      expect(jsonDecode(utf8.decode(sent.body!)), {
        'engage_version': Compatibility.engage,
        'clikgate_sdk_version': '2.0.0',
        'requires_clikgate_sdk': Compatibility.sdkMin,
      });
      expect(sent.headers['Clikgate-Engage-Version'], Compatibility.engage);
      expect(sent.headers['Clikgate-Engage-Requires-SDK'], Compatibility.sdkMin);
      expect(kit.log.where((line) => line.contains('needs Clikgate SDK')), hasLength(1));
    });

    messageTest('the features are plugged in once, the first time the gate opens, never at startup', published: false, awake: false,
        (tester, kit) async {
      var installed = 0;
      MessagesRuntime.install = (_) => installed++;
      addTearDown(() => MessagesRuntime.install = null);
      kit.runtime.attach(const ['cgpk_test_key'], later: false);
      await kit.settle();
      expect(installed, 0);
      kit.core.on = true;
      await kit.runtime.gate.evaluate();
      expect(installed, 1);
      kit.runtime.gate.manifestSays(false, 'unavailable');
      await tester.pump(const Duration(hours: 2));
      await kit.runtime.gate.evaluate();
      expect(kit.runtime.gate.isActive, isTrue);
      expect(installed, 1);
    });

    messageTest('the app coming back to the front looks at the switches again', published: false, (tester, kit) async {
      expect(kit.runtime.gate.isActive, isFalse);
      kit.core.on = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await kit.settle();
      expect(kit.runtime.gate.isActive, isTrue);
    });

    messageTest('memory running low in front takes messages down and says so; in the background it says nothing',
        (tester, kit) async {
      kit.source.places['home_top'] = one(requestOf('iam_card'));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      tester.binding.handleMemoryPressure();
      await kit.settle();
      expect(find.byType(MessageSurface), findsNothing);
      expect(reasonsFor(kit, 'iam_card'), ['memory_low']);

      kit.source.places['home_top'] = one(requestOf('iam_other'));
      kit.runtime.invalidate();
      await kit.settle();
      expect(find.byType(MessageSurface), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleMemoryPressure();
      await kit.settle();
      expect(reasonsFor(kit, 'iam_other'), isEmpty);
      // Back in front, the place is asked again and the banner is there
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await kit.settle();
      expect(find.byType(MessageSurface), findsOneWidget);
    });

    messageTest('a message kept away after it broke the renderer is not got ready again in this launch', (tester, kit) async {
      final painter = BreakablePainter(kit)..throwInPrepare = StateError('in prepare');
      kit.runtime.painters.register(BlockKind.heading, painter);
      kit.source.places['home_top'] = one(requestOf('iam_bad'));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      expect(reasonsFor(kit, 'iam_bad'), ['render_failed']);
      painter.throwInPrepare = null;
      kit.runtime.invalidate();
      await kit.settle();
      expect(find.byType(MessageSurface), findsNothing);
      // A new version of it may be tried
      kit.source.places['home_top'] = one(requestOf('iam_bad', version: 2));
      kit.runtime.invalidate();
      await kit.settle();
      expect(find.byType(MessageSurface), findsOneWidget);
    });

    messageTest('showings are numbered from one counter, places and pop-ups alike', (tester, kit) async {
      kit.source.places['a'] = one(requestOf('iam_a'));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('a'), ClikgatePlace('b')]));
      await kit.settle();
      kit.runtime.overlay.show(OverlayRequest(requestOf('iam_pop', format: 'dialog')));
      await kit.settle();
      kit.source.places['b'] = one(requestOf('iam_b'));
      kit.runtime.overlay.dismiss('close');
      kit.runtime.invalidate();
      await kit.settle();
      final ids = [for (final event in kit.heard.of('shown')) event.split('#')[1]];
      expect(ids, ['1', '2', '3']);
      expect(ids.toSet().length, 3);
    });
  });

  group('taps', () {
    messageTest('a second tap while the first is being carried out does nothing; the next one after it counts',
        (tester, kit) async {
      final opening = Completer<void>();
      kit.performer
        ..closes = false
        ..busy = opening.future;
      kit.source.places['home_top'] = one(requestOf('iam_card'));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      await tester.tap(find.bySemanticsLabel('Got it'));
      await tester.tap(find.bySemanticsLabel('Got it'));
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Got it'));
      expect(kit.performer.done, ['close'], reason: 'two pages are never opened for one press');
      opening.complete();
      await tester.pump();
      kit.performer.busy = null;
      await tester.tap(find.bySemanticsLabel('Got it'));
      await tester.pump();
      expect(kit.performer.done, ['close', 'close']);
      expect(kit.heard.of('tapped'), hasLength(2));
      // An action that never answers doesn't hold the message for ever
      kit.performer.busy = Completer<void>().future;
      await tester.tap(find.bySemanticsLabel('Got it'));
      await tester.pump(const Duration(seconds: 4));
      kit.performer.busy = null;
      await tester.tap(find.bySemanticsLabel('Got it'));
      await tester.pump();
      expect(kit.performer.done, hasLength(4));
      expectNothingEscaped(tester);
    });

    messageTest('a tap on a message whose time has ended does nothing, and the message is told to go', (tester, kit) async {
      kit.source.places['home_top'] = one(requestOf('iam_card'));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      var over = false;
      var told = 0;
      kit.runtime
        ..live = ((ref) => !over)
        ..ended = () => told++;
      await tester.tap(find.bySemanticsLabel('Got it'));
      await tester.pump();
      expect(kit.performer.done, ['close']);
      over = true;
      await tester.tap(find.bySemanticsLabel('Got it'));
      await tester.pump();
      expect(kit.performer.done, ['close'], reason: 'nothing is opened by a message that should be gone');
      expect(kit.heard.of('tapped'), hasLength(1));
      expect(told, 1);
      // Whoever answers that question may fail: the tap then does nothing
      kit.runtime.live = (ref) => throw StateError('broken');
      await tester.tap(find.bySemanticsLabel('Got it'));
      await tester.pump();
      expect(kit.performer.done, ['close']);
      expectNothingEscaped(tester);
    });
  });

  group('the crash note', () {
    messageTest('is taken off when the app leaves the front, so a launch the system ends later is held against nobody',
        (tester, kit) async {
      kit.source.places['home_top'] = one(requestOf('iam_card'));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      // Got ready and on the screen, within the moment the note still stands
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 1));
      }
      String state() => utf8.decode(kit.files.files['/durable/clikgate_messages/state.json'] ?? const []);
      expect(state(), contains('iam_card'));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(state(), isNot(contains('"drawing"')));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await kit.settle();
    });
  });

  group('images that differ by language', () {
    messageTest('a block shows the image its language has for it, checked and stored like any other', (tester, kit) async {
      // Two pictures of the same message, both stored: the block's own and the one another language has for it
      final own = await storedPicture(kit);
      final yoruba = File('test/image/fixtures/picture.jpg').readAsBytesSync();
      final other = <String, Object?>{
        'ias_01JFIXTUREYORUBA000000000': {
          'width': 120,
          'height': 120,
          'variants': {
            '1x': {'sha256': shaOf(yoruba), 'bytes': yoruba.length, 'content_type': 'image/jpeg', 'width': 120, 'height': 120},
          },
        },
      };
      final assets = {...own, ...other};
      final first = File('test/image/fixtures/picture.png').readAsBytesSync();
      kit.transport.answer = (request) => HttpAnswer(200, request.address.path.endsWith(shaOf(yoruba)) ? yoruba : first);
      await kit.runtime.assets!.sync([
        AssetsOf([
          for (final id in assets.keys) AssetNeed.from(assets, id, 3)!,
        ], liveNow: true),
      ]);
      await kit.runtime.assets!.settled;
      RenderRequest card({Map<String, String> images = const {}}) => RenderRequest(
            ref: const MessageRef('iam_pic', 1),
            message: requestOf('x', layout: pictureLayout()).message,
            texts: const {...cardTexts, 't_alt': 'A picture'},
            policy: const ActionPolicy(),
            assets: assets,
            images: images,
          );
      kit.source.places['home_top'] = one(card());
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await settleReal(tester, kit);
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(kit.runtime.memory!.count, 1);
      final before = kit.runtime.memory!.used;
      // Another language, another picture for the same block: drawn again in place, with that file
      kit.source.places['home_top'] = one(card(images: {'pic': other.keys.first}));
      kit.runtime.invalidate();
      await settleReal(tester, kit);
      expect(kit.heard.of('redrawn'), hasLength(1));
      expect(kit.runtime.memory!.count, 1, reason: 'the first picture was given back');
      expect(kit.runtime.memory!.used, isNot(0));
      expect(before, isNot(0));
      // A language's picture that isn't one of the message's own signed assets keeps the message away
      kit.source.places['home_top'] = one(card(images: {'pic': 'ias_01JNOTSIGNED0000000000000'}));
      kit.runtime.invalidate();
      await settleReal(tester, kit);
      expect(find.byType(MessageSurface), findsNothing);
      expect(reasonsFor(kit, 'iam_pic'), ['asset_missing']);
    });
  });

  test('every reason a guarded step can end with is one of the shared codes', () {
    for (final site in GuardSite.values) {
      expect(SkipReason.values, contains(site.reason));
    }
  });
}
