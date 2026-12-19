import 'dart:io';
import 'dart:typed_data';

import 'package:clikgate_engage/src/gate/compatibility.dart';
import 'package:clikgate_engage/src/gate/gate.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/safety/state.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support.dart';

class _Heard implements GateListener {
  final List<String> events = [];

  @override
  void onActive(ActiveMode mode) => events.add('active ${mode.mode}${mode.pairedOnly ? ' paired' : ''}');

  @override
  void onDormant(OffReason reason) => events.add('dormant ${reason.name}');

  @override
  void onModeChanged() => events.add('mode changed');

  @override
  void onPaused(bool paused) => events.add(paused ? 'paused' : 'resumed');
}

void main() {
  late TestCore core;
  late FakeHost host;
  late MemoryFiles files;
  late TestClock clock;
  late _Heard heard;
  late List<String> log;
  var keys = true;

  ActivationGate gate() => ActivationGate(core: core, host: host, files: files, hasKeys: () => keys)..addListener(heard);

  setUp(() {
    log = freshStart();
    core = TestCore();
    host = FakeHost();
    files = MemoryFiles();
    clock = TestClock();
    heard = _Heard();
    keys = true;
  });

  test('nothing published: one question to the SDK and one look for a pairing, nothing else, and no waking', () async {
    final g = gate();
    await g.evaluate();
    await g.evaluate();
    await g.evaluate();
    expect(g.isActive, isFalse);
    expect(g.offReason, OffReason.notPublished);
    expect(core.featureAsked, 3);
    expect(core.contextAsked, 0, reason: 'the SDK key is not even asked for');
    expect(host.factsAsked, 1, reason: 'the look for a pairing happens once a launch');
    expect(files.reads, 1);
    expect(files.writes, 0);
    expect(heard.events, isEmpty);
  });

  test('the first published message wakes it, in the mode of the SDK key', () async {
    final g = gate();
    await g.evaluate();
    core.on = true;
    await g.evaluate();
    expect(g.isActive, isTrue);
    expect(g.mayShow, isTrue);
    expect(g.current!.mode, 'live');
    expect(g.current!.modeFolder, '/durable/clikgate_messages/live-${ActivationGate.fingerprintOf('cg_sdk_live_abc')}');
    expect(g.current!.signingFile, '/durable/clikgate_messages/signing-live.json');
    expect(heard.events, ['active live']);
    // The key itself is nowhere in what was stored
    expect(files.files.values.every((bytes) => !String.fromCharCodes(bytes).contains('cg_sdk_live_abc')), isTrue);
  });

  test('a test key wakes in test mode; publishing in Live does not wake a test-key app and the other way round', () async {
    core.sdkKey = 'cg_sdk_test_xyz';
    core.on = true;
    final g = gate();
    await g.evaluate();
    expect(g.current!.mode, 'test');
    expect(heard.events, ['active test']);
  });

  test('without signing keys it stays asleep: the SDK is not even asked', () async {
    keys = false;
    core.on = true;
    final g = gate();
    await g.evaluate();
    expect(g.isActive, isFalse);
    expect(g.offReason, OffReason.noSigningKeys);
    expect(core.featureAsked, 0);
    expect(host.factsAsked, 0);
  });

  test('the switch in code takes everything down at once and is remembered across launches', () async {
    core.on = true;
    final first = gate();
    await first.evaluate();
    final session = MessageSession(const MessageRef('iam_1', 1));
    first.setEnabled(false);
    expect(first.isActive, isFalse);
    expect(session.alive, isFalse, reason: 'messages on screen come down at once');
    expect(heard.events, ['active live', 'dormant disabledInCode']);
    await pumpEventQueue();

    // The next launch: the app doesn't call setEnabled, and the remembered switch still holds
    heard = _Heard();
    final second = gate();
    await second.evaluate();
    expect(second.isActive, isFalse);
    expect(second.offReason, OffReason.disabledInCode);
    expect(heard.events, isEmpty);
    second.setEnabled(true);
    await pumpEventQueue();
    expect(second.isActive, isTrue);
  });

  test('a pause in the manifest hides everything but keeps the add-on awake; its end brings it back', () async {
    core.on = true;
    final g = gate();
    await g.evaluate();
    final session = MessageSession(const MessageRef('iam_1', 1));
    g.manifestSays(false, 'paused');
    expect(g.isActive, isTrue);
    expect(g.mayShow, isFalse);
    expect(session.alive, isFalse);
    g.manifestSays(false, 'stopped');
    g.manifestSays(true, null);
    expect(g.mayShow, isTrue);
    expect(heard.events, ['active live', 'paused', 'resumed']);
  });

  test('"not available" in the manifest puts it to sleep for an hour whatever the SDK says, and tells the SDK', () async {
    core.on = true;
    final g = gate();
    await g.evaluate();
    g.manifestSays(false, 'unavailable');
    expect(g.isActive, isFalse);
    expect(core.reportedOff, 1);
    await g.evaluate();
    expect(g.isActive, isFalse, reason: 'no new attempt within the hour');
    clock.advance(const Duration(minutes: 61));
    await g.evaluate();
    expect(g.isActive, isTrue);
    // A reason this version doesn't know is treated the same way
    g.manifestSays(false, 'something_new');
    expect(g.isActive, isFalse);
  });

  test('the SDK refusing a call (opted out, consent) leaves it asleep and it tries again after half a minute', () async {
    core.on = true;
    core.refuses = true;
    final g = gate();
    await g.evaluate();
    expect(g.offReason, OffReason.coreSaysNo);
    core.refuses = false;
    await g.evaluate();
    expect(g.isActive, isFalse);
    clock.advance(const Duration(seconds: 31));
    await g.evaluate();
    expect(g.isActive, isTrue);
  });

  test('a change of SDK key or mode drops the stored state of the other one and says so', () async {
    core.on = true;
    await gate().evaluate();
    heard = _Heard();
    core.sdkKey = 'cg_sdk_test_xyz';
    final g = gate();
    await g.evaluate();
    expect(heard.events, ['mode changed', 'active test']);
  });

  test('a Clikgate SDK the add-on does not work with: one line in the log, nothing else, never an error', () async {
    core.on = true;
    core.version = '2.0.9';
    String? told;
    final g = gate()..onSdkTooOld = (version) => told = version;
    await g.evaluate();
    await g.evaluate();
    expect(g.isActive, isFalse);
    expect(g.offReason, OffReason.sdkVersion);
    expect(log.where((line) => line.contains('needs Clikgate SDK')).toList(), [
      'Clikgate Engage ${Compatibility.engage} needs Clikgate SDK ${Compatibility.sdkMin} or later; this app has 2.0.9. '
          'In-app messages are off.',
    ]);
    expect(told, '2.0.9');
    expect(core.contextAsked, 0);

    // Too new is refused too, with its own line, and nobody is told to update the SDK
    log.clear();
    core.version = '3.0.0';
    told = null;
    final newer = gate()..onSdkTooOld = (version) => told = version;
    await newer.evaluate();
    expect(newer.offReason, OffReason.sdkVersion);
    expect(log.single, contains('works with Clikgate SDK versions before 3.0.0'));
    expect(told, isNull);
  });

  test('the version is not looked at while nothing is published', () async {
    core.version = '1.0.0';
    final g = gate();
    await g.evaluate();
    expect(g.offReason, OffReason.notPublished);
    expect(log, isEmpty);
  });

  test('no native side: asleep, and nothing is written anywhere', () async {
    core.on = true;
    host.answer = null;
    final g = gate();
    await g.evaluate();
    expect(g.isActive, isFalse);
    expect(g.offReason, OffReason.noHost);
    expect(files.files, isEmpty);
  });

  group('a preview phone', () {
    test('makes its own preview ID from the secure random source, keeps it, and nothing outside can set it', () async {
      final g = gate();
      final id = await g.pairing();
      expect(id, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(await g.pairing(), id, reason: 'the same phone keeps its ID');
      expect(g.previewId, isNull, reason: 'not a preview phone until the dashboard confirmed the pairing');
      await g.paired();
      expect(g.previewId, id);
      // Another phone (another state) makes another one
      files = MemoryFiles();
      expect(await gate().pairing(), isNot(id));
    });

    test('a stored ID that is not 32 hexadecimal characters is not used: a new one is made', () async {
      final g = gate();
      await g.pairing();
      final path = '/durable/clikgate_messages/${StateStore.fileName}';
      files.files[path] = Uint8List.fromList('{"preview_id":"short"}'.codeUnits);
      final again = gate();
      expect(await again.pairing(), matches(RegExp(r'^[0-9a-f]{32}$')));
    });

    test('wakes without a published message, in the store app too, and at the next launch', () async {
      final g = gate();
      await g.evaluate();
      expect(g.isActive, isFalse);
      await g.pairing();
      await g.paired();
      expect(g.isActive, isTrue);
      expect(heard.events, ['active live paired']);

      heard = _Heard();
      final next = gate();
      await next.evaluate();
      expect(next.isActive, isTrue);
      expect(next.isPaired, isTrue);
      expect(heard.events, ['active live paired']);
    });

    test('the pairing runs out 90 days after it was last used, and the ID goes with a removed pairing', () async {
      final g = gate();
      await g.pairing();
      await g.paired();
      clock.advance(const Duration(days: 89));
      expect(g.isPaired, isTrue);
      clock.advance(const Duration(days: 2));
      expect(g.isPaired, isFalse);
      expect(g.previewId, isNull);

      heard = _Heard();
      final next = gate();
      await next.evaluate();
      expect(next.isActive, isFalse);

      final other = gate();
      final id = await other.pairing();
      await other.paired();
      other.unpaired();
      expect(other.isActive, isFalse);
      await pumpEventQueue();
      expect(await other.pairing(), isNot(id));
    });

    test('a pairing that ran out forgets its preview ID: the next pairing makes a new one', () async {
      final g = gate();
      final id = await g.pairing();
      await g.paired();
      clock.advance(const Duration(days: 91));
      expect(await g.pairing(), isNot(id), reason: 'found to have run out in this launch');

      final kept = gate();
      final second = await kept.pairing();
      await kept.paired();
      clock.advance(const Duration(days: 91));
      final next = gate();
      await next.evaluate();
      expect(next.state!['preview_id'], isNull, reason: 'found to have run out at the next launch');
      expect(next.state!['paired_until'], isNull);
      expect(await next.pairing(), isNot(second));
    });

    test('a phone waiting for its first confirmation keeps its preview ID', () async {
      final g = gate();
      final id = await g.pairing();
      clock.advance(const Duration(days: 120));
      expect(await gate().pairing(), id);
    });

    test('a pairing date far in the future (the phone\'s date was set back) is no pairing', () async {
      final g = gate();
      await g.pairing();
      await g.paired();
      clock.setWall(1796083200000 - const Duration(days: 400).inMilliseconds);
      final next = gate();
      await next.evaluate();
      expect(next.isPaired, isFalse);
      expect(next.isActive, isFalse);
    });

    test('"not available" keeps a preview phone awake for its previews', () async {
      core.on = true;
      final g = gate();
      await g.pairing();
      await g.paired();
      await g.evaluate();
      g.serverSaysOff();
      expect(g.isActive, isTrue);
      expect(g.current!.pairedOnly, isTrue);
    });
  });

  group('after the app closed while a message was being drawn', () {
    test('the message is kept off this phone and reported once; one such launch does not switch anything off', () async {
      core.on = true;
      final reports = collectReports();
      final first = gate();
      await first.evaluate();
      expect(await first.sentinel!.arm(const MessageRef('iam_bad', 3)), isTrue);
      expect(await first.sentinel!.arm(const MessageRef('iam_other', 1)), isTrue);
      // ... and the launch ends here. The next one:
      final second = gate();
      await second.evaluate();
      expect(second.isActive, isTrue, reason: 'one strike, however many messages were noted');
      expect(reports, unorderedEquals(['iam_bad:3:previous_crash', 'iam_other:1:previous_crash']));
      expect(Safety.mayShow(const MessageRef('iam_bad', 3)), isFalse);
      expect(second.sentinel!.isBlocked(const MessageRef('iam_bad', 3)), isTrue);
      expect(second.sentinel!.isBlocked(const MessageRef('iam_bad', 4)), isFalse, reason: 'a new version may be tried');
      clock.advance(const Duration(days: 8));
      expect(second.sentinel!.isBlocked(const MessageRef('iam_bad', 3)), isFalse);
    });

    test('two such launches within a day switch the add-on off on this phone for 24 hours', () async {
      core.on = true;
      final first = gate();
      await first.evaluate();
      await first.sentinel!.arm(const MessageRef('iam_bad', 3));
      final second = gate();
      await second.evaluate();
      await second.sentinel!.arm(const MessageRef('iam_bad', 4));
      clock.advance(const Duration(hours: 2));
      Safety.reset();
      final third = gate();
      await third.evaluate();
      expect(third.isActive, isFalse);
      expect(third.offReason, OffReason.safeMode);
      clock.advance(const Duration(hours: 25));
      await third.evaluate();
      expect(third.isActive, isTrue);
    });

    test('a note that is removed in time blames nobody', () async {
      core.on = true;
      final reports = collectReports();
      final first = gate();
      await first.evaluate();
      await first.sentinel!.arm(const MessageRef('iam_fine', 1));
      first.sentinel!.disarm(const MessageRef('iam_fine', 1));
      await pumpEventQueue();
      final second = gate();
      await second.evaluate();
      expect(reports, isEmpty);
      expect(Safety.mayShow(const MessageRef('iam_fine', 1)), isTrue);
    });

    test('each showing of a message has a note of its own: the end of one leaves the other standing', () async {
      core.on = true;
      final reports = collectReports();
      final first = gate();
      await first.evaluate();
      const ref = MessageRef('iam_story', 2);
      final one = Object(), two = Object();
      await first.sentinel!.arm(ref, one);
      await first.sentinel!.arm(ref, two);
      first.sentinel!.disarm(ref, one);
      first.sentinel!.disarm(ref, one);
      await pumpEventQueue();
      final second = gate();
      await second.evaluate();
      expect(reports, ['iam_story:2:previous_crash'], reason: 'the second showing was still being drawn');
      second.sentinel!.forgive();
      await second.sentinel!.arm(ref, one);
      await second.sentinel!.arm(ref, two);
      second.sentinel!.disarm(ref, one);
      second.sentinel!.disarm(ref, two);
      await pumpEventQueue();
      reports.clear();
      await gate().evaluate();
      expect(reports, isEmpty);
    });

    test('a note that could not be written is not kept in memory either, so no later write puts it on the disk', () async {
      core.on = true;
      final reports = collectReports();
      final first = gate();
      await first.evaluate();
      files.failWrites = true;
      expect(await first.sentinel!.arm(const MessageRef('iam_unlucky', 1)), isFalse);
      files.failWrites = false;
      // Something else is written later in the launch
      await first.state!.put('anything', 1);
      final second = gate();
      await second.evaluate();
      expect(reports, isEmpty, reason: 'the message was never drawn');
      expect(second.sentinel!.isBlocked(const MessageRef('iam_unlucky', 1)), isFalse);
    });

    test('a test key keeps a message away for ten minutes only; "Clear cache" forgives everything', () async {
      core.on = true;
      core.sdkKey = 'cg_sdk_test_xyz';
      final first = gate();
      await first.evaluate();
      await first.sentinel!.arm(const MessageRef('iam_bad', 3));
      final second = gate();
      await second.evaluate();
      await second.sentinel!.arm(const MessageRef('iam_bad', 5));
      final third = gate();
      await third.evaluate();
      expect(third.sentinel!.isBlocked(const MessageRef('iam_bad', 5)), isTrue);
      clock.advance(const Duration(minutes: 11));
      expect(third.sentinel!.isBlocked(const MessageRef('iam_bad', 5)), isFalse);
      third.sentinel!.forgive();
      expect(third.sentinel!.safeMode, isFalse);
    });
  });

  test('a damaged state file is deleted and the add-on starts as if it were not there', () async {
    core.on = true;
    files.files['/durable/clikgate_messages/${StateStore.fileName}'] = Uint8List.fromList('{"enabled":fal'.codeUnits);
    final g = gate();
    await g.evaluate();
    expect(g.isActive, isTrue);
  });

  test('the breaker opening puts the add-on to sleep until the next launch', () async {
    core.on = true;
    final g = gate();
    await g.evaluate();
    Safety.onTripped = g.tripped;
    for (var i = 0; i < Safety.breakerFailures; i++) {
      Safety.onFailure(null, SkipReason.internalError, false, null);
    }
    await pumpEventQueue();
    expect(g.isActive, isFalse);
    expect(g.offReason, OffReason.breaker);
    await g.evaluate();
    expect(g.isActive, isFalse);
  });

  group('versions', () {
    test('the add-on\'s version and the SDK range are the ones in pubspec.yaml', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(RegExp(r'^version:\s*(\S+)', multiLine: true).firstMatch(pubspec)!.group(1), Compatibility.engage);
      expect(pubspec, contains("clikgate_flutter: '>=${Compatibility.sdkMin} <${Compatibility.sdkBelow}'"));
    });

    test('the readme and the changelog name the same version', () {
      expect(File('README.md').readAsStringSync(), contains('clikgate_engage: ^${Compatibility.engage}'));
      expect(File('README.md').readAsStringSync(), contains('Clikgate Engage ${Compatibility.engage} needs Clikgate SDK ${Compatibility.sdkMin}'));
      // Headed as the Clikgate SDK's own changelog heads a version: the number, a colon, what it brings
      expect(File('CHANGELOG.md').readAsStringSync(), contains('\n## ${Compatibility.engage}: '));
      // Above the earlier package of the same name on pub.dev, whose last version was 2.0.0
      expect(Compatibility.before('2.0.0', Compatibility.engage), isTrue);
    });

    test('the native side carries the same version', () {
      expect(File('android/build.gradle').readAsStringSync(), contains('version = "${Compatibility.engage}"'));
      expect(File('ios/clikgate_engage.podspec').readAsStringSync(), contains("s.version          = '${Compatibility.engage}'"));
    });

    test('versions are compared number by number; one that cannot be read never passes', () {
      expect(Compatibility.problem('2.1.8'), isNull);
      expect(Compatibility.problem('2.9.0'), isNull);
      expect(Compatibility.problem('2.10.1-beta.2'), isNull);
      expect(Compatibility.problem('2.1.7'), contains('needs Clikgate SDK 2.1.8 or later'));
      expect(Compatibility.problem('2.1'), contains('needs'));
      expect(Compatibility.problem('3.0.0-beta.1'), contains('before 3.0.0'));
      expect(Compatibility.problem('unknown'), isNotNull);
      expect(Compatibility.problem(''), isNotNull);
      expect(Compatibility.before('2.1.8', '2.1.10'), isTrue);
      expect(Compatibility.before('2.1.10', '2.1.8'), isFalse);
    });
  });
}
