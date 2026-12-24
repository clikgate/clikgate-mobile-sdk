import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clikgate_engage/src/assets/transport.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:flutter_test/flutter_test.dart';

/// The real transport against a real server on this machine's own loopback address. No test here starts the
/// widget test binding: it would replace the system's HTTP client.
void main() {
  late HttpServer server;
  late Uri base;
  late IoTransport transport;
  final seen = <String>[];

  setUp(() async {
    HttpOverrides.global = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://127.0.0.1:${server.port}');
    transport = IoTransport(wait: const Duration(milliseconds: 400));
    seen.clear();
  });

  tearDown(() async {
    transport.close();
    await server.close(force: true);
    MsgClock.reset();
  });

  void serve(FutureOr<void> Function(HttpRequest request) handler) {
    server.listen((request) async {
      seen.add('${request.method} ${request.uri}');
      await handler(request);
    });
  }

  test('a call sends its method, headers and body, and brings back the status, the body and the tag', () async {
    late Map<String, String> headers;
    late String body;
    serve((request) async {
      headers = {};
      request.headers.forEach((name, values) => headers[name] = values.join(','));
      body = await utf8.decodeStream(request);
      request.response
        ..statusCode = 201
        ..headers.set(HttpHeaders.etagHeader, 'W/"v7"')
        ..write('{"ok":true}');
      await request.response.close();
    });
    final answer = await transport.send(
      'POST',
      base.replace(path: '/v1/sdk/inapp/events', queryParameters: {'a': '1'}),
      {'Clikgate-SDK-Key': 'cg_sdk_test_k', 'Content-Type': 'application/json; charset=utf-8'},
      utf8.encode('{"events":[]}'),
      1024,
    );
    expect(answer!.status, 201);
    expect(utf8.decode(answer.body), '{"ok":true}');
    expect(answer.etag, 'W/"v7"');
    expect(seen, ['POST /v1/sdk/inapp/events?a=1']);
    expect(headers['clikgate-sdk-key'], 'cg_sdk_test_k');
    expect(headers['content-type'], 'application/json; charset=utf-8');
    expect(headers['content-length'], '13');
    expect(body, '{"events":[]}');
  });

  test('an answer without a tag has none; an empty answer is an empty body', () async {
    serve((request) async {
      request.response.statusCode = 304;
      await request.response.close();
    });
    final answer = await transport.send('GET', base.replace(path: '/x'), const {}, null, 10);
    expect(answer!.status, 304);
    expect(answer.body, isEmpty);
    expect(answer.etag, isNull);
  });

  test('an answer that says it is larger than the limit isn\'t read', () async {
    serve((request) async {
      request.response
        ..contentLength = 2000
        ..add(List.filled(2000, 7));
      await request.response.close();
    });
    expect(await transport.send('GET', base.replace(path: '/big'), const {}, null, 1999), isNull);
    // At the limit it is taken whole
    final whole = await transport.send('GET', base.replace(path: '/big'), const {}, null, 2000);
    expect(whole!.body, hasLength(2000));
  });

  test('an answer that grows past the limit without saying its length is dropped where it passes it', () async {
    serve((request) async {
      request.response.bufferOutput = false;
      for (var i = 0; i < 50; i++) {
        request.response.add(List.filled(1000, i));
        await request.response.flush();
      }
      await request.response.close();
    });
    expect(await transport.send('GET', base.replace(path: '/stream'), const {}, null, 4096), isNull);
  });

  test('an answer that sends the call elsewhere comes back as it is: the other address is never asked', () async {
    serve((request) async {
      if (request.uri.path == '/first') {
        request.response
          ..statusCode = 302
          ..headers.set(HttpHeaders.locationHeader, '/second');
      } else {
        request.response.write('followed');
      }
      await request.response.close();
    });
    final answer = await transport.send('GET', base.replace(path: '/first'), const {}, null, 1024);
    expect(answer!.status, 302);
    expect(seen, ['GET /first']);
  });

  test('a server that goes silent in the middle of its answer ends the call', () async {
    final hold = Completer<void>();
    serve((request) async {
      request.response.bufferOutput = false;
      request.response.add([1, 2, 3]);
      await request.response.flush();
      await hold.future;
    });
    final watch = Stopwatch()..start();
    expect(await transport.send('GET', base.replace(path: '/stall'), const {}, null, 1024), isNull);
    expect(watch.elapsedMilliseconds, lessThan(5000));
    hold.complete();
  });

  test('a server that never answers ends the call when the call\'s whole time is up', () async {
    final hold = Completer<void>();
    serve((request) => hold.future);
    // The call's own time runs on the clock the package reads: here more than a minute passes between two
    // looks at it, so the time is up the first time the call asks how much is left
    var now = 0;
    MsgClock.micros = () => now += 70 * 1000 * 1000;
    final watch = Stopwatch()..start();
    expect(await transport.send('GET', base.replace(path: '/never'), const {}, null, 1024), isNull);
    expect(watch.elapsedMilliseconds, lessThan(5000));
    hold.complete();
  });

  test('an answer that comes a little at a time is given up on when the call\'s whole time is up', () async {
    var now = 0;
    MsgClock.micros = () => now;
    final second = Completer<void>();
    serve((request) async {
      request.response.bufferOutput = false;
      request.response.add([1]);
      await request.response.flush();
      await second.future;
      request.response.add([2]);
      await request.response.close();
    });
    final call = transport.send('GET', base.replace(path: '/drip'), const {}, null, 1024);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    // A minute later by the package's clock, the next piece arrives
    now = 61 * 1000 * 1000;
    second.complete();
    expect(await call, isNull);
  });

  test('nothing listens at the address: no answer, no error', () async {
    final port = server.port;
    await server.close(force: true);
    expect(await transport.send('GET', Uri.parse('http://127.0.0.1:$port/x'), const {}, null, 10), isNull);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  });

  test('a header that can\'t be a header ends the call before anything is sent', () async {
    serve((request) => request.response.close());
    expect(await transport.send('GET', base.replace(path: '/x'), {'X-A': 'a\r\nB: c'}, null, 10), isNull);
    expect(seen, isEmpty);
  });

  test('only https, or plain http to the phone itself by its loopback address or the name localhost', () async {
    expect(IoTransport.reachable(Uri.parse('https://sdk.clikgate.com/v1/sdk/inapp/manifest')), isTrue);
    for (final address in [
      'http://127.0.0.1',
      'http://127.0.0.1/x',
      'http://127.0.0.1:8000/x',
      'http://[::1]',
      'http://[::1]:8000/x',
      'http://localhost:8000',
      'http://localhost:8000/x',
      'http://LOCALHOST.:8000',
      'http://LocalHost/x',
      'http://localhost./x',
    ]) {
      expect(IoTransport.reachable(Uri.parse(address)), isTrue, reason: address);
    }
    for (final address in [
      'http://sdk.clikgate.com/x',
      'http://192.168.1.10/x',
      // Another name, or the computer an emulator runs on, is not the phone itself
      'http://10.0.2.2',
      'http://10.0.2.2:8000/x',
      'http://0.0.0.0/x',
      'http://127.0.0.1.evil.example/x',
      'http://127.example.com/x',
      'http://127.evil.example:8000',
      'http://127.1.example/x',
      'http://localhost.evil.example/x',
      'http://localhost.example.com',
      'http://localhost.example.com:8000/x',
      'http://mylocalhost',
      'http://mylocalhost:8000/x',
      'http://localhost-dev/x',
      'http://localhost../x',
      'ftp://localhost/x',
      'file:///etc/hosts',
      'https://user:secret@sdk.clikgate.com/x',
      'http://user@localhost/x',
      '/v1/sdk/inapp/manifest',
      'https:///x',
    ]) {
      expect(IoTransport.reachable(Uri.parse(address)), isFalse, reason: address);
    }
    // And such a call is never made
    serve((request) => request.response.close());
    expect(await transport.send('GET', Uri.parse('http://192.168.1.10:${server.port}/x'), const {}, null, 10), isNull);
    expect(await transport.send('GET', Uri.parse('ftp://127.0.0.1:${server.port}/x'), const {}, null, 10), isNull);
    expect(seen, isEmpty);
  });
}
