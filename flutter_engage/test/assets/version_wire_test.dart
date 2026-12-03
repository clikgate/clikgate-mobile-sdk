import 'dart:convert';
import 'dart:io';

import 'package:clikgate_engage/src/assets/http.dart';
import 'package:clikgate_engage/src/features/version.dart';
import 'package:clikgate_engage/src/gate/core.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Clikgate SDK as an app has it, with keys and IDs as long as real ones.
class _Core implements CoreAccess {
  _Core(this.base);

  final String base;

  @override
  String get sdkVersion => '2.1.8';

  @override
  Future<bool> featureOn() async => true;

  @override
  Future<CoreContext?> context() async => CoreContext(
        apiBaseUrl: base,
        sdkKey: 'cg_sdk_live_${'k' * 40}',
        sdkVersion: 'flutter/2.1.8',
        nativeSdkVersion: 'android/2.1.8',
        installationId: '0b0e8a3c-1111-4222-8333-444455556666',
      );

  @override
  void reportOff() {}

  @override
  Future<Map<String, String>> attribution() async => const {};
}

/// "Has anything changed?" on a real socket: what goes over the wire, counted byte by byte.
void main() {
  test('a "nothing changed" version check is at most 0.5 KB each way, and reuses its connection', () async {
    final body = utf8.encode(jsonEncode(
        {'version': 'v' * 32, 'min_interval_seconds': null, 'server_time': '2026-12-02T20:30:00Z'}));
    // The answer as the API sends it: its few headers and the body
    final answer = utf8.encode('HTTP/1.1 200 OK\r\n'
        'date: Wed, 02 Dec 2026 20:30:00 GMT\r\n'
        'content-type: application/json\r\n'
        'content-length: ${body.length}\r\n'
        'etag: "${'v' * 32}"\r\n'
        'cache-control: max-age=30\r\n'
        '\r\n');
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final requests = <int>[];
    var connections = 0;
    server.listen((socket) {
      connections++;
      final seen = <int>[];
      socket.listen((chunk) {
        seen.addAll(chunk);
        final text = latin1.decode(seen);
        final end = text.indexOf('\r\n\r\n');
        if (end < 0) return;
        requests.add(end + 4);
        seen.removeRange(0, end + 4);
        socket
          ..add(answer)
          ..add(body);
      });
    });
    final transport = IoTransport();
    final http = MessageHttp(_Core('http://127.0.0.1:${server.port}'), transport);
    for (var i = 0; i < 2; i++) {
      final got = await http.call('GET', '${MessageHttp.prefix}version',
          headers: {'X-Clikgate-Check-Interval': '180'}, maxBytes: 4096);
      expect(got?.status, 200);
      expect(VersionCheck.read(got!.body)?['version'], 'v' * 32);
    }
    transport.close();
    await server.close();
    final answered = answer.length + body.length;
    // ignore: avoid_print
    print('version check on the wire: request ${requests.first} bytes, answer $answered bytes');
    expect(answered, lessThanOrEqualTo(512));
    expect(requests, hasLength(2));
    expect(requests.every((bytes) => bytes <= 512), isTrue, reason: '$requests');
    expect(connections, 1, reason: 'the second check reuses the connection');
  });
}
