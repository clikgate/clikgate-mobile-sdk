import 'dart:convert';

import 'package:clikgate_engage/src/assets/http.dart';
import 'package:clikgate_engage/src/gate/compatibility.dart';
import 'package:clikgate_engage/src/gate/core.dart';
import 'package:clikgate_engage/src/gate/real_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const String _sha = 'b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9';

/// The headers every call carries, and nothing else, for the context [FakeCore] gives.
Map<String, String> _base({bool json = true}) => {
      'Clikgate-SDK-Key': 'cg_sdk_live_abc',
      'Clikgate-SDK-Version': 'flutter/2.1.8',
      'Clikgate-SDK-Native-Version': 'android/2.1.8',
      'Clikgate-Installation-Id': '0b0e8a3c-1111-4222-8333-444455556666',
      'Clikgate-Engage-Version': Compatibility.engage,
      'Clikgate-Engage-Requires-SDK': Compatibility.sdkMin,
      if (json) 'Accept': 'application/json',
    };

void main() {
  late FakeCore core;
  late FakeTransport transport;
  late MessageHttp http;

  setUp(() {
    core = FakeCore();
    transport = FakeTransport();
    http = MessageHttp(core, transport);
  });

  group('what a call carries', () {
    test('the manifest call: the app, the installation, the add-on, the languages and the tag, and nothing else',
        () async {
      final answer = await http.call('GET', '/v1/sdk/inapp/manifest', query: {
        'app_version': '4.2.0 (17)'
      }, headers: {
        'Clikgate-App-Language': 'yo',
        'Clikgate-App-Languages': 'en-NG,yo,ha',
        'Clikgate-Phone-Language': 'en-NG',
        'If-None-Match': 'W/"abc"',
      });
      expect(answer!.status, 200);
      final sent = transport.sent.single;
      expect(sent.method, 'GET');
      expect(sent.address.toString(), 'https://sdk.example.test/v1/sdk/inapp/manifest?app_version=4.2.0+%2817%29');
      expect(sent.headers, {
        ..._base(),
        'Clikgate-App-Language': 'yo',
        'Clikgate-App-Languages': 'en-NG,yo,ha',
        'Clikgate-Phone-Language': 'en-NG',
        'If-None-Match': 'W/"abc"',
      });
      expect(sent.body, isNull);
      expect(sent.maxBytes, 1 << 20);
    });

    test('the add-on says which version it is and the oldest Clikgate SDK it works with, on every call', () async {
      await http.call('GET', '/v1/sdk/inapp/manifest');
      await http.call('POST', '/v1/sdk/inapp/events', body: utf8.encode('{}'));
      await http.asset(_sha, 1000);
      for (final sent in transport.sent) {
        expect(sent.headers['Clikgate-Engage-Version'], Compatibility.engage);
        expect(sent.headers['Clikgate-Engage-Requires-SDK'], '2.1.8');
        expect(sent.headers['Clikgate-SDK-Version'], 'flutter/2.1.8');
      }
    });

    test('a body is JSON when the caller names no content type', () async {
      await http.call('POST', '/v1/sdk/inapp/events', body: utf8.encode('{"events":[]}'));
      final sent = transport.sent.single;
      expect(sent.headers, {..._base(), 'Content-Type': 'application/json; charset=utf-8'});
      expect(utf8.decode(sent.body!), '{"events":[]}');
    });

    test('a form with a picture keeps the content type it names, given either way', () async {
      const form = 'multipart/form-data; boundary=----clikgate42';
      await http.call('POST', '/v1/sdk/inapp/previews', body: [1, 2, 3], contentType: form);
      await http.call('POST', '/v1/sdk/inapp/previews', body: [1, 2, 3], headers: {'content-type': form});
      await http.call('POST', '/v1/sdk/inapp/previews',
          body: [1, 2, 3], contentType: form, headers: {'Content-Type': 'text/plain'});
      for (final sent in transport.sent) {
        expect(sent.headers, {..._base(), 'Content-Type': form});
      }
    });

    test('a call without a body names no content type', () async {
      await http.call('GET', '/v1/sdk/inapp/manifest');
      expect(transport.sent.single.headers.containsKey('Content-Type'), isFalse);
    });

    test('without a native SDK version there is no header for it', () async {
      core.ctx = const CoreContext(
          apiBaseUrl: 'https://sdk.example.test',
          sdkKey: 'cg_sdk_test_x',
          sdkVersion: 'flutter/2.1.8',
          installationId: 'i-1');
      await http.call('GET', '/v1/sdk/inapp/manifest');
      expect(transport.sent.single.headers, {
        'Clikgate-SDK-Key': 'cg_sdk_test_x',
        'Clikgate-SDK-Version': 'flutter/2.1.8',
        'Clikgate-Installation-Id': 'i-1',
        'Clikgate-Engage-Version': Compatibility.engage,
        'Clikgate-Engage-Requires-SDK': Compatibility.sdkMin,
        'Accept': 'application/json',
      });
    });

    test('nothing a caller adds gets through, except the few headers a call may set', () async {
      await http.call('POST', '/v1/sdk/inapp/report', body: utf8.encode('{}'), headers: {
        'Clikgate-Identity-Token': 'cit_secret',
        'Clikgate-Customer-User-Id': 'customer-42',
        'Authorization': 'Bearer x',
        'Cookie': 'a=b',
        'Clikgate-SDK-Key': 'cg_sdk_live_other',
        'Clikgate-Installation-Id': 'someone-else',
        'Clikgate-Engage-Version': '9.9.9',
        'Accept': 'text/html',
        'X-Anything': '1',
        'clikgate-app-language': 'ha',
      });
      expect(transport.sent.single.headers, {
        ..._base(),
        'Content-Type': 'application/json; charset=utf-8',
        'Clikgate-App-Language': 'ha',
      });
    });

    test('a header that could start a line of its own stops the call', () async {
      expect(await http.call('GET', '/v1/sdk/inapp/manifest', headers: {'Clikgate-App-Language': 'en\r\nX-Evil: 1'}),
          isNull);
      expect(await http.call('GET', '/v1/sdk/inapp/manifest', headers: {'If-None-Match': 'café'}), isNull);
      core.ctx = const CoreContext(
          apiBaseUrl: 'https://sdk.example.test',
          sdkKey: 'key\nX: y',
          sdkVersion: 'flutter/2.1.8',
          installationId: 'i');
      expect(await http.call('GET', '/v1/sdk/inapp/manifest'), isNull);
      expect(transport.sent, isEmpty);
    });

    test('the address is the SDK API\'s own, whatever slashes or path the base ends with', () async {
      core.ctx = const CoreContext(
          apiBaseUrl: 'https://sdk.example.test/api///', sdkKey: 'k', sdkVersion: 'flutter/2.1.8', installationId: 'i');
      await http.call('POST', '/v1/sdk/inapp/pair', body: utf8.encode('{}'));
      expect(transport.sent.single.address.toString(), 'https://sdk.example.test/api/v1/sdk/inapp/pair');
    });

    test('a base address that is no address means no call', () async {
      core.ctx =
          const CoreContext(apiBaseUrl: 'https://[bad', sdkKey: 'k', sdkVersion: 'flutter/2.1.8', installationId: 'i');
      expect(await http.call('GET', '/v1/sdk/inapp/manifest'), isNull);
      expect(transport.sent, isEmpty);
    });
  });

  group('which calls are made at all', () {
    test('only paths of the in-app API, written plainly', () async {
      for (final path in [
        '/v1/sdk/config',
        '/v1/sdk/inapp/',
        '/v1/sdk/inapp/../config',
        '/v1/sdk/inapp/assets/../../x',
        '/v1/sdk/inapp/manifest?x=1',
        '/v1/sdk/inapp/manifest#x',
        '/v1/sdk/inapp//manifest',
        '/v1/sdk/inapp/manifest/',
        'https://evil.example/v1/sdk/inapp/manifest',
        '/v1/sdk/inapp/mani fest',
        '/v1/sdk/inapp/%2e%2e',
      ]) {
        expect(await http.call('GET', path), isNull, reason: path);
      }
      expect(transport.sent, isEmpty);
      expect(core.asked, 0);
    });

    test('while the add-on may not call, nothing is sent and the SDK isn\'t even asked', () async {
      var allowed = false;
      http = MessageHttp(core, transport, allowed: () => allowed);
      expect(await http.call('GET', '/v1/sdk/inapp/manifest'), isNull);
      expect(await http.asset(_sha, 1000), isNull);
      expect(core.asked, 0);
      expect(transport.sent, isEmpty);
      allowed = true;
      expect(await http.call('GET', '/v1/sdk/inapp/manifest'), isNotNull);
      expect(transport.sent, hasLength(1));
    });

    test('when the Clikgate SDK says no call may be made, none is', () async {
      core.ctx = null;
      expect(await http.call('GET', '/v1/sdk/inapp/manifest'), isNull);
      expect(await http.asset(_sha, 1000), isNull);
      expect(core.asked, 2);
      expect(transport.sent, isEmpty);
    });

    test('switched off while the SDK was being asked: still no call', () async {
      var allowed = true;
      http = MessageHttp(core, transport, allowed: () => allowed);
      core.whileAsked = () => allowed = false;
      expect(await http.call('GET', '/v1/sdk/inapp/manifest'), isNull);
      expect(transport.sent, isEmpty);
    });

    test('a call that fails on the way answers null', () async {
      transport.answer = (_) => null;
      expect(await http.call('GET', '/v1/sdk/inapp/manifest'), isNull);
      expect(await http.asset(_sha, 1000), isNull);
    });
  });

  group('answers', () {
    test('an answer that sends the call elsewhere is an error; "nothing changed" is an answer', () async {
      for (final status in [300, 301, 302, 303, 307, 308, 399]) {
        transport.answer = (_) => HttpAnswer(status, Uint8List(0));
        expect(await http.call('GET', '/v1/sdk/inapp/manifest'), isNull, reason: '$status');
        expect(await http.asset(_sha, 1000), isNull, reason: '$status');
      }
      transport.answer = (_) => HttpAnswer(304, Uint8List(0), 'W/"abc"');
      final same = await http.call('GET', '/v1/sdk/inapp/manifest', headers: {'If-None-Match': 'W/"abc"'});
      expect(same!.status, 304);
      expect(same.etag, 'W/"abc"');
    });

    test('a refusal comes back with its status and body', () async {
      transport.answer = (_) => HttpAnswer(403, Uint8List.fromList(utf8.encode('{"error":{"code":"test_keys_only"}}')));
      final refused = await http.call('POST', '/v1/sdk/inapp/previews', body: [0]);
      expect(refused!.status, 403);
      expect(utf8.decode(refused.body), contains('test_keys_only'));
      transport.answer = (_) => HttpAnswer(503, Uint8List(0));
      expect((await http.call('GET', '/v1/sdk/inapp/manifest'))!.status, 503);
    });
  });

  group('an image', () {
    test('is asked for at the address made from its checksum, with the same few headers', () async {
      final picture = blob(1, 300);
      transport.answer = (_) => HttpAnswer(200, picture);
      expect(await http.asset(_sha, 4096), picture);
      final sent = transport.sent.single;
      expect(sent.method, 'GET');
      expect(sent.address.toString(), 'https://sdk.example.test/v1/sdk/inapp/assets/$_sha');
      expect(sent.headers, _base(json: false));
      expect(sent.body, isNull);
      expect(sent.maxBytes, 4096);
    });

    test('anything that isn\'t a checksum is never asked for', () async {
      for (final name in [
        '',
        'abc',
        _sha.toUpperCase(),
        '${_sha}0',
        _sha.substring(1),
        '${_sha.substring(0, 62)}/x',
        '../${_sha.substring(3)}',
        '${_sha.substring(0, 60)}%2e%2e',
        'https://evil.example/$_sha',
      ]) {
        expect(await http.asset(name, 1000), isNull, reason: name);
      }
      expect(transport.sent, isEmpty);
    });

    test('is only the body of a plain success', () async {
      for (final status in [204, 206, 304, 404, 500]) {
        transport.answer = (_) => HttpAnswer(status, blob(2, 10));
        expect(await http.asset(_sha, 1000), isNull, reason: '$status');
      }
    });
  });

  group('with the Clikgate SDK itself, after the app identified its customer', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('com.clikgate/sdk');

    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'getRequestContext') return null;
        // What the SDK hands out once the app called identifyUser with a token
        return <String, Object?>{
          'installationId': 'inst-1',
          'sdkKey': 'cg_sdk_live_abc',
          'environment': 'production',
          'apiBaseUrl': 'https://sdk.example.test',
          'identityToken': 'cit_THE_CUSTOMERS_TOKEN',
          'customerUserId': 'customer-42',
          'sdkVersion': 'flutter/2.1.8',
          'nativeSdkVersion': 'ios/2.1.8',
        };
      });
    });

    tearDown(() =>
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

    test('no call of the add-on carries the customer\'s identity token or customer ID', () async {
      http = MessageHttp(const RealCore(), transport);
      const form = 'multipart/form-data; boundary=x';
      await http.call('GET', '/v1/sdk/inapp/manifest',
          query: {'app_version': '1.0'}, headers: {'Clikgate-App-Language': 'en'});
      await http.call('POST', '/v1/sdk/inapp/events', body: utf8.encode('{"events":[]}'));
      await http.call('POST', '/v1/sdk/inapp/report', body: utf8.encode('{}'));
      await http.call('POST', '/v1/sdk/inapp/arrival', body: utf8.encode('{"click_id":"c"}'));
      await http.call('POST', '/v1/sdk/inapp/pair', body: utf8.encode('{"code":"ABC123"}'));
      await http.call('POST', '/v1/sdk/inapp/previews', body: [1, 2, 3], contentType: form);
      await http.asset(_sha, 1000);
      expect(transport.sent, hasLength(7));
      for (final sent in transport.sent) {
        final where = sent.address.path;
        final text =
            '${sent.address} ${sent.headers} ${sent.body == null ? '' : latin1.decode(sent.body!)}'.toLowerCase();
        expect(text, isNot(contains('cit_the_customers_token')), reason: where);
        expect(text, isNot(contains('customer-42')), reason: where);
        expect(text, isNot(contains('identity')), reason: where);
        expect(text, isNot(contains('customer')), reason: where);
        expect(sent.headers['Clikgate-SDK-Key'], 'cg_sdk_live_abc', reason: where);
        expect(sent.headers['Clikgate-Installation-Id'], 'inst-1', reason: where);
        expect(sent.headers['Clikgate-SDK-Native-Version'], 'ios/2.1.8', reason: where);
        final allowed = {
          'Clikgate-SDK-Key',
          'Clikgate-SDK-Version',
          'Clikgate-SDK-Native-Version',
          'Clikgate-Installation-Id',
          'Clikgate-Engage-Version',
          'Clikgate-Engage-Requires-SDK',
          'Accept',
          'Content-Type',
          'Clikgate-App-Language',
        };
        expect(sent.headers.keys.toSet().difference(allowed), isEmpty, reason: where);
      }
    });
  });
}
