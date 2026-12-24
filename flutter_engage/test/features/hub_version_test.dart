import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/assets/http.dart';
import 'package:clikgate_engage/src/features/manifest.dart';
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
      // And the waits start again from 60 s: the success reset them
      final before = versions(kit);
      kit.server.online = false;
      await kit.settle(const Duration(minutes: 5));
      expect(kit.server.at['version']![before + 1] - kit.server.at['version']![before], 60000);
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

    testWidgets('after an error from Clikgate the wait holds, however often the app comes back to the front',
        (tester) async {
      final kit = await launched(tester);
      kit.server.routes['version'] = (_) => Server.json({'error': 'unavailable'}, 503);
      await kit.settle(const Duration(seconds: 185));
      expect(versions(kit), 2, reason: 'the check that failed');
      // A person flicking between apps during the outage
      for (var i = 0; i < 8; i++) {
        await leave(tester);
        await kit.settle(const Duration(seconds: 3));
        await comeBack(tester);
        await kit.settle(const Duration(seconds: 3));
      }
      expect(versions(kit), 2, reason: 'not one call more before the 60 seconds are over');
      await kit.settle(const Duration(seconds: 15));
      expect(versions(kit), 3);
      expect(gaps(kit, 'version').last, 60);
      // Away over the whole wait: the try that was due is made on return, at once
      await leave(tester);
      await kit.settle(const Duration(minutes: 5));
      expect(versions(kit), 3);
      await comeBack(tester);
      await kit.settle();
      expect(versions(kit), 4);
      await kit.end();
    });

    testWidgets('with no answer at all, coming back tries again at most once in 30 seconds', (tester) async {
      final kit = await launched(tester);
      kit.server.online = false;
      await kit.settle(const Duration(seconds: 185));
      expect(versions(kit), 2);
      for (var i = 0; i < 4; i++) {
        await leave(tester);
        await kit.settle(const Duration(seconds: 2));
        await comeBack(tester);
        await kit.settle(const Duration(seconds: 2));
      }
      expect(versions(kit), 2);
      await kit.settle(const Duration(seconds: 15));
      expect(versions(kit), 3, reason: 'one try, 30 seconds after the one that got no answer');
      await kit.end();
    });

    testWidgets('a manifest that could not be read is asked for again, without waiting for the next change',
        (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1)));
      expect(titles(tester), ['Title 1']);
      // The new version's manifest arrives as something this package can't read
      kit.server.routes['manifest'] = (_) => Server.json({'schema_version': 99, 'messages': <Object?>[]});
      replace(kit, titled(1, version: 2, title: 'Title 1, edited'));
      await kit.settle(const Duration(minutes: 4));
      expect(manifests(kit), 2);
      expect(titles(tester), ['Title 1'], reason: 'what the phone holds stays in use');
      expect(kit.features.manifest.taken, isFalse);
      // Put right on the server, under the same version
      kit.server.routes.remove('manifest');
      await kit.settle(const Duration(minutes: 8));
      expect(titles(tester), ['Title 1, edited']);
      await kit.end();
    });

    testWidgets('a manifest that throws while it is taken in is a failure: it waits 60, then 120 s, and is not taken',
        (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1)));
      final mode = kit.runtime.gate.current!;
      var throws = false;
      var told = 0;
      // A manifest client like the add-on's own, whose taking in fails on every manifest that comes
      final client = ManifestClient(
        kit.runtime,
        languages: () => ('en', const ['en'], 'en'),
        appVersion: () => null,
        customKeys: () => const [],
        canInvite: () => false,
        onCatalog: (catalog, {required fresh}) {
          told++;
          if (throws) throw StateError('a fault while the manifest is taken in');
        },
      );
      await client.open(mode);
      await kit.settle();
      throws = true;
      replace(kit, titled(1, version: 2, title: 'Title 1, edited'));
      final before = manifests(kit);
      await client.fetch();
      await kit.settle();
      expect(manifests(kit), before + 1);
      expect(told, greaterThanOrEqualTo(2), reason: 'it got as far as the catalog');
      expect(client.taken, isFalse);
      expect(client.due, isFalse, reason: 'a failure waits, it is not asked for at every check');
      await kit.settle(const Duration(seconds: 55));
      expect(client.due, isFalse);
      await kit.settle(const Duration(seconds: 6));
      expect(client.due, isTrue, reason: '60 s after the first failure');
      await client.fetch();
      await kit.settle();
      expect(client.due, isFalse);
      await kit.settle(const Duration(seconds: 115));
      expect(client.due, isFalse, reason: 'the second wait is 120 s');
      await kit.settle(const Duration(seconds: 6));
      expect(client.due, isTrue);
      // Put right: the manifest is taken, and only that resets the waits
      throws = false;
      await client.fetch();
      await kit.settle();
      expect(client.taken, isTrue);
      expect(client.due, isTrue);
      expect(tester.takeException(), isNull, reason: 'the app never sees it');
      await kit.end();
    });

    testWidgets('a change seen just before the app left is fetched as soon as the app is back', (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1)));
      await tester.pump(const Duration(seconds: 170));
      kit.server.revise();
      while (versions(kit) == 1) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      // The app leaves before the random wait is over, and is back within the interval
      final fetched = manifests(kit);
      if (fetched == 1) {
        await leave(tester);
        await kit.settle(const Duration(seconds: 40));
        expect(manifests(kit), 1, reason: 'nothing is fetched while away');
        await comeBack(tester);
        await kit.settle(const Duration(seconds: 1));
      }
      expect(manifests(kit), 2, reason: 'not an interval later');
      expect(versions(kit), 2, reason: 'and no check more for it');
      await kit.settle(const Duration(seconds: 40));
      expect(manifests(kit), 2, reason: 'fetched once');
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

    testWidgets('the remote switch slows the checks down to one an hour at the most', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.minInterval = 86400;
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      for (var i = 0; i < 7; i++) {
        await kit.settle(const Duration(minutes: 31));
      }
      expect(gaps(kit, 'version').skip(1).toSet(), {3600});
      await kit.end();
    });

    testWidgets('a signed window is judged on the phone\'s own date, whatever time Clikgate gives', (tester) async {
      // On the production clock: the phone's real date, and a message whose signed end passed ten minutes ago
      final phone = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final kit = await launched(tester, (kit) => kit.server.publish(messageDoc(1,
          notBefore: phone - 7200, notAfter: phone - 600, translations: {'en': {...cardTexts, 't_title': 'Title 1'}})));
      MsgClock.reset();
      MsgClock.micros = () => tester.binding.clock.now().microsecondsSinceEpoch;
      MsgClock.raw = MsgClock.micros;
      // Clikgate (a stale cache, a fault) says it is an hour ago: before the message's end
      kit.server.serverTime = DateTime.fromMillisecondsSinceEpoch((phone - 3600) * 1000, isUtc: true).toIso8601String();
      kit.features.versions.start();
      await kit.settle();
      // The manifest read again, whole
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 2));
      expect(kit.features.manifest.catalog?.entry(messageId(1)), isNull, reason: 'refused as expired');
      expect(find.byType(MessageSurface), findsNothing);
      expect((MsgClock.wallMs() ~/ 1000 - phone).abs(), lessThan(60), reason: 'dates stay the phone\'s');
      await kit.end();
    });

    testWidgets('a schedule is judged on Clikgate\'s time when the phone is more than a minute off, at once',
        (tester) async {
      String iso(Duration from) =>
          DateTime.fromMillisecondsSinceEpoch(MsgClock.wallMs() + from.inMilliseconds, isUtc: true).toIso8601String();
      final kit = HubKit.make(tester);
      await kit.launch();
      kit.server.publish(messageDoc(1,
          schedule: {'ends_at': iso(const Duration(hours: 1))},
          translations: {'en': {...cardTexts, 't_title': 'Title 1'}}));
      await kit.refresh();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(titles(tester), ['Title 1']);
      // Within a minute: the phone's date stands
      kit.server.serverTime = iso(const Duration(seconds: 50));
      kit.features.versions.start();
      await kit.settle(const Duration(seconds: 2));
      expect(MsgClock.skewMs, 0);
      // Two hours on by Clikgate: the schedule has ended, and the place empties at once, with no new manifest
      kit.server.serverTime = iso(const Duration(hours: 2));
      final fetched = manifests(kit);
      kit.features.versions.start();
      await kit.settle(const Duration(seconds: 2));
      expect(MsgClock.skewMs, closeTo(7200000, 3000));
      expect(manifests(kit), fetched);
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });

    testWidgets('is asked without If-None-Match, so each answer carries the remote switch', (tester) async {
      final kit = await launched(tester);
      await kit.settle(const Duration(minutes: 7));
      expect(kit.server.calls('version').where((call) => call.headers.containsKey('If-None-Match')), isEmpty);
      kit.server.minInterval = 600;
      await kit.settle(const Duration(minutes: 25));
      expect(gaps(kit, 'version').skip(3).toSet(), {600});
      await kit.end();
    });

    testWidgets('a manifest that keeps failing waits 60, 120, 240, 480, 900 s, and only its own success resets it',
        (tester) async {
      final kit = HubKit.make(tester);
      await kit.launch(configure: false);
      ClikgateMessages.configure(signingKeys: [kit.server.live.text()], checkInterval: const Duration(seconds: 60));
      kit.server.routes['manifest'] = (_) => Server.json({'error': 'unavailable'}, 503);
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(minutes: 45));
      final waits = gaps(kit, 'manifest');
      expect(waits.length, greaterThanOrEqualTo(5));
      for (final (i, least) in [60, 120, 240, 480, 900, 900].indexed.take(waits.length)) {
        expect(waits[i], greaterThanOrEqualTo(least), reason: '$waits');
        expect(waits[i], lessThan(least + 60 + 31), reason: '$waits');
      }
      kit.server.routes.remove('manifest');
      await kit.settle(const Duration(minutes: 16));
      final ok = kit.server.calls('manifest').length;
      kit.server.routes['manifest'] = (_) => Server.json({'error': 'unavailable'}, 503);
      kit.server.revise();
      await kit.settle(const Duration(minutes: 5));
      final after = kit.server.at['manifest']!.skip(ok - 1).toList();
      expect(after.length, greaterThanOrEqualTo(3));
      expect((after[2] - after[1]) ~/ 1000, inInclusiveRange(60, 60 + 60 + 31), reason: 'back to 60 s after a success');
      await kit.end();
    });

    testWidgets('at most 30 manifests in any hour, whatever asks', (tester) async {
      final kit = await launched(tester);
      for (var i = 0; i < 100; i++) {
        await kit.features.manifest.fetch();
      }
      expect(manifests(kit), 30);
      await kit.end();
    });

    testWidgets('a manifest the hourly cap refuses is not a failure: no wait is set', (tester) async {
      final kit = await launched(tester);
      for (var i = 0; i < 40; i++) {
        await kit.features.manifest.fetch();
      }
      expect(manifests(kit), 30);
      expect(kit.features.manifest.ok, isTrue);
      expect(kit.features.manifest.due, isTrue);
      await kit.end();
    });

    testWidgets('new screens with a goal message leave room for a change: a pause arrives within 4 minutes',
        (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(titled(1));
      // A pop-up for a goal: its presence makes a new screen ask for the manifest
      kit.server.publish(messageDoc(2, format: 'dialog', trigger: {'type': 'goal_reached', 'goal_key': 'funded'}));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(titles(tester), ['Title 1']);
      // The person moves to a new screen about once a minute for 35 minutes
      for (var i = 0; i < 35; i++) {
        ClikgateMessages.setScreen('s$i');
        await kit.settle(const Duration(seconds: 61));
      }
      expect(manifests(kit), lessThanOrEqualTo(14), reason: 'at most once every 3 minutes');
      final pausedAt = MsgClock.raw() ~/ 1000;
      (kit.server.manifest['messages'] as List<Object?>)
          .removeWhere((listed) => (listed as Map<Object?, Object?>)['id'] == messageId(1));
      kit.server.revise();
      var goneAfter = -1;
      for (var i = 0; i < 45 && goneAfter < 0; i++) {
        ClikgateMessages.setScreen('t$i');
        await kit.settle(const Duration(seconds: 61));
        if (titles(tester).isEmpty) goneAfter = (MsgClock.raw() ~/ 1000 - pausedAt) ~/ 1000;
      }
      // The manifest that comes for a new screen also makes a check skip (never twice in a row): at most two
      // intervals, the random wait and the minute between this test's looks
      expect(goneAfter, inInclusiveRange(0, 2 * 180 + 30 + 61), reason: 'not held back by the hourly cap');
      await kit.end();
    });

    testWidgets('a server_time that ends in Z but can\'t be read is ignored, never taken for 1970', (tester) async {
      String iso(Duration from) =>
          DateTime.fromMillisecondsSinceEpoch(MsgClock.wallMs() + from.inMilliseconds, isUtc: true).toIso8601String();
      final kit = HubKit.make(tester);
      await kit.launch();
      kit.server.publish(messageDoc(1,
          schedule: {'ends_at': iso(const Duration(hours: -1))},
          translations: {'en': {...cardTexts, 't_title': 'Title 1'}}));
      await kit.refresh();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(titles(tester), isEmpty, reason: 'its schedule ended an hour ago');
      kit.server.serverTime = 'soonZ';
      kit.features.versions.start();
      await kit.settle(const Duration(seconds: 2));
      expect(MsgClock.skewMs, 0);
      expect(titles(tester), isEmpty);
      await kit.end();
    });

    testWidgets('no call at all when no key of the app fits its mode, also on leaving and coming back',
        (tester) async {
      final kit = HubKit.make(tester);
      await kit.launch(configure: false);
      // A store build (a live SDK key) given only the test key
      kit.runtime.attach([kit.server.test.text()], later: false);
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(minutes: 10));
      await leave(tester);
      await kit.settle(const Duration(minutes: 5));
      await comeBack(tester);
      await kit.settle(const Duration(minutes: 10));
      expect(manifests(kit) + versions(kit) + kit.server.calls('wait').length, 0);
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

    // The guard's own entry to the timer and to the check's work (1), and the scheduler's own steps inside it: as
    // the check starts (2) and after its answer (3)
    for (final (site, nth) in [(GuardSite.timer, 1), (GuardSite.background, 1), (GuardSite.background, 2), (GuardSite.background, 3)]) {
      testWidgets('a fault thrown in the scheduler (${site.name}, step $nth) is caught, and the next check comes on time',
          (tester) async {
        final kit = await launched(tester);
        var faultAt = 0;
        var hits = 0;
        // Thrown in the version check's own timer or its work, nowhere else
        Faults.hook = (at) {
          if (at == site && faultAt == 0 && StackTrace.current.toString().contains('features/version.dart') && ++hits == nth) {
            faultAt = MsgClock.raw() ~/ 1000;
            throw StateError('fault in the scheduler');
          }
        };
        await kit.settle(const Duration(seconds: 200));
        Faults.hook = null;
        expect(faultAt, isNot(0));
        final called = nth == 3;
        expect(versions(kit), called ? 2 : 1, reason: 'a check that failed before its call made none');
        expect(tester.takeException(), isNull, reason: 'the app never sees it');
        expect(find.text('the app'), findsOneWidget);
        await kit.settle(const Duration(minutes: 4));
        expect(kit.server.at['version']![called ? 2 : 1] - faultAt, 180000, reason: 'the next check, on time');
        await kit.settle(const Duration(minutes: 3));
        expect(gaps(kit, 'version').last, 180, reason: 'and the one after it');
        await kit.end();
      });
    }

    testWidgets('a fault in the preview loop is caught, and the loop goes on a minute later', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.routes['wait'] = (_) => Server.json({'session_open': false, 'retry_after_seconds': 180});
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      var thrown = 0;
      Faults.hook = (at) {
        if (at == GuardSite.background && thrown == 0 && kit.server.calls('wait').isNotEmpty &&
            StackTrace.current.toString().contains('features/version.dart')) {
          thrown++;
          throw StateError('fault in the preview loop');
        }
      };
      expect(await kit.pairAnswering('K7P2QX'), isTrue);
      await kit.settle(const Duration(seconds: 5));
      Faults.hook = null;
      expect(thrown, 1);
      await kit.settle(const Duration(minutes: 5));
      expect(gaps(kit, 'wait').first, 60, reason: 'a minute after the fault');
      expect(gaps(kit, 'wait').skip(1).toSet(), {180});
      await kit.end();
    });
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
