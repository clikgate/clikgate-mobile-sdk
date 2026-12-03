import 'package:flutter/widgets.dart';

import '../carousel/carousel.dart';
import '../layout/model.dart' show CarouselSettings;
import '../runtime/pipeline.dart';
import '../runtime/runtime.dart';
import '../view/surface.dart';

/// What a place or a pop-up shows: one message as its one frame, or a carousel (a carousel message's slides,
/// or the several messages of a place that rotates them).
class MessageBody extends StatelessWidget {
  const MessageBody({
    super.key,
    required this.runtime,
    required this.items,
    required this.showId,
    required this.close,
    this.rotation,
  });

  final MessagesRuntime runtime;

  /// One message, or the messages a place rotates.
  final List<Prepared> items;
  final int showId;

  /// Closes the message after an action that asks for it (a pop-up leaves; a message in a place stays).
  final void Function() close;
  final CarouselSettings? rotation;

  @override
  Widget build(BuildContext context) {
    final first = items.first;
    // One frame: a single message, and a carousel with one slide left is shown the same way, without dots
    if (items.length == 1 && first.frames.length == 1) {
      return MessageSurface(
        prepared: first,
        frame: 0,
        onTap: (blockId) => runtime.act(first, 0, blockId, showId, close),
      );
    }
    final pages = <CarouselPage>[
      for (final item in items)
        for (var i = 0; i < item.frames.length; i++) CarouselPage(item, i),
    ];
    return MessageCarousel(
      runtime: runtime,
      pages: pages,
      settings: rotation ?? first.plan.carousel ?? const CarouselSettings(false, true, 5, true, 0, false),
      rotating: items.length > 1,
      showId: showId,
      close: close,
    );
  }
}
