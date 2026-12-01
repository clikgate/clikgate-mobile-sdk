import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/check_safety_rules.dart';

void main() {
  test('the add-on\'s own code keeps its rules: what it imports, and what is done in one place only', () {
    expect(violations(Directory('lib')), isEmpty);
  });

  test('the check finds what it is there to find', () {
    final folder = Directory.systemTemp.createTempSync('clikgate_engage_rules');
    addTearDown(() => folder.deleteSync(recursive: true));
    Directory('${folder.path}/src/place').createSync(recursive: true);
    Directory('${folder.path}/src/view').createSync(recursive: true);
    File('${folder.path}/src/place/bad.dart').writeAsStringSync('''
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:flutter/material.dart';
/// A comment may say setState( and print( as often as it likes.
void f() {
  setState(() {});
  Timer(Duration.zero, () {});
  print('x');
  final now = DateTime.now();
  runtime.display?.onShown(ref, 1);
  Image.network('https://example.com/a.png');
  Navigator.of(context).push(route);
  final n = BigInt.one; // and a comment
}
''');
    File('${folder.path}/src/view/guarded.dart').writeAsStringSync('void g() { setState(() {}); }\n');
    final found = violations(folder);
    String at(int line) => found.where((entry) => entry.startsWith('lib/src/place/bad.dart:$line:')).join('\n');
    expect(at(1), contains('dart:io only'));
    expect(at(2), contains('only Flutter itself'));
    expect(at(3), contains('no Material'));
    expect(at(4), isEmpty);
    expect(at(6), contains('guarded update'));
    expect(at(7), contains('timers'));
    expect(at(8), contains('printed'));
    expect(at(9), contains('clocks'));
    expect(at(10), contains('display listener'));
    expect(at(11), contains('pictures'));
    expect(at(12), contains('navigator'));
    expect(at(13), contains('big integers'));
    expect(found.where((entry) => entry.contains('guarded.dart')), isEmpty, reason: 'the one place that may');
  });
}
