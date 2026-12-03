import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../features/hub_kit.dart';

/// Asleep (the Clikgate SDK's cached configuration doesn't say a message is published yet), the add-on asks
/// Clikgate once a launch, in front, whether the organisation has messages: a yes wakes it at once.
void main() {
  const page = [ClikgatePlace('home_top'), Text('the app')];

  int versions(HubKit kit) => kit.server.calls('version').length;

  Future<void> leave(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  }

  Future<void> comeBack(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  /// A cold start with nothing published as far as the Clikgate SDK knows; [active]: what Clikgate answers.
  Future<HubKit> asleep(WidgetTester tester, {bool? active, List<String>? keys, bool disabled = false}) async {
    final kit = HubKit.make(tester);
    if (active != null) {
      kit.server.routes['version'] = (_) => Server.json({'version': 'v1', 'min_interval_seconds': null, 'active': active});
    }
    kit.server.publish(messageDoc(1, translations: {'en': {...cardTexts, 't_title': 'Title 1'}}));
    await kit.launch(published: false, configure: false);
    if (disabled) kit.runtime.gate.setEnabled(false);
    kit.runtime.attach(keys ?? [kit.server.live.text(), kit.server.backup.text()], later: false);
    await tester.pumpWidget(kit.app(page));
    await kit.settle(const Duration(seconds: 5));
    return kit;
  }

  testWidgets('one call on a cold start while asleep, and nothing more when the answer is no', (tester) async {
    final kit = await asleep(tester, active: false);
    expect(versions(kit), 1);
    expect(kit.runtime.gate.isActive, isFalse);
    // Not again on a return to the front, nor later in the launch
    await leave(tester);
    await kit.settle(const Duration(minutes: 5));
    await comeBack(tester);
    await kit.settle(const Duration(minutes: 30));
    expect(versions(kit), 1);
    expect(kit.server.transport.sent, hasLength(1), reason: 'no other call either');
    expect(kit.runtime.gate.isActive, isFalse);
    await kit.end();
  });

  testWidgets('a yes wakes the add-on at once: the manifest is fetched and the message shows', (tester) async {
    final kit = await asleep(tester, active: true);
    expect(kit.runtime.gate.isActive, isTrue);
    expect(kit.server.calls('manifest'), isNotEmpty);
    await kit.settle(const Duration(seconds: 2));
    expect(find.byType(MessageSurface), findsOneWidget);
    // Still awake when the Clikgate SDK, asked again, hasn't heard yet
    await leave(tester);
    await comeBack(tester);
    await kit.settle(const Duration(seconds: 5));
    expect(kit.runtime.gate.isActive, isTrue);
    await kit.end();
  });

  testWidgets('a failure stays asleep, with no retry in this launch', (tester) async {
    final kit = HubKit.make(tester);
    kit.server.online = false;
    await kit.launch(published: false);
    await tester.pumpWidget(kit.app(page));
    await kit.settle(const Duration(minutes: 10));
    kit.server.online = true;
    await leave(tester);
    await comeBack(tester);
    await kit.settle(const Duration(minutes: 10));
    expect(kit.server.transport.sent, hasLength(1));
    expect(kit.runtime.gate.isActive, isFalse);
    await kit.end();
  });

  testWidgets('no call while messages are switched off in the app\'s code', (tester) async {
    final kit = await asleep(tester, active: true, disabled: true);
    await kit.settle(const Duration(minutes: 5));
    expect(kit.server.transport.sent, isEmpty);
    expect(kit.runtime.gate.isActive, isFalse);
    await kit.end();
  });

  testWidgets('no call without a signing key that fits the build\'s mode', (tester) async {
    // A store build (a live SDK key) given only the test key
    final kit = await asleep(tester, active: true, keys: [TestKey.vector('ed25519 test key 1').text()]);
    await kit.settle(const Duration(minutes: 5));
    expect(kit.server.transport.sent, isEmpty);
    expect(kit.runtime.gate.isActive, isFalse);
    await kit.end();
  });

  testWidgets('no call before the app is in front: the check waits for the first look in front', (tester) async {
    final kit = HubKit.make(tester);
    kit.server.routes['version'] = (_) => Server.json({'version': 'v1', 'active': false});
    await leave(tester);
    await kit.launch(published: false);
    await kit.settle(const Duration(minutes: 5));
    expect(kit.server.transport.sent, isEmpty);
    await comeBack(tester);
    await tester.pumpWidget(kit.app(page));
    await kit.settle(const Duration(seconds: 5));
    expect(versions(kit), 1);
    await kit.end();
  });
}
