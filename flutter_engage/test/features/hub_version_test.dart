import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/assets/http.dart';
import 'package:clikgate_engage/src/place/place.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hub_kit.dart';

/// Updates without an app restart: the version check, when it runs and what it costs, what follows a change, the
/// preview phones' live channel, and what a change does to what is on screen.
void main() {
  const page = [ClikgatePlace('home_top'), Text('the app')];
  const second = Duration(seconds: 1);

  Map<String, Object?> titled(int n, {int version = 1, String format = 'inline_card', String? title, Object? preview = false}) =>
      messageDoc(n,
          version: version,
          format: format,
          preview: preview,
          translations: {'en': {...cardTexts, 't_title': title ?? 'Title $n'}});

  List<String> titles(WidgetTester tester) => [
        for (final label in spoken(tester))
          if (label.startsWith('Title ')) label,
      ];

  String? upNow(HubKit kit) => kit.runtime.overlay.up?.session.ref.messageId;

  /// The app launched with [page] on screen, after [publish] put what the server has.
  Future<HubKit> launched(WidgetTester tester, [void Function(HubKit kit)? publish]) async {
    final kit = HubKit.make(tester);
    publish?.call(kit);
    await kit.launch();
    await tester.pumpWidget(kit.app(page));
    await kit.settle();
    return kit;
  }

  int versions(HubKit kit) => kit.server.calls('version').length;
  int manifests(HubKit kit) => kit.server.calls('manifest').length;

  /// A call to Clikgate that succeeds, other than a version check.
  Future<void> otherCall(HubKit kit) async =>
      expect((await kit.runtime.http!.call('POST', '${MessageHttp.prefix}report', body: [123, 125]))?.status, 200);

  /// The gaps between the calls of [name], in seconds.
  List<int> gaps(HubKit kit, String name) {
    final at = kit.server.at[name] ?? const [];
    return [for (var i = 1; i < at.length; i++) ((at[i] - at[i - 1]) / 1000).round()];
  }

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

  /// Message [n] as the only one the server has, as a new version.
  void replace(HubKit kit, Map<String, Object?> doc) {
    (kit.server.manifest['messages'] as List<Object?>).clear();
    kit.server.publish(doc);
  }

  group('the version check', () {
    testWidgets('runs once when the app opens, after the manifest, then every 180 seconds in front', (tester) async {
      final kit = await launched(tester);
      expect(manifests(kit), 1);
      expect(versions(kit), 1);
      final order = [for (final sent in kit.server.transport.sent) sent.address.pathSegments.last];
      expect(order.indexOf('manifest'), lessThan(order.indexOf('version')));
      expect(kit.server.calls('version').single.headers['X-Clikgate-Check-Interval'], '180');
      // The next one comes 180 seconds after the last call to Clikgate that succeeded (the setup report goes a
      // few seconds after the opening), then every 180 seconds
      await kit.settle(const Duration(seconds: 20));
      final last = kit.server.at.values.expand((at) => at).reduce((a, b) => a > b ? a : b);
      final next = last + 180000;
      await tester.pump(Duration(milliseconds: next - MsgClock.raw() ~/ 1000 - 1000));
      expect(versions(kit), 1);
      await kit.settle(const Duration(seconds: 2));
      expect(versions(kit), 2);
      expect(kit.server.at['version']![1], next);
      await kit.settle(const Duration(minutes: 30));
      expect(gaps(kit, 'version').skip(1).toSet(), {180});
      // Nothing changed: the manifest isn't asked for again
      expect(manifests(kit), 1);
      await kit.end();
    });

    testWidgets('a change is fetched after a random wait of at most 30 seconds, every time', (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1)));
      final waits = <int>[];
      for (var round = 0; round < 12; round++) {
        kit.server.revise();
        final before = versions(kit);
        while (versions(kit) == before) {
          await tester.pump(second);
        }
        await kit.settle(const Duration(seconds: 31));
        expect(manifests(kit), round + 2);
        waits.add(kit.server.at['manifest']!.last - kit.server.at['version']!.last);
      }
      expect(waits.every((wait) => wait >= 0 && wait <= 30000), isTrue, reason: '$waits');
      expect(waits.toSet().length, greaterThan(1), reason: 'the waits are random');
      await kit.end();
    });

    testWidgets('a publish reaches a place on screen within 4 minutes, where it is', (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1)));
      expect(titles(tester), ['Title 1']);
      final place = tester.state(find.byType(MessagePlace));
      replace(kit, titled(1, version: 2, title: 'Title 1, edited'));
      await kit.settle(const Duration(minutes: 4));
      expect(titles(tester), ['Title 1, edited']);
      expect(tester.state(find.byType(MessagePlace)), same(place), reason: 'the person stayed where they are');
      await kit.end();
    });

    testWidgets('is skipped while another call to Clikgate succeeded within the interval', (tester) async {
      final kit = await launched(tester);
      await tester.pump(const Duration(seconds: 100));
      await otherCall(kit);
      await kit.settle(const Duration(seconds: 90));
      expect(versions(kit), 1, reason: 'skipped at 180 seconds');
      await kit.settle(const Duration(seconds: 91));
      expect(versions(kit), 2, reason: 'at 180 seconds after the other call');
      await kit.end();
    });

    testWidgets('is never skipped twice in a row: steady traffic still gets a check every second interval at least',
        (tester) async {
      final kit = await launched(tester);
      for (var i = 0; i < 40; i++) {
        await kit.settle(const Duration(seconds: 60));
        await otherCall(kit);
      }
      final seen = gaps(kit, 'version');
      expect(seen.length, greaterThanOrEqualTo(5));
      expect(seen.every((gap) => gap >= 180 && gap <= 360), isTrue, reason: '$seen');
      await kit.end();
    });

    testWidgets('never in the background, and once at once on return after the interval', (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1)));
      kit.server.revise();
      await leave(tester);
      final before = [versions(kit), manifests(kit), kit.server.calls('wait').length];
      await kit.settle(const Duration(hours: 2));
      expect([versions(kit), manifests(kit), kit.server.calls('wait').length], before, reason: 'no check while away');
      await comeBack(tester);
      await kit.settle();
      expect(versions(kit), 2);
      await kit.settle(const Duration(seconds: 31));
      expect(manifests(kit), 2, reason: 'the change that came while away');
      await kit.end();
    });

    testWidgets('not again on return within the interval, and a waiting fetch is dropped while away', (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1)));
      await tester.pump(const Duration(seconds: 60));
      await leave(tester);
      await kit.settle(const Duration(minutes: 1));
      await comeBack(tester);
      await kit.settle();
      expect(versions(kit), 1);
      // A change seen, then the app leaves before its random wait is over: nothing is fetched while away, and
      // the change is fetched once the app is back
      kit.server.revise();
      while (versions(kit) == 1) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final fetched = manifests(kit);
      await leave(tester);
      await kit.settle(const Duration(minutes: 10));
      expect(manifests(kit), fetched);
      await comeBack(tester);
      await kit.settle(const Duration(seconds: 31));
      expect(manifests(kit), 2);
      await kit.end();
    });

    testWidgets('at most 60 in any hour, whatever asks: a fault that loops hits the cap, not the network',
        (tester) async {
      final kit = await launched(tester);
      // A fault that starts the check again and again
      for (var i = 0; i < 500; i++) {
        kit.features.versions.start();
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(versions(kit), 60);
      // And one that calls the address itself
      for (var i = 0; i < 100; i++) {
        expect(await kit.runtime.http!.call('GET', '${MessageHttp.prefix}version'), isNull);
      }
      expect(versions(kit), 60);
      await tester.pump(const Duration(hours: 1));
      await kit.settle();
      expect(versions(kit), greaterThan(60), reason: 'an hour on, calls go again');
      await kit.end();
    });

    testWidgets('a failure waits 60, 120, 240, 480, then 900 seconds, shows nothing, and the messages stay',
        (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1)));
      kit.server.online = false;
      await kit.settle(const Duration(seconds: 180));
      await kit.settle(const Duration(minutes: 60));
      expect(gaps(kit, 'version').skip(1).take(7), [60, 120, 240, 480, 900, 900, 900]);
      expect(titles(tester), ['Title 1'], reason: 'the stored messages keep working');
      expect(find.byType(ErrorWidget), findsNothing);
      expect(tester.takeException(), isNull);
      kit.server.online = true;
      await kit.settle(const Duration(minutes: 15));
      final after = gaps(kit, 'version');
      expect(after.last, 180, reason: 'back to normal after a success');
      await kit.end();
    });

    testWidgets('runs at once when Clikgate can be reached again', (tester) async {
      final kit = await launched(tester);
      kit.server.online = false;
      await kit.settle(const Duration(seconds: 200));
      expect(versions(kit), 2);
      await kit.settle(const Duration(seconds: 20));
      kit.server.online = true;
      await otherCall(kit);
      await kit.settle();
      expect(versions(kit), 3, reason: 'the network is back');
      expect(kit.server.at['version']!.last, kit.server.at['report']!.last, reason: 'at once');
      await kit.end();
    });

    testWidgets('the remote switch lengthens the interval, and never shortens it', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.minInterval = 600;
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(minutes: 31));
      expect(gaps(kit, 'version').skip(1).toSet(), {600});
      kit.server.minInterval = 30;
      await kit.settle(const Duration(minutes: 10));
      await kit.settle(const Duration(minutes: 10));
      expect(gaps(kit, 'version').last, 180);
      await kit.end();
    });

    testWidgets('Clikgate\'s time from the answer is what dates count from, not the phone\'s date', (tester) async {
      final kit = await launched(tester);
      // Dates as an app has them (the phone's own, until Clikgate says), on a clock that runs on
      MsgClock.reset();
      MsgClock.micros = () => tester.binding.clock.now().microsecondsSinceEpoch;
      MsgClock.raw = MsgClock.micros;
      final server = DateTime.utc(2031, 1, 1).millisecondsSinceEpoch;
      expect((MsgClock.wallMs() - server).abs(), greaterThan(86400000));
      kit.server.serverTime = '2031-01-01T00:00:00Z';
      final before = versions(kit);
      while (versions(kit) == before) {
        await tester.pump(second);
      }
      await tester.pump();
      final then = MsgClock.wallMs();
      expect(then - server, inInclusiveRange(0, 1000));
      await tester.pump(const Duration(seconds: 10));
      expect(MsgClock.wallMs() - then, 10000);
      await kit.end();
    });
    testWidgets('while the phone saves data, every 600 seconds, or the app\'s interval when that is longer',
        (tester) async {
      final kit = HubKit.make(tester);
      await kit.launch();
      // Flutter can't tell Data Saver, Low Data Mode or 2G without another plugin: the rule is tested through
      // the input the scheduler reads
      kit.features.versions.saving = () => true;
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(minutes: 41));
      expect(gaps(kit, 'version').skip(1).toSet(), {600});
      kit.features.versions.configure(const Duration(seconds: 900));
      await kit.settle(const Duration(minutes: 10));
      final before = kit.server.at['version']!.length;
      await kit.settle(const Duration(minutes: 45));
      expect(gaps(kit, 'version').skip(before).toSet(), {900});
      kit.features.versions.saving = () => false;
      kit.features.versions.configure(const Duration(seconds: 180));
      await kit.settle(const Duration(minutes: 30));
      expect(gaps(kit, 'version').last, 180, reason: 'back to the app\'s interval');
      await kit.end();
    });

    for (final site in [GuardSite.timer, GuardSite.background]) {
      testWidgets('a fault thrown in the scheduler (${site.name}) is caught, and the next check comes on time',
          (tester) async {
        final kit = await launched(tester);
        var faultAt = 0;
        // Thrown in the version check's own timer or its work, nowhere else
        Faults.hook = (at) {
          if (at == site && faultAt == 0 && StackTrace.current.toString().contains('features/version.dart')) {
            faultAt = MsgClock.raw() ~/ 1000;
            throw StateError('fault in the scheduler');
          }
        };
        await kit.settle(const Duration(seconds: 200));
        Faults.hook = null;
        expect(faultAt, isNot(0));
        expect(versions(kit), 1, reason: 'the tick that failed made no call');
        expect(tester.takeException(), isNull, reason: 'the app never sees it');
        expect(find.text('the app'), findsOneWidget);
        await kit.settle(const Duration(minutes: 4));
        expect(kit.server.at['version']![1] - faultAt, 180000, reason: 'the next check, on time');
        await kit.settle(const Duration(minutes: 3));
        expect(gaps(kit, 'version').skip(1), [180], reason: 'and the one after it');
        await kit.end();
      });
    }
  });

  group('checkInterval', () {
    Future<HubKit> configured(WidgetTester tester, Duration interval) async {
      final kit = HubKit.make(tester);
      await kit.launch(configure: false);
      ClikgateMessages.configure(signingKeys: [kit.server.live.text()], checkInterval: interval);
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 11));
      return kit;
    }

    testWidgets('sets the interval and is reported', (tester) async {
      final kit = await configured(tester, const Duration(seconds: 120));
      await kit.settle(const Duration(minutes: 10));
      expect(gaps(kit, 'version').skip(1).toSet(), {120});
      expect(kit.server.calls('version').first.headers['X-Clikgate-Check-Interval'], '120');
      expect(kit.log.where((line) => line.contains('checkInterval')), isEmpty);
      await kit.end();
    });

    for (final (asked, used) in [(30, 60), (7200, 900)]) {
      testWidgets('of $asked seconds is clamped to $used, with one debug line', (tester) async {
        final kit = await configured(tester, Duration(seconds: asked));
        await kit.settle(const Duration(minutes: 31));
        expect(gaps(kit, 'version').skip(1).toSet(), {used});
        expect(kit.server.calls('version').first.headers['X-Clikgate-Check-Interval'], '$used');
        expect(kit.log.where((line) => line.contains('checkInterval')),
            ['checkInterval of $asked s is outside 60 to 900 s: $used s is used']);
        await kit.end();
      });
    }
  });

  group('a preview phone', () {
    Future<HubKit> paired(WidgetTester tester) async {
      final kit = await launched(tester);
      expect(await kit.pairAnswering('K7P2QX'), isTrue);
      await kit.settle();
      expect(kit.runtime.gate.isPaired, isTrue);
      return kit;
    }

    testWidgets('an ordinary phone never waits on the preview channel', (tester) async {
      final kit = await launched(tester);
      await kit.settle(const Duration(minutes: 30));
      expect(kit.server.calls('wait'), isEmpty);
      await kit.end();
    });

    testWidgets('waits in a loop while a session is open; a pending preview comes at once, with no random wait',
        (tester) async {
      var pending = false;
      var pendingAt = 0;
      final kit = HubKit.make(tester);
      kit.server.routes['wait'] = (request) {
        final answer = Server.json({'session_open': true, 'pending': pending});
        if (pending) pendingAt = MsgClock.raw() ~/ 1000;
        pending = false;
        return answer;
      };
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      expect(await kit.pairAnswering('K7P2QX'), isTrue);
      await kit.settle(const Duration(seconds: 10));
      expect(kit.server.calls('wait').length, greaterThanOrEqualTo(8));
      expect(Server.bodyOf(kit.server.calls('wait').last), {'preview_id': kit.runtime.gate.previewId});
      kit.server.publish(messageDoc(1,
          format: 'dialog',
          preview: {'device': kit.runtime.gate.previewId},
          notAfter: MsgClock.wallMs() ~/ 1000 + 3600));
      kit.server.manifest['show_now'] = {'message_id': messageId(1), 'mode': 'preview'};
      kit.server.revise();
      final before = manifests(kit);
      pending = true;
      await kit.settle(const Duration(seconds: 2));
      expect(manifests(kit), before + 1);
      expect(kit.server.at['manifest']!.last - pendingAt, lessThan(100), reason: 'at once');
      expect(upNow(kit), messageId(1));
      await kit.end();
    });

    testWidgets('without a session, waits once per retry_after_seconds', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.routes['wait'] = (_) => Server.json({'session_open': false, 'retry_after_seconds': 180});
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      expect(await kit.pairAnswering('K7P2QX'), isTrue);
      await kit.settle(const Duration(minutes: 20));
      expect(gaps(kit, 'wait').toSet(), {180});
      await kit.end();
    });

    testWidgets('the channel is capped at 240 an hour, apart from the version checks', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.routes['wait'] = (_) => Server.json({'session_open': true, 'pending': false});
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      expect(await kit.pairAnswering('K7P2QX'), isTrue);
      await kit.settle(const Duration(minutes: 50));
      expect(kit.server.calls('wait'), hasLength(240));
      expect(versions(kit), greaterThan(10));
      await kit.end();
    });

    testWidgets('a preview for a place shows there while it is listed, without being asked to show now', (tester) async {
      final kit = await paired(tester);
      kit.server.publish(
          messageDoc(1,
              preview: {'device': kit.runtime.gate.previewId},
              notAfter: MsgClock.wallMs() ~/ 1000 + 3600,
              translations: {'en': {...cardTexts, 't_title': 'Title 1'}}),
          delivery: {'preview': true});
      await kit.refresh();
      await kit.settle(const Duration(seconds: 1));
      expect(titles(tester), ['Title 1']);
      (kit.server.manifest['messages'] as List<Object?>).clear();
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 1));
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });

    testWidgets('a preview pop-up opens only on a fresh show now: not by a trigger, not when listed again',
        (tester) async {
      final kit = await paired(tester);
      // Listed, with the app's opening as its trigger: not a moment for a preview
      kit.server.publish(
          messageDoc(1,
              format: 'dialog',
              preview: {'device': kit.runtime.gate.previewId},
              notAfter: MsgClock.wallMs() ~/ 1000 + 3600),
          delivery: {'preview': true});
      await kit.refresh();
      await kit.settle(const Duration(seconds: 1));
      expect(upNow(kit), isNull);
      kit.server.manifest['show_now'] = {'message_id': messageId(1), 'mode': 'preview'};
      kit.server.revise();
      await kit.refresh();
      expect(upNow(kit), messageId(1));
      kit.runtime.overlay.dismiss('close');
      await kit.settle(const Duration(seconds: 1));
      // Still listed, "show now" went with the first answer only
      kit.server.manifest['show_now'] = null;
      kit.server.revise();
      await kit.refresh();
      expect(upNow(kit), isNull);
      await kit.end();
    });
  });

  group('on screen', () {
    testWidgets('an open pop-up is never changed under the person: the new version shows from the next display',
        (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1, format: 'dialog')));
      expect(upNow(kit), messageId(1));
      expect(titles(tester), ['Title 1']);
      replace(kit, titled(1, version: 2, format: 'dialog', title: 'Title 1, edited'));
      await kit.refresh();
      await kit.settle(const Duration(seconds: 1));
      expect(titles(tester), ['Title 1']);
      expect(kit.runtime.overlay.up?.session.ref.version, 1);
      expect(kit.features.manifest.catalog!.entry(messageId(1))!.ref.version, 2);
      await kit.end();
    });

    testWidgets('a withdrawn message still closes an open pop-up', (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1, format: 'dialog')));
      expect(upNow(kit), messageId(1));
      (kit.server.manifest['messages'] as List<Object?>).clear();
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 1));
      expect(upNow(kit), isNull);
      await kit.end();
    });

    testWidgets('a withdrawn message fades out of its place', (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1)));
      await kit.settle(const Duration(seconds: 1));
      expect(titles(tester), ['Title 1']);
      (kit.server.manifest['messages'] as List<Object?>).clear();
      kit.server.revise();
      await kit.features.manifest.fetch();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 1));
      }
      await tester.pump(const Duration(milliseconds: 80));
      final fade = tester.widget<FadeTransition>(find.byType(FadeTransition).first);
      expect(fade.opacity.value, inExclusiveRange(0, 1), reason: 'on its way out');
      await kit.settle();
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });

    testWidgets('with animations off, a withdrawn message leaves its place at once', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1)));
      await kit.settle(const Duration(seconds: 1));
      expect(titles(tester), ['Title 1']);
      (kit.server.manifest['messages'] as List<Object?>).clear();
      kit.server.revise();
      await kit.features.manifest.fetch();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 1));
      }
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });
  });
}
