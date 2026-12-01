import 'dart:typed_data';

import 'package:clikgate_engage/src/image/sniff.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Matcher refusedWith(SkipReason reason) => throwsA(isA<Refused>().having((e) => e.reason, 'reason', reason));

(int, int, int) read(Uint8List bytes) {
  final head = ImageHead.read(bytes);
  return (head.kind, head.width, head.height);
}

void main() {
  group('the three kinds a message image may be', () {
    test('real files', () {
      expect(read(fixture('picture.png')), (0, 120, 120));
      expect(read(fixture('picture.jpg')), (1, 120, 120));
      expect(read(fixture('picture.webp')), (2, 240, 120));
      expect(read(fixture('large.png')), (0, 2048, 2048));
    });

    test('a PNG says its size right after its signature', () {
      expect(read(pngHead(360, 200)), (0, 360, 200));
      expect(read(pngHead(1, 1)), (0, 1, 1));
      // Other parts before the picture don't matter
      expect(read(pngHead(64, 48, before: ['gAMA', 'pHYs', 'tEXt', 'iTXt'])), (0, 64, 48));
    });

    test('a JPEG says its size after whatever the camera or the editor wrote first', () {
      expect(read(jpegHead(640, 480)), (1, 640, 480));
      expect(read(jpegHead(640, 480, filler: true)), (1, 640, 480));
      // A JPEG that builds up in passes, and the other ways of writing one
      for (final marker in [0xC1, 0xC2, 0xC3, 0xC5, 0xC9, 0xCA, 0xCF]) {
        expect(read(jpegHead(300, 100, sizeMarker: marker)), (1, 300, 100), reason: marker.toRadixString(16));
      }
    });

    test('a WebP of each of its three kinds', () {
      expect(read(webpLossy(360, 180)), (2, 360, 180));
      expect(read(webpLossless(360, 180)), (2, 360, 180));
      expect(read(webpLossless(1, 1)), (2, 1, 1));
      expect(read(webpLossless(4096, 1900)), (2, 4096, 1900));
      expect(read(webpExtended(360, 180)), (2, 360, 180));
      expect(read(webpExtended(4000, 2000)), (2, 4000, 2000));
    });
  });

  group('what is refused before a pixel is decoded', () {
    test('a picture that moves', () {
      expect(() => read(pngHead(100, 100, animated: true)), refusedWith(SkipReason.imageFormatUnsupported));
      expect(() => read(pngHead(100, 100, animated: true, before: ['gAMA', 'tEXt'])),
          refusedWith(SkipReason.imageFormatUnsupported));
      expect(() => read(webpExtended(100, 100, animated: true)), refusedWith(SkipReason.imageFormatUnsupported));
    });

    test('any other kind of file', () {
      final others = <String, List<int>>{
        'gif': [...'GIF89a'.codeUnits, 10, 0, 10, 0, 0, 0, 0, 0, 0, 0],
        'bmp': [...'BM'.codeUnits, ...List.filled(30, 0)],
        'tiff': [0x49, 0x49, 0x2A, 0x00, ...List.filled(20, 0)],
        'heic': [0, 0, 0, 0x18, ...'ftypheic'.codeUnits, ...List.filled(12, 0)],
        'avif': [0, 0, 0, 0x1C, ...'ftypavif'.codeUnits, ...List.filled(12, 0)],
        'svg': '<svg xmlns="http://www.w3.org/2000/svg"></svg>'.codeUnits,
        'html': '<!doctype html><script>alert(1)</script>'.codeUnits,
        'pdf': '%PDF-1.7 ...........'.codeUnits,
        'riff, not webp': [...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WAVE'.codeUnits, ...List.filled(20, 0)],
        'zeros': List.filled(64, 0),
      };
      others.forEach((name, bytes) {
        expect(() => read(Uint8List.fromList(bytes)), refusedWith(SkipReason.imageFormatUnsupported), reason: name);
      });
    });

    test('a picture over 4,096 pixels a side or 8 megapixels', () {
      for (final (width, height) in [(4097, 10), (10, 4097), (4096, 4096), (2829, 2829), (4000, 2001), (70000, 2)]) {
        expect(() => read(pngHead(width, height)), refusedWith(SkipReason.imageTooLarge), reason: '$width x $height');
      }
      expect(() => read(jpegHead(5000, 300)), refusedWith(SkipReason.imageTooLarge));
      expect(() => read(jpegHead(4000, 2500)), refusedWith(SkipReason.imageTooLarge));
      expect(() => read(webpLossy(5000, 10)), refusedWith(SkipReason.imageTooLarge));
      expect(() => read(webpLossless(4097, 10)), refusedWith(SkipReason.imageTooLarge));
      expect(() => read(webpExtended(16000000, 16000000)), refusedWith(SkipReason.imageTooLarge));
      // A PNG may claim any size at all
      expect(() => read(pngHead(0xFFFFFFFF, 0xFFFFFFFF)), refusedWith(SkipReason.imageTooLarge));
      expect(() => read(pngHead(0x80000000, 1)), refusedWith(SkipReason.imageTooLarge));
      // At the limits a picture is taken
      expect(read(pngHead(4096, 1953)), (0, 4096, 1953));
      expect(read(pngHead(2828, 2828)), (0, 2828, 2828));
      expect(read(jpegHead(4000, 2000)), (1, 4000, 2000));
      expect(ImageHead.tooLarge(4096, 1953), isFalse);
      expect(ImageHead.tooLarge(4096, 1954), isTrue);
    });

    test('a picture with no size', () {
      expect(() => read(pngHead(0, 100)), refusedWith(SkipReason.imageDecodeFailed));
      expect(() => read(pngHead(100, 0)), refusedWith(SkipReason.imageDecodeFailed));
      expect(() => read(jpegHead(0, 0)), refusedWith(SkipReason.imageDecodeFailed));
      expect(() => read(webpLossy(0, 7)), refusedWith(SkipReason.imageDecodeFailed));
    });

    test('a file cut short', () {
      expect(() => read(Uint8List(0)), refusedWith(SkipReason.imageDecodeFailed));
      expect(() => read(Uint8List.fromList([0x89, 0x50, 0x4E])), refusedWith(SkipReason.imageDecodeFailed));
      for (final (name, whole) in [
        ('png', fixture('picture.png')),
        ('jpg', fixture('picture.jpg')),
        ('webp', fixture('picture.webp')),
        ('lossless', webpLossless(10, 10)),
        ('extended', webpExtended(10, 10)),
      ]) {
        // Every beginning of the file either reads as the whole file does, or is refused: never anything else
        final full = read(whole);
        var refusedSome = false;
        for (var length = 0; length < whole.length && length < 400; length++) {
          try {
            expect(read(Uint8List.sublistView(whole, 0, length)), full, reason: '$name cut at $length');
          } on Refused catch (e) {
            refusedSome = true;
            expect(e.reason, SkipReason.imageDecodeFailed, reason: '$name cut at $length');
          }
        }
        expect(refusedSome, isTrue, reason: name);
      }
    });

    test('a file that is not what its first bytes say', () {
      // A PNG whose first part isn't the one that carries the size
      final wrongFirst = pngHead(10, 10);
      wrongFirst.setRange(12, 16, 'gAMA'.codeUnits);
      expect(() => read(wrongFirst), refusedWith(SkipReason.imageDecodeFailed));
      // A JPEG that ends, or starts its picture, without ever saying a size
      expect(() => read(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 1, 2, 0xFF, 0xD9])),
          refusedWith(SkipReason.imageDecodeFailed));
      expect(() => read(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xDA, 0, 4, 1, 2, 0xFF, 0xC0, 0, 17, 8, 0, 9, 0, 9])),
          refusedWith(SkipReason.imageDecodeFailed));
      expect(() => read(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0xFF, 0xFF, ...List.filled(40, 7)])),
          refusedWith(SkipReason.imageDecodeFailed));
      // A JPEG whose parts have no length: the walk still ends
      expect(
          () => read(Uint8List.fromList([
                0xFF,
                0xD8,
                for (var i = 0; i < 3000; i++) ...[0xFF, 0xE0, 0, 0]
              ])),
          refusedWith(SkipReason.imageDecodeFailed));
      // A WebP of a kind that doesn't exist, or without its start code
      final unknown = webpLossy(10, 10);
      unknown.setRange(12, 16, 'VP9 '.codeUnits);
      expect(() => read(unknown), refusedWith(SkipReason.imageDecodeFailed));
      final noStart = webpLossy(10, 10);
      noStart[23] = 0;
      expect(() => read(noStart), refusedWith(SkipReason.imageDecodeFailed));
      final noSignature = webpLossless(10, 10);
      noSignature[20] = 0;
      expect(() => read(noSignature), refusedWith(SkipReason.imageDecodeFailed));
    });

    test('whatever the bytes are, reading a head ends with a picture or a refusal', () {
      var state = 12345;
      int next() => state = (state * 1103515245 + 12345) & 0x7fffffff;
      final starts = [fixture('picture.png'), fixture('picture.jpg'), fixture('picture.webp'), webpExtended(9, 9)];
      for (var round = 0; round < 20000; round++) {
        final from = starts[round % starts.length];
        final bytes = Uint8List.fromList(from.sublist(0, from.length < 200 ? from.length : 200));
        for (var changes = 1 + next() % 4; changes > 0; changes--) {
          bytes[next() % bytes.length] = next() & 0xFF;
        }
        try {
          final head = ImageHead.read(bytes);
          expect(head.width > 0 && head.height > 0 && !ImageHead.tooLarge(head.width, head.height), isTrue);
        } on Refused catch (e) {
          expect(
            [SkipReason.imageDecodeFailed, SkipReason.imageFormatUnsupported, SkipReason.imageTooLarge],
            contains(e.reason),
          );
        }
      }
    });
  });
}
