import 'dart:io';
import 'dart:typed_data';

/// The picture files in test/image/fixtures: `picture.png` (120 by 120), `picture.webp` (240 by 120),
/// `picture.jpg` (120 by 120), `large.png` (2048 by 2048, one colour).
Uint8List fixture(String name) => File('test/image/fixtures/$name').readAsBytesSync();

List<int> _be32(int value) => [(value >> 24) & 0xFF, (value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF];

List<int> _chunk(String kind, List<int> data) => [..._be32(data.length), ...kind.codeUnits, ...data, 0, 0, 0, 0];

/// The start of a PNG file that says its picture is [width] by [height] (no pixels: enough for reading its
/// head). With [animated], it carries the part that makes a PNG move, before its picture.
Uint8List pngHead(int width, int height, {bool animated = false, List<String> before = const []}) =>
    Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
      ..._chunk('IHDR', [..._be32(width), ..._be32(height), 8, 6, 0, 0, 0]),
      for (final kind in before) ..._chunk(kind, [1, 2, 3]),
      if (animated) ..._chunk('acTL', [0, 0, 0, 2, 0, 0, 0, 0]),
      ..._chunk('IDAT', [0x78, 0x9C]),
      if (!animated) ..._chunk('IEND', const []),
    ]);

/// The start of a JPEG file whose picture is [width] by [height]: some parts a camera or an editor writes
/// first, then the part that carries the size (marked [sizeMarker]).
Uint8List jpegHead(int width, int height, {int sizeMarker = 0xC0, bool filler = false}) => Uint8List.fromList([
      0xFF, 0xD8, //
      0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 1, 1, 0, 0, 72, 0, 72, 0, 0, //
      0xFF, 0xE1, 0x00, 0x06, 1, 2, 3, 4, //
      if (filler) ...[0xFF, 0xFF, 0xFF],
      0xFF, 0xDB, 0x00, 0x05, 0, 1, 2, //
      0xFF, 0xC4, 0x00, 0x04, 9, 9, //
      0xFF, sizeMarker, 0x00, 0x11, 8, (height >> 8) & 0xFF, height & 0xFF, (width >> 8) & 0xFF, width & 0xFF, 3, //
      1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1, //
      0xFF, 0xDA, 0x00, 0x03, 0,
    ]);

List<int> _le(int value, int bytes) => [for (var i = 0; i < bytes; i++) (value >> (8 * i)) & 0xFF];

Uint8List _riff(String kind, List<int> data) => Uint8List.fromList([
      ...'RIFF'.codeUnits, ..._le(4 + 8 + data.length, 4), ...'WEBP'.codeUnits, //
      ...kind.codeUnits, ..._le(data.length, 4), ...data,
    ]);

/// The start of a WebP file of the ordinary (lossy) kind.
Uint8List webpLossy(int width, int height) =>
    _riff('VP8 ', [0x10, 0x02, 0x00, 0x9D, 0x01, 0x2A, ..._le(width, 2), ..._le(height, 2), 0, 0, 0, 0]);

/// The start of a WebP file of the lossless kind.
Uint8List webpLossless(int width, int height) =>
    _riff('VP8L', [0x2F, ..._le((width - 1) | ((height - 1) << 14), 4), 0, 0, 0, 0, 0, 0]);

/// The start of a WebP file of the extended kind: a still picture, or with [animated] one that moves.
Uint8List webpExtended(int width, int height, {bool animated = false}) =>
    _riff('VP8X', [animated ? 0x02 : 0x10, 0, 0, 0, ..._le(width - 1, 3), ..._le(height - 1, 3), 0, 0]);
