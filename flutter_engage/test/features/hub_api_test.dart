import 'dart:async';
import 'dart:io';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/features/features.dart';
import 'package:clikgate_engage/src/gate/gate.dart';
import 'package:clikgate_engage/src/runtime/runtime.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/log.dart';
import 'package:clikgate_engage/src/view/guarded.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hub_kit.dart';

/// The public API, `ClikgateMessages`, in every state the add-on can be in.
void main() {
  const page = [ClikgatePlace('home_top'), Text('the app')];

  String? upNow(HubKit kit) => kit.runtime.overlay.up?.session.ref.messageId;

  /// A launch of an app given the test signing key too, with an SDK key of [mode].
  Future<void> launchAs(HubKit kit, WidgetTester tester, String mode, {bool published = true}) async {
    kit.core.sdkKey = 'cg_sdk_${mode}_abc';
    kit.server.manifest['mode'] = mode;
    kit.log = freshStart();
    ErrorNet.remove();
    MsgClock.micros = () => tester.binding.clock.now().microsecondsSinceEpoch;
    MsgClock.wallMs = () => tester.binding.clock.now().millisecondsSinceEpoch;
    kit.core.on = published;
    kit.runtime = MessagesRuntime(core: kit.core, host: kit.host, files: kit.files, transport: () => kit.server.transport);
    MessagesRuntime.instance = kit.runtime;
    MessagesRuntime.install = Features.install;
    Features.of(kit.runtime);
    kit.runtime.attach([kit.server.live.text(), kit.server.backup.text(), kit.server.test.text()], later: false);
    await tester.pump();
  }

  /// Every call of the public API but `configure`, `setEnabled` and a pairing code, with what an app passes.
  Future<void> everyCall() async {
    ClikgateMessages.setTheme(const ClikgateMessageTheme());
    ClikgateMessages.setTheme(null);
    ClikgateMessages.setLanguage(const Locale('fr'));
    ClikgateMessages.setLanguage(const Locale('en', 'US'));
    ClikgateMessages.setTranslations((key) => 'own $key');
    ClikgateMessages.setTranslations(null);
    ClikgateMessages.setScreen('wallet');
    ClikgateMessages.setScreen(null);
    ClikgateMessages.registerAction('open_kyc', (_) {});
    ClikgateMessages.registerPaths(const ['/wallet', '/offers/*']);
    ClikgateMessages.onOpenPath((path, data) => true);
    ClikgateMessages.onOpenPath(null);
    expect(ClikgateMessages.observer, isNotNull);
    ClikgateMessages.isDebugLogEnabled = true;
    expect(ClikgateMessages.isDebugLogEnabled, isTrue);
    ClikgateMessages.isDebugLogEnabled = false;
    ClikgateMessages.isEnabled;
    ClikgateMessages.clearCache();
    await ClikgateMessages.checkSetup();
    expect(await ClikgateMessages.pair('not a code!'), isFalse);
    await ClikgateMessages.unpair();
  }

  /// The calls made, by the last part of their path.
  List<String> callsMade(HubKit kit) => [
        for (final sent in kit.server.transport.sent) sent.address.path.substring(sent.address.path.lastIndexOf('/') + 1),
      ];

  group('every call', () {
    testWidgets('before configure: nothing throws, nothing is drawn, nothing is sent', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      kit.server.publish(messageDoc(2, format: 'dialog'));
      await kit.launch(configure: false);
      await tester.pumpWidget(kit.app(page));
      await everyCall();
      await kit.settle(const Duration(seconds: 15));
      expect(find.byType(MessageSurface), findsNothing);
      expect(upNow(kit), isNull);
      expect(kit.server.besidesWakeCheck, isEmpty);
      expect(kit.runtime.gate.isActive, isFalse);
      expectNothingEscaped(tester);
      await kit.end();
    });

    testWidgets('before the add-on wakes (nothing published): nothing throws, nothing is drawn, nothing is sent',
        (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await kit.launch(published: false);
      await tester.pumpWidget(kit.app(page));
      await everyCall();
      ClikgateMessages.setEnabled(true);
      await kit.settle(const Duration(seconds: 15));
      expect(find.byType(MessageSurface), findsNothing);
      expect(kit.server.besidesWakeCheck, isEmpty);
      expect(kit.runtime.gate.isActive, isFalse);
      expectNothingEscaped(tester);
      await kit.end();
    });

    testWidgets('while it sleeps because messages aren\'t available: nothing throws, nothing is drawn, no manifest call',
        (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      kit.server.manifest
        ..['active'] = false
        ..['reason'] = 'unavailable';
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(kit.runtime.gate.isActive, isFalse);
      final before = kit.server.transport.sent.length;
      await everyCall();
      await kit.settle(const Duration(seconds: 15));
      expect(find.byType(MessageSurface), findsNothing);
      expect(callsMade(kit).skip(before), isEmpty);
      expectNothingEscaped(tester);
      await kit.end();
    });

    testWidgets('after setEnabled(false): nothing throws, nothing is drawn, nothing is sent', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsOneWidget);
      ClikgateMessages.setEnabled(false);
      await kit.settle(const Duration(seconds: 6));
      final before = kit.server.transport.sent.length;
      await everyCall();
      await kit.settle(const Duration(seconds: 15));
      expect(find.byType(MessageSurface), findsNothing);
      expect(callsMade(kit).skip(before), isEmpty);
      expectNothingEscaped(tester);
      await kit.end();
    });
  });

  group('setEnabled(false)', () {
    testWidgets('takes everything down at once and is remembered at the next launch', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      kit.server.publish(messageDoc(2, format: 'dialog'));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsNWidgets(2));
      expect(upNow(kit), messageId(2));
      ClikgateMessages.setEnabled(false);
      await tester.pump();
      expect(find.byType(MessageSurface), findsNothing);
      expect(upNow(kit), isNull);
      expect(ClikgateMessages.isEnabled, isFalse);
      await kit.end();

      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 15));
      expect(ClikgateMessages.isEnabled, isFalse);
      expect(kit.runtime.gate.isActive, isFalse);
      expect(kit.runtime.gate.offReason, OffReason.disabledInCode);
      expect(find.byType(MessageSurface), findsNothing);
      expect(kit.server.calls('manifest'), hasLength(1), reason: 'only the first launch asked');
      // Switched on again: back
      ClikgateMessages.setEnabled(true);
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsWidgets);
      await kit.end();
    });
  });

  group('checkSetup()', () {
    Future<List<String>> steps() async => [for (final step in await ClikgateMessages.checkSetup()) step.name];

    testWidgets('in a store build says nothing, asleep or awake', (tester) async {
      final kit = HubKit.make(tester);
      await kit.launch(published: false);
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      expect(await steps(), isEmpty);
      await kit.end();
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      expect(kit.runtime.gate.isActive, isTrue);
      expect(await steps(), isEmpty);
      await kit.end();
    });

    testWidgets('in a test build, asleep, says what it can; awake, the whole list', (tester) async {
      final kit = HubKit.make(tester);
      await launchAs(kit, tester, 'test', published: false);
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      final asleep = await ClikgateMessages.checkSetup();
      expect({for (final step in asleep) step.name: step.passed}, containsPair('activated', false));
      expect(asleep.map((step) => step.name), containsAll(<String>['sdk_version', 'overlay_host', 'navigator_observer']));
      await kit.end();

      await launchAs(kit, tester, 'test');
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      expect(kit.runtime.gate.isActive, isTrue);
      final awake = {for (final step in await ClikgateMessages.checkSetup()) step.name: step.passed};
      expect(awake, containsPair('overlay_host', true));
      expect(awake, containsPair('navigator_observer', true));
      expect(awake, containsPair('signing_keys', true));
      expect(awake.keys, containsAll(<String>['places', 'screens', 'custom_actions', 'languages']));
      await kit.end();
    });
  });

  group('clearCache()', () {
    testWidgets('removes the stored manifest and images and asks again', (tester) async {
      final kit = HubKit.make(tester);
      final bytes = File('test/image/fixtures/picture.png').readAsBytesSync();
      final sha = shaOf(bytes);
      kit.server.files[sha] = bytes;
      kit.server.publish(messageDoc(1, layout: cardLayout(children: [
        {'id': 'pic', 'type': 'image', 'asset_id': 'ias_01JFIXTURESQUARE0000000000', 'alt': 't_title', 'style': {'width': 120, 'height': 120}},
        {'id': 'title', 'type': 'heading', 'text': 't_title'},
      ]), more: {
        'assets': {
          'ias_01JFIXTURESQUARE0000000000': {
            'width': 120,
            'height': 120,
            'variants': {
              '1x': {'sha256': sha, 'bytes': bytes.length, 'content_type': 'image/png', 'width': 120, 'height': 120},
            },
          },
        },
      }));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 3));
      bool imageStored() => kit.files.files.entries.any((file) => file.key.startsWith('/cache/') && file.value.length == bytes.length);
      bool manifestStored() => kit.files.files.keys.any((path) => path.contains('/manifest.json'));
      expect(imageStored(), isTrue);
      expect(manifestStored(), isTrue);
      final asked = kit.server.calls('manifest').length;
      final fetched = kit.server.calls(sha).length;
      // Offline, so that nothing comes back while the test looks
      kit.server.online = false;
      ClikgateMessages.clearCache();
      await kit.settle(const Duration(seconds: 1));
      expect(imageStored(), isFalse);
      expect(manifestStored(), isFalse);
      expect(kit.server.calls('manifest').length, asked + 1, reason: 'asked again');
      kit.server.online = true;
      await kit.refresh();
      await kit.settle(const Duration(seconds: 3));
      expect(manifestStored(), isTrue);
      expect(kit.server.calls(sha).length, greaterThan(fetched), reason: 'the image is fetched again');
      await kit.end();
    });
  });

  group('clearCache() and suspected crashes', () {
    for (final (mode, forgiven) in [('test', true), ('live', false)]) {
      testWidgets('with a $mode key ${forgiven ? 'forgets them' : 'keeps them'}', (tester) async {
        final kit = HubKit.make(tester);
        await launchAs(kit, tester, mode);
        await tester.pumpWidget(kit.app(page));
        await kit.settle();
        expect(kit.runtime.gate.current?.mode, mode);
        const suspect = MessageRef('iam_01JE0000000000000000000009', 1);
        final sentinel = kit.runtime.gate.sentinel!;
        await sentinel.arm(suspect);
        sentinel.recover();
        expect(sentinel.isBlocked(suspect), isTrue);
        ClikgateMessages.clearCache();
        await kit.settle(const Duration(seconds: 1));
        expect(sentinel.isBlocked(suspect), !forgiven);
        await kit.end();
      });
    }
  });

  group('isDebugLogEnabled', () {
    testWidgets('is kept as the app sets it, and logs only in a test build', (tester) async {
      final kit = HubKit.make(tester);
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      expect(ClikgateMessages.isDebugLogEnabled, isFalse);
      ClikgateMessages.isDebugLogEnabled = true;
      expect(ClikgateMessages.isDebugLogEnabled, isTrue);
      expect(MsgLog.debugOn, isFalse, reason: 'a store build');
      await kit.end();
      await launchAs(kit, tester, 'test');
      await tester.pumpWidget(kit.app(page));
      ClikgateMessages.isDebugLogEnabled = true;
      await kit.settle();
      expect(MsgLog.debugOn, isTrue);
      ClikgateMessages.isDebugLogEnabled = false;
      expect(MsgLog.debugOn, isFalse);
      await kit.end();
    });
  });

  group('an error in the app\'s own handler reaches the app\'s zone and never takes the add-on down', () {
    Map<String, Object?> buttonLayout(Map<String, Object?> action) => cardLayout(children: [
          {'id': 'title', 'type': 'heading', 'text': 't_title', 'translation_key': 'home.title'},
          {'id': 'go', 'type': 'button', 'text': 't_go', 'action': action},
        ]);

    Future<void> stillWorks(WidgetTester tester, HubKit kit) async {
      expect(kit.runtime.gate.isActive, isTrue);
      expect(Safety.tripped, isFalse);
      expect(find.byType(MessageSurface), findsOneWidget);
      expectNothingEscaped(tester);
    }

    testWidgets('a custom action\'s', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, layout: buttonLayout({'type': 'custom', 'key': 'open_kyc', 'values': <String, Object?>{}})));
      await kit.launch();
      final caught = <Object>[];
      runZonedGuarded(() => ClikgateMessages.registerAction('open_kyc', (_) => throw StateError('the app')), (error, _) => caught.add(error));
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      await tester.tap(find.bySemanticsLabel('Got it'));
      await kit.settle();
      expect(caught.map((error) => '$error'), ['Bad state: the app']);
      await stillWorks(tester, kit);
      await kit.end();
    });

    testWidgets('onOpenPath\'s', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, layout: buttonLayout({'type': 'deep_link', 'path': '/wallet'})));
      await kit.launch();
      final caught = <Object>[];
      runZonedGuarded(() => ClikgateMessages.onOpenPath((path, data) => throw StateError('the app')), (error, _) => caught.add(error));
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      await tester.tap(find.bySemanticsLabel('Got it'));
      await kit.settle();
      expect(caught.map((error) => '$error'), ['Bad state: the app']);
      await stillWorks(tester, kit);
      await kit.end();
    });

    testWidgets('setTranslations\'', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, layout: buttonLayout({'type': 'close'})));
      await kit.launch();
      final caught = <Object>[];
      runZonedGuarded(() => ClikgateMessages.setTranslations((key) => throw StateError('the app')), (error, _) => caught.add(error));
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      // The message's own words stand in
      expect(spoken(tester), contains('Welcome'));
      expect(caught.map((error) => '$error'), contains('Bad state: the app'));
      await stillWorks(tester, kit);
      await kit.end();
    });
  });
}
