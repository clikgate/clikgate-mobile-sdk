import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import '../safety/clock.dart';
import '../safety/guard.dart';
import 'runtime.dart';

/// A picture of one message as it is on the screen, with the three checks the dashboard asks of a preview.
class MessagePicture {
  const MessagePicture(this.png, this.fits, this.textNotCutOff, this.imagesLoaded, this.dark, this.textScale, this.width);

  /// The picture as a PNG with a clear background: the message alone, nothing of the app's screen.
  final Uint8List png;

  /// The message is whole in its space: a place holds all of it, a pop-up needs no scrolling.
  final bool fits;

  /// No text had to grow past the box its design gave it, and no text box reaches outside the message.
  final bool textNotCutOff;

  /// Every image block and image fill has its picture, and no carousel slide was left out for one.
  final bool imagesLoaded;
  final bool dark;
  final double textScale;

  /// The width the message was drawn at, in logical pixels.
  final double width;
}

/// The picture of a message for a preview on a paired phone.
abstract final class MessagePictures {
  /// The most pixels a picture has, and its longest side.
  static const int maxPixels = 4 * 1000 * 1000;
  static const int maxSide = 4096;

  /// Takes a picture of the showing [showId] (as `onShown` or `onRedrawn` named it). Only the message is in
  /// it: the picture is made from the message's own layer, which holds nothing of the app's screen, of what is
  /// dimmed behind a pop-up, or of the "Preview" mark.
  ///
  /// Null means "no picture now": the phone isn't a paired preview phone (checked here, whoever calls), the
  /// message is gone or leaving, a place is still opening (ask again a moment later), or the picture couldn't
  /// be made.
  static Future<MessagePicture?> take(MessagesRuntime runtime, int showId) async {
    if (!runtime.gate.isPaired || !runtime.gate.mayShow) return null;
    final shown = runtime.showings[showId];
    if (shown == null || !shown.settled()) return null;
    final items = shown.items();
    if (items.isEmpty) return null;
    final first = items.first;
    final image = Guard.run<ui.Image?>(GuardSite.paint, null, null, () {
      // Asked for by a person testing the app: its time isn't held against the message
      Guard.untimed();
      final box = shown.boundary.currentContext?.findRenderObject();
      if (box is! RenderRepaintBoundary || !box.hasSize || box.size.isEmpty || box.debugNeedsPaint) return null;
      final size = box.size;
      var ratio = first.around.devicePixelRatio;
      ratio = math.min(ratio, math.sqrt(maxPixels / (size.width * size.height)));
      ratio = math.min(ratio, maxSide / math.max(size.width, size.height));
      // The picture's sides are rounded up to whole pixels: a little less, until it is within the limit
      while ((size.width * ratio).ceil() * (size.height * ratio).ceil() > maxPixels) {
        ratio *= 0.995;
      }
      return box.toImageSync(pixelRatio: ratio);
    });
    if (image == null) return null;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) return null;
      var whole = true;
      var loaded = true;
      for (final item in items) {
        if (!item.session.alive) return null;
        whole = whole && item.textWhole;
        loaded = loaded && item.imagesLoaded;
      }
      return MessagePicture(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), shown.fits(), whole,
          loaded, first.around.dark, first.plan.env.textScaleFixed, first.around.width);
    } catch (_) {
      return null;
    } finally {
      image.dispose();
    }
  }
}
