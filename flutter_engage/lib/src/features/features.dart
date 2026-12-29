import 'dart:async';
import 'dart:convert';

import '../assets/gate.dart';
import '../assets/http.dart';
import '../gate/gate.dart';
import '../host/overlay.dart';
import '../layout/blocks.dart';
import '../layout/model.dart';
import '../runtime/extensions.dart';
import '../runtime/runtime.dart';
import '../runtime/values.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/log.dart';
import '../safety/reasons.dart';
import '../story/chrome.dart';
import '../story/host.dart';
import '../trust/actions.dart';
import '../trust/bytes.dart';
import '../trust/hash.dart';
import 'actions.dart';
import 'contracts.dart';
import 'events.dart';
import 'ledger.dart';
import 'manifest.dart';
import 'pairing.dart';
import 'previews.dart';
import 'rules.dart';
import 'screens.dart';
import 'setup.dart';
import 'texts.dart';
import 'theme.dart';
import 'version.dart';

/// A moment that may bring up a bottom sheet, a dialog or a full-screen message.
enum _Moment { open, manifest, screen, seconds, arrival, resume }

/// Everything built on the renderer core, held together: the manifest, what each place shows (schedule, phone
/// conditions, limits, priority and ties, languages, images ready), when a pop-up message shows (the app opens,
/// a screen, seconds on a screen, a goal reached, a link that opened the app, the dashboard's "Show now"),
/// follow-ons, the events, the report and "Check my setup".
///
/// The parts never call each other: each is asked here for what it knows. What the app sets before the add-on
/// wakes (its theme, languages, screens, actions) is only kept; everything that costs anything starts with
/// [start], the first time the activation gate opens. Pairing alone works while the add-on sleeps.
class Features extends DisplayListener implements MessageSource, GateListener {
  Features(this.runtime)
      : actions = ActionsFeature(runtime),
        pairing = Pairing(runtime) {
    screens.attach(runtime.routes);
    runtime.frontChanged = _front;
    pairing
      ..onPaired = _paired
      ..onUnpaired = _unpaired
      ..onClick = _click;
  }

  static final Expando<Features> _made = Expando<Features>();

  /// The one for [runtime], made the first time it is asked for.
  static Features of(MessagesRuntime runtime) => _made[runtime] ??= Features(runtime);

  /// Given to the runtime as what to call the first time the gate opens.
  static void install(MessagesRuntime runtime) => of(runtime).start();

  final MessagesRuntime runtime;
  final ThemeFeature theme = ThemeFeature();
  final TextsFeature texts = TextsFeature();
  final ScreensFeature screens = ScreensFeature();
  final ActionsFeature actions;
  final Pairing pairing;
  static const Rules rules = Rules();
  late final Ledger ledger = Ledger(runtime.files);
  late final Events events = Events(runtime.files, _sendEvents);
  late final ManifestClient manifest = ManifestClient(
    runtime,
    languages: () => (texts.language, texts.languages, texts.phoneLanguage),
    appVersion: () => appVersion,
    customKeys: () => actions.customKeys,
    canInvite: () => actions.invite != null,
    onCatalog: _catalogChanged,
    onAnswer: _checkClock,
  );
  late final VersionCheck versions = VersionCheck(runtime, manifest)..moved = (() => _checkClock(force: true));
  late final SetupFeature setup =
      SetupFeature(runtime, facts: _facts, messages: () => manifest.catalog?.entries ?? const <Entry>[]);
  late final PhonePreviews previews = PhonePreviews(runtime, refetch: () => unawaited(manifest.fetch()));

  /// The app's version, as the phone says it; read when the add-on wakes.
  String? appVersion;

  /// The app asked for the debug log.
  bool debugWanted = false;

  static const int sessionGapMs = 30 * 60 * 1000;
  static const int rotating = 5;
  static const int showTries = 30;
  static const int _dayMs = 24 * 60 * 60 * 1000;

  /// A timer for the next start or end never waits longer than this before it looks again (the phone's date may
  /// be set meanwhile).
  static const int momentWaitMostMs = 60 * 60 * 1000;
  static const int momentSlackMs = 20;

  /// The longest a link's messages may show after the open, in seconds; and how long the page the link opens
  /// gets to load before its message comes up.
  static const int arrivalSeconds = 30;
  static const Duration arrivalWait = Duration(milliseconds: 1500);
  static const int _unknownOffset = 1 << 30;

  bool _started = false;
  bool _ready = false;
  int _generation = 0;

  /// True once the add-on has woken for the first time in this launch.
  bool get started => _started;

  /// Changes whenever what is on screen has to be drawn again for a reason no request names.
  int _epoch = 0;
  bool _openPending = false;
  int _awayAt = 0;

  /// When the app last came to the front, by the add-on's own clock (which only runs while the app is in front).
  int _openedAt = 0;
  final Set<String> _goalsDue = {};
  Set<String> _arrivalIds = const {};
  Map<Object?, Object?> _arrivalValues = const {};
  int _arrivalUntil = 0;

  /// Place to the message shown there by force: what the dashboard asked for, or a button's follow-on.
  final Map<String, String> _overrides = {};
  final Set<String> _followOns = {};
  String? _showNowDone;
  Set<String> _listed = const {};
  int _screenSince = 0;

  /// The next moment by the phone's date at which what may show changes; 0: none known.
  int _nextMoment = 0;
  Timer? _momentTimer;
  final List<Timer> _timers = [];

  /// The pop-up that is up, and whether it came by force (a preview, "Show now", a follow-on).
  String? _popUpId;
  bool _popUpForced = false;
  bool _forcedShow = false;
  String? _popUpStamp;

  /// What is up in each place, by showing.
  final Map<int, (String, Set<String>)> _up = {};
  final Set<int> _overlaysCounted = {};
  final Map<String, (String, bool)> _shownLanguage = {};

  /// The stories of the row that is open (or was last), each with the stamp of the message it was opened from.
  Map<String, String> _openRow = const {};
  final Map<String, int> _offsets = {};
  final Set<String> _offsetsAsked = {};

  // ---------------------------------------------------------------------------------------------- waking

  /// Plugs everything into the core. Called the first time the add-on wakes.
  void start() {
    if (_started) return;
    _started = true;
    runtime
      ..source = this
      ..actions = actions
      ..display = this
      ..live = ((ref) => _mayStay(ref.messageId, MsgClock.wallMs()))
      ..ended = (() => _checkClock(force: true));
    theme
      ..install(runtime)
      ..onChanged = _lookChanged;
    texts.onChanged = _languageChanged;
    screens
      ..onScreen = _screenShown
      ..onNew = setup.changed
      ..onFront = _pageInFront;
    actions
      ..onFollowOn = _followOn
      ..onNew = _actionsChanged;
    Safety.setReporter(_skipped);
    // The header, progress bars and controls of a story
    runtime.storyChrome ??= StoryHeader(runtime, _storyTitle);
    // The app's host widget is on the screen: a pop-up that had nowhere to go may come now
    runtime.overlay.onHost = () => _consider(_Moment.resume);
    // The phone's own language changed while the app runs
    runtime.ambient.onLocales = texts.localesChanged;
    runtime.gate.addListener(this);
    final mode = runtime.gate.current;
    if (mode != null) onActive(mode);
  }

  @override
  void onActive(ActiveMode mode) {
    final generation = ++_generation;
    _ready = false;
    MsgLog.debugOn = debugWanted && mode.mode == 'test';
    _openPending = true;
    _openedAt = MsgClock.micros();
    appVersion = mode.facts.version.isEmpty ? null : mode.facts.version;
    texts.localesChanged();
    unawaited(Guard.async(GuardSite.background, null, () async {
      // What an SDK key or mode used before left behind is of no use now
      final dropped = runtime.gate.dropped;
      if (dropped != null) {
        runtime.gate.dropped = null;
        await runtime.files.removeAll('${mode.folder}/$dropped');
      }
      await ledger.open(mode.modeFolder);
      await events.open(mode.modeFolder);
      if (generation != _generation) return;
      _ready = true;
      await manifest.open(mode);
      if (generation != _generation) return;
      // The manifest at once, then the first version check
      unawaited(manifest.fetch().then((_) {
        if (generation == _generation) Guard.call(GuardSite.background, null, versions.start);
      }));
      unawaited(events.flush());
      _consider(_Moment.open);
      setup.changed();
      // The names of the app's own variables, when they changed since they were last taken
      unawaited(_reportVariables());
    }));
  }

  @override
  void onDormant(OffReason reason) {
    _generation++;
    _ready = false;
    manifest.stop();
    versions.stop();
    events.stop();
    unawaited(ledger.save());
    _momentTimer?.cancel();
    _momentTimer = null;
    for (final timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
    _up.clear();
    _popUpId = null;
  }

  @override
  void onModeChanged() {
    _overrides.clear();
    _followOns.clear();
    _goalsDue.clear();
    _clearArrival();
    _showNowDone = null;
  }

  @override
  void onPaused(bool paused) {
    final catalog = manifest.catalog;
    if (!paused && catalog != null) _syncAssets(catalog);
  }

  /// The app came to the front or left it. Also told while the add-on sleeps, for pairing alone.
  void _front(bool front) {
    if (front) {
      pairing.appInFront();
    } else {
      pairing.appAway();
    }
    if (!_started) return;
    final now = MsgClock.wallMs();
    if (!front) {
      _awayAt = now;
      versions.stop();
      _momentTimer?.cancel();
      _momentTimer = null;
      if (runtime.gate.isActive) unawaited(events.flush());
      unawaited(ledger.save());
      return;
    }
    _openedAt = MsgClock.micros();
    if (!runtime.gate.isActive) return;
    texts.localesChanged();
    // What ended by the clock while the app was away is taken off the screen it comes back to
    _checkClock();
    // Back after half an hour away: a new session, with its own pop-up message. What a link brought belongs to
    // the session it opened
    if (_awayAt > 0 && now - _awayAt > sessionGapMs) {
      ledger.newSession();
      _openPending = true;
      _clearArrival();
    }
    _awayAt = 0;
    versions.front();
    unawaited(events.flush());
    _consider(_Moment.resume);
    setup.changed();
  }

  // ---------------------------------------------------------------------------------------------- the manifest

  /// The messages this phone holds have changed: its limits and goals are brought up to date, the images are
  /// asked for, and every place asks again.
  void _catalogChanged(Catalog catalog, {required bool fresh}) {
    final now = MsgClock.wallMs();
    // "Reset limits" in the dashboard is for a paired test phone in a test build, and means nothing elsewhere
    if (runtime.gate.isPaired && runtime.gate.current?.mode == 'test') ledger.reset(catalog.limitsResetAtMs);
    ledger.forget({for (final entry in catalog.entries) entry.id}, now);
    for (final entry in catalog.entries) {
      // A goal reached in the last day brings its message up, once for each time it was reached
      if (entry.triggerType == 'goal_reached' &&
          entry.goalAtMs > 0 &&
          now - entry.goalAtMs < _dayMs &&
          ledger.takeGoal(entry.id, entry.goalAtMs)) {
        _goalsDue.add(entry.id);
      }
    }
    unawaited(ledger.save());
    _overrides.removeWhere((_, id) => catalog.entry(id) == null);
    _syncAssets(catalog);
    _zones(catalog, now);
    final ids = {for (final entry in catalog.entries) entry.id};
    if (fresh) runtime.withdrawn = _listed.difference(ids);
    _listed = ids;
    // What the dashboard asked this phone to show now is for the moment it was asked: a manifest read back
    // from the phone's own storage at a later launch asks for nothing
    if (fresh) _showNow(catalog);
    runtime.invalidate();
    _popUpAgain(catalog, fresh && catalog.showNow?['message_id'] == _popUpId);
    _storyAgain(now);
    _consider(_Moment.manifest);
    setup.changed();
    _watchClock(now);
  }

  /// Hands every live and coming message's images to the asset gate (which removes the files no message uses).
  void _syncAssets(Catalog catalog) {
    final assets = runtime.assets;
    if (assets == null || !runtime.gate.mayShow) return;
    unawaited(assets.sync([
      for (final entry in catalog.entries)
        AssetsOf(
          entry.needs.values.toList(),
          liveNow: !entry.startsLater,
          startsAtMs: Entry.time(entry.schedule['starts_at']),
          ref: entry.ref,
        ),
    ]));
  }

  /// This phone was just paired: it watches for its first preview.
  void _paired() {
    if (_started) versions.preview();
  }

  /// This phone was unpaired: a preview that is on screen is taken off now, and a message shown only because
  /// the dashboard asked this phone to goes by its own rules again.
  void _unpaired() {
    if (!_started) return;
    final catalog = manifest.catalog;
    _overrides.removeWhere((_, id) => catalog?.entry(id)?.preview ?? true);
    _showNowDone = null;
    manifest.unpaired();
    _checkClock(force: true);
  }

  // ---------------------------------------------------------------------------------------------- the clock

  /// A message is never on screen outside the time it was signed for, outside its schedule, or (a preview) on a
  /// phone that is no longer a preview phone. Those ends come by the clock, with no word from the server: so
  /// the next of them is waited for, and looked for again after every answer of the server, when the app comes
  /// to the front, and at a tap.
  void _watchClock(int now) {
    _nextMoment = _nextMomentAfter(now);
    _armClock(now);
  }

  /// Has a start or an end passed? Then every place asks again, and a pop-up whose time is over leaves.
  void _checkClock({bool force = false}) {
    final catalog = manifest.catalog;
    if (catalog == null) return;
    final now = MsgClock.wallMs();
    if (!force && (_nextMoment == 0 || now < _nextMoment)) return _armClock(now);
    // What is drawn may depend on the time too (a slide that starts or ends): drawn again as it is now
    _epoch++;
    _zones(catalog, now);
    runtime.invalidate();
    final up = _popUpId;
    if (up != null && !_mayStay(up, now)) {
      if (MsgLog.on) MsgLog.d('$up: its time is over: taken off the screen');
      if (runtime.overlay.up?.session.ref.messageId == up) runtime.overlay.dismiss('gone');
    }
    _storyAgain(now);
    _watchClock(now);
  }

  void _armClock(int now) {
    _momentTimer?.cancel();
    _momentTimer = null;
    // Not while the app is away: it looks again when it is back in front
    if (_nextMoment == 0 || !runtime.ambient.inFront) return;
    final wait = (_nextMoment - now).clamp(0, momentWaitMostMs) + momentSlackMs;
    _momentTimer = Guard.later(() {
      _momentTimer = null;
      _checkClock();
    }, Duration(milliseconds: wait));
  }

  /// The earliest start or end after [now] among the messages this phone holds; 0 when there is none.
  int _nextMomentAfter(int now) {
    final catalog = manifest.catalog;
    if (catalog == null) return 0;
    var next = 0;
    void at(int moment) {
      if (moment > now && (next == 0 || moment < next)) next = moment;
    }

    final ctx = _rules(now);
    var previews = false;
    for (final entry in catalog.entries) {
      previews = previews || entry.preview;
      final schedule = entry.schedule;
      at(entry.notBeforeMs);
      at(entry.notAfterMs);
      // A schedule's times are Clikgate's when the phone's date is more than a minute off
      final skew = MsgClock.skewMs;
      at(Entry.time(schedule['starts_at']) - skew);
      at(Entry.time(schedule['ends_at']) - skew);
      at(rules.nextHour(schedule, ctx) - skew);
      for (final frame in entry.parsed.frames) {
        at(frame.startsAtMs);
        at(frame.endsAtMs);
      }
    }
    if (previews) at(runtime.gate.pairedUntil);
    return next;
  }

  /// True when the dashboard asked this paired test phone to show the published message [entry] now: the one
  /// case in which a message may be on screen outside the time it was signed for. Never a preview, and never
  /// in a Live app.
  bool _asked(Entry entry, Catalog catalog) =>
      !entry.preview &&
      runtime.gate.current?.mode == 'test' &&
      runtime.gate.isPaired &&
      catalog.showNow?['message_id'] == entry.id;

  bool _inWindow(Entry entry, Catalog catalog, int now) =>
      _asked(entry, catalog) ||
      ((entry.notBeforeMs == 0 || now >= entry.notBeforeMs) && (entry.notAfterMs == 0 || now < entry.notAfterMs));

  /// May the message [id], which is on screen, stay there at [now]? Not when it left the manifest, after the
  /// end it was signed for, after its schedule's end (unless it was shown by force, which no schedule
  /// decides), nor a preview on a phone that isn't a preview phone any more.
  bool _mayStay(String id, int now) {
    final catalog = manifest.catalog;
    if (catalog == null) return true;
    final entry = catalog.entry(id);
    if (entry == null) return false;
    if (entry.preview && !runtime.gate.isPaired) return false;
    if (!_inWindow(entry, catalog, now)) return false;
    final forced =
        entry.preview || _asked(entry, catalog) || (_popUpId == id && _popUpForced) || _overrides.containsValue(id);
    final end = Entry.time(entry.schedule['ends_at']);
    return forced || end <= 0 || now + MsgClock.skewMs < end;
  }

  RuleContext _rules(int now) => RuleContext(
        nowMs: now + MsgClock.skewMs,
        appLanguage: texts.language,
        phoneLanguage: texts.phoneLanguage,
        appVersion: appVersion,
        offsetOf: _offsetOf,
        deviceType: Rules.deviceType(),
      );

  /// How far east of UTC [zone] is in the hour of [atMs], as the phone says; null until the phone has said it
  /// (it is asked then, and everything is looked at again when the answer is there) and for a zone the phone
  /// doesn't know.
  int? _offsetOf(String zone, int atMs) {
    if (zone.isEmpty || zone.length > 64) return null;
    final key = '$zone@${atMs ~/ 3600000}';
    final known = _offsets[key];
    if (known != null) return known == _unknownOffset ? null : known;
    if (!_offsetsAsked.add(key)) return null;
    unawaited(Guard.async(GuardSite.background, null, () async {
      final seconds = await runtime.host.zoneOffset(zone, atMs);
      _offsetsAsked.remove(key);
      if (_offsets.length >= 200) _offsets.clear();
      _offsets[key] = seconds ?? _unknownOffset;
      if (seconds == null || !_ready) return;
      // The hours of a schedule are known now: the next start or end is worked out again (in a zone half an
      // hour off, an hour begins on the half hour), every place asks again, and a pop-up may come
      if (manifest.catalog != null) _watchClock(MsgClock.wallMs());
      runtime.invalidate();
      _consider(_Moment.resume);
    }));
    return null;
  }

  /// Asks ahead for the offsets of the time zones the schedules name, for this hour and the next: by the time
  /// a moment comes, the phone has answered.
  void _zones(Catalog catalog, int now) {
    for (final entry in catalog.entries) {
      final zone = Entry.text(entry.schedule['timezone']);
      if (zone == null) continue;
      _offsetOf(zone, now);
      _offsetOf(zone, now + 3600000);
    }
  }

  // ---------------------------------------------------------------------------------------------- places

  @override
  FutureOr<PlaceContent?> forPlace(String placeKey) async {
    screens.placeSeen(placeKey);
    final catalog = manifest.catalog;
    if (catalog == null || !_ready || !runtime.gate.mayShow) return null;
    final now = MsgClock.wallMs();
    // A place with stories to show shows their circles, and nothing else
    final row = await _storyRow(placeKey, catalog, now);
    if (row != null) return PlaceContent(const [], stories: row);
    final chosen = <Entry>[];
    // What the dashboard asked for here, else a preview for this place, which is shown while it is listed
    final forced = catalog.entry(_overrides[placeKey] ?? '') ??
        catalog.entries.where((entry) => entry.preview && !entry.overlay && entry.place == placeKey).firstOrNull;
    if (forced != null) {
      chosen.add(forced);
    } else {
      final showing = {
        for (final up in _up.values)
          if (up.$1 == placeKey) ...up.$2,
      };
      final count = catalog.rotating.contains(placeKey) ? rotating : 1;
      final eligible = [
        for (final entry in catalog.entries)
          if (!entry.overlay &&
              entry.place == placeKey &&
              !entry.followOnOnly &&
              _eligible(entry, catalog, now, overlay: false, showing: showing.contains(entry.id)))
            entry,
      ];
      var picked = _pick(eligible, count);
      // A rotation doesn't draw the states of a Question or a Reveal: a message with one that comes first shows
      // alone, else the others rotate without the messages that hold one
      if (count > 1 && picked.isNotEmpty) {
        picked = _holdsBlock(picked.first)
            ? [picked.first]
            : _pick([
                for (final entry in eligible)
                  if (!_holdsBlock(entry)) entry,
              ], count);
      }
      chosen.addAll(picked);
    }
    if (chosen.isEmpty) return null;
    final requests = <RenderRequest>[];
    for (final entry in chosen) {
      final request = await _request(entry, catalog, placeKey: placeKey);
      if (request != null) requests.add(request);
    }
    if (requests.isEmpty) return null;
    return PlaceContent(requests, rotation: requests.length > 1 ? const CarouselSettings(false, true, 5, true, 0, true) : null);
  }

  static bool _holdsBlock(Entry entry) =>
      MessageBlocks.installed != null && entry.parsed.frames.first.blocks.any((block) => block.extra != null);

  /// The highest priority first, then the one shown least to this person, then the lowest id.
  List<Entry> _pick(List<Entry> list, int count) {
    list.sort((a, b) {
      if (a.priority != b.priority) return b.priority - a.priority;
      final seen = ledger.count(a.id) - ledger.count(b.id);
      return seen != 0 ? seen : a.id.compareTo(b.id);
    });
    return list.length > count ? list.sublist(0, count) : list;
  }

  /// Why not, in the debug log.
  static bool _no(Entry entry, String why) {
    if (MsgLog.on) MsgLog.d('${entry.id}: not shown: $why');
    return false;
  }

  /// [showing]: the place that asks has [entry] up, so the limits that count when a showing starts don't end
  /// this one.
  bool _eligible(Entry entry, Catalog catalog, int now, {required bool overlay, bool showing = false}) {
    if (entry.preview) return false;
    if (!_inWindow(entry, catalog, now)) return _no(entry, 'outside the time it was signed for');
    final ctx = _rules(now);
    if (!rules.scheduled(entry.schedule, ctx)) return _no(entry, 'schedule');
    if (!rules.conditions(entry.conditions, ctx)) return _no(entry, 'not in audience');
    final blocked = ledger.blocked(entry, catalog, now, overlay: overlay, showing: showing);
    if (blocked != null) return _no(entry, blocked);
    if (!Safety.mayShow(entry.ref)) return _no(entry, 'failed in this launch');
    return true;
  }

  /// The values a message's placeholders are filled from: the manifest's for this person and, for a message a
  /// link brought, that link's own while they may still show. None of them is trusted to be what it should be:
  /// each is used only in the shape its placeholder allows.
  Map<Object?, Object?> _valuesFor(Entry entry, Catalog catalog) =>
      _arrivalIds.contains(entry.id) && _arrivalLive() ? {...catalog.values, ..._arrivalValues} : catalog.values;

  /// Everything the core needs to draw [entry] now, or null when it can't show now: outside the time it was
  /// signed for, a preview on a phone that isn't a preview phone, no words for this person, or an image that
  /// is still on its way. [placeKey]: the place it is drawn in; null for a pop-up.
  Future<RenderRequest?> _request(Entry entry, Catalog catalog, {String? placeKey}) async {
    // The time a message was signed for holds for every way it can come up, a preview too
    if (!_inWindow(entry, catalog, MsgClock.wallMs())) {
      _no(entry, 'outside the time it was signed for');
      return null;
    }
    if (entry.preview && !runtime.gate.isPaired) {
      _no(entry, 'a preview, and this phone is no preview phone');
      return null;
    }
    final choice = texts.choose(entry, catalog, _valuesFor(entry, catalog), catalog.goalsDone);
    final assets = runtime.assets;
    if (choice == null || assets == null) return null;
    final carousel = entry.parsed.format == MessageFormat.inlineCarousel;
    for (final frame in entry.parsed.frames) {
      for (final block in frame.blocks) {
        final other = choice.images[block.id];
        for (final own in [block.assetId, block.style.backgroundImage]) {
          final need = own == null ? null : entry.needs[other ?? own];
          if (need == null || await assets.ready([need])) continue;
          // Stored once but gone now, or still on its way: asked for again, and nothing shows half-loaded
          assets.again(need.sha256);
          if (carousel) continue;
          _no(entry, 'image still downloading');
          return null;
        }
      }
    }
    _shownLanguage[entry.id] = (choice.language, choice.usedFallback);
    final ref = entry.ref.placeKey == placeKey
        ? entry.ref
        : MessageRef(entry.id, entry.ref.version, variant: entry.ref.variant, placeKey: placeKey, preview: entry.preview);
    return RenderRequest(
      ref: ref,
      message: entry.parsed,
      texts: choice.texts,
      policy: manifest.policyOf(entry),
      assets: entry.message['assets'],
      values: choice.values,
      theme: theme.tokens,
      rtl: choice.rtl,
      goalsDone: catalog.goalsDone,
      textScaleCap: catalog.textScaleCap,
      // The same message in another language, theme or appearance, or a draft changed under its version, is
      // drawn again where it is
      look: '$_epoch:${theme.stamp}:${choice.language}:${entry.stamp}',
      images: choice.images,
      local: entry.localNames(catalog.variableMaxLength),
    );
  }

  // ---------------------------------------------------------------------------------------------- pop-ups

  /// May a pop-up message cover the screen in front now? Not a quiet one, and not one the app never named
  /// while it names its others.
  bool _mayCover() => !screens.frontUnnamed && !(manifest.catalog?.quiet(screens.screen) ?? false);

  /// A moment that may bring up a pop-up message: the highest-priority one that is due shows, never on a quiet
  /// screen and never two at a time.
  void _consider(_Moment moment, [String? only]) {
    final catalog = manifest.catalog;
    if (catalog == null || !_ready || !runtime.gate.mayShow) return;
    if (!_mayCover()) {
      if (MsgLog.on) MsgLog.d('quiet screen: no pop-up message');
      return;
    }
    if (_arrivalUntil > 0 && !_arrivalLive()) _clearArrival();
    final now = MsgClock.wallMs();
    final screen = screens.screen;
    final due = _pick([
      for (final entry in catalog.entries)
        if (entry.overlay &&
            !entry.followOnOnly &&
            // A story opens by itself only when it has a trigger of its own: without one it opens from its circle
            (entry.story == null || entry.trigger != null) &&
            (only == null || entry.id == only) &&
            _due(entry, moment, only, screen) &&
            _eligible(entry, catalog, now, overlay: true))
          entry,
    ], 1);
    if (due.isNotEmpty) _show(due.first, force: false, follow: false);
  }

  bool _due(Entry entry, _Moment moment, String? only, String? screen) {
    if (entry.arrival) return _arrivalIds.contains(entry.id);
    return switch (entry.triggerType) {
      'screen_view' => moment == _Moment.screen && Entry.text(entry.trigger?['screen']) == screen,
      'seconds_on_screen' => moment == _Moment.seconds && only != null,
      'goal_reached' => _goalsDue.contains(entry.id),
      _ => _openPending,
    };
  }

  /// A pop-up message came up: the moment that brought it is used (a message that never came up keeps it).
  void _used(String id) {
    _goalsDue.remove(id);
    final entry = manifest.catalog?.entry(id);
    if (entry == null) return;
    if (entry.arrival) {
      _arrivalIds = {..._arrivalIds}..remove(id);
    } else if (entry.triggerType == null || entry.triggerType == 'app_open') {
      _openPending = false;
    }
  }

  /// Shows [entry] over the screen in front. [force]: a preview, "Show now" or a follow-on (tried again while
  /// the message it replaces leaves). [follow]: it counts no limit. [sheet]: a message made for a place, shown
  /// in a sheet on a preview phone.
  void _show(Entry entry, {required bool force, required bool follow, bool sheet = false, int tries = 0}) {
    if (entry.story != null) return _showStory(entry, force: force, follow: follow, tries: tries);
    final host = runtime.overlay;
    final catalog = manifest.catalog;
    if (catalog == null) return;
    if (!host.canShow()) {
      // The message it replaces is still leaving
      if (force && tries < showTries) {
        _later(() => _show(entry, force: force, follow: follow, sheet: sheet, tries: tries + 1),
            const Duration(milliseconds: 100));
      }
      return;
    }
    unawaited(Guard.async(GuardSite.present, null, () async {
      final request = await _request(entry, catalog);
      if (request == null) return;
      // What a moment brought up is asked again at the last moment: the screen may have changed to a quiet one
      // while it was got ready. A preview, "Show now" and a follow-on are asked for
      final shown = host.show(OverlayRequest(
        request,
        presentation: sheet ? Presentation.previewSheet : null,
        allowed: force ? null : _mayCover,
      ));
      if (!shown) return;
      _forcedShow = force;
      _popUpStamp = request.look;
      if (follow) _followOns.add(entry.id);
    }));
  }

  /// The pop-up that is up, after the messages changed: one that left the manifest, was revoked or whose time is
  /// over goes. A new version of it is never put in under the person: it shows from the next display, unless
  /// the dashboard sent it to this phone again just now ([sentAgain]). The same version is drawn again in its
  /// place when its look changed (theme, language).
  void _popUpAgain(Catalog catalog, [bool sentAgain = false]) {
    final up = runtime.overlay.up;
    final id = _popUpId;
    if (up == null || id == null || up.leaving) return;
    final entry = catalog.entry(id);
    if (entry == null || !_mayStay(id, MsgClock.wallMs())) return runtime.overlay.dismiss('gone');
    if (!sentAgain && !(_popUpStamp?.endsWith(entry.stamp) ?? false)) return;
    unawaited(Guard.async(GuardSite.present, null, () async {
      final request = await _request(entry, catalog);
      if (runtime.overlay.up != up) return;
      if (request == null) return runtime.overlay.dismiss('gone');
      if (request.look == _popUpStamp) return;
      _popUpStamp = request.look;
      runtime.overlay.redraw(request);
    }));
  }

  /// The story that is up, after the messages changed or a time passed: it goes like a pop-up when it left the
  /// manifest, was revoked or changed, or its time is over.
  void _storyAgain(int now) {
    final story = runtime.stories.current;
    if (story != null && !_storyStands(story.messageId, now)) runtime.stories.dismiss(StoryHost.gone);
  }

  /// May the story [id] of the row that is open be shown at [now]: it is still what the phone holds, as it was
  /// when the row opened, and in its time?
  bool _storyStands(String id, int now) => manifest.catalog?.entry(id)?.stamp == _openRow[id] && _mayStay(id, now);

  /// What the dashboard asked this phone to show now ("Preview on my phone", "Show now"). Only a phone paired
  /// with the dashboard is ever told what to show: in a test build a preview or a published Test message, in
  /// the app from the store a preview alone (which was signed for this very phone). On any other phone the
  /// manifest's word for it means nothing: a message comes up at its own moment or not at all.
  void _showNow(Catalog catalog) {
    final asked = catalog.showNow;
    final id = asked?['message_id'];
    final entry = id is String ? catalog.entry(id) : null;
    if (asked == null || entry == null) return;
    if (!runtime.gate.isPaired || !(entry.preview || runtime.gate.current?.mode == 'test')) return;
    final key = '${entry.id}${catalog.generatedAt}';
    if (_showNowDone == key) return;
    _showNowDone = key;
    // Up already: it is drawn again in its place
    if (_popUpId == entry.id && !(runtime.overlay.up?.leaving ?? true)) return;
    final now = MsgClock.wallMs();
    final honour = asked['honour_rules'] == true && asked['mode'] != 'preview';
    if (honour &&
        !(rules.conditions(entry.conditions, _rules(now)) &&
            ledger.blocked(entry, catalog, now, overlay: entry.overlay) == null)) {
      return;
    }
    if (entry.overlay) return _show(entry, force: true, follow: true);
    final place = entry.place;
    if (place == null) return;
    _overrides[place] = entry.id;
    // It is in its place from now on; the person may be on another screen, so a note says where it appears (on
    // the screen the place was seen on, when it was seen on a named one) and offers to show it here. On that
    // screen the message is there already: the note only stays briefly
    final words = runtime.words;
    final screen = screens.places[place] ?? '';
    final named = screen.isNotEmpty && screen != '/';
    final said = words[named ? 'preview_place' : 'preview_place_only'] ?? '';
    runtime.overlay.showNote(PreviewNote(
      said.replaceAll('{screen}', screen).replaceAll('{place}', place),
      words['preview_show'] ?? '',
      () => _show(entry, force: true, follow: true, sheet: true),
      theme.tokens,
      named && screen == screens.screen,
    ));
  }

  /// A button opens another message. One made for a place takes the place the tap came from (or its own); a
  /// pop-up comes up once the message that was tapped has left.
  void _followOn(String messageId, ActionSource source) {
    final entry = manifest.catalog?.entry(messageId);
    if (entry == null) {
      if (MsgLog.on) MsgLog.d('$messageId: follow-on not in the manifest');
      return;
    }
    if (entry.overlay) return _show(entry, force: true, follow: true);
    final place = source.ref.placeKey ?? entry.place;
    if (place == null) return;
    _overrides[place] = entry.id;
    _followOns.add(entry.id);
    runtime.invalidate();
  }

  // ---------------------------------------------------------------------------------------------- screens, links

  /// Another screen is in front.
  void _screenShown(String name) {
    if (!_started || !runtime.gate.isActive) return;
    final since = _screenSince = MsgClock.micros();
    final catalog = manifest.catalog;
    if (catalog == null) return;
    // A pop-up on its way to a quiet screen is given up (the moment that brought it stays), and a story a
    // trigger opened goes
    if (!_mayCover()) _quiet();
    // A goal may have just been reached: a fresh manifest says so (at most once every 3 minutes, and not while
    // the manifest waits after a failure, so the hourly cap keeps room for a change of version)
    if (catalog.entries.any((entry) => entry.triggerType == 'goal_reached') &&
        manifest.due &&
        MsgClock.wallMs() - manifest.lastFetchMs > 180000) {
      unawaited(manifest.fetch());
    }
    _consider(_Moment.screen);
    for (final entry in catalog.entries) {
      if (entry.triggerType != 'seconds_on_screen' || Entry.text(entry.trigger?['screen']) != name) continue;
      final seconds = entry.trigger?['seconds'];
      _later(() {
        if (screens.screen == name && _screenSince == since) _consider(_Moment.seconds, entry.id);
      }, Duration(seconds: (seconds is int ? seconds : 0).clamp(1, 600)));
    }
  }

  /// Another page is on top of the app's navigator: a pop-up that waited for a page without a name to leave
  /// may come now, and one on its way to a quiet screen is given up.
  void _pageInFront() {
    if (!_started || !runtime.gate.isActive) return;
    if (_mayCover()) {
      _consider(_Moment.resume);
    } else {
      _quiet();
    }
  }

  /// The screen in front is one where no pop-up may appear: the one on its way is given up, and a story that a
  /// trigger opened goes, as a pop-up would. A story the person opened from its circle stays.
  void _quiet() {
    runtime.overlay.cancelPending();
    if (_storyByTrigger && runtime.stories.showing) runtime.stories.dismiss(StoryHost.gone);
  }

  void _later(void Function() task, Duration wait) {
    _timers.removeWhere((timer) => !timer.isActive);
    _timers.add(Guard.later(task, wait));
  }

  /// The click of the link that brought the person, as the Clikgate SDK names it: asked about once. The call
  /// says how long ago the app came to the front, counted on the add-on's own clock, and the server answers
  /// with the link's messages only while that, and its own record of the click, are recent.
  void _click(String click) {
    final http = runtime.http;
    if (!_ready || http == null || click.length < 4 || click.length > 64 || !ledger.takeArrival(click)) return;
    unawaited(ledger.save());
    final ago = ((MsgClock.micros() - _openedAt) ~/ 1000000).clamp(0, 86400);
    unawaited(Guard.async(GuardSite.background, null, () async {
      final answer = await http.call('POST', '${MessageHttp.prefix}arrival',
          body: utf8.encode(jsonEncode({'click_id': click, 'opened_seconds_ago': ago})), maxBytes: 64 * 1024);
      final answered = MsgClock.micros();
      if (answer == null || answer.status != 200) return;
      final Object? said;
      try {
        said = jsonDecode(utf8.decode(answer.body));
      } catch (_) {
        return;
      }
      if (said is! Map<Object?, Object?>) return;
      // How long the messages may still show, counted from the moment the answer arrived. Nothing left (the
      // open was too long ago): nothing is shown and none of the link's values are used
      final expires = said['expires_in_seconds'];
      final left = (expires is int ? expires : arrivalSeconds).clamp(0, arrivalSeconds);
      if (left <= 0) return _clearArrival();
      _arrivalIds = Entry.strings(said['message_ids']).toSet();
      _arrivalValues = Entry.map(said['values']) ?? const {};
      _arrivalUntil = answered + left * 1000000;
      // After the page the link opens has had a moment to load
      if (_arrivalIds.isNotEmpty) _later(() => _consider(_Moment.arrival), arrivalWait);
    }));
  }

  /// True while what the last link brought may still show.
  bool _arrivalLive() => _arrivalUntil > 0 && MsgClock.micros() < _arrivalUntil;

  void _clearArrival() {
    _arrivalIds = const {};
    _arrivalValues = const {};
    _arrivalUntil = 0;
  }

  // ---------------------------------------------------------------------------------------------- what changes the look

  void _languageChanged() {
    setup.changed();
    if (!_started) return;
    _epoch++;
    _again();
  }

  void _lookChanged() {
    setup.changed();
    if (_started) _again();
  }

  /// The app's own texts by key changed: what is on screen is drawn again with them.
  void wordsChanged() {
    if (!_started) return;
    _epoch++;
    _again();
  }

  void _actionsChanged() {
    setup.changed();
    if (!_started) return;
    // A button whose action the app has registered by now can be drawn
    _epoch++;
    runtime.invalidate();
  }

  /// Everything on screen is drawn again as things are now: each place where it is, a pop-up in its place.
  void _again() {
    runtime.invalidate();
    final catalog = manifest.catalog;
    if (catalog != null) _popUpAgain(catalog);
  }

  // ---------------------------------------------------------------------------------------------- what happened

  @override
  void onShown(MessageRef ref, int showId) {
    final place = ref.placeKey;
    final entry = manifest.catalog?.entry(ref.messageId);
    if (place == null) {
      _popUpForced = _forcedShow;
      _popUpId = ref.messageId;
      // A story opened from its circle was asked for: it counts against no pop-up limit, and uses no moment
      final tapped = _fromCircle.remove(ref.messageId);
      // A pop-up that comes back on a rebuilt screen is the same showing
      if (_overlaysCounted.add(showId) && !tapped && !_followOns.contains(ref.messageId) && entry != null) {
        ledger.overlayShown(entry, MsgClock.wallMs());
      }
      if (_overlaysCounted.length > 500) _overlaysCounted.remove(_overlaysCounted.first);
      if (!tapped) _used(ref.messageId);
      // A story opened: its circle is grey from now on, wherever it is shown (a preview leaves no trace)
      if (entry?.story != null && !ref.preview) {
        ledger.saw(seenKey(entry!));
        unawaited(ledger.save());
        runtime.invalidate();
      }
    } else {
      (_up[showId] ??= (place, <String>{})).$2.add(ref.messageId);
    }
    _picture(ref, showId, entry);
  }

  /// The same showing, drawn again (a new language or theme, a new width).
  @override
  void onRedrawn(MessageRef ref, int showId) => _picture(ref, showId, manifest.catalog?.entry(ref.messageId));

  /// A message previewed from the dashboard on this paired phone: its picture goes back to the dashboard.
  /// Never from a phone that isn't paired.
  void _picture(MessageRef ref, int showId, Entry? entry) {
    // A story is pictured part by part, as each comes up
    if (!ref.preview || entry == null || entry.story != null || !runtime.gate.isPaired) return;
    previews.ask(ref.messageId, showId, Entry.text(entry.delivery['fingerprint']), _shownLanguage[ref.messageId]?.$1);
  }

  @override
  void onHidden(MessageRef ref, int showId, String reason) {
    final up = _up[showId];
    if (up != null) {
      up.$2.remove(ref.messageId);
      if (up.$2.isEmpty) _up.remove(showId);
    }
    if (ref.placeKey == null && _popUpId == ref.messageId) _popUpId = null;
    // A story says where it was left with an event of its own
    final story = _storiesLeft.remove(showId);
    if (!story && (reason == 'close' || reason == 'outside' || reason == 'swipe' || reason == 'back')) {
      events.add(MessageEvent(MessageEvent.dismiss, ref, atMs: MsgClock.wallMs(), reason: reason));
    }
    unawaited(ledger.save());
  }

  /// A view: counted by the core once for each showing and slide.
  @override
  void onViewed(MessageRef ref, int showId, String? slideId, int visibleMs, int visiblePercent) {
    final now = MsgClock.wallMs();
    final ms = visibleMs.clamp(1000, 60000);
    if (slideId != null) {
      return events.add(MessageEvent(MessageEvent.slideView, ref,
          atMs: now, slideId: slideId, visibleMs: ms, visiblePercent: visiblePercent));
    }
    final language = _shownLanguage[ref.messageId];
    events.add(MessageEvent(MessageEvent.view, ref,
        atMs: now,
        language: language?.$1,
        usedFallback: language?.$2 ?? false,
        visibleMs: ms,
        visiblePercent: visiblePercent));
    // Previews and follow-ons count no limit
    final entry = manifest.catalog?.entry(ref.messageId);
    if (entry == null || ref.preview || _followOns.remove(ref.messageId)) return;
    ledger.viewed(entry, now);
    unawaited(ledger.save());
  }

  @override
  void onTapped(SafeAction action, ActionSource source) {
    final ref = source.ref;
    final now = MsgClock.wallMs();
    final part = source.partId;
    events.add(MessageEvent(
      MessageEvent.tap,
      ref,
      atMs: now,
      slideId: part ?? source.frame.slideId,
      // From layout version 2 a tap on the whole message, or on a story's part, is named too
      buttonId: source.block?.block.id ??
          (part != null || (manifest.catalog?.entry(ref.messageId)?.parsed.version ?? 1) >= Limits.tapsSchemaVersion
              ? 'message'
              : null),
      actionType: action.linkId != null ? 'clikgate_link' : _wire(action.kind),
      linkId: action.linkId,
    ));
    // A preview's tap counts for nothing: "stop after a tap" is about the published message
    final entry = manifest.catalog?.entry(ref.messageId);
    if (entry != null && !ref.preview) {
      ledger.tapped(entry, now);
      unawaited(ledger.save());
    }
    // At a tap the clock is looked at as well: what has ended goes
    _checkClock();
  }

  static String _wire(ActionKind kind) => switch (kind) {
        ActionKind.appPath || ActionKind.appLink => 'deep_link',
        ActionKind.web => 'web',
        ActionKind.message => 'message',
        ActionKind.referralInvite => 'referral_invite',
        ActionKind.custom => 'custom',
        ActionKind.close => 'close',
      };

  /// A message wasn't shown, or came down: the reason, and for a signature that didn't hold the check that
  /// failed (one of a few fixed words, nothing of the message or the person).
  void _skipped(MessageRef ref, SkipReason reason, String? detail) =>
      events.add(MessageEvent(MessageEvent.skipped, ref, atMs: MsgClock.wallMs(), reason: reason.code, detail: detail));

  Future<HttpAnswer?> _sendEvents(List<int> body) async =>
      runtime.http?.call('POST', '${MessageHttp.prefix}events', body: body, maxBytes: 16 * 1024);

  // ---------------------------------------------------------------------------------------------- stories

  /// The stories opened by a tap on their circle, until they are up: those count against no pop-up limit.
  final Set<String> _fromCircle = {};

  /// The story showings that have been left: each says where with an event of its own, never a dismissal.
  final Set<int> _storiesLeft = {};

  /// The story that is up, or on its way, was opened by a trigger (not by a tap, nor by the dashboard).
  bool _storyByTrigger = false;

  /// What a story's seen state is kept under: a new version of it is a story not seen yet.
  static String seenKey(Entry entry) => '${entry.id}:${entry.ref.version}';

  /// The circles of the stories for [placeKey], or null when it has none to show: those whose dates, audience
  /// and schedule allow them now, whose every picture (of every part, and the circle's own) is stored and
  /// verified, and that have a label in this person's language; not seen first, then by priority. Showing them
  /// is not a view and counts no limit: limits hold for stories that open by themselves.
  Future<StoryRow?> _storyRow(String placeKey, Catalog catalog, int now) async {
    if (!catalog.entries.any((entry) => entry.story != null && entry.place == placeKey)) return null;
    final ctx = _rules(now);
    final ready = <(Entry, String, bool)>[];
    for (final entry in catalog.entries) {
      if (entry.story == null || entry.place != placeKey || entry.followOnOnly) continue;
      if (entry.preview && !runtime.gate.isPaired) continue;
      if (!_inWindow(entry, catalog, now)) {
        _no(entry, 'outside the time it was signed for');
        continue;
      }
      if (!rules.scheduled(entry.schedule, ctx)) {
        _no(entry, 'schedule');
        continue;
      }
      if (!rules.conditions(entry.conditions, ctx)) {
        _no(entry, 'not in audience');
        continue;
      }
      if (!Safety.mayShow(entry.ref)) {
        _no(entry, 'failed in this launch');
        continue;
      }
      final label = _storyLabel(entry, catalog);
      if (label == null || !await _storyReady(entry)) continue;
      ready.add((entry, label, ledger.seen(seenKey(entry))));
    }
    if (ready.isEmpty) return null;
    ready.sort((a, b) {
      if (a.$3 != b.$3) return a.$3 ? 1 : -1;
      if (a.$1.priority != b.$1.priority) return b.$1.priority - a.$1.priority;
      return a.$1.id.compareTo(b.$1.id);
    });
    final shown = ready.length > StoryRow.most ? ready.sublist(0, StoryRow.most) : ready;
    final row = [for (final item in shown) item.$1];
    return StoryRow(
      [
        for (final (entry, label, seen) in shown)
          StoryCircle(entry.ref, label, seen: seen, picture: _thumbnail(entry)),
      ],
      open: (index) => _openStories(row, index, force: false, fromCircle: true),
      theme: theme.tokens,
      rtl: TextsFeature.rtlLanguage(texts.language),
      textScaleCap: catalog.textScaleCap,
    );
  }

  /// True when every picture of [entry] is stored whole and matches its signed checksum: every part's, and the
  /// circle's own. A story is never offered half: one still on its way is asked for again.
  Future<bool> _storyReady(Entry entry) async {
    final assets = runtime.assets;
    if (assets == null) return false;
    final needs = entry.needs.values.toList();
    if (await assets.ready(needs)) return true;
    for (final need in needs) {
      if (!await assets.ready([need])) assets.again(need.sha256);
    }
    _no(entry, 'image still downloading');
    return false;
  }

  /// A story's label in this person's language; null when it has none (the story isn't offered).
  String? _storyLabel(Entry entry, Catalog catalog) {
    final story = entry.story;
    if (story == null) return null;
    final words = texts.choose(entry, catalog, _valuesFor(entry, catalog), catalog.goalsDone)?.texts[story.labelId]?.trim();
    return words == null || words.isEmpty ? null : words;
  }

  /// The circle's picture: the story's own, else the first picture of the part it names, else of its first part.
  /// Null: the label's first letter is drawn.
  static AssetNeed? _thumbnail(Entry entry) {
    final story = entry.story!;
    final named = story.thumbnailPart;
    final part = story.parts.where((part) => part.id == named).firstOrNull ?? story.parts.first;
    final asset = story.thumbnailAsset ?? _firstPicture(part.message.frames.first.root);
    return asset == null ? null : entry.needs[asset];
  }

  static String? _firstPicture(Block block) {
    final own = block.assetId;
    if (own != null) return own;
    for (final child in block.children) {
      final found = _firstPicture(child);
      if (found != null) return found;
    }
    return null;
  }

  /// The words of a story's header: the app's name and the story's label.
  StoryTitle? _storyTitle(MessageRef ref) {
    final catalog = manifest.catalog;
    final entry = catalog?.entry(ref.messageId);
    if (catalog == null || entry == null) return null;
    final label = _storyLabel(entry, catalog);
    if (label == null) return null;
    final app = runtime.gate.current?.facts.name.trim() ?? '';
    return (app: app, label: label, rtl: TextsFeature.rtlLanguage(_shownLanguage[entry.id]?.$1 ?? texts.language));
  }

  /// Opens a story that a trigger, "Show now" or another message's button brought ([force]: the last two),
  /// once every picture of it is on the phone. [follow]: it counts no limit.
  void _showStory(Entry entry, {required bool force, required bool follow, int tries = 0}) {
    if (!runtime.stories.canShow()) {
      // What it replaces is still leaving
      if (force && tries < showTries) {
        _later(() => _showStory(entry, force: force, follow: follow, tries: tries + 1), const Duration(milliseconds: 100));
      }
      return;
    }
    unawaited(Guard.async(GuardSite.present, null, () async {
      if (!await _storyReady(entry)) return;
      if (_openStories([entry], 0, force: force, fromCircle: false) && follow) _followOns.add(entry.id);
    }));
  }

  /// Opens the story at [start] of [row] over the screen in front: from a tap on its circle ([fromCircle], the
  /// rest of the row to move through), or by itself. Each part is drawn from the signed, verified story alone.
  bool _openStories(List<Entry> row, int start, {required bool force, required bool fromCircle}) {
    final catalog = manifest.catalog;
    if (catalog == null) return false;
    final id = row[start].id;
    if (fromCircle) _fromCircle.add(id);
    final before = _openRow;
    _openRow = {for (final entry in row) entry.id: entry.stamp};
    final opened = runtime.stories.show(StoryRequest(
      [for (final entry in row) _storyOf(entry, catalog, force: force, fromCircle: fromCircle)],
      start: start,
      onClosed: (_) {
        _fromCircle.remove(id);
        _storyByTrigger = false;
      },
    ));
    if (!opened) {
      _openRow = before;
      _fromCircle.remove(id);
      if (MsgLog.on) MsgLog.d('$id: the story can\'t open now');
      return false;
    }
    _storyByTrigger = !force && !fromCircle;
    _forcedShow = force;
    return true;
  }

  Story _storyOf(Entry entry, Catalog catalog, {required bool force, required bool fromCircle}) => Story(
        entry.ref,
        [
          for (final part in entry.story!.parts)
            StoryPart(part.id, () => _partRequest(entry, part), durationMs: part.seconds * 1000),
        ],
        seen: ledger.seen(seenKey(entry)),
        // Asked again as it goes up, each story of a row as its turn comes: the screen may have turned quiet (a
        // tap on a circle was asked for), and the story may have been stopped, changed or run out since
        allowed: () => (force || fromCircle || _mayCover()) && _storyStands(entry.id, MsgClock.wallMs()),
        label: _storyLabel(entry, catalog),
      );

  /// One part of the story [entry], as things are now (the language, the theme, the values), read from the
  /// story's own signed text; null when it can't be drawn now (the story is then given up).
  RenderRequest? _partRequest(Entry entry, ParsedPart part) {
    final catalog = manifest.catalog;
    // Looked up again for every part: what the phone holds may have changed since the row was opened
    if (catalog == null || !_storyStands(entry.id, MsgClock.wallMs())) return null;
    final choice = texts.choose(entry, catalog, _valuesFor(entry, catalog), catalog.goalsDone);
    if (choice == null) return null;
    _shownLanguage[entry.id] = (choice.language, choice.usedFallback);
    return RenderRequest(
      ref: entry.ref,
      message: part.message,
      texts: choice.texts,
      policy: manifest.policyOf(entry),
      assets: entry.message['assets'],
      values: choice.values,
      theme: theme.tokens,
      rtl: choice.rtl,
      goalsDone: catalog.goalsDone,
      textScaleCap: catalog.textScaleCap,
      look: '$_epoch:${theme.stamp}:${choice.language}:${entry.stamp}',
      images: choice.images,
      local: entry.localNames(catalog.variableMaxLength),
    );
  }

  /// A part of a story came up: the first time in a showing it is the part's reach, reported free.
  @override
  void onStoryPart(MessageRef ref, int showId, String partId, int index, int count, bool first) {
    if (!first) return;
    events.add(MessageEvent(MessageEvent.storyPart, ref, atMs: MsgClock.wallMs(), slideId: partId));
    final entry = manifest.catalog?.entry(ref.messageId);
    if (!ref.preview || entry == null || !runtime.gate.isPaired) return;
    previews.askPart(ref.messageId, showId, Entry.text(entry.delivery['fingerprint']), _shownLanguage[ref.messageId]?.$1,
        partId, index, count);
  }

  /// A story left the screen: watched to its end, or left on a part. Never a dismissal.
  @override
  void onStoryLeft(MessageRef ref, int showId, String? partId, int index, String reason, bool watched) {
    _storiesLeft.add(showId);
    if (_storiesLeft.length > 100) _storiesLeft.remove(_storiesLeft.first);
    final now = MsgClock.wallMs();
    events.add(watched
        ? MessageEvent(MessageEvent.storyComplete, ref, atMs: now)
        : MessageEvent(MessageEvent.storyClose, ref, atMs: now, slideId: partId));
    if (ref.preview) previews.storyLeft(showId);
  }

  // ---------------------------------------------------------------------------------------------- the app's own values

  /// The app's own variables: names and descriptions, never values.
  List<(String, String?)> _variables = const [];

  /// The report of the names on its way, so it isn't sent twice.
  String? _variablesSending;

  /// The most names an app may list, and the longest description.
  static const int maxVariables = 200;
  static const int _maxDescription = 200;

  /// `ClikgateMessages.setLocalVariables`: the names (and what each holds) the app can give values for. Names
  /// that aren't short code names are left out. Only these names are ever asked for; they are reported, with the
  /// app's version, so the team can use them. Their values stay on the phone.
  void setLocalVariables(List<(String, String?)> list) {
    final names = <String>{};
    final kept = <(String, String?)>[];
    for (final (name, description) in list) {
      if (!Entry.variableName.hasMatch(name)) {
        if (MsgLog.on) MsgLog.d('a local variable was left out: its name is not a letter followed by letters, digits or _');
        continue;
      }
      if (kept.length >= maxVariables || !names.add(name)) continue;
      final about = description?.trim();
      kept.add((
        name,
        about == null || about.isEmpty
            ? null
            : about.runes.length > _maxDescription
                ? String.fromCharCodes(about.runes.take(_maxDescription))
                : about,
      ));
    }
    _variables = kept;
    LocalValues.declared = names;
    if (MsgLog.on) MsgLog.d('Local variables: names reported, values never sent');
    if (!_started) return;
    setup.changed();
    unawaited(_reportVariables());
    // A message on screen that uses one of them is drawn again, asking for it
    runtime.invalidate();
  }

  List<Map<String, String>> _variablesJson() => [
        for (final (name, description) in _variables) {'name': name, if (description != null) 'description': description},
      ];

  /// Sends the names and descriptions with the app's version, only when they differ from the ones Clikgate last
  /// took for this SDK key and mode. Never a value: nothing here holds one.
  Future<void> _reportVariables() async {
    await Guard.async(GuardSite.background, null, () async {
      final mode = runtime.gate.current;
      final http = runtime.http;
      if (!_ready || mode == null || http == null || _variables.isEmpty) return;
      final version = appVersion;
      final body = utf8.encode(jsonEncode({
        'variables': _variablesJson(),
        if (version != null && version.isNotEmpty) 'app_version': version.length > 50 ? version.substring(0, 50) : version,
      }));
      final digest = Bytes.hex(Sha256.of(body));
      final file = '${mode.modeFolder}/variables.sent';
      if (digest == _variablesSending || await runtime.files.readText(file, 256) == digest) return;
      _variablesSending = digest;
      try {
        final answer = await http.call('POST', '${MessageHttp.prefix}variables', body: body, maxBytes: 4096);
        if (answer != null && answer.status >= 200 && answer.status < 300) await runtime.files.writeText(file, digest);
        if (MsgLog.on) MsgLog.d('Local variables: names reported, values never sent');
      } finally {
        _variablesSending = null;
      }
    });
  }

  // ---------------------------------------------------------------------------------------------- report, tools

  /// What the app reports about itself.
  Map<String, Object?> _facts() => {
        'theme': theme.report(),
        'places': screens.places,
        'screens': screens.seen,
        'custom_actions': actions.customKeys,
        'paths': actions.paths,
        'languages': texts.languages.isEmpty ? [texts.language] : texts.languages,
        'language': texts.language,
        'app_version': appVersion,
        'referral_invite': actions.invite != null,
        'variables': _variablesJson(),
      };

  /// "Clear cache": the stored images and manifest go. With a test SDK key, suspected crashes are forgotten too,
  /// as at the first download; in a store build they are kept, so an app can't switch the crash protection off.
  void clearCache() {
    if (!_started || !runtime.gate.isActive) return;
    final test = runtime.gate.current?.mode == 'test';
    unawaited(Guard.async(GuardSite.background, null, () async {
      await runtime.store?.clear();
      if (test) runtime.gate.sentinel?.forgive();
      runtime.invalidate();
      await manifest.clear();
    }));
  }

  /// The app switched the debug log on or off.
  void setDebug(bool wanted) {
    debugWanted = wanted;
    MsgLog.debugOn = wanted && runtime.gate.current?.mode == 'test';
  }
}
