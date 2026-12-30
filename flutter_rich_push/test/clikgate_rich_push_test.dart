// The package is a bridge: it calls the native add-on over its channel, reports the answer, and never throws.
import 'dart:io';

import 'package:clikgate_rich_push/clikgate_rich_push.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const channel = MethodChannel('com.clikgate/rich_push');
const keys = ['cgpk_live_a', 'cgpk_test_b'];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;

  void answer(Object? Function(MethodCall call) reply) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return reply(call);
    });
  }

  setUp(() {
    calls = [];
    ClikgateRichPush.resetForTesting();
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  group('install', () {
    test('calls the native install once, with the keys and the App Group, and answers true', () async {
      answer((_) => true);
      expect(await ClikgateRichPush.install(signingKeys: keys, appGroup: 'group.example.app'), isTrue);
      expect(await ClikgateRichPush.install(signingKeys: keys), isTrue);
      expect(calls.map((c) => c.method), ['install']);
      expect(calls.single.arguments, {'signingKeys': keys, 'appGroup': 'group.example.app'});
    });

    test('without an App Group it passes null (the Info.plist entry is used)', () async {
      answer((_) => true);
      await ClikgateRichPush.install(signingKeys: keys);
      expect(calls.single.arguments, {'signingKeys': keys, 'appGroup': null});
    });

    test('answers false when the native add-on refuses, and asks again later', () async {
      answer((_) => false);
      expect(await ClikgateRichPush.install(signingKeys: keys), isFalse);
      expect(await ClikgateRichPush.install(signingKeys: keys), isFalse);
      expect(calls, hasLength(2));
    });

    test('answers false when the plugin is not in the build', () async {
      expect(await ClikgateRichPush.install(signingKeys: keys), isFalse);
    });

    test('answers false, never throws, when the native side fails', () async {
      answer((_) => throw PlatformException(code: 'failed'));
      expect(await ClikgateRichPush.install(signingKeys: keys), isFalse);
    });

    test('an answer that is not true counts as not installed', () async {
      answer((_) => 'yes');
      expect(await ClikgateRichPush.install(signingKeys: keys), isFalse);
    });
  });

  group('handleMessage', () {
    test('hands the data to the native add-on unchanged and reports its answer', () async {
      answer((call) => (call.arguments as Map)['data']['cg_t'] == 'rp');
      final data = <String, dynamic>{
        'cg_t': 'rp',
        'nested': {'a': 1},
      };
      expect(await ClikgateRichPush.handleMessage(data), isTrue);
      expect(calls.single.method, 'handle');
      expect(calls.single.arguments, {'data': data});
      expect(await ClikgateRichPush.handleMessage({'other': 'push'}), isFalse);
    });

    test('needs no install first', () async {
      answer((_) => true);
      expect(await ClikgateRichPush.handleMessage({'cg_t': 'rp'}), isTrue);
      expect(calls.map((c) => c.method), ['handle']);
    });

    test('answers false for no data, without calling native', () async {
      answer((_) => true);
      expect(await ClikgateRichPush.handleMessage(null), isFalse);
      expect(await ClikgateRichPush.handleMessage({}), isFalse);
      expect(calls, isEmpty);
    });

    test('answers false, never throws, when the plugin is missing or fails', () async {
      expect(await ClikgateRichPush.handleMessage({'cg_t': 'rp'}), isFalse);
      answer((_) => throw PlatformException(code: 'failed'));
      expect(await ClikgateRichPush.handleMessage({'cg_t': 'rp'}), isFalse);
    });
  });

  test('the version is the pubspec version', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(RegExp(r'^version: (.+)$', multiLine: true).firstMatch(pubspec)!.group(1), ClikgateRichPush.version);
  });
}
