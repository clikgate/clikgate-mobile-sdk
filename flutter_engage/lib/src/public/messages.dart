import 'package:flutter/widgets.dart';

import '../host/overlay.dart';
import '../place/place.dart';
import '../runtime/runtime.dart';

/// In-app messages: messages a business's marketing team creates in Clikgate and shows inside the app, drawn
/// with Flutter widgets in the app's own font and colours.
///
/// The add-on does nothing until the organisation has published its first message: no network call, no
/// download, no drawing. It shows a message only when one of the organisation's own keys, built into the app
/// with [configure], signed it. Every call into it is wrapped: when something goes wrong with a message, that
/// message isn't shown (or comes down) and the app carries on.
abstract final class ClikgateMessages {
  /// Starts the add-on. Call once, after `Clikgate.configure`.
  ///
  /// [signingKeys] are your organisation's public signing keys (`cgpk_live_…`, `cgpk_backup_…`,
  /// `cgpk_test_…`), as your signing setup printed them. They are not secret. A message is shown only when one
  /// of them signed it; without any, the add-on stays off.
  static void configure({required List<String> signingKeys}) => MessagesRuntime.instance.attach(signingKeys);

  /// The switch in your own code: `false` takes every message down at once and is remembered until it is set
  /// to `true` again.
  static void setEnabled(bool enabled) => MessagesRuntime.instance.gate.setEnabled(enabled);

  static bool get isEnabled => MessagesRuntime.instance.gate.enabledInCode;

  /// Give this to your app's navigator (`navigatorObservers`, or your router's `observers`), so the phone's
  /// Back closes a pop-up message instead of leaving the page under it.
  static NavigatorObserver get observer => MessagesRuntime.instance.routes;
}

/// Goes around your app once, near its root (for example in `MaterialApp.builder`). Bottom sheets, dialogs and
/// full-screen messages are drawn in it, over the app, and never as a page of your navigator.
class ClikgateMessagesHost extends StatelessWidget {
  const ClikgateMessagesHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => MessagesHost(child: child);
}

/// A named place in one of your screens where a banner, a card or a carousel made for it appears. Empty, it
/// takes no space at all.
class ClikgatePlace extends StatelessWidget {
  const ClikgatePlace(this.placeKey, {super.key});

  /// The place's name, as the dashboard lists it (`home_top`).
  final String placeKey;

  @override
  Widget build(BuildContext context) => MessagePlace(placeKey);
}
