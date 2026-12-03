import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// One of the shared signing vector files (`shared/signing` at the root of the repository). Tests run with the
/// package as the working directory.
Map<String, Object?> vectors(String name) =>
    jsonDecode(File('../shared/signing/$name.json').readAsStringSync()) as Map<String, Object?>;

List<Map<String, Object?>> listOf(Object? value) => (value as List<Object?>).cast<Map<String, Object?>>();

Uint8List unhex(String hex) {
  final out = Uint8List(hex.length >> 1);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

Uint8List utf8Bytes(String text) => Uint8List.fromList(utf8.encode(text));
