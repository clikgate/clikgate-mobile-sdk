// The rules the add-on's own code keeps, checked over every file under lib/: what it may import, and which
// things are done in one place only (the network, files, the platform channel, isolates, timers, the clocks,
// the log, the app-wide error hooks, decoding a picture). Run from the package folder:
//   dart run tool/check_safety_rules.dart
// The same check runs with the tests (test/safety/rules_test.dart).
import 'dart:io';

class Rule {
  const Rule(this.what, this.pattern, [this.only = const []]);

  /// What the rule keeps, as it is printed when it is broken.
  final String what;
  final String pattern;

  /// The files (under lib/src) that may do it; none: nothing may.
  final List<String> only;
}

const List<Rule> rules = [
  Rule('only Flutter itself and the Clikgate SDK are imported', r'''^\s*(import|export)\s+'package:(?!flutter/|clikgate_flutter/)'''),
  Rule('the Clikgate SDK is reached in one place (and its referral features in a library an app asks for)',
      r'package:clikgate_flutter/', ['gate/real_core.dart', 'public/referral_invite.dart']),
  Rule('no Material or Cupertino library (the add-on brings neither into an app)', r'package:flutter/(material|cupertino)\.dart'),
  Rule('no code is loaded or run, no web view, no native memory',
      r'dart:mirrors|dart:ffi|dart:html|dart:js|Isolate\.spawnUri|Function\.apply|WebView|noSuchMethod'),
  Rule('isolates are started in one place, with a time limit', r"Isolate\.spawn\(|'dart:isolate'", ['safety/work.dart']),
  Rule('one way to the network', r'HttpClient\(|\bSocket\b|WebSocket|RawSocket|RawDatagramSocket', ['assets/transport.dart']),
  Rule('dart:io only for files and the one HTTP client', r"'dart:io'", ['assets/transport.dart', 'safety/files.dart']),
  Rule('files are touched in one place', r'\bFile\(|\bDirectory\(|\bLink\(', ['safety/files.dart']),
  Rule('one platform channel', r'MethodChannel\(|EventChannel\(|BasicMessageChannel\(', ['gate/host.dart']),
  Rule('widget states change only through the guarded update', r'\bsetState\(', ['view/guarded.dart']),
  Rule('timers and waits go through the guard',
      r'\bTimer\(|Timer\.periodic\(|Timer\.run\(|Future(<[^>]*>)?\.delayed\(|scheduleMicrotask\(',
      ['safety/guard.dart', 'safety/work.dart', 'image/decoder.dart', 'runtime/pipeline.dart']),
  Rule('zones are made by the guard, and once around what a tap sets off', r'runZonedGuarded\(|runZoned\(',
      ['safety/guard.dart', 'runtime/runtime.dart']),
  Rule('nothing is printed', r'(^|[^\w.])print\(|debugPrint\('),
  Rule('one way to the log', r"developer\.log\(|'dart:developer'", ['safety/log.dart']),
  Rule('the clocks are read in one place', r'DateTime\.now\(\)|\bStopwatch\(|DateTime\.timestamp\(', ['safety/clock.dart']),
  Rule('random values come from the system\'s secure source', r'\bRandom\('),
  Rule('the app-wide error hooks are set in one place', r'FlutterError\.onError\s*=[^=]|ErrorWidget\.builder\s*=[^=]',
      ['view/guarded.dart']),
  Rule('no big integers (they would cost every app tens of kilobytes)', r'\bBigInt\b'),
  Rule('a message is never a page of the app\'s navigator',
      r'Navigator\.(of|maybeOf|push|pop)|showDialog\(|showModalBottomSheet\(|showGeneralDialog\(|PageRouteBuilder'),
  Rule('pictures come from the checked store, never from an address, a file or the app\'s assets',
      r'Image\.(network|asset|file|memory)\(|NetworkImage|AssetImage|FileImage|MemoryImage|precacheImage|decodeImageFromList'),
  Rule('a picture is decoded in one place, within the memory limits', r'ImageDescriptor|instantiateImageCodec',
      ['image/decoder.dart']),
  Rule('the display listener is told through the guard', r'\bdisplay[?!]\.'),
  Rule('a painter that isn\'t the guarded one guards itself', r'extends CustomPainter',
      ['view/guarded.dart', 'host/overlay.dart', 'carousel/carousel.dart']),
  Rule('the overlay\'s entries are made once, in the host widget', r'OverlayEntry\(|Overlay\.of\(|OverlayPortal',
      ['host/overlay.dart']),
  Rule('nothing is put into the overlay or taken out of it while the app runs',
      r'[oO]verlay[\w.!?]*\.(insert|insertAll|rearrange)\('),
];

/// Every line under [lib] that breaks a rule, as `file:line: rule`.
List<String> violations(Directory lib) {
  final found = <String>[];
  final files = lib.listSync(recursive: true).whereType<File>().where((file) => file.path.endsWith('.dart')).toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final file in files) {
    final name = file.path.substring(lib.path.length + 1).replaceAll(r'\', '/');
    // Generated tables hold data, no code of their own
    if (name.endsWith('.g.dart')) continue;
    final short = name.startsWith('src/') ? name.substring(4) : name;
    final lines = file.readAsLinesSync();
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i];
      final trimmed = line.trimLeft();
      if (trimmed.startsWith('//') || trimmed.startsWith('*') || trimmed.startsWith('/*')) continue;
      final comment = line.indexOf(' // ');
      if (comment >= 0) line = line.substring(0, comment);
      for (final rule in rules) {
        if (rule.only.contains(short)) continue;
        if (RegExp(rule.pattern).hasMatch(line)) found.add('lib/$name:${i + 1}: ${rule.what}');
      }
    }
  }
  return found;
}

void main() {
  final broken = violations(Directory('lib'));
  if (broken.isEmpty) {
    stdout.writeln('Safety rules kept (${rules.length} rules).');
    return;
  }
  broken.forEach(stderr.writeln);
  stderr.writeln('${broken.length} line(s) break the safety rules.');
  exitCode = 1;
}
