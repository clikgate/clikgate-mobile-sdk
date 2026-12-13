import 'dart:async';
import 'dart:convert';

import '../assets/http.dart';
import '../host/overlay.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/log.dart';

/// Pairing a phone with the dashboard as a preview phone ("Preview on my phone", "Show now").
///
/// A phone becomes a preview phone only by what its user does on it. There are two ways:
///
/// - **A code.** The dashboard shows a code; the person types or scans it in the app, on a screen of the app's
///   own, and the app hands it over (`ClikgateMessages.pair`).
/// - **The dashboard's pairing link.** The QR code of "Preview on my phone" is a Clikgate link on the
///   organisation's own link domain, so it opens the app like any of its links and the Clikgate SDK takes it like
///   any link: the app needs no code for pairing. The add-on sees no link. After the app came to the front it
///   asks the SDK, a few times, which link brought the person last (a read of what the SDK holds: no call, no
///   file), and looks whether that is a pairing link: its link ID has a form no other link's ID has. Any other
///   link, and no link, cause nothing at all. **A link alone pairs nothing:** the person is asked first, on a
///   small sheet that names the app and says what pairing does, and only "Pair" sends the click to Clikgate.
///
/// With either goes this phone's **preview ID**, which the phone makes itself from the system's secure random
/// source: a preview of a draft is signed for one phone's preview ID and only that phone shows it. Clikgate
/// learns the ID and never chooses it. Whoever made the code or the link still confirms the phone in the
/// dashboard before a preview is sent to it, and nothing reaches it but what the organisation signed for it.
///
/// One click is asked about once. The answer is remembered across launches (the SDK goes on naming the same
/// click until another link is opened), unless no answer came from Clikgate: then the click is asked about again
/// the next time the app is started. A phone whose Clikgate SDK makes no calls (opted out, no consent) is asked
/// nothing.
///
/// Pairing works while the add-on sleeps: a team's first draft is previewed before anything is published.
class Pairing {
  Pairing(this.runtime);

  final MessagesRuntime runtime;

  /// Told when this phone has just become a preview phone, and when it has just stopped being one.
  void Function()? onPaired;
  void Function()? onUnpaired;

  /// Told the click of the link that brought the person, each time the add-on looks and it is any other link
  /// than a pairing link (whoever shows the messages a link brings asks about each click once).
  void Function(String clickId)? onClick;

  /// When the add-on looks, after the app came to the front: the SDK asks Clikgate about a link first.
  static const List<int> lookMs = [600, 2000, 5000, 12000, 25000];
  static const String prefix = 'clikgate-pair:';

  /// What the pairing call may say of the phone's model: at most this many characters.
  static const int maxModel = 80;
  static const int _maxName = 60;

  static const String _pair = '${MessageHttp.prefix}pair';
  static const String _byClick = '${MessageHttp.prefix}pair-by-click';
  static const String _unpair = '${MessageHttp.prefix}unpair';

  /// The ID of a pairing link: `lnk_PAIR` and 22 characters of `0-9 A-H J K M N P-T V-Z`. No other link's ID
  /// has this form. And the click of a pairing link: no other click is written like it.
  static final RegExp _link = RegExp(r'^lnk_PAIR[0-9A-HJKMNP-TV-Z]{22}$');
  static final RegExp _click = RegExp(r'^clk_0000000000[0-9A-HJKMNP-TV-Z]{16}$');
  static final RegExp _code = RegExp(r'^[A-Za-z0-9]{6,12}$');

  /// The dashboard's pairing link as its QR code holds it: `https://<the organisation's link domain>/_pair/<code>`.
  static final RegExp _linkText = RegExp(r'^https://[A-Za-z0-9.-]{1,253}/_pair/([A-Za-z0-9]{6,12})/?(?:[?#].*)?$');
  static final RegExp _kept = RegExp(r"[A-Za-z0-9_.,()+/'-]");

  int _round = 0;
  bool _busy = false;
  final List<Timer> _timers = [];

  /// The pairing click that has had its turn in this launch.
  String? _dealt;

  /// The last yes was "Pair and show my values": pictures this phone takes for the dashboard show the app's own
  /// values (on this phone only; they are covered otherwise).
  bool _showValues = false;

  static bool isPairingLink(String linkId) => _link.hasMatch(linkId);
  static bool isPairingClick(String clickId) => _click.hasMatch(clickId);

  /// The pairing code in a scanned or typed text: the bare code, what follows `clikgate-pair:`, or the last
  /// part of the dashboard's pairing link (the text of its QR code); 6 to 12 letters and digits, in capitals.
  /// Null when the text holds no pairing code. Nothing is opened or looked up: the text is only read.
  static String? codeFrom(String? text) {
    if (text == null || text.length > 2048) return null;
    final raw = text.trim();
    final inLink = _linkText.firstMatch(raw)?.group(1);
    final code = inLink ?? (raw.toLowerCase().startsWith(prefix) ? raw.substring(prefix.length) : raw);
    return _code.hasMatch(code) ? code.toUpperCase() : null;
  }

  /// The phone's model as the system names it, for the dashboard's "Pair this phone?": letters and digits of
  /// ASCII, spaces and `_ . , ( ) + / ' -` only, at most [maxModel] characters. Null when nothing is left.
  static String? modelOf(String? name) {
    if (name == null) return null;
    final out = StringBuffer();
    var space = true;
    for (var i = 0; i < name.length && i < 400; i++) {
      final c = name[i];
      if (_kept.hasMatch(c)) {
        out.write(c);
        space = false;
      } else if (!space) {
        // Anything else reads as a space, and spaces never come in a row
        out.write(' ');
        space = true;
      }
    }
    final text = out.toString();
    final cut = (text.length > maxModel ? text.substring(0, maxModel) : text).trim();
    return cut.isEmpty ? null : cut;
  }

  /// True when the pairing call's answer [body] says the code or the click was taken with the preview ID [id]
  /// the phone sent. An answer that names another preview ID isn't one: the phone's ID is never chosen for it.
  static bool taken(List<int> body, String id) {
    try {
      final answer = jsonDecode(utf8.decode(body));
      return answer is Map<Object?, Object?> && (!answer.containsKey('preview_id') || answer['preview_id'] == id);
    } catch (_) {
      return false;
    }
  }

  /// `ClikgateMessages.pair`: asks the person on the phone first, on the add-on's own sheet that names the app
  /// and says what pairing does (as for the dashboard's link), and only on "Pair" sends [code] (as the
  /// dashboard shows it, or the text of its QR code, which is the pairing link) with this phone's preview ID.
  /// True when Clikgate took the code: the phone is a preview phone from then on. False for a text with no code,
  /// "Not now", a question that couldn't be asked (no host widget, a pop-up is up, the app is away) or went with
  /// its screen, a refused code, and a phone that can't be a preview phone now (the breaker stopped the add-on
  /// for this launch). Never throws.
  Future<bool> pair(String code) async =>
      await Guard.async(GuardSite.background, null, () async {
        final valid = codeFrom(code);
        if (valid == null || !await runtime.gate.canPair()) return false;
        final facts = await runtime.host.facts();
        if (facts == null) return false;
        if (!await _confirm(facts.name.trim().isEmpty ? facts.identifier : facts.name.trim())) return false;
        return await _send(_pair, {'code': valid}) == true;
      }) ??
      false;

  /// The add-on's own question for [app]; completes with the person's answer, false when it can't be asked.
  Future<bool> _confirm(String app) {
    final answer = Completer<bool>();
    void said(bool yes) {
      if (!answer.isCompleted) answer.complete(yes);
    }

    if (!runtime.overlay.ask(_question(app, said, () => said(false), () => said(true)))) {
      return Future<bool>.value(false);
    }
    return answer.future;
  }

  /// The question for [app]: "Pair", "Pair and show my values" ([onValues]), or "Not now".
  Question _question(String app, void Function(bool yes) onAnswer, void Function() onGone, void Function() onValues) {
    final words = runtime.words;
    final name = app.length > _maxName ? app.substring(0, _maxName) : app;
    return Question(
      words['pair_title'] ?? '',
      (words['pair_text'] ?? '').replaceAll('{app}', name),
      words['pair_yes'] ?? '',
      words['pair_no'] ?? '',
      (yes) {
        _showValues = false;
        onAnswer(yes);
      },
      onGone: onGone,
      more: words['pair_values'],
      onMore: () {
        _showValues = true;
        onValues();
      },
    );
  }

  /// `ClikgateMessages.unpair`: this phone forgets its preview ID and its pairing at once, previews leave the
  /// screen, and Clikgate is told so the dashboard lists the phone no more. The phone is unpaired whether or
  /// not that call gets through, and nothing is sent from a phone that wasn't paired.
  Future<void> unpair() async {
    await Guard.async(GuardSite.background, null, () async {
      final id = await runtime.gate.unpair();
      _tell(onUnpaired);
      if (id == null) return;
      await runtime.once('POST', _unpair, body: utf8.encode(jsonEncode({'preview_id': id})));
    });
  }

  /// The app is in front (or was just started): looks which link brought the person, a few times.
  void appInFront() {
    _cancel();
    final turn = ++_round;
    for (final ms in lookMs) {
      _timers.add(Guard.later(() {
        if (turn == _round) unawaited(_look());
      }, Duration(milliseconds: ms)));
    }
  }

  /// The app left the front: nothing is looked for until it is back.
  void appAway() {
    _round++;
    _cancel();
  }

  void _cancel() {
    for (final timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
  }

  Future<void> _look() => Guard.async(GuardSite.lifecycle, null, () async {
        final gate = runtime.gate;
        // Not in an app that switched messages off or was given no signing key, and one question at a time
        if (_busy || runtime.overlay.asked.value != null || !runtime.ambient.inFront) return;
        if (!gate.enabledInCode || runtime.signingKeys.isEmpty) return;
        final link = await runtime.core.attribution();
        final clickId = link['cg_click_id'];
        final linkId = link['cg_link_id'];
        if (clickId == null) return;
        if (linkId == null || !isPairingLink(linkId) || !isPairingClick(clickId)) {
          // Any other link. A pairing click is never a click to anybody else: it brings no message and no credit
          final listener = onClick;
          if (listener != null && !isPairingClick(clickId)) {
            Guard.call(GuardSite.callback, null, () => listener(clickId));
          }
          return;
        }
        if (clickId == _dealt) return;
        _busy = true;
        try {
          // Asked about in an earlier launch?
          if (await gate.pairClickKnown(clickId)) {
            _dealt = clickId;
            return;
          }
          // Could this phone be a preview phone at all, and may the Clikgate SDK make a call? A phone that
          // opted out or gave no consent is asked nothing
          if (!await gate.canPair() || await runtime.core.context() == null) return;
          final facts = await runtime.host.facts();
          if (facts == null) return;
          _ask(clickId, linkId, facts.name.trim().isEmpty ? facts.identifier : facts.name.trim());
        } finally {
          _busy = false;
        }
      });

  void _ask(String clickId, String linkId, String app) {
    if (clickId == _dealt) return;
    // The question went with its screen: asked again on the next look
    final question = _question(app, (yes) => _answered(clickId, linkId, yes), () {
      _dealt = null;
      if (runtime.ambient.inFront) appInFront();
    }, () => _answered(clickId, linkId, true));
    // Nobody to ask while no host widget is on the screen, or a message is up: the click is looked at again
    if (runtime.overlay.ask(question)) _dealt = clickId;
  }

  void _answered(String clickId, String linkId, bool yes) {
    final gate = runtime.gate;
    if (!yes) {
      unawaited(Guard.async(GuardSite.background, null, () => gate.pairClickAnswered(clickId)));
      return;
    }
    unawaited(Guard.async(GuardSite.background, null, () async {
      final paired = await _send(_byClick, {'click_id': clickId, 'link_id': linkId});
      // A click with an answer is never asked about again; one without is, the next time the app is started
      if (paired != null) await gate.pairClickAnswered(clickId);
      if (MsgLog.on) MsgLog.d(paired == null ? 'pairing: no answer' : (paired ? 'pairing: taken' : 'pairing: refused'));
    }));
  }

  /// Sends a pairing call with this phone's preview ID. True: the phone is a preview phone now. False: Clikgate
  /// refused (the code or the click was used, or its ten minutes are over). Null: no answer came, or this phone
  /// can't be a preview phone now.
  Future<bool?> _send(String path, Map<String, Object?> ask) async {
    final gate = runtime.gate;
    // A code works once: it isn't spent on a phone that couldn't keep the pairing or show a preview
    if (!await gate.canPair()) return null;
    final id = await gate.pairing();
    if (id == null) return null;
    ask['preview_id'] = id;
    final model = modelOf((await runtime.host.facts())?.model);
    if (model != null) ask['device_model'] = model;
    final sent = MsgClock.micros();
    final answer = await runtime.once('POST', path, body: utf8.encode(jsonEncode(ask)));
    // No answer, or one that says "later": nothing is known about the code or the click
    if (answer == null || answer.status >= 500 || answer.status == 429 || answer.status == 408) return null;
    if (answer.status != 200 || !taken(answer.body, id)) return false;
    // Paired once the pairing is kept: a phone that can't keep it couldn't take a preview. The choice to show the
    // app's own values in its pictures is kept with it
    await gate.paired(showValues: _showValues);
    if (!gate.isPaired) return null;
    if (MsgLog.on) MsgLog.d('pairing: answered in ${(MsgClock.micros() - sent) ~/ 1000} ms');
    _tell(onPaired);
    return true;
  }

  static void _tell(void Function()? listener) {
    if (listener != null) Guard.call(GuardSite.callback, null, listener);
  }
}
