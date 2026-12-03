import 'package:clikgate_engage/src/gate/core.dart';
import 'package:clikgate_engage/src/gate/host.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/log.dart';
import 'package:clikgate_engage/src/safety/work.dart';

export 'assets/support.dart';

/// The Clikgate SDK as the add-on sees it, with every answer in the test's hands.
class TestCore implements CoreAccess {
  bool on = false;
  String version = '2.1.8';
  String sdkKey = 'cg_sdk_live_abc';
  bool refuses = false;
  int featureAsked = 0;
  int contextAsked = 0;
  int reportedOff = 0;

  @override
  String get sdkVersion => version;

  @override
  Future<bool> featureOn() async {
    featureAsked++;
    return on;
  }

  @override
  Future<CoreContext?> context() async {
    contextAsked++;
    if (refuses) return null;
    return CoreContext(
      apiBaseUrl: 'https://sdk.example.test',
      sdkKey: sdkKey,
      sdkVersion: 'flutter/$version',
      nativeSdkVersion: 'android/$version',
      installationId: '0b0e8a3c-1111-4222-8333-444455556666',
    );
  }

  @override
  void reportOff() => reportedOff++;

  /// The link that brought the person last, as the SDK names it.
  Map<String, String> link = {};
  int linkAsked = 0;

  @override
  Future<Map<String, String>> attribution() async {
    linkAsked++;
    return link;
  }

  /// The programmes the share sheet was asked for (null: the default one), when a test gives [invite] to the
  /// add-on as the app's way to the referral share sheet.
  final List<String?> invited = [];
  bool shares = true;

  Future<bool> invite(String? programId) async {
    invited.add(programId);
    if (!shares) throw StateError('nothing to share');
    return true;
  }
}

/// The phone as the add-on's native side describes it.
class FakeHost implements HostPlatform {
  HostFacts? answer = const HostFacts(
    platform: 'android',
    identifier: 'com.example.app',
    durable: '/durable',
    cache: '/cache',
    model: 'Test Phone 1',
    system: '15',
  );
  int free = 1 << 30;
  int net = 2;
  int factsAsked = 0;
  List<String> schemes = ['example'];
  final List<String> opened = [];
  bool opens = true;

  @override
  Future<HostFacts?> facts() async {
    factsAsked++;
    return answer;
  }

  @override
  Future<int> freeBytes() async => free;

  @override
  Future<int> network() async => net;

  @override
  Future<bool> ownsScheme(String scheme) async => schemes.contains(scheme);

  @override
  Future<bool> open(OpenHow how, String address) async {
    opened.add('${how.name} $address');
    return opens;
  }

  /// Seconds east of UTC by zone; a zone that isn't here isn't known to the phone.
  final Map<String, int> zones = {'Africa/Lagos': 3600, 'UTC': 0};

  @override
  Future<int?> zoneOffset(String zone, int atMs) async => zones[zone];

  final List<String> logged = [];

  @override
  Future<void> log(String line) async => logged.add(line);
}

/// Both clocks in the test's hands: `advance` moves them together.
class TestClock {
  TestClock({int wallMs = 1796083200000}) : _wall = wallMs {
    MsgClock.micros = () => _micros;
    MsgClock.wallMs = () => _wall;
  }

  int _micros = 1000000;
  int _wall;

  void advance(Duration by) {
    _micros += by.inMicroseconds;
    _wall += by.inMilliseconds;
  }

  /// The date alone (somebody set the phone's date).
  void setWall(int ms) => _wall = ms;
}

/// Everything the package keeps in statics, as at launch. Call in `setUp`.
List<String> freshStart() {
  final lines = <String>[];
  Safety.reset();
  MainBudget.reset();
  MsgClock.reset();
  Faults.hook = null;
  Work.inline = true;
  MsgLog.sink = lines.add;
  return lines;
}
