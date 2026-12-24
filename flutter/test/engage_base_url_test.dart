import 'package:clikgate_flutter/src/engage/client.dart' show secureOrThisDevice;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('https, or plain http to this device itself by a whole loopback address or the name localhost', () {
    for (final address in [
      'https://sdk.clikgate.com/v1',
      'https://127.example.com',
      'http://localhost:8000/v1',
      'http://LOCALHOST/v1',
      'http://[::1]:8000',
      'http://127.0.0.1',
      'http://127.0.0.1:8000/v1',
      'http://127.255.255.254/x',
    ]) {
      expect(secureOrThisDevice(Uri.parse(address)), isTrue, reason: address);
    }
    for (final address in [
      'http://sdk.clikgate.com/v1',
      'http://127.example.com',
      'http://127.example.com:8000/v1',
      'http://127.0.0.1.evil.example/x',
      'http://127.1.example',
      'http://127.0.0.256',
      'http://127.0.0',
      'http://10.0.2.2:8000',
      'http://localhost.example.com',
      'ftp://127.0.0.1/x',
    ]) {
      expect(secureOrThisDevice(Uri.parse(address)), isFalse, reason: address);
    }
  });
}
