import 'dart:async';

import 'package:flutter/widgets.dart';

import '../features/features.dart';
import '../features/setup.dart';
import '../host/overlay.dart';
import '../layout/blocks.dart';
import '../place/place.dart';
import '../runtime/runtime.dart';
import '../runtime/values.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../view/stage.dart';
import 'setup.dart';
import 'theme.dart';

/// In-app messages: messages a business's marketing team creates in Clikgate and shows inside the app, drawn
/// with Flutter widgets in the app's own font and colours.
///
/// Until the organisation has published its first message the add-on makes one small check per app launch,
/// and nothing else: no download, no drawing. It shows a message only when one of the organisation's own keys, built into the app
/// with [configure], signed it. Every call into it is wrapped: when something goes wrong with a message, that
/// message isn't shown (or comes down) and the app carries on. No call here throws.
abstract final class ClikgateMessages {
  static MessagesRuntime get _runtime => MessagesRuntime.instance;

  /// The parts built on the core. What the app sets here before the add-on wakes is only kept.
  static Features get _features {
    MessagesRuntime.install ??= Features.install;
    return Features.of(_runtime);
  }

  static void _do(void Function() call) => Guard.call(GuardSite.callback, null, call);

  /// Starts the add-on. Call once, after `Clikgate.configure`.
  ///
  /// [signingKeys] are your organisation's public signing keys (`cgpk_live_…`, `cgpk_backup_…`,
  /// `cgpk_test_…`), as your signing setup printed them. They are not secret. A message is shown only when one
  /// of them signed it; without any, the add-on stays off.
  ///
  /// [theme] is your app's look for "Match my app" messages (see [setTheme]). [languages] are the languages
  /// your app is translated into and [language] the one it is in now (see [setLanguage]); leave them out and
  /// the phone's language is used.
  ///
  /// [checkInterval] is how often, while the app is in front, the add-on asks Clikgate whether anything changed
  /// (a tiny call; the messages themselves are fetched only when something did): from 60 seconds to 15 minutes,
  /// 3 minutes when left out. Values outside are clamped, with one line in the debug log. Clikgate may lengthen
  /// it for every phone; it is never shorter than what you set.
  static void configure({
    required List<String> signingKeys,
    ClikgateMessageTheme? theme,
    List<Locale>? languages,
    Locale? language,
    Duration checkInterval = const Duration(minutes: 3),
  }) =>
      _do(() {
        final features = _features;
        features.versions.configure(checkInterval);
        if (theme != null) features.theme.setTheme(theme);
        features.texts.configure(languages: languages, language: language);
        _runtime.attach(signingKeys);
      });

  /// The switch in your own code: `false` takes every message down at once and is remembered until it is set
  /// to `true` again.
  static void setEnabled(bool enabled) => _do(() => _runtime.gate.setEnabled(enabled));

  static bool get isEnabled => _runtime.gate.enabledInCode;

  /// Give this to your app's navigator (`navigatorObservers`, or your router's `observers`), so the phone's
  /// Back closes a pop-up message instead of leaving the page under it, and so messages know which of your
  /// screens is in front (a named route's name is the screen's name).
  static NavigatorObserver get observer => _runtime.routes;

  /// Your app's colours, corner radius, font and light or dark, for "Match my app" messages. Messages on
  /// screen are drawn again with it. `null` goes back to the neutral look.
  static void setTheme(ClikgateMessageTheme? theme) => _do(() => _features.theme.setTheme(theme));

  /// Your app switched language: messages on screen are drawn again in it (one without words in it closes).
  static void setLanguage(Locale language) => _do(() => _features.texts.setLanguage(language));

  /// Your app's own texts by key, for the headings, texts and badges of a message that name a key of your
  /// language files (a button always shows the words written for it in the dashboard): [resolve] answers the
  /// text for a key in the language your app is in, or null when it has none (the message's own words are
  /// used then). An error in [resolve] is yours: it goes to your error handler, and the message's own words
  /// are used.
  static void setTranslations(String? Function(String key)? resolve) => _do(() {
        final features = _features;
        features.texts.resolver = resolve;
        features.wordsChanged();
      });

  /// Names the screen that is in front, for messages that show on a screen, and for screens where no pop-up
  /// message may appear. Not needed for pages whose route has a name and that your navigator shows with
  /// [observer] attached.
  static void setScreen(String? name) => _do(() => _features.screens.setScreen(name));

  /// An action of your own that a button can run by its [key] (`open_kyc`). [handler] gets the values the
  /// button carries.
  static void registerAction(String key, FutureOr<void> Function(Map<String, String> values) handler) =>
      _do(() => _features.actions.register(key, handler));

  /// Names are shared with Clikgate; values stay on this device and are never sent to Clikgate.
  ///
  /// The variables your app can fill in messages and stories (`{{first_name}}`). Their names and descriptions
  /// are reported with your app version, so your team can pick them in the editor; give the values with
  /// [onMessageValues]. Call it once when your app starts; a later call replaces the list. A name is a letter
  /// followed by up to 39 letters, digits or `_` (others are left out); at most 200.
  ///
  /// ```dart
  /// ClikgateMessages.setLocalVariables([
  ///   ClikgateLocalVariable('first_name', description: 'Customer first name'),
  ///   ClikgateLocalVariable('balance', description: 'Wallet balance, like ₦12,400'),
  /// ]);
  /// ```
  static void setLocalVariables(List<ClikgateLocalVariable> variables) => _do(() => _features
      .setLocalVariables([for (final variable in variables) (variable.name, variable.description)]));

  /// Names are shared with Clikgate; values stay on this device and are never sent to Clikgate.
  ///
  /// Gives the values of the variables you named with [setLocalVariables]. [values] is called just before a
  /// message or a story part that uses one is drawn, with the names it uses ([needed]), and nowhere else; it
  /// answers a value for each name it has now, matched by name (a name it leaves out, or a value that isn't
  /// text, shows the message's fallback, and names you didn't list are ignored). It may be `async`: after
  /// 300 ms the message shows with fallbacks and stays on time. A value is used for that one drawing and
  /// nowhere else: it isn't stored, logged or sent, and is cut to 60 characters as plain text. If [values]
  /// throws, fallbacks are used and your app carries on. Pictures your team asks for from a paired phone always
  /// cover the values, in texts and in labels alike. `null` takes it away.
  ///
  /// ```dart
  /// ClikgateMessages.onMessageValues((needed) async => {
  ///   'first_name': session.user?.firstName,
  ///   'balance': formatNaira(await wallet.currentBalance()),
  /// });
  /// ```
  static void onMessageValues(FutureOr<Map<String, Object?>?> Function(List<String> needed)? values) =>
      _do(() => LocalValues.source = values == null ? null : (needed) => values(needed));

  /// Your app's pages as path patterns (`/product/:id`, `/offers/*`). With any registered, a button whose page
  /// matches none of them opens its fallback instead.
  static void registerPaths(List<String> patterns) => _do(() => _features.actions.registerPaths(patterns));

  /// Your handler for a button that opens a page of your app: it gets the page's path and the values that go
  /// with it, and answers true when it opened the page. A link on your app's own scheme comes here too, as the
  /// path it names; it is never handed to the system.
  static void onOpenPath(FutureOr<bool> Function(String path, Map<String, String> data)? handler) =>
      _do(() => _features.actions.onOpenPath = handler);

  /// What a "referral invite" button of a message does: opens the share sheet with the person's own referral
  /// link. Add this one line when your app uses referrals; without it a message with such a button isn't shown
  /// in your app (and "Check my setup" says so):
  ///
  /// ```dart
  /// import 'package:clikgate_engage/referral_invite.dart';
  ///
  /// ClikgateMessages.onReferralInvite(shareReferralLink);
  /// ```
  ///
  /// `shareReferralLink` uses the Clikgate SDK's own referral features; you can give a handler of your own
  /// instead. It gets the referral programme the button names (null: your app's default one) and answers true
  /// when the share sheet was shown.
  static void onReferralInvite(Future<bool> Function(String? programId)? handler) =>
      _do(() => _features.actions.invite = handler);

  /// Shows messages with a Question or a Reveal block. Add these two lines when your app should show them:
  ///
  /// ```dart
  /// import 'package:clikgate_engage/blocks.dart';
  ///
  /// ClikgateMessages.useBlocks(questionAndRevealBlocks);
  /// ```
  ///
  /// From then on your app tells Clikgate that it can draw the two blocks each time it asks for its messages,
  /// and only then is it sent messages that hold one. Without it your app is never sent one, and carries none of
  /// their code. Call it once, before [configure] or right after it in the same start-up code; called later
  /// (after an `await`, or from a screen), the messages are asked for twice at every launch. A second call
  /// changes nothing.
  static void useBlocks(MessageBlocks blocks) => _do(() {
        if (MessageBlocks.installed != null) return;
        MessageBlocks.installed = blocks;
        if (blocks is BlockStage) BlockStage.installed = blocks as BlockStage;
        // Messages already asked for without the blocks are asked for once more
        _features.manifest.again();
      });

  /// "Check my setup": what is in place on this phone, step by step, also shown in the dashboard once the
  /// add-on is awake. Test builds only: with a live SDK key the list is empty.
  static Future<List<ClikgateSetupStep>> checkSetup() async {
    final features = _features;
    return SetupFeature.steps(_runtime, features.started ? features.setup : null);
  }

  /// Pairs this phone with the dashboard as a preview phone ("Preview on my phone", "Show now"), with the code
  /// the dashboard shows, or with the text of its QR code when your app scanned it itself (the pairing link:
  /// the code is taken out of it). It works in every kind of build. The add-on first asks the person on the
  /// phone, over your app (the host widget must be on the screen), and sends the code only when they tap
  /// "Pair". A code works once, for ten minutes. True when the person tapped "Pair" and Clikgate took the code;
  /// whoever made the code then confirms this phone in the
  /// dashboard, and only after that is a preview sent to it. A preview of a draft is signed by your
  /// organisation for this one phone and is shown by no other. False, with nothing asked or sent, while in-app
  /// messages are off for the rest of the launch after repeated errors: the code stays unused until the app is
  /// started again.
  ///
  /// The dashboard's QR code is also a Clikgate link: opened on the phone, it opens your app like any of your
  /// links, the add-on asks the person whether to pair, and nothing here needs to be called.
  static Future<bool> pair(String code) => _features.pairing.pair(code);

  /// Ends this phone's time as a preview phone: it forgets its pairing, a preview that is on screen is taken
  /// off, and Clikgate is told so the dashboard lists the phone no more. The phone is unpaired at once, also
  /// when that call doesn't get through. To preview again, pair it again.
  static Future<void> unpair() => _features.pairing.unpair();

  /// Removes the stored images and messages, as at the first download. For testing: with a test SDK key it also
  /// forgets suspected crashes; with a live key they are kept, so the crash protection stays on.
  static void clearCache() => _do(() => _features.clearCache());

  /// The debug log: why each message did or didn't show. Only with a test SDK key, and never in a release
  /// build; it never holds a message's words, a value or anything about the person.
  static bool get isDebugLogEnabled => _features.debugWanted;

  static set isDebugLogEnabled(bool enabled) => _do(() => _features.setDebug(enabled));
}

/// One of your app's own variables, for your team to use in messages and stories as `{{name}}` (for example
/// `first_name`). Names are shared with Clikgate; values stay on this device and are never sent to Clikgate.
/// [name]: a letter, then up to 39 letters, digits or `_`. [description] tells your team what it holds, in a few
/// words; never put a value in it.
class ClikgateLocalVariable {
  const ClikgateLocalVariable(this.name, {this.description});

  final String name;
  final String? description;
}

/// The same as [ClikgateLocalVariable], under the name the documentation's short examples use.
typedef LocalVariable = ClikgateLocalVariable;

/// The same as [ClikgateMessages], under the name the documentation's short examples use
/// (`Engage.setLocalVariables`, `Engage.onMessageValues`).
typedef Engage = ClikgateMessages;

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
