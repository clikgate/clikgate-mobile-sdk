import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../layout/plan.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/reasons.dart';
import 'memory.dart';
import 'sniff.dart';

/// The decoded pictures of one message (one [MessageSession]).
///
/// Every picture is decoded by the engine's own decoder, off the screen's isolate, **at the size it is shown**:
/// never at the file's full size when its box is smaller, never larger than the file. That is what the
/// framework does for an image given a cache size, done here through the decoder itself, so the add-on owns
/// the memory: each picture is counted against the message's and the add-on's limits ([ImageMemory]), given
/// back the moment the message leaves, and never put into the app's own image cache.
///
/// If the pictures don't fit, they are decoded at half, then a quarter of the size; if they still don't fit,
/// the message isn't shown (`memory_low`).
///
/// Some kinds of file take more memory while they are decoded than the picture they make (a PNG is decoded
/// whole, then made smaller): that memory is counted in the add-on's while the decode runs, so nothing else is
/// decoded into it, and only one such decode runs at a time.
class MessageImages {
  MessageImages(this._session, this._memory);

  final MessageSession _session;
  final ImageMemory _memory;

  /// The memory this message's pictures take.
  int _bytes = 0;
  int _own = 0;

  /// No box is larger than this many pixels a side.
  static const int maxBox = 8192;

  /// How long one decode may take. Changed only by tests.
  static Duration limit = Deadline.decode;

  /// Decodes that take more memory while they run than the picture they make wait for each other: at most one
  /// at a time in the whole add-on.
  static Future<void> _whole = Future<void>.value();

  /// The memory the engine takes while it decodes a [head] picture to [width] by [height]: a PNG is decoded
  /// whole and made smaller after; a JPEG is decoded at an eighth, a quarter or half of its size when that
  /// still covers the target, then made smaller; a WebP is decoded at the size asked for.
  static int decodingBytes(ImageHead head, int width, int height) {
    switch (head.kind) {
      case 0:
        return head.width * head.height * 4;
      case 1:
        for (final step in const [8, 4, 2]) {
          final w = (head.width + step - 1) ~/ step;
          final h = (head.height + step - 1) ~/ step;
          if (w >= width && h >= height) return w * h * 4;
        }
        return head.width * head.height * 4;
      default:
        return width * height * 4;
    }
  }

  /// The size to decode a [srcW] by [srcH] picture at so it fills ([cover]) or fits a [boxW] by [boxH] box,
  /// divided by [shrink] (1, 2 or 4: used when memory is short). Never larger than the file's own.
  static (int, int) targetSize(int srcW, int srcH, int boxW, int boxH, bool cover, int shrink) {
    final sx = boxW / srcW;
    final sy = boxH / srcH;
    var scale = cover ? (sx > sy ? sx : sy) : (sx < sy ? sx : sy);
    if (scale > 1) scale = 1;
    scale /= shrink;
    final w = (srcW * scale).ceil();
    final h = (srcH * scale).ceil();
    return (w < 1 ? 1 : w, h < 1 ? 1 : h);
  }

  /// The picture for [need], decoded from [bytes]: a stored file whose checksum has been checked. [sha256] is
  /// that checksum; with it, the same picture at the same size in another slide or place is decoded once and
  /// shared. The picture is the session's: it is given back when the session ends, and nobody else disposes it.
  ///
  /// Throws [Refused]: the file isn't a still PNG, JPEG or WebP, is larger than a message image may be, can't
  /// be decoded, took too long to decode (the phone is busy: tried again later), or doesn't fit in memory.
  Future<ui.Image> load(ImageNeed need, Uint8List bytes, {String? sha256}) async {
    if (need.width <= 0 || need.height <= 0 || need.width > maxBox || need.height > maxBox) {
      throw const Refused(SkipReason.invalidLayout);
    }
    final head = ImageHead.read(bytes);
    // Some kinds of file are decoded whole before they are made smaller: on a phone with little memory a
    // picture gets half the pixels it may have elsewhere
    if (_memory.lowMemory && head.width * head.height > ImageHead.maxPixelsLowMemory) {
      throw const Refused(SkipReason.imageTooLarge);
    }
    var shrink = _memory.tight ? 2 : 1;
    for (;;) {
      final (width, height) = targetSize(head.width, head.height, need.width, need.height, need.cover, shrink);
      // The session's own when nobody says which image it is: never shared
      final key = sha256 != null ? '$sha256:${width}x$height' : 'own:${identityHashCode(this)}:${_own++}';
      // Four bytes a pixel until the decoded picture says more (one with a wide range of colours takes eight)
      final estimate = width * height * 4;
      final shared = _memory.acquire(key);
      if (shared != null) return _keep(key, shared as ui.Image);
      if (_bytes + estimate <= _memory.messageLimit && _memory.fits(estimate)) {
        final image = await _decodeCounted(bytes, head, width, height, estimate);
        final size = image.width * image.height * (image.colorSpace == ui.ColorSpace.extendedSRGB ? 8 : 4);
        if (!_session.alive) {
          // Its message left while it was being decoded
          image.dispose();
          throw const Refused(SkipReason.internalError);
        }
        if (_bytes + size <= _memory.messageLimit && _memory.put(key, image, size, image.dispose)) {
          return _keep(key, image);
        }
        // Decoded for another place meanwhile (that copy is used), or there is no room for it after all
        final other = _memory.acquire(key);
        image.dispose();
        if (other != null) return _keep(key, other as ui.Image);
      }
      if (shrink >= 4) throw const Refused(SkipReason.memoryLow);
      shrink *= 2;
    }
  }

  /// One more user of the copy held under [key]: the session gets a handle of its own, which it gives back
  /// (with its place in the memory) when it ends.
  ui.Image _keep(String key, ui.Image held) {
    final mine = held.clone();
    final bytes = _memory.bytesOf(key);
    _bytes += bytes;
    final kept = _session.hold(() {
      mine.dispose();
      _memory.release(key);
      _bytes -= bytes;
    });
    if (!kept) throw const Refused(SkipReason.internalError);
    return mine;
  }

  /// Decodes; one that takes more memory while it runs than the picture it makes counts that memory in the
  /// add-on's while it runs, and waits for any other such decode to end first.
  Future<ui.Image> _decodeCounted(Uint8List bytes, ImageHead head, int width, int height, int estimate) async {
    final extra = decodingBytes(head, width, height) - estimate;
    if (extra <= 0) return _decode(bytes, head, width, height);
    final before = _whole;
    final turn = Completer<void>();
    _whole = turn.future;
    await before;
    _memory.startWork(extra);
    try {
      return await _decode(bytes, head, width, height);
    } finally {
      _memory.doneWork(extra);
      turn.complete();
    }
  }

  /// Decodes with a time limit. A picture that arrives after the limit is disposed at once.
  Future<ui.Image> _decode(Uint8List bytes, ImageHead head, int width, int height) {
    Faults.at(GuardSite.decode);
    final done = Completer<ui.Image>();
    final timer = Limit(limit, () {
      if (!done.isCompleted) done.completeError(const Refused(SkipReason.prepareTimeout));
    });
    _run(bytes, head, width, height).then((image) {
      timer.cancel();
      if (done.isCompleted) {
        image.dispose();
      } else {
        done.complete(image);
      }
    }, onError: (Object error) {
      timer.cancel();
      // The file passed its checksum but the decoder can't read it
      if (!done.isCompleted) done.completeError(error is Refused ? error : const Refused(SkipReason.imageDecodeFailed));
    });
    return done.future;
  }

  static Future<ui.Image> _run(Uint8List bytes, ImageHead head, int width, int height) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      // The decoder must see the picture the file's head announced
      if (descriptor.width != head.width || descriptor.height != head.height) {
        throw const Refused(SkipReason.imageDecodeFailed);
      }
      codec = await descriptor.instantiateCodec(targetWidth: width, targetHeight: height);
      if (codec.frameCount != 1) throw const Refused(SkipReason.imageFormatUnsupported);
      return (await codec.getNextFrame()).image;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }
}
