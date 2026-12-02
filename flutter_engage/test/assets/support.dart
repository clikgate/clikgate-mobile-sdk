import 'dart:typed_data';

import 'package:clikgate_engage/src/assets/http.dart';
import 'package:clikgate_engage/src/gate/core.dart';
import 'package:clikgate_engage/src/safety/files.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/trust/bytes.dart';
import 'package:clikgate_engage/src/trust/hash.dart';

/// The package's files, kept in memory: a path to its bytes.
class MemoryFiles extends MsgFiles {
  final Map<String, Uint8List> files = {};

  /// When true, nothing can be written (a full or broken disk).
  bool failWrites = false;

  /// How many files were read and written.
  int reads = 0;
  int writes = 0;

  /// While set, nothing that is read comes back (a disk that hangs).
  Future<void>? stuck;

  @override
  Future<Uint8List?> read(String path, int max) async {
    reads++;
    final wait = stuck;
    if (wait != null) await wait;
    final bytes = files[path];
    return bytes == null || bytes.length > max ? null : Uint8List.fromList(bytes);
  }

  @override
  Future<bool> write(String path, List<int> bytes) async {
    if (failWrites) return false;
    writes++;
    files[path] = Uint8List.fromList(bytes);
    return true;
  }

  @override
  Future<void> remove(String path) async => files.remove(path);

  @override
  Future<Map<String, int>> list(String folder) async {
    final out = <String, int>{};
    final prefix = '$folder/';
    files.forEach((path, bytes) {
      if (path.startsWith(prefix) && !path.substring(prefix.length).contains('/')) {
        out[path.substring(prefix.length)] = bytes.length;
      }
    });
    return out;
  }

  @override
  Future<void> removeAll(String folder) async => files.removeWhere((path, _) => path.startsWith('$folder/'));
}

/// The Clikgate SDK as the add-on sees it.
class FakeCore implements CoreAccess {
  CoreContext? ctx = const CoreContext(
    apiBaseUrl: 'https://sdk.example.test',
    sdkKey: 'cg_sdk_live_abc',
    sdkVersion: 'flutter/2.1.8',
    nativeSdkVersion: 'android/2.1.8',
    installationId: '0b0e8a3c-1111-4222-8333-444455556666',
  );

  int asked = 0;
  void Function()? whileAsked;

  @override
  String get sdkVersion => '2.1.8';

  @override
  Future<bool> featureOn() async => true;

  @override
  Future<CoreContext?> context() async {
    asked++;
    whileAsked?.call();
    return ctx;
  }

  @override
  void reportOff() {}

  @override
  Future<Map<String, String>> attribution() async => const {};
}

/// One request as it would have gone out.
class Sent {
  Sent(this.method, this.address, this.headers, this.body, this.maxBytes);

  final String method;
  final Uri address;
  final Map<String, String> headers;
  final List<int>? body;
  final int maxBytes;
}

/// A transport that sends nothing: it keeps what it was asked to send and answers what the test says.
class FakeTransport implements MessageTransport {
  final List<Sent> sent = [];
  HttpAnswer? Function(Sent request) answer = (_) => HttpAnswer(200, Uint8List(0));

  @override
  Future<HttpAnswer?> send(
      String method, Uri address, Map<String, String> headers, List<int>? body, int maxBytes) async {
    final request = Sent(method, address, Map.of(headers), body, maxBytes);
    sent.add(request);
    return answer(request);
  }
}

/// [length] bytes that differ for every [seed]: a stand-in for an image file.
Uint8List blob(int seed, int length) {
  final out = Uint8List(length);
  var state = seed * 2654435761 + 12345;
  for (var i = 0; i < length; i++) {
    state = (state * 1103515245 + 12345) & 0x7fffffff;
    out[i] = state >> 16;
  }
  return out;
}

String shaOf(List<int> bytes) => Bytes.hex(Sha256.of(bytes));

/// What was reported as `inapp_render_skipped`, as `message:version:reason`.
List<String> collectReports() {
  final out = <String>[];
  Safety.setReporter((MessageRef ref, SkipReason reason, String? detail) => out.add('${ref.key}:${reason.code}'));
  return out;
}
