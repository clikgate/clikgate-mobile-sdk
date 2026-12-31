// This add-on is released with exactly one version of clikgate_engage (pubspec.yaml) and works through Engage's own
// runtime: its HTTP client, signature check, limits, event queue and renderer. Nothing of Engage is changed.
// ignore_for_file: implementation_imports
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show PlatformDispatcher;

import 'package:clikgate_engage/src/assets/gate.dart' show AssetNeed;
import 'package:clikgate_engage/src/assets/http.dart' show MessageHttp;
import 'package:clikgate_engage/src/features/contracts.dart' show Catalog, Entry, MessageEvent, RuleContext;
import 'package:clikgate_engage/src/features/features.dart' show Features;
import 'package:clikgate_engage/src/layout/blocks.dart' show MessageBlocks;
import 'package:clikgate_engage/src/layout/model.dart' show ParsedMessage;
import 'package:clikgate_engage/src/runtime/extensions.dart' show ActionSource, RenderRequest;
import 'package:clikgate_engage/src/runtime/runtime.dart' show MessagesRuntime;
import 'package:clikgate_engage/src/safety/clock.dart' show MsgClock;
import 'package:clikgate_engage/src/safety/guard.dart' show MessageRef, Safety;
import 'package:clikgate_engage/src/safety/reasons.dart' show SkipReason;
import 'package:clikgate_engage/src/safety/work.dart' show Work;
import 'package:clikgate_engage/src/trust/actions.dart' show ActionKind, SafeAction;
import 'package:clikgate_engage/src/trust/bytes.dart' show Bytes;
import 'package:clikgate_engage/src/trust/hash.dart' show Sha256;
import 'package:clikgate_engage/src/trust/seal.dart' show SigningState;
import 'package:clikgate_engage/src/view/guarded.dart' show ErrorNet;
import 'package:flutter/widgets.dart';

import 'anchor_report.dart';
import 'anchors.dart';
import 'guidance_read.dart';
import 'guidance_view.dart';

/// One guidance message the phone may show: Engage's view of it (for limits, words and actions) and its layout.
class GuidanceEntry {
  const GuidanceEntry(this.entry, this.layout);

  final Entry entry;
  final GuidanceLayout layout;

  /// The screen it shows on (as Engage names screens); null: none, and it never shows.
  String? get screen => Entry.text(entry.message['screen']) ?? Entry.text(entry.trigger?['screen']);

  /// The same signed message as Engage sees it, with [layout] as its layout: Engage picks the words, values and
  /// pictures a layout uses, so each bubble (and the coach marks' controls) gets its own.
  Entry withLayout(ParsedMessage layout) => Entry(
        ref: entry.ref,
        message: entry.message,
        parsed: layout,
        delivery: entry.delivery,
        notBeforeMs: entry.notBeforeMs,
        notAfterMs: entry.notAfterMs,
        stamp: entry.stamp,
      );
}

/// What is shown: the message, one request per bubble, and the number of this showing.
class GuidanceShowing {
  GuidanceShowing(this.item, this.requests, this.showId, this.overlay);

  final GuidanceEntry item;
  final List<RenderRequest> requests;
  final int showId;
  final OverlayEntry overlay;
  bool closed = false;

  /// The steps whose view was counted in this showing: each once, whatever is drawn again.
  final Set<int> counted = {};

  /// It took one of the session's pop-up slots (once its first bubble was up).
  bool slotTaken = false;

  /// A tap is being carried out: another one does nothing meanwhile.
  bool acting = false;

  MessageRef get ref => item.entry.ref;
}

/// Tooltips, spotlights and coach marks: asks for the guidance manifest, checks it with Engage's verifier, picks
/// what the screen in front shows, draws it beside its anchor, and reports what happened with Engage's in-app
/// events. One at a time, never over an Engage pop-up, a story or the keyboard, and only while Engage is awake.
class GuidanceRuntime {
  GuidanceRuntime(this.runtime, {AnchorReport? report}) : report = report ?? AnchorReport();

  /// The one the app's `ClikgateGuidance.install()` starts.
  static GuidanceRuntime? current;

  static const String manifestPath = '${MessageHttp.prefix}guidance/manifest';
  static const String anchorsPath = '${MessageHttp.prefix}guidance/anchors';
  static const String addonsPath = '${MessageHttp.prefix}addons';
  static const String addonName = 'guidance_widgets';
  static const List<String> capabilities = guidanceFormats;

  /// How long an anchor may take to be laid out after its screen comes up before it counts as not found.
  static const int settleMs = 1000;

  final MessagesRuntime runtime;
  final AnchorReport report;

  /// This package's version, sent with the add-on report.
  String version = '';

  /// Where views, taps, dismissals and skips go: Engage's own event queue. Replaced in tests.
  late void Function(MessageEvent event) record = (event) => features.events.add(event);

  Features get features => Features.of(runtime);

  Timer? _tick;
  List<GuidanceEntry> entries = const [];
  String? _etag;
  int _fetchedAt = -(1 << 52);
  int _refreshMs = 60000;
  int _fails = 0;
  int _engageFetch = -1;

  /// When the list was last refused (401, 403, 410), on the wall clock; null: not refused. A refused list is asked
  /// for again only after a fetch of Engage's own list that came an hour or more later.
  int? _refusedAt;
  static const int refusedWaitMs = 60 * 60 * 1000;

  /// The list kept on disk with its ETag (the add-on's own file), read on the first call of a launch.
  bool _keptRead = false;
  String? _keptEtag;
  String? _keptBody;
  int _scannedAt = -(1 << 52);
  bool _fetching = false;

  /// The guidance manifest's own values (for placeholders) and goals done: worked out for the messages it lists.
  Map<Object?, Object?> _values = const {};
  Set<String> _goals = const {};

  /// How long to wait after the n-th failure in a row, in seconds (as Engage waits for its own calls).
  static const List<int> backoff = [60, 120, 240, 480, 900];
  String? _mode;
  String? _screen;
  int _visitAt = 0;
  final Set<String> _doneThisVisit = {};
  /// Messages that were on the screen in this run of the app: however they left, they don't come back in it.
  final Set<String> _upThisLaunch = {};
  final Set<String> _missing = {};
  bool _reporting = false;
  bool _addonSent = false;
  GuidanceShowing? up;
  bool _pending = false;

  /// Starts watching. Safe to call more than once.
  void start() {
    if (_tick != null) return;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _safely(_onTick));
    Anchors.instance.addListener(_anchorsChanged);
  }

  void stop() {
    _tick?.cancel();
    _tick = null;
    Anchors.instance.removeListener(_anchorsChanged);
    close('gone');
  }

  void _anchorsChanged() => _safely(consider);

  /// Runs [run]; a fault in guidance ends the guidance that is up and goes no further (it never counts against
  /// Engage's own safety limits, and never reaches the app).
  void _safely(void Function() run) {
    try {
      run();
    } catch (_) {
      close('gone');
    }
  }

  /// Runs [work] in the background; whatever it throws stays here.
  void _later(Future<void> Function() work) => unawaited(Future<void>.sync(work).catchError((Object _) {}));

  void _onTick() {
    final mode = runtime.gate.current;
    if (mode == null || !features.started) {
      if (up != null) close('gone');
      return;
    }
    // Nothing happens while the app is away: no call, no scan
    if (!runtime.ambient.inFront) {
      if (up != null) close('gone');
      return;
    }
    if (mode.mode != _mode) {
      _mode = mode.mode;
      entries = const [];
      _etag = null;
      _fetchedAt = -(1 << 52);
      _engageFetch = -1;
      _fails = 0;
      _refusedAt = null;
      _keptRead = false;
      _keptEtag = null;
      _keptBody = null;
    }
    final now = MsgClock.raw() ~/ 1000;
    if (_due(now)) _later(fetch);
    if (!_addonSent) _later(reportAddon);
    final screen = features.screens.screen;
    if (screen != _screen) {
      _screen = screen;
      _visitAt = now;
      _doneThisVisit.clear();
      if (up != null) close('gone');
    }
    final showing = up;
    if (showing != null && (runtime.overlay.up != null || runtime.stories.showing)) close('gone');
    if (mode.mode == 'test' && screen != null && now - _scannedAt >= 5000) {
      _scannedAt = now;
      _later(() => reportAnchors(screen));
    }
    consider();
  }

  /// The guidance manifest is asked for when the add-on wakes and each time Engage asks for its own manifest
  /// (which it does when Clikgate says something changed), never sooner than the manifest's `refresh_seconds`
  /// after the last call, and after a failure only once the wait for it is over (60 s, then 2, 4, 8 and 15 min).
  bool _due(int nowMs) {
    if (_fetching) return false;
    final mode = runtime.gate.current;
    if (mode == null || !runtime.keysFit(mode.mode)) return false;
    final since = nowMs - _fetchedAt;
    final refused = _refusedAt;
    if (refused != null) return features.manifest.lastFetchMs >= refused + refusedWaitMs;
    if (_fails > 0) return since >= backoff[(_fails - 1).clamp(0, backoff.length - 1)] * 1000;
    final first = _engageFetch < 0;
    final engageAsked = features.manifest.lastFetchMs != _engageFetch;
    return (first || engageAsked) && since >= _refreshMs;
  }

  /// Asks for the guidance manifest (Engage's client, its hourly cap and its headers) and takes in what passed
  /// Engage's verifier. A 304 keeps what is held.
  Future<void> fetch() async {
    final http = runtime.http;
    final mode = runtime.gate.current;
    if (http == null || mode == null || _fetching) return;
    if (!runtime.calls.take(manifestPath, false)) return;
    _fetching = true;
    _fetchedAt = MsgClock.raw() ~/ 1000;
    _engageFetch = features.manifest.lastFetchMs;
    var ok = false;
    final files = runtime.files;
    final keptFile = '${mode.folder}/$_listFile-${mode.mode}.json';
    try {
      if (!_keptRead) {
        _keptRead = true;
        try {
          final kept = jsonDecode(await files.readText(keptFile, maxGuidanceBytes * 2) ?? 'null');
          if (kept is Map && kept['etag'] is String && kept['body'] is String) {
            _keptEtag = kept['etag'] as String;
            _keptBody = kept['body'] as String;
          }
        } catch (_) {
          // A list that can't be read is asked for whole
        }
      }
      final etag = _etag ?? _keptEtag;
      final texts = features.texts;
      final version = features.appVersion;
      final answer = await http.call('GET', manifestPath,
          query: {if (version != null && version.isNotEmpty) 'app_version': version.length > 50 ? version.substring(0, 50) : version},
          headers: {
            'Clikgate-App-Language': texts.language,
            'Clikgate-Phone-Language': texts.phoneLanguage,
            'Clikgate-App-Languages': (texts.languages.isEmpty ? [texts.language] : texts.languages).take(100).join(','),
            if (etag != null) 'If-None-Match': etag,
          },
          maxBytes: maxGuidanceBytes);
      if (runtime.gate.current?.mode != mode.mode || answer == null) return;
      if (answer.status == 401 || answer.status == 403 || answer.status == 410) {
        // Not for this app now (the switch is off, the key refused): nothing held is shown, and it isn't asked for
        // again as if it were a failure (Engage's own calls tell the Clikgate SDK about a refused key)
        entries = const [];
        _etag = null;
        _keptEtag = null;
        _keptBody = null;
        unawaited(files.remove(keptFile).catchError((Object _) {}));
        _refusedAt = MsgClock.wallMs();
        ok = true;
        close('gone');
        return;
      }
      _refusedAt = null;
      final Uint8List body;
      if (answer.status == 304) {
        // Held in memory: nothing changes. Kept on disk from an earlier launch: read again, as when it came
        if (_etag != null) {
          ok = true;
          return;
        }
        final kept = _keptBody;
        if (kept == null) return;
        body = Uint8List.fromList(utf8.encode(kept));
      } else if (answer.status == 200) {
        body = answer.body;
      } else {
        return;
      }
      final newEtag = answer.status == 304 ? etag : answer.etag;
      final engageState = await files.readText(mode.signingFile);
      // Engage's memory can't be read (a file cut off half way): nothing is checked until it can
      if (engageState != null && !SigningState.readable(engageState)) return;
      final ownFile = '${mode.folder}/$_signingFile-${mode.mode}.json';
      final ownState = await files.readText(ownFile);
      final memory = SigningState.decode(engageState);
      final own = SigningState.decode(ownState != null && SigningState.readable(ownState) ? ownState : null);
      for (final MapEntry(:key, :value) in own.entries.entries) {
        if (key.startsWith('#')) {
          memory.entries[key] = 0;
        } else {
          memory.saw(key, value);
        }
      }
      final before = SigningState.decode(memory.encode());
      final job = GuidanceJob(
        body: body,
        keys: List<String>.of(runtime.signingKeys),
        mode: mode.mode,
        platform: mode.facts.platform,
        identifier: mode.facts.identifier,
        nowSeconds: MsgClock.wallMs() ~/ 1000,
        state: memory.encode(),
        held: await files.readText(mode.settingsFile),
        blocks: MessageBlocks.installed,
      );
      final GuidanceManifest? read;
      try {
        read = await Work.run(readGuidance, job);
      } catch (_) {
        return;
      }
      if (read == null || runtime.gate.current?.mode != mode.mode) return;
      // What this check learned for good (newer versions, withdrawals, revoked keys) goes to the add-on's own file
      // first, never to Engage's; when it can't be written, nothing this phone hadn't seen before is used
      final state = read.state;
      final remembered = state == null || await files.writeText(ownFile, state);
      _refreshMs = read.refreshSeconds * 1000;
      final catalog = Catalog(read.json);
      _values = catalog.values;
      _goals = catalog.goalsDone;
      for (final (id, version, detail) in read.refused) {
        Safety.note(MessageRef(id, version), SkipReason.signatureInvalid, detail);
      }
      final taken = <GuidanceEntry>[];
      for (final item in read.messages) {
        final sealed = item.sealed;
        if (!remembered && before.newest(sealed.id) < sealed.version) continue;
        final ref = MessageRef(sealed.id, sealed.version, variant: sealed.variant, preview: sealed.preview);
        final layout = item.layout;
        if (layout == null) {
          Safety.refuse(ref, item.problem ?? SkipReason.invalidLayout);
          continue;
        }
        taken.add(GuidanceEntry(
            Entry(
              ref: ref,
              message: sealed.message,
              parsed: layout.steps.first.layout,
              delivery: item.delivery,
              notBeforeMs: (sealed.notBefore ?? 0) * 1000,
              notAfterMs: (sealed.notAfter ?? 0) * 1000,
              stamp: sealed.digest,
            ),
            layout));
      }
      taken.sort((a, b) => b.entry.priority.compareTo(a.entry.priority));
      entries = taken;
      _etag = newEtag;
      ok = true;
      // Kept with its ETag for the next launch's first call (the add-on's own file, never Engage's)
      if (answer.status == 200) {
        if (newEtag != null) {
          _keptEtag = newEtag;
          _keptBody = utf8.decode(body, allowMalformed: true);
          unawaited(files.writeText(keptFile, jsonEncode({'etag': newEtag, 'body': _keptBody})).catchError((Object _) => false));
        } else {
          _keptEtag = null;
          _keptBody = null;
          unawaited(files.remove(keptFile).catchError((Object _) {}));
        }
      }
      // What is up and no longer listed goes
      final showing = up;
      if (showing != null && !taken.any((item) => item.entry.ref.key == showing.ref.key)) close('gone');
      consider();
    } finally {
      _fetching = false;
      _fails = ok ? 0 : (_fails + 1).clamp(1, backoff.length);
    }
  }

  static const String _signingFile = 'guidance-signing';
  static const String _listFile = 'guidance-list';

  RuleContext _rules(int now) {
    final views = PlatformDispatcher.instance.views;
    final size = views.isEmpty ? Size.zero : views.first.physicalSize / views.first.devicePixelRatio;
    return RuleContext(
      nowMs: now,
      appLanguage: features.texts.language,
      phoneLanguage: features.texts.phoneLanguage,
      appVersion: features.appVersion,
      deviceType: size.shortestSide >= 600 ? 'tablet' : 'phone',
    );
  }

  bool _eligible(Entry entry, Catalog catalog, int now) {
    // Drafts are previewed with Engage's own pop-ups; guidance shows published messages only
    if (entry.preview) return false;
    if (entry.notBeforeMs > 0 && now < entry.notBeforeMs) return false;
    if (entry.notAfterMs > 0 && now >= entry.notAfterMs) return false;
    final ctx = _rules(now);
    if (!Features.rules.scheduled(entry.schedule, ctx)) return false;
    if (!Features.rules.conditions(entry.conditions, ctx)) return false;
    // A goal the guidance manifest says is done (Engage's own manifest may not list it)
    final goal = Entry.text(entry.limits['goal_key']);
    if (entry.limits['stop_after_goal'] == true && goal != null && _goals.contains(goal)) return false;
    // Engage's limiter: the message's own limits, the person-level caps and pop-ups per session
    if (features.ledger.blocked(entry, catalog, now, overlay: true) != null) return false;
    return Safety.mayShow(entry.ref);
  }

  /// Shows the first message that is due on the screen in front, when one may come up now.
  void consider() {
    if (up != null || _pending || entries.isEmpty) return;
    final screen = features.screens.screen;
    final catalog = features.manifest.catalog;
    if (screen == null || catalog == null || catalog.quiet(screen)) return;
    if (!runtime.overlay.canShow()) return;
    final now = MsgClock.wallMs();
    final size = _screenSize();
    for (final item in entries) {
      final entry = item.entry;
      if (item.screen != screen || _doneThisVisit.contains(entry.id) || _upThisLaunch.contains(entry.id)) continue;
      final trigger = entry.triggerType;
      if (trigger != null && trigger != 'screen_view') continue;
      if (!_eligible(entry, catalog, now)) continue;
      final anchor = item.layout.steps.first.anchor;
      final frame = Anchors.instance.frame(anchor, screen: size);
      if (frame == null || !frame.visible) {
        // Laid out late is fine; still missing once the screen has settled is reported, and nothing is guessed
        if (MsgClock.raw() ~/ 1000 - _visitAt < settleMs) continue;
        _doneThisVisit.add(entry.id);
        anchorMissing(entry.ref, anchor, null);
        continue;
      }
      _doneThisVisit.add(entry.id);
      _pending = true;
      unawaited(_show(item, catalog, anchor).whenComplete(() => _pending = false));
      return;
    }
  }

  Size _screenSize() {
    final views = PlatformDispatcher.instance.views;
    return views.isEmpty ? Size.zero : views.first.physicalSize / views.first.devicePixelRatio;
  }

  Future<void> _show(GuidanceEntry item, Catalog catalog, String anchor) async {
    final entry = item.entry;
    // Pictures come only from Engage's store, checked against the signed message: one that isn't there yet waits
    final assets = entry.message['assets'];
    final store = runtime.assets;
    if (assets is Map<Object?, Object?> && assets.isNotEmpty) {
      final views = PlatformDispatcher.instance.views;
      final ratio = views.isEmpty ? 1.0 : views.first.devicePixelRatio;
      final needs = [
        for (final id in assets.keys.take(8))
          if (id is String) AssetNeed.from(assets, id, ratio),
      ];
      if (store == null || needs.contains(null) || !await store.ready(needs.cast<AssetNeed>())) return;
    }
    // The person may have moved on while the pictures were looked at
    if (features.screens.screen != item.screen || up != null || !runtime.overlay.canShow()) return;
    final context = Anchors.instance.contextOf(anchor, screen: _screenSize());
    final overlay = context == null || !context.mounted ? null : Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    final requests = this.requests(item, catalog);
    if (requests == null) return;
    present(item, requests, overlay);
  }

  /// One request per bubble, each with the words, values and pictures its own layout uses, in the language picked
  /// for this person; coach marks also with their controls' words. Null when any of them has no words.
  List<RenderRequest>? requests(GuidanceEntry item, Catalog catalog) {
    final entry = item.entry;
    final values = {...catalog.values, ..._values};
    final goals = {...catalog.goalsDone, ..._goals};
    final controls = item.layout.controlsLayout;
    final words = controls == null ? null : features.texts.choose(item.withLayout(controls), catalog, values, goals);
    if (controls != null && words == null) return null;
    final policy = features.manifest.policyOf(entry);
    final out = <RenderRequest>[];
    for (final step in item.layout.steps) {
      final choice = features.texts.choose(item.withLayout(step.layout), catalog, values, goals);
      if (choice == null) return null;
      out.add(RenderRequest(
        ref: entry.ref,
        message: step.layout,
        texts: {...?words?.texts, ...choice.texts},
        policy: policy,
        assets: entry.message['assets'],
        values: choice.values,
        theme: features.theme.tokens,
        rtl: choice.rtl,
        goalsDone: goals,
        textScaleCap: catalog.textScaleCap,
        images: choice.images,
        local: entry.localNames(catalog.variableMaxLength),
      ));
    }
    return out;
  }

  /// The first bubble of [showing] is on screen: it takes one of the session's pop-up slots now, not before.
  void firstUp(GuidanceShowing showing) {
    if (showing.slotTaken) return;
    showing.slotTaken = true;
    features.ledger.overlayShown(showing.item.entry, MsgClock.wallMs());
  }

  /// Puts [item] up in [overlay], one bubble request per step.
  @visibleForTesting
  GuidanceShowing present(GuidanceEntry item, List<RenderRequest> requests, OverlayState overlay) {
    late final GuidanceShowing showing;
    final mount = OverlayEntry(builder: (_) => GuidanceView(runtime: this, showing: showing));
    showing = GuidanceShowing(item, requests, runtime.nextShowId(), mount);
    up = showing;
    // Errors in a bubble stay in it, also when guidance is the first thing of Clikgate's drawn in this launch
    ErrorNet.install();
    overlay.insert(mount);
    return showing;
  }

  /// How a person can close guidance, in the words every platform sends with `inapp_dismiss` (`swipe`: only when the
  /// layout allows it).
  static const List<String> dismissals = ['close_button', 'tap_outside', 'back', 'skip', 'done', 'auto', 'swipe'];

  /// Takes what is up down. [reason] goes out with `inapp_dismiss` when it is one of [dismissals]; a closing that
  /// wasn't the person's (`gone`, `action`) sends none.
  void close(String reason, {String? stepId}) {
    final showing = up;
    if (showing == null || showing.closed) return;
    showing.closed = true;
    up = null;
    _upThisLaunch.add(showing.item.entry.id);
    showing.overlay
      ..remove()
      ..dispose();
    if (dismissals.contains(reason)) {
      record(MessageEvent(MessageEvent.dismiss, showing.ref,
          atMs: MsgClock.wallMs(), reason: reason, slideId: stepId));
    }
    unawaited(features.ledger.save());
  }

  /// [showing]'s widget left the tree without being closed here (the app's overlay went): nothing is reported.
  void gone(GuidanceShowing showing) {
    if (showing.closed) return;
    showing.closed = true;
    _upThisLaunch.add(showing.item.entry.id);
    if (identical(up, showing)) up = null;
  }

  /// The bubble [stepId] (null: a tooltip or spotlight) was on screen for a second.
  void viewed(GuidanceShowing showing, int step, int visibleMs) {
    if (!showing.counted.add(step)) return;
    final entry = showing.item.entry;
    final now = MsgClock.wallMs();
    final ms = visibleMs.clamp(1000, 60000);
    if (showing.counted.length == 1) {
      record(MessageEvent(MessageEvent.view, showing.ref,
          atMs: now, language: features.texts.language, visibleMs: ms, visiblePercent: 100));
      features.ledger.viewed(entry, now);
      unawaited(features.ledger.save());
    }
    final id = showing.item.layout.steps[step].id;
    if (id != null) {
      record(MessageEvent(MessageEvent.slideView, showing.ref,
          atMs: now, slideId: id, visibleMs: ms, visiblePercent: 100));
    }
  }

  /// A tap on a checked action: reported as Engage reports taps, then carried out by the app's performer. True
  /// when the bubble should close.
  Future<bool> tapped(SafeAction action, ActionSource source, Map<String, String> values, String? stepId) async {
    final now = MsgClock.wallMs();
    record(MessageEvent(MessageEvent.tap, source.ref,
        atMs: now,
        slideId: stepId,
        buttonId: source.block?.block.id ?? 'message',
        actionType: action.linkId != null ? 'clikgate_link' : _wire(action.kind),
        linkId: action.linkId));
    final entry = up?.item.entry;
    if (entry != null) {
      features.ledger.tapped(entry, now);
      unawaited(features.ledger.save());
    }
    final performer = runtime.actions;
    if (performer == null) return false;
    return await performer.perform(action, values, source);
  }

  static String _wire(ActionKind kind) => switch (kind) {
        ActionKind.appPath || ActionKind.appLink => 'deep_link',
        ActionKind.web => 'web',
        ActionKind.message => 'message',
        ActionKind.referralInvite => 'referral_invite',
        ActionKind.custom => 'custom',
        ActionKind.close => 'close',
      };

  /// The anchor wasn't on screen: nothing is shown, and Clikgate hears it once per message, version and session.
  void anchorMissing(MessageRef ref, String anchor, String? stepId) {
    if (!_missing.add('${ref.key}:${stepId ?? ''}')) return;
    record(MessageEvent(MessageEvent.skipped, ref,
        atMs: MsgClock.wallMs(), reason: 'anchor_not_found', detail: anchor, slideId: stepId));
  }

  /// Test mode: the anchors laid out on [screen], at most once a minute per screen, names only.
  Future<void> reportAnchors(String screen) async {
    final size = _screenSize();
    report.observe(screen, {
      for (final name in Anchors.instance.names)
        if (Anchors.instance.frame(name, screen: size)?.visible ?? false) name,
    });
    final http = runtime.http;
    if (_reporting || http == null) return;
    final body = report.take(appVersion: features.appVersion);
    if (body == null) return;
    _reporting = true;
    try {
      final answer = await http.call('POST', anchorsPath, body: utf8.encode(jsonEncode(body)), maxBytes: 4096);
      if (answer == null || answer.status != 200) {
        report.failed(body);
      } else {
        report.succeeded();
      }
    } finally {
      _reporting = false;
    }
  }

  static const String _markerFile = 'guidance-addon.json';

  /// `POST /v1/sdk/inapp/addons` (the add-ons report): which guidance formats this app draws, once per app version and add-on version (and
  /// again when the server says), so guidance is sent only to apps that can show it. Names only.
  Future<void> reportAddon() async {
    final mode = runtime.gate.current;
    final http = runtime.http;
    if (mode == null || http == null) return;
    // Once per launch at most: a failure waits for the next app open
    _addonSent = true;
    final files = runtime.files;
    final marker = '${mode.modeFolder}/$_markerFile';
    final appVersion = features.appVersion ?? '';
    final ctx = await runtime.core.context();
    if (ctx == null) return;
    // Sent again on a new installation (a backup restored on another phone)
    final install = Bytes.hex(Sha256.of(utf8.encode(ctx.installationId))).substring(0, 16);
    final hash = capabilities.join(',');
    final now = MsgClock.wallMs() ~/ 1000;
    try {
      final held = jsonDecode(await files.readText(marker, 4096) ?? '{}');
      if (held is Map<String, Object?> &&
          held['app_version'] == appVersion &&
          held['addon_version'] == version &&
          held['capabilities_hash'] == hash &&
          held['mode'] == mode.mode &&
          held['installation'] == install &&
          now < ((held['again_at'] as int?) ?? 0)) {
        return;
      }
    } catch (_) {
      // A marker that can't be read is sent again
    }
    {
      // Engage's own client: the SDK's key, version and installation id, its opt-out and consent, https only
      final answer = await http.call('POST', addonsPath,
          body: utf8.encode(jsonEncode({
            'addon': addonName,
            'version': version,
            if (appVersion.isNotEmpty) 'app_version': appVersion,
            'capabilities': capabilities,
          })),
          maxBytes: 4096);
      if (answer == null || answer.status != 200) return;
      var again = 2592000;
      try {
        final said = jsonDecode(utf8.decode(answer.body));
        if (said is Map<String, Object?> && said['report_again_after_seconds'] is int) {
          again = (said['report_again_after_seconds'] as int).clamp(3600, 31536000);
        }
      } catch (_) {
        // The default wait
      }
      await files.writeText(
          marker,
          jsonEncode({
            'app_version': appVersion,
            'addon_version': version,
            'capabilities_hash': hash,
            'mode': mode.mode,
            'installation': install,
            'again_at': now + again,
          }));
    }
  }
}
