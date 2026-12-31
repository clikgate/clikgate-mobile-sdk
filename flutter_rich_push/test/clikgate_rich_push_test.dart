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

  group('onAction', () {
    Future<void> tap(Object? arguments, {String method = 'action'}) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(method, arguments)),
        (_) {},
      );
    }

    test('tells the native side to hand taps over, and passes each one to the handler', () async {
      answer((_) => true);
      final got = <ClikgateRichPushAction>[];
      await ClikgateRichPush.onAction(got.add);
      expect(calls.single.method, 'listen');
      expect(calls.single.arguments, {'on': true});
      await tap({
        'type': 'message',
        'target': 'iam_01',
        'values': {'a': '1', 'n': 2},
      });
      expect(got, hasLength(1));
      expect(got.single.type, 'message');
      expect(got.single.target, 'iam_01');
      expect(got.single.values, {'a': '1'});
      // A page of the app, as the iOS plugin hands it over: its path and values
      await tap({'type': 'deep_link', 'target': '/promo/7', 'values': {'ref': 'push'}});
      expect([got.last.type, got.last.target, got.last.values], ['deep_link', '/promo/7', {'ref': 'push'}]);
    });

    test('null stops it on the native side', () async {
      answer((_) => true);
      await ClikgateRichPush.onAction((_) {});
      await ClikgateRichPush.onAction(null);
      expect(calls.last.arguments, {'on': false});
    });

    test('a malformed call or one that is not a tap is ignored; an error in the handler stays there', () async {
      answer((_) => true);
      var count = 0;
      await ClikgateRichPush.onAction((_) {
        count++;
        throw StateError('app bug');
      });
      await tap({'type': 1, 'target': 'x'});
      await tap('nonsense');
      await tap({'type': 'custom', 'target': 'k'}, method: 'other');
      expect(count, 0);
      await tap({'type': 'custom', 'target': 'k'});
      expect(count, 1);
    });

    test('never throws without the plugin', () async {
      await ClikgateRichPush.onAction((_) {});
    });
  });

  test('the version is the pubspec version', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(RegExp(r'^version: (.+)$', multiLine: true).firstMatch(pubspec)!.group(1), ClikgateRichPush.version);
  });
}
