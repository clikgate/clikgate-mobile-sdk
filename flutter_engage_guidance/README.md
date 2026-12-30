# clikgate_engage_guidance

Tooltips, coach marks and spotlights of Clikgate in-app messages for Flutter: an optional add-on to
[`clikgate_engage`](https://pub.dev/packages/clikgate_engage), always of the same version. Drawn with Flutter widgets,
like the rest of Clikgate Engage for Flutter.

Mark each widget marketers may point at with a stable name:

```dart
import 'package:clikgate_engage_guidance/clikgate_engage_guidance.dart';

ClikgateAnchor(name: 'deposit_button', child: depositButton)
```

A name is a lower-case letter followed by up to 59 lower-case letters, digits or `_`. `ClikgateAnchor` adds nothing to
the layout and never records what is on screen.

Widgets (banners, carousels, grids of tiles, story rows, progress cards) need no add-on: they fill the places you
already put on your screens with `ClikgatePlace` from `clikgate_engage`.

## Licence

Apache 2.0
