import 'dart:typed_data';

import '../safety/reasons.dart';

/// What an image file says about itself in its first bytes: which kind it is and how large its picture is. Read
/// before a single pixel is decoded, so a file that is the wrong kind, moves, or is larger than a message image
/// may be never reaches the decoder.
class ImageHead {
  const ImageHead(this.kind, this.width, this.height);

  /// 0: PNG. 1: JPEG. 2: WebP.
  final int kind;

  /// The picture in pixels.
  final int width;
  final int height;

  /// An image file is at most this many pixels a side, and this many in all.
  static const int maxSide = 4096;
  static const int maxPixels = 8000000;

  /// On a phone with little memory: some kinds of file are decoded whole before they are made smaller, so a
  /// picture gets about half the pixels there (2,048 by 2,048).
  static const int maxPixelsLowMemory = 2048 * 2048;

  /// True when a picture of [width] by [height] pixels is larger than a message image may be.
  static bool tooLarge(int width, int height) => width > maxSide || height > maxSide || width * height > maxPixels;

  /// Reads the head of the file [b]. Throws [Refused]: `image_format_unsupported` for anything that isn't a
  /// PNG, JPEG or WebP still image (a picture that moves included), `image_decode_failed` for a file cut short
  /// or not as its kind says, `image_too_large` for a picture over the limits.
  static ImageHead read(Uint8List b) {
    final head = _read(b);
    if (head.width <= 0 || head.height <= 0) throw const Refused(SkipReason.imageDecodeFailed);
    if (tooLarge(head.width, head.height)) throw const Refused(SkipReason.imageTooLarge);
    return head;
  }

  static ImageHead _read(Uint8List b) {
    final n = b.length;
    if (_at(b, 0, '\x89PNG\r\n\x1a\n')) {
      if (n < 24 || !_at(b, 12, 'IHDR')) throw const Refused(SkipReason.imageDecodeFailed);
      // A PNG that moves says so in a part of its own, before the picture's first part
      var at = 8;
      for (var i = 0; i < 64 && at + 8 <= n && !_at(b, at + 4, 'IDAT'); i++) {
        if (_at(b, at + 4, 'acTL')) throw const Refused(SkipReason.imageFormatUnsupported);
        at += 12 + _big(b, at);
      }
      return ImageHead(0, _big(b, 16), _big(b, 20));
    }
    if (n >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) {
      // From marker to marker until the one that carries the picture's size
      var at = 2;
      for (var i = 0; i < 1000 && at + 4 <= n && b[at] == 0xFF; i++) {
        final marker = b[at + 1];
        if (marker == 0xFF) {
          at++;
        } else if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) {
          at += 2;
        } else if (marker == 0xD9 || marker == 0xDA) {
          break;
        } else if (marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC) {
          if (at + 9 > n) break;
          return ImageHead(1, (b[at + 7] << 8) | b[at + 8], (b[at + 5] << 8) | b[at + 6]);
        } else {
          at += 2 + ((b[at + 2] << 8) | b[at + 3]);
        }
      }
      throw const Refused(SkipReason.imageDecodeFailed);
    }
    if (_at(b, 0, 'RIFF') && _at(b, 8, 'WEBP')) {
      if (n >= 30) {
        if (_at(b, 12, 'VP8 ') && b[23] == 0x9D && b[24] == 0x01 && b[25] == 0x2A) {
          return ImageHead(2, (b[26] | (b[27] << 8)) & 0x3FFF, (b[28] | (b[29] << 8)) & 0x3FFF);
        }
        if (_at(b, 12, 'VP8L') && b[20] == 0x2F) {
          final bits = b[21] | (b[22] << 8) | (b[23] << 16) | (b[24] << 24);
          return ImageHead(2, (bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1);
        }
        if (_at(b, 12, 'VP8X')) {
          // The second bit of its flags: the picture moves
          if (b[20] & 0x02 != 0) throw const Refused(SkipReason.imageFormatUnsupported);
          return ImageHead(2, 1 + (b[24] | (b[25] << 8) | (b[26] << 16)), 1 + (b[27] | (b[28] << 8) | (b[29] << 16)));
        }
      }
      throw const Refused(SkipReason.imageDecodeFailed);
    }
    // Too short to say what it is: a file cut off. Else: another kind of file
    throw Refused(n < 12 ? SkipReason.imageDecodeFailed : SkipReason.imageFormatUnsupported);
  }

  /// True when the bytes of [b] from [from] on are the characters of [text].
  @pragma('vm:never-inline')
  static bool _at(Uint8List b, int from, String text) {
    if (from + text.length > b.length) return false;
    for (var i = 0; i < text.length; i++) {
      if (b[from + i] != text.codeUnitAt(i)) return false;
    }
    return true;
  }

  /// Four bytes as one number, the largest part first.
  @pragma('vm:never-inline')
  static int _big(Uint8List b, int at) => (b[at] << 24) | (b[at + 1] << 16) | (b[at + 2] << 8) | b[at + 3];
}
