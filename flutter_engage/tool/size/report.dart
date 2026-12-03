// Reads what the Dart compiler wrote with --print-instructions-sizes-to and prints the instruction bytes of
// each library of this package, largest first, then the total. Usage:
//   dart tool/size/report.dart <sizes.json> [--functions <library suffix>]
import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: dart tool/size/report.dart <sizes.json> [--functions <library suffix>]');
    exit(64);
  }
  final entries = (jsonDecode(File(args[0]).readAsStringSync()) as List<Object?>).cast<Map<String, Object?>>();
  final functionsOf = args.length >= 3 && args[1] == '--functions' ? args[2] : null;
  final byLibrary = <String, int>{};
  final functions = <MapEntry<String, int>>[];
  var own = 0;
  var all = 0;
  for (final entry in entries) {
    final size = (entry['s'] as num?)?.toInt() ?? 0;
    final library = entry['l'] as String? ?? '';
    all += size;
    if (!library.startsWith('package:clikgate_engage/')) continue;
    own += size;
    final name = library.substring('package:clikgate_engage/'.length);
    byLibrary[name] = (byLibrary[name] ?? 0) + size;
    if (functionsOf != null && name.endsWith(functionsOf)) {
      functions.add(MapEntry('${entry['c'] ?? ''}.${entry['n'] ?? ''}', size));
    }
  }
  final libraries = byLibrary.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  for (final library in libraries) {
    stdout.writeln('${library.value.toString().padLeft(8)}  ${library.key}');
  }
  stdout.writeln('${own.toString().padLeft(8)}  this package (instructions; the snapshot holds about 1.7 times this)');
  stdout.writeln('${all.toString().padLeft(8)}  the whole program');
  if (functionsOf != null) {
    functions.sort((a, b) => b.value.compareTo(a.value));
    stdout.writeln('--- $functionsOf');
    for (final function in functions.take(60)) {
      stdout.writeln('${function.value.toString().padLeft(8)}  ${function.key}');
    }
  }
}
