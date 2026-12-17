import 'dart:convert';
import 'dart:typed_data';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/assets/http.dart';
import 'package:clikgate_engage/src/features/features.dart';
import 'package:clikgate_engage/src/features/manifest.dart';
import 'package:clikgate_engage/src/gate/gate.dart';
import 'package:clikgate_engage/src/gate/host.dart';
import 'package:clikgate_engage/src/runtime/runtime.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/work.dart';
import 'package:clikgate_engage/src/view/guarded.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hub_kit.dart';

/// The manifest: how it is asked for, checked, kept and read back, from the network to the screen.
void main() {
  const page = [ClikgatePlace('home_top'), ClikgatePlace('second'), ClikgatePlace('third'), Text('the app')];
  const folder = '/durable/clikgate_messages';

  int nowSeconds() => MsgClock.wallMs() ~/ 1000;

  Map<String, Object?> titled(String title) => {
        'en': {...cardTexts, 't_title': title},
      };

  /// A launch of the app given [keys] (the live and backup keys when none are named).
  Future<void> launchWith(HubKit kit, WidgetTester tester, {List<String>? keys}) async {
    kit.log = freshStart();
    ErrorNet.remove();
    MsgClock.micros = () => tester.binding.clock.now().microsecondsSinceEpoch;
    MsgClock.wallMs = () => tester.binding.clock.now().millisecondsSinceEpoch;
    kit.core.on = true;
    kit.runtime = MessagesRuntime(core: kit.core, host: kit.host, files: kit.files, transport: () => kit.server.transport);
    MessagesRuntime.instance = kit.runtime;
    MessagesRuntime.install = Features.install;
    Features.of(kit.runtime);
    kit.runtime.attach(keys ?? [kit.server.live.text(), kit.server.backup.text()], later: false);
    await tester.pump();
  }

  Future<HubKit> shown(WidgetTester tester, {HubKit? again, bool online = true}) async {
    final kit = again ?? HubKit.make(tester);
    kit.server.online = online;
    await kit.launch();
    await tester.pumpWidget(kit.app(page));
    await kit.settle(const Duration(seconds: 2));
    return kit;
  }

  List<String> stored(HubKit kit) => [
        for (final path in kit.files.files.keys)
          if (path.contains('/manifest.')) path.substring(path.lastIndexOf('/') + 1),
      ]..sort();

  /// A revocation notice for [revoked], signed by [signer] as the organisation's signing service does it.
  Map<String, Object?> notice(TestKey signer, TestKey revoked) {
    final signed = canonical({
      'v': 1,
      'type': 'revocation',
      'org': 'org_01JE0000000000000000000000',
      'revoked_kid': revoked.keyId,
      'issued_at': nowSeconds(),
    });
    return {'signed': signed, 'signatures': [signer.sign(signed, purpose: 'revocation')]};
  }

  group('asking for it', () {
    testWidgets('If-None-Match goes only with a manifest held; a 304 keeps what is held', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await shown(tester, again: kit);
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(kit.server.calls('manifest').single.headers.containsKey('If-None-Match'), isFalse);
      await kit.refresh();
      final second = kit.server.calls('manifest').last;
      expect(second.headers['If-None-Match'], '"m${kit.server.revision}"');
      expect(find.byType(MessageSurface), findsOneWidget, reason: 'nothing new: what it holds stands');
      await kit.end();
      // A phone that holds nothing (its stored manifest is gone) asks without it
      kit.files.files.removeWhere((path, _) => path.contains('/manifest.'));
      await shown(tester, again: kit);
      expect(kit.server.calls('manifest').last.headers.containsKey('If-None-Match'), isFalse);
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.end();
    });

    testWidgets('the app\'s version and its three languages go with it, as the app is', (tester) async {
      final kit = HubKit.make(tester);
      kit.host.answer = const HostFacts(
        platform: 'android',
        identifier: 'com.example.app',
        durable: '/durable',
        cache: '/cache',
        model: 'Test Phone 1',
        system: '15',
        version: '4.2.0',
      );
      // The phone's language is what the platform says (the test platform's: en-US); a test can't change it
      await shown(tester, again: kit);
      final first = kit.server.calls('manifest').single;
      expect(first.address.queryParameters['app_version'], '4.2.0');
      expect(first.headers['Clikgate-Phone-Language'], 'en-US');
      expect(first.headers['Clikgate-App-Language'], 'en-US', reason: 'the app named no language: the phone\'s');
      expect(first.headers['Clikgate-App-Languages'], 'en-US');
      kit.features.texts.configure(languages: const [Locale('en'), Locale('fr'), Locale('yo')], language: const Locale('fr'));
      kit.server.revise();
      await kit.refresh();
      final next = kit.server.calls('manifest').last;
      expect(next.headers['Clikgate-App-Language'], 'fr');
      expect(next.headers['Clikgate-App-Languages'], 'en,fr,yo');
      expect(next.headers['Clikgate-Phone-Language'], 'en-US');
      expect(next.address.queryParameters['app_version'], '4.2.0');
      await kit.end();
    });
  });

  group('what is for this person alone', () {
    String body(HubKit kit) => utf8.decode(kit.files.files.entries.firstWhere((file) => file.key.endsWith('/manifest.json')).value);
    String meta(HubKit kit) => utf8.decode(kit.files.files.entries.firstWhere((file) => file.key.endsWith('/manifest.meta')).value);
    bool onDisk(HubKit kit, String text) => kit.files.files.values.any((bytes) => latin1.decode(bytes).contains(text));

    testWidgets('is never written to the phone: it is used from memory, and comes again at the next launch', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.manifest['values'] = <String, Object?>{'first_name_of_referrer': 'Ngozichukwu'};
      kit.server.publish(messageDoc(1));
      await shown(tester, again: kit);
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(kit.features.manifest.catalog!.values['first_name_of_referrer'], 'Ngozichukwu', reason: 'in memory it is there');
      expect(onDisk(kit, 'Ngozichukwu'), isFalse, reason: 'in no file of the add-on');
      expect(body(kit), isNot(contains('"values"')));
      expect(body(kit), contains(messageId(1)), reason: 'the rest of the manifest is stored');
      // In this launch nothing new is nothing new: what is in memory stands
      await kit.refresh();
      expect(kit.server.calls('manifest').last.headers.containsKey('If-None-Match'), isTrue);
      expect(kit.features.manifest.catalog!.values['first_name_of_referrer'], 'Ngozichukwu');
      await kit.end();
      // The next launch shows what was stored at once, and asks for the manifest whole
      await shown(tester, again: kit);
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(kit.server.calls('manifest').last.headers.containsKey('If-None-Match'), isFalse);
      expect(kit.features.manifest.catalog!.values['first_name_of_referrer'], 'Ngozichukwu');
      expect(onDisk(kit, 'Ngozichukwu'), isFalse);
      await kit.end();
    });

    testWidgets('a manifest with nothing for this person is stored as it came and asked for as nothing new', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await shown(tester, again: kit);
      expect(body(kit), contains('"values"'));
      expect(meta(kit), contains('"m${kit.server.revision}'));
      await kit.end();
      await shown(tester, again: kit);
      expect(kit.server.calls('manifest').last.headers['If-None-Match'], '"m${kit.server.revision}"');
      await kit.end();
    });

    testWidgets('a file an older version stored with a name in it is written again at once without it', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await shown(tester, again: kit);
      await kit.end();
      // As an older version left it: the values in the file, and the tag beside it
      final path = kit.files.files.keys.firstWhere((path) => path.endsWith('/manifest.json'));
      final old = (jsonDecode(body(kit)) as Map<String, Object?>)..['values'] = {'first_name_of_referrer': 'Ngozichukwu'};
      kit.files.files[path] = Uint8List.fromList(utf8.encode(jsonEncode(old)));
      expect(onDisk(kit, 'Ngozichukwu'), isTrue);
      await shown(tester, again: kit, online: false);
      expect(find.byType(MessageSurface), findsOneWidget, reason: 'what was stored still shows');
      expect(onDisk(kit, 'Ngozichukwu'), isFalse, reason: 'with no word from the network');
      expect(body(kit), isNot(contains('"values"')));
      expect(meta(kit), isNot(contains('"m')));
      await kit.end();
    });
  });

  group('the signing state', () {
    testWidgets('that can\'t be written: nothing new is shown, what was seen stays, what was dropped goes', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, translations: titled('Seen')));
      kit.server.publish(messageDoc(3, place: 'third', translations: titled('Dropped')));
      await shown(tester, again: kit);
      expect(spoken(tester), containsAll(<String>['Seen', 'Dropped']));
      kit.files.failWrites = true;
      kit.server.messages.removeLast();
      kit.server.publish(messageDoc(2, place: 'second', translations: titled('New')));
      await kit.refresh();
      await kit.settle(const Duration(seconds: 2));
      expect(spoken(tester), contains('Seen'));
      expect(spoken(tester), isNot(contains('New')));
      expect(spoken(tester), isNot(contains('Dropped')));
      // Once it can be written, the new one comes
      kit.files.failWrites = false;
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 2));
      expect(spoken(tester), containsAll(<String>['Seen', 'New']));
      expectNothingEscaped(tester);
      await kit.end();
    });
  });

  group('a stored manifest, read back at launch', () {
    testWidgets('loses a message whose end passed while the app was closed, with no report', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, notAfter: tester.binding.clock.now().millisecondsSinceEpoch ~/ 1000 + 120));
      await shown(tester, again: kit);
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.settle(const Duration(seconds: 6));
      await kit.end();
      await tester.pump(const Duration(minutes: 3));
      // The server doesn't list it any more; the phone still has it stored
      kit.server.messages.clear();
      kit.server.revise();
      await shown(tester, again: kit, online: false);
      expect(find.byType(MessageSurface), findsNothing);
      kit.server.online = true;
      await kit.refresh();
      await kit.settle(const Duration(seconds: 8));
      expect(kit.server.eventsOf('inapp_render_skipped'), isEmpty);
      await kit.end();
    });

    testWidgets('refuses a message signed with a key that isn\'t built in any more', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await shown(tester, again: kit);
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.end();
      kit.server.online = false;
      await launchWith(kit, tester, keys: [kit.server.backup.text()]);
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });

    for (final (what, file, bytes) in [
      ('a half-written manifest', 'manifest.json', utf8.encode('{"schema_version":1,"active":true,"messages":[{"id":"iam_')),
      ('a manifest that isn\'t JSON', 'manifest.json', [0xff, 0xfe, 0x00, 0x41]),
      ('a damaged note of its ETag', 'manifest.meta', utf8.encode('{"etag": "m1"')),
      ('a damaged note of which key signed what', 'manifest.checked', utf8.encode('[1, 2')),
    ]) {
      testWidgets('with $what: nothing wrong is shown, nothing escapes, and the network brings it back', (tester) async {
        final kit = HubKit.make(tester);
        kit.server.publish(messageDoc(1));
        await shown(tester, again: kit);
        await kit.end();
        final path = kit.files.files.keys.firstWhere((path) => path.endsWith('/$file'));
        kit.files.files[path] = Uint8List.fromList(bytes);
        await shown(tester, again: kit, online: false);
        expectNothingEscaped(tester);
        if (file == 'manifest.json') {
          expect(find.byType(MessageSurface), findsNothing);
          expect(stored(kit), isEmpty, reason: 'what can\'t be read back is dropped');
        }
        await kit.end();
        await shown(tester, again: kit);
        expect(find.byType(MessageSurface), findsOneWidget);
        expectNothingEscaped(tester);
        await kit.end();
      });
    }

    testWidgets('with a damaged signing state: nothing stored is used', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await shown(tester, again: kit);
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.end();
      kit.files.files['$folder/signing-live.json'] = Uint8List.fromList(utf8.encode('{"#njqwrd5z7c3f'));
      await shown(tester, again: kit, online: false);
      expect(find.byType(MessageSurface), findsNothing);
      expectNothingEscaped(tester);
      await kit.end();
    });
  });

  group('versions and revocations', () {
    testWidgets('an older version of a message than one seen is refused, across launches', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, version: 2, translations: titled('Second version')));
      await shown(tester, again: kit);
      expect(spoken(tester), contains('Second version'));
      kit.server.messages.clear();
      kit.server.publish(messageDoc(1, translations: titled('First version')));
      await kit.refresh();
      await kit.settle(const Duration(seconds: 8));
      expect(spoken(tester), isNot(contains('First version')));
      expect(kit.server.eventsOf('inapp_render_skipped', ['reason', 'detail']), contains('${messageId(1)} signature_invalid older_version'));
      await kit.end();
      await shown(tester, again: kit);
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });

    testWidgets('a notice signed by the backup key refuses the revoked key for good: after "Clear cache" and offline',
        (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await shown(tester, again: kit);
      expect(find.byType(MessageSurface), findsOneWidget);
      kit.server.manifest['revocations'] = [notice(kit.server.backup, kit.server.live)];
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 8));
      expect(find.byType(MessageSurface), findsNothing);
      expect(kit.server.eventsOf('inapp_render_skipped', ['reason', 'detail']), contains('${messageId(1)} signature_invalid key_revoked'));
      // The notice is no longer sent: the key stays revoked
      kit.server.manifest['revocations'] = <Object?>[];
      kit.server.revise();
      await kit.refresh();
      expect(find.byType(MessageSurface), findsNothing);
      ClikgateMessages.clearCache();
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
      await shown(tester, again: kit, online: false);
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
      await shown(tester, again: kit);
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });

    Future<HubKit> popUp(WidgetTester tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, format: 'dialog'));
      kit.server.publish(messageDoc(2, place: 'home_top'));
      await kit.launch();
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), Text('the app')]));
      await kit.settle(const Duration(seconds: 2));
      expect(kit.runtime.overlay.up?.session.ref.messageId, messageId(1));
      return kit;
    }

    testWidgets('a pop-up on screen closes when a new manifest withdraws its message', (tester) async {
      final kit = await popUp(tester);
      kit.server.messages.removeWhere((entry) => entry['id'] == messageId(1));
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 1));
      expect(kit.runtime.overlay.up, isNull);
      expect(find.byType(MessageSurface), findsOneWidget, reason: 'the message in its place stays');
      expectNothingEscaped(tester);
      await kit.end();
    });

    testWidgets('a pop-up on screen closes when a revocation hits the key that signed it', (tester) async {
      final kit = await popUp(tester);
      kit.server.manifest['revocations'] = [notice(kit.server.backup, kit.server.live)];
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 1));
      expect(kit.runtime.overlay.up, isNull);
      expect(find.byType(MessageSurface), findsNothing);
      expectNothingEscaped(tester);
      await kit.end();
    });

    testWidgets('a notice signed by anything but a backup key revokes nothing', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      kit.server.manifest['revocations'] = [notice(kit.server.live, kit.server.live), notice(kit.server.stranger, kit.server.live)];
      await shown(tester, again: kit);
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.end();
    });
  });

  group('a manifest that can\'t be taken: nothing is used and nothing escapes', () {
    Future<void> refused(WidgetTester tester, HubKit kit) async {
      await shown(tester, again: kit);
      expect(find.byType(MessageSurface), findsNothing);
      expect(stored(kit), isEmpty);
      expectNothingEscaped(tester);
      await kit.end();
    }

    testWidgets('more than 200 messages', (tester) async {
      final kit = HubKit.make(tester);
      final one = kit.server.publish(messageDoc(1));
      kit.server.messages.addAll(List.filled(200, one));
      kit.server.revise();
      expect(kit.server.messages, hasLength(201));
      await refused(tester, kit);
    });

    testWidgets('exactly 200 messages are taken', (tester) async {
      final kit = HubKit.make(tester);
      final one = kit.server.publish(messageDoc(1));
      kit.server.messages.addAll(List.filled(199, one));
      kit.server.revise();
      await shown(tester, again: kit);
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.end();
    });

    testWidgets('over 1 MiB', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      kit.server.manifest['padding'] = 'x' * (1 << 20);
      await refused(tester, kit);
    });

    testWidgets('bytes that aren\'t JSON', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      kit.server.routes['manifest'] = (_) => HttpAnswer(200, Uint8List.fromList([0x7b, 0xff, 0x00, 0x22]), '"m1"');
      await refused(tester, kit);
    });

    for (final version in [0, 2, '1', null]) {
      testWidgets('schema_version $version', (tester) async {
        final kit = HubKit.make(tester);
        kit.server.publish(messageDoc(1));
        kit.server.manifest['schema_version'] = version;
        await refused(tester, kit);
      });
    }
  });

  group('a change of SDK key or mode', () {
    testWidgets('drops what was kept for the one before and keeps the signing state', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, version: 3));
      await shown(tester, again: kit);
      await kit.end();
      final before = '$folder/live-${ActivationGate.fingerprintOf(kit.core.sdkKey)}';
      expect(kit.files.files.keys.where((path) => path.startsWith('$before/')), isNotEmpty);
      final signing = utf8.decode(kit.files.files['$folder/signing-live.json']!);
      expect(signing, contains(messageId(1)));

      kit.core.sdkKey = 'cg_sdk_live_another';
      await shown(tester, again: kit);
      expect(kit.files.files.keys.where((path) => path.startsWith('$before/')), isEmpty);
      expect(kit.files.files.keys.where((path) => path.startsWith('$folder/live-${ActivationGate.fingerprintOf('cg_sdk_live_another')}/')),
          isNotEmpty);
      expect(kit.files.files['$folder/signing-live.json'], isNotNull);
      expect(utf8.decode(kit.files.files['$folder/signing-live.json']!), contains(messageId(1)));
      await kit.end();

      // To a test key: the live key's folder goes, the live signing state stays
      final second = '$folder/live-${ActivationGate.fingerprintOf('cg_sdk_live_another')}';
      kit.core.sdkKey = 'cg_sdk_test_abc';
      kit.server.manifest['mode'] = 'test';
      kit.server.messages.clear();
      kit.server.revise();
      await launchWith(kit, tester, keys: [kit.server.live.text(), kit.server.backup.text(), kit.server.test.text()]);
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(kit.runtime.gate.current?.mode, 'test');
      expect(kit.files.files.keys.where((path) => path.startsWith('$second/')), isEmpty);
      expect(utf8.decode(kit.files.files['$folder/signing-live.json']!), contains(messageId(1)));
      await kit.end();
    });
  });

  group('reading a manifest in a background isolate', () {
    setUp(() => Work.inline = false);
    tearDown(() => Work.inline = true);

    test('gives the same answer as reading it in place, for accepted, refused and unreadable messages', () async {
      final server = Server();
      server.publish(messageDoc(1));
      server.publish(messageDoc(2, format: 'dialog'), delivery: {'priority': 'high'});
      server.publish(messageDoc(3), signers: [server.stranger]);
      server.publish(messageDoc(4, layout: {
        'schema_version': 1,
        'root': {'id': 'root', 'type': 'no_such_block'},
      }));
      final listed = server.publish(messageDoc(5));
      listed['signed'] = (listed['signed']! as String).replaceFirst('Welcome', 'Changed');
      server.manifest['revocations'] = [notice(server.backup, server.stranger)];
      ManifestJob job(List<int> body) => ManifestJob(
            body: Uint8List.fromList(body),
            keys: [server.live.text(), server.backup.text()],
            mode: 'live',
            platform: 'android',
            identifier: 'com.example.app',
            nowSeconds: DateTime.now().millisecondsSinceEpoch ~/ 1000,
          );

      Object? summary(ManifestRead? read) => read == null
          ? null
          : {
              'messages': [
                for (final item in read.messages)
                  '${item.sealed.id} ${item.sealed.version} ${item.parsed?.format.wire} ${item.problem?.code} ${jsonEncode(item.delivery)}',
              ],
              'refused': [for (final item in read.refused) '$item'],
              'state': read.state,
              'signed_by': read.signedBy,
              'usable': read.usable,
              'previews': read.previews,
              'json': jsonEncode(read.json),
            };

      final body = utf8.encode(jsonEncode(server.manifest));
      final inPlace = summary(readManifest(job(body)));
      final before = Work.spawned;
      final away = summary(await Work.run(readManifest, job(body)));
      expect(Work.spawned, greaterThan(before), reason: 'it ran in another isolate');
      expect(away, inPlace);
      final read = inPlace! as Map<String, Object?>;
      expect((read['messages']! as List<Object?>).length, 3);
      expect(read['refused'], hasLength(2));
      expect((read['messages']! as List<Object?>).where((line) => '$line'.contains('invalid_layout')), hasLength(1));
      // Bytes that aren't a manifest: the same nothing, both ways
      for (final bad in [
        [0xff, 0x00],
        utf8.encode('{"schema_version": 2}'),
      ]) {
        expect(readManifest(job(bad)), isNull);
        expect(await Work.run(readManifest, job(bad)), isNull);
      }
    });
  });
}
