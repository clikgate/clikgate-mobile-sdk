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

Then turn guidance on once, after `ClikgateMessages.configure`:

```dart
ClikgateMessages.configure(signingKeys: const ['cgpk_live_…']);
ClikgateGuidance.install();
```

A tooltip, spotlight or coach mark shows on the screen it was made for (name your screens with
`ClikgateMessages.observer` or `ClikgateMessages.setScreen`), beside its anchor. It is checked with the same signing
keys as your other in-app messages and follows the same limits, and its views, taps and dismissals appear with your
in-app message results. When the anchor isn't on screen, nothing is shown and Clikgate is told which anchor was
missing. Back and Escape always close it; spotlights and coach marks always have a close control.

With a test SDK key, the app tells Clikgate which anchors each screen has, so your team can pick them in the
dashboard.

## What's different on Flutter

Flutter apps draw guidance in Dart with Clikgate Engage for Flutter. Compared with native Android and iOS apps:

- A bubble with a picture shows once that picture is already on the phone (for example from one of your other
  in-app messages); until then it waits.
- Guidance limited to certain days or hours of the week doesn't show; guidance without days or hours does.
- Guidance shows when its screen comes up. Other triggers (seconds on a screen, a goal, an app open) don't start it.
- Drafts of guidance aren't shown on a paired preview phone; preview them on an Android or iOS build.
- When an in-app pop-up or a story opens, guidance that is up closes.
- A limit on how many times someone sees guidance starts again after 90 days in which they weren't shown it.

Widgets (banners, carousels, grids of tiles, story rows, progress cards) need no add-on: they fill the places you
already put on your screens with `ClikgatePlace` from `clikgate_engage`.

## Licence

Apache 2.0
