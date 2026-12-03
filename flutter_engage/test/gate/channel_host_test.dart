import 'package:clikgate_engage/src/features/pairing.dart';
import 'package:clikgate_engage/src/gate/host.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The phone's model as the native side names it reaches a pairing as it is: on an iOS simulator the native side
/// gives the model it stands for (`SIMULATOR_MODEL_IDENTIFIER`), never the Mac's processor, and "iPhone" when
/// it knows neither.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.clikgate/engage_messages');

  Future<String?> modelAs(String model) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'facts') return null;
      return <String, Object?>{
        'platform': 'ios',
        'identifier': 'com.example.app',
        'durable': '/durable',
        'cache': '/cache',
        'lowMemory': false,
        'model': model,
        'system': '18.2',
      };
    });
    return Pairing.modelOf((await const ChannelHost().facts())?.model);
  }

  tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

  test('a simulator\'s model, a phone\'s, and the fallback go out as the device model', () async {
    expect(await modelAs('iPhone16,1'), 'iPhone16,1');
    expect(await modelAs('iPhone15,2'), 'iPhone15,2');
    expect(await modelAs('iPhone'), 'iPhone');
  });
}
