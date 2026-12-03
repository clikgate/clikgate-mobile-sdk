import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/features/features.dart';
import 'package:clikgate_engage/src/gate/gate.dart';
import 'package:clikgate_engage/src/runtime/runtime.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/work.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

/// What the add-on costs an app that has it: at the app's start, and for as long as the organisation has
/// published no message.
void main() {
  const sdkChannel = MethodChannel('com.clikgate/sdk');
  const ownChannel = MethodChannel('com.clikgate/engage_messages');

  testWidgets(
      'with nothing published the add-on asks the Clikgate SDK its switch and which link opened the app, and '
      'looks once for a pairing: no network call, no isolate, no file written, nothing drawn', (tester) async {
    freshStart();
    // Isolates would really be started, so one that is would be counted
    Work.inline = false;
    final isolates = Work.spawned;
    final messenger = tester.binding.defaultBinaryMessenger;
    final asked = <String>[];
    final own = <String>[];
    messenger.setMockMethodCallHandler(sdkChannel, (call) async {
      asked.add(call.method);
      return call.method == 'isFeatureEnabled' ? false : null;
    });
    messenger.setMockMethodCallHandler(ownChannel, (call) async {
      own.add(call.method);
      if (call.method != 'facts') return null;
      return <String, Object?>{
        'platform': 'android',
        'identifier': 'com.example.app',
        'durable': '/durable',
        'cache': '/cache',
        'lowMemory': false,
        'model': 'Test Phone 1',
        'system': '15',
      };
    });
    final files = MemoryFiles();
    var transports = 0;
    // The real way to the Clikgate SDK and to the add-on's native side; only the disk and the network are counted
    final runtime = MessagesRuntime(
      files: files,
      transport: () {
        transports++;
        return FakeTransport();
      },
    );
    MessagesRuntime.instance = runtime;
    addTearDown(() {
      runtime.ambient.stop();
      MessagesRuntime.install = null;
      messenger.setMockMethodCallHandler(sdkChannel, null);
      messenger.setMockMethodCallHandler(ownChannel, null);
      Work.inline = true;
    });

    // The app starts, as an app with the add-on does: configure, the host widget, a place in its first screen
    ClikgateMessages.configure(signingKeys: const ['cgpk_live_example']);
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [ClikgateMessages.observer],
      builder: (context, child) => ClikgateMessagesHost(child: child!),
      home: Scaffold(body: ListView(children: const [ClikgatePlace('home_top'), Text('the app')])),
    ));
    await tester.pump(const Duration(seconds: 11));
    // It is used for a while: it goes to the background and comes back five times
    for (var i = 0; i < 5; i++) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 1));
    }
    // And is left: nothing of the add-on goes on in the background
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 30));

    expect(runtime.gate.isActive, isFalse);
    expect(runtime.gate.offReason, OffReason.notPublished);
    // The switch, answered by the SDK from what it already holds: at the start, two and ten seconds later, and
    // each time the app comes back. And which link opened the app (a read of what the SDK holds, for the
    // dashboard's pairing link): a few times after the app came to the front, here three times in the first
    // eleven seconds and once in each second it was back. Nothing else is asked of it: without its request
    // context no call can be made
    // And once, for the one small check a launch makes while nothing is published, its request context (here the
    // SDK gives none, so no call is made)
    expect(asked.toSet(), {'isFeatureEnabled', 'attributionMetadata', 'getRequestContext'});
    expect(asked.where((method) => method == 'getRequestContext'), hasLength(1));
    expect(asked.where((method) => method == 'isFeatureEnabled'), hasLength(8));
    expect(asked.where((method) => method == 'attributionMetadata'), hasLength(8));
    // The app's own name and folders, once, to look for a pairing as a preview phone
    expect(own, ['facts']);
    expect(files.reads, 1);
    expect(files.writes, 0);
    expect(files.files, isEmpty);
    expect(transports, 0, reason: 'nothing that could make a network call was even made');
    expect(runtime.transport, isNull);
    expect(runtime.http, isNull);
    expect(runtime.store, isNull);
    expect(runtime.assets, isNull);
    expect(runtime.memory, isNull);
    expect(Work.spawned, isolates, reason: 'no isolate was started');
    expect(Safety.live, isEmpty);
    expect(find.byType(MessageSurface), findsNothing);
    expect(tester.getSize(find.byType(ClikgatePlace, skipOffstage: false)).height, 0);
    expect(find.text('the app'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the app\'s start gives the add-on far less than the 20 ms a start may take', (tester) async {
    // The time code takes on the screen's isolate, by the real clock (the test's own time stands still while
    // code runs). The quickest of twenty starts counts: the machine the tests run on compiles as it goes and
    // may stall by itself, and what the add-on's own code takes is there every time.
    // With every part of the add-on in place, as `ClikgateMessages.configure` puts them
    MessagesRuntime.install = Features.install;
    addTearDown(() => MessagesRuntime.install = null);
    Future<int> start({required bool published}) async {
      freshStart();
      final core = TestCore()..on = published;
      final runtime = MessagesRuntime(core: core, host: FakeHost(), files: MemoryFiles(), transport: FakeTransport.new);
      final watch = Stopwatch()..start();
      final features = Features.of(runtime);
      runtime.attach(const ['cgpk_live_example'], later: false);
      await tester.pump();
      await tester.pump();
      watch.stop();
      expect(runtime.gate.isActive, published);
      expect(features.started, published);
      // Put to sleep, so nothing of this start goes on under the next one
      runtime.gate.tripped();
      features.pairing.appAway();
      runtime.ambient.stop();
      return watch.elapsedMicroseconds;
    }

    for (final published in [false, true]) {
      var best = 1 << 40;
      for (var i = 0; i < 20; i++) {
        final micros = await start(published: published);
        if (micros < best) best = micros;
      }
      // ignore: avoid_print
      print('startup: ${published ? 'messages published' : 'nothing published'}: ${(best / 1000).toStringAsFixed(2)} ms '
          'on this machine, in a test build');
      expect(best, lessThan(20 * 1000));
    }
    expect(MainBudget.worstMicros, lessThan(MainBudget.hardMicros));
    // What the starts left waiting (a report that is sent a little later) runs out
    await tester.pump(const Duration(seconds: 40));
  });
}
