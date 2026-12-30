// This add-on is released with exactly one version of clikgate_engage (pubspec.yaml) and works through Engage's own
// runtime: its HTTP client, signature check, limits, event queue and renderer. Nothing of Engage is changed.
// ignore_for_file: implementation_imports
import 'dart:async';
import 'dart:convert';
import 'dart:ui' show PlatformDispatcher;

import 'package:clikgate_engage/src/assets/gate.dart' show AssetNeed;
import 'package:clikgate_engage/src/assets/http.dart' show MessageHttp;
import 'package:clikgate_engage/src/assets/transport.dart' show IoTransport, MessageTransport;
import 'package:clikgate_engage/src/features/contracts.dart' show Catalog, Entry, MessageEvent, RuleContext;
import 'package:clikgate_engage/src/features/features.dart' show Features;
import 'package:clikgate_engage/src/layout/blocks.dart' show MessageBlocks;
import 'package:clikgate_engage/src/runtime/extensions.dart' show ActionSource, RenderRequest;
import 'package:clikgate_engage/src/runtime/runtime.dart' show MessagesRuntime;
import 'package:clikgate_engage/src/safety/clock.dart' show GuardSite, MsgClock;
import 'package:clikgate_engage/src/safety/guard.dart' show Guard, MessageRef, Safety;
import 'package:clikgate_engage/src/safety/reasons.dart' show SkipReason;
import 'package:clikgate_engage/src/safety/work.dart' show Work;
import 'package:clikgate_engage/src/trust/actions.dart' show ActionKind, SafeAction;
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
}

/// What is shown: the message, one request per bubble, and the number of this showing.
class GuidanceShowing {
  GuidanceShowing(this.item, this.requests, this.showId, this.overlay);

  final GuidanceEntry item;
  final List<RenderRequest> requests;
  final int showId;
  final OverlayEntry overlay;
  bool closed = false;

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
  static const String addonName = 'guidance_widgets';
  static const List<String> capabilities = guidanceFormats;

  /// How long an anchor may take to be laid out after its screen comes up before it counts as not found.
  static const int settleMs = 1000;

  final MessagesRuntime runtime;
  final AnchorReport report;

  /// This package's version, sent with the add-on report.
  String version = '';

  /// The connection the add-on report goes over (Engage's own client allows in-app paths only). Replaced in tests.
  MessageTransport Function() transport = IoTransport.new;

  /// Where views, taps, dismissals and skips go: Engage's own event queue. Replaced in tests.
  late void Function(MessageEvent event) record = (event) => features.events.add(event);

  Features get features => Features.of(runtime);

  Timer? _tick;
  List<GuidanceEntry> entries = const [];
  String? _etag;
  int _fetchedAt = -(1 << 52);
  int _refreshMs = 300000;
  bool _fetching = false;
  String? _mode;
  String? _screen;
  int _visitAt = 0;
  final Set<String> _doneThisVisit = {};
  final Set<String> _missing = {};
  bool _reporting = false;
  bool _addonSent = false;
  GuidanceShowing? up;
  bool _pending = false;

  /// Starts watching. Safe to call more than once.
  void start() {
    if (_tick != null) return;
    _tick = Timer.periodic(const Duration(milliseconds: 500), (_) => Guard.call(GuardSite.timer, null, _onTick));
    Anchors.instance.addListener(_anchorsChanged);
  }

  void stop() {
    _tick?.cancel();
    _tick = null;
    Anchors.instance.removeListener(_anchorsChanged);
    close('gone');
  }

  void _anchorsChanged() => Guard.call(GuardSite.callback, null, consider);

  void _onTick() {
    final mode = runtime.gate.current;
    if (mode == null || !features.started) {
      if (up != null) close('gone');
      return;
    }
    if (mode.mode != _mode) {
      _mode = mode.mode;
      entries = const [];
      _etag = null;
      _fetchedAt = -(1 << 52);
    }
    final now = MsgClock.raw() ~/ 1000;
    if (!_fetching && now - _fetchedAt >= _refreshMs) unawaited(fetch());
    if (!_addonSent) unawaited(reportAddon());
    final screen = features.screens.screen;
    if (screen != _screen) {
      _screen = screen;
      _visitAt = now;
      _doneThisVisit.clear();
      if (up != null) close('gone');
    }
    final showing = up;
    if (showing != null && (runtime.overlay.up != null || runtime.stories.showing || !runtime.ambient.inFront)) {
      close('gone');
    }
    if (mode.mode == 'test' && screen != null) unawaited(reportAnchors(screen));
    consider();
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
    try {
      final texts = features.texts;
      final version = features.appVersion;
      final answer = await http.call('GET', manifestPath,
          query: {if (version != null && version.isNotEmpty) 'app_version': version.length > 50 ? version.substring(0, 50) : version},
          headers: {
            'Clikgate-App-Language': texts.language,
            'Clikgate-Phone-Language': texts.phoneLanguage,
            'Clikgate-App-Languages': (texts.languages.isEmpty ? [texts.language] : texts.languages).take(100).join(','),
            if (_etag != null && entries.isNotEmpty) 'If-None-Match': _etag!,
          },
          maxBytes: maxGuidanceBytes);
      if (answer == null || answer.status != 200 || runtime.gate.current?.mode != mode.mode) return;
      final files = runtime.files;
      final job = GuidanceJob(
        body: answer.body,
        keys: List<String>.of(runtime.signingKeys),
        mode: mode.mode,
        platform: mode.facts.platform,
        identifier: mode.facts.identifier,
        nowSeconds: MsgClock.wallMs() ~/ 1000,
        state: await files.readText(mode.signingFile),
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
      _refreshMs = read.refreshSeconds * 1000;
      for (final (id, version, detail) in read.refused) {
        Safety.note(MessageRef(id, version), SkipReason.signatureInvalid, detail);
      }
      final taken = <GuidanceEntry>[];
      for (final item in read.messages) {
        final sealed = item.sealed;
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
      _etag = answer.etag;
      consider();
    } finally {
      _fetching = false;
    }
  }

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
      if (item.screen != screen || _doneThisVisit.contains(entry.id)) continue;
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
    final context = Anchors.instance.contextOf(anchor);
    final overlay = context == null || !context.mounted ? null : Overlay.maybeOf(context, rootOverlay: true);
    final choice = features.texts.choose(entry, catalog, catalog.values, catalog.goalsDone);
    if (overlay == null || choice == null || up != null || !runtime.overlay.canShow()) return;
    final policy = features.manifest.policyOf(entry);
    final requests = [
      for (final step in item.layout.steps)
        RenderRequest(
          ref: entry.ref,
          message: step.layout,
          texts: choice.texts,
          policy: policy,
          assets: assets,
          values: choice.values,
          theme: features.theme.tokens,
          rtl: choice.rtl,
          goalsDone: catalog.goalsDone,
          textScaleCap: catalog.textScaleCap,
          images: choice.images,
          local: entry.localNames(catalog.variableMaxLength),
        ),
    ];
    present(item, requests, overlay);
    features.ledger.overlayShown(entry, MsgClock.wallMs());
  }

  /// Puts [item] up in [overlay], one bubble request per step.
  @visibleForTesting
  GuidanceShowing present(GuidanceEntry item, List<RenderRequest> requests, OverlayState overlay) {
    late final GuidanceShowing showing;
    final mount = OverlayEntry(builder: (_) => GuidanceView(runtime: this, showing: showing));
    showing = GuidanceShowing(item, requests, runtime.nextShowId(), mount);
    up = showing;
    overlay.insert(mount);
    return showing;
  }

  /// Takes what is up down. [reason] goes out with `inapp_dismiss` when the person closed it (`close`, `outside`,
  /// `swipe`, `back`, `skip`, `auto`); `gone` and `action` send none.
  void close(String reason, {String? stepId}) {
    final showing = up;
    if (showing == null || showing.closed) return;
    showing.closed = true;
    up = null;
    showing.overlay.remove();
    if (reason != 'gone' && reason != 'action') {
      record(MessageEvent(MessageEvent.dismiss, showing.ref,
          atMs: MsgClock.wallMs(), reason: reason, slideId: stepId));
    }
    unawaited(features.ledger.save());
  }

  /// [showing]'s widget left the tree without being closed here (the app's overlay went): nothing is reported.
  void gone(GuidanceShowing showing) {
    if (showing.closed) return;
    showing.closed = true;
    if (identical(up, showing)) up = null;
  }

  /// The bubble [stepId] (null: a tooltip or spotlight) was on screen for a second.
  void viewed(GuidanceShowing showing, int step, int visibleMs) {
    final entry = showing.item.entry;
    final now = MsgClock.wallMs();
    final ms = visibleMs.clamp(1000, 60000);
    if (step == 0) {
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
        if (Anchors.instance.frame(name, screen: size) != null) name,
    });
    final http = runtime.http;
    if (_reporting || http == null) return;
    final body = report.take(appVersion: features.appVersion);
    if (body == null) return;
    _reporting = true;
    try {
      final answer = await http.call('POST', anchorsPath, body: utf8.encode(jsonEncode(body)), maxBytes: 4096);
      if (answer == null || answer.status != 200) report.failed(body);
    } finally {
      _reporting = false;
    }
  }

  static const String _markerFile = 'guidance-addon.json';

  /// `POST /v1/sdk/addons`: which guidance formats this app draws, once per app version and add-on version (and
  /// again when the server says), so guidance is sent only to apps that can show it. Names only.
  Future<void> reportAddon() async {
    _addonSent = true;
    final mode = runtime.gate.current;
    if (mode == null) return;
    final files = runtime.files;
    final marker = '${mode.folder}/$_markerFile';
    final appVersion = features.appVersion ?? '';
    final hash = capabilities.join(',');
    final now = MsgClock.wallMs() ~/ 1000;
    try {
      final held = jsonDecode(await files.readText(marker, 4096) ?? '{}');
      if (held is Map<String, Object?> &&
          held['app_version'] == appVersion &&
          held['addon_version'] == version &&
          held['capabilities_hash'] == hash &&
          held['mode'] == mode.mode &&
          now < ((held['again_at'] as int?) ?? 0)) {
        return;
      }
    } catch (_) {
      // A marker that can't be read is sent again
    }
    final ctx = await runtime.core.context();
    if (ctx == null) return;
    final Uri address;
    try {
      address = Uri.parse('${ctx.apiBaseUrl.replaceFirst(RegExp(r'/+$'), '')}/v1/sdk/addons');
    } catch (_) {
      return;
    }
    if (const bool.fromEnvironment('dart.vm.product') && !IoTransport.reachable(address)) return;
    final wire = transport();
    try {
      final answer = await wire.send('POST', address, {
        'Clikgate-SDK-Key': ctx.sdkKey,
        'Clikgate-SDK-Version': ctx.sdkVersion,
        'Clikgate-Installation-Id': ctx.installationId,
        'Content-Type': 'application/json; charset=utf-8',
        'Accept': 'application/json',
      }, utf8.encode(jsonEncode({
        'addon': addonName,
        'version': version,
        if (appVersion.isNotEmpty) 'app_version': appVersion,
        'capabilities': capabilities,
      })), 4096);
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
            'again_at': now + again,
          }));
    } finally {
      if (wire is IoTransport) wire.close();
    }
  }
}
