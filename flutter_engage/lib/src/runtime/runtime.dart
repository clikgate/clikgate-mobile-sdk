import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';

import '../assets/gate.dart';
import '../assets/http.dart';
import '../assets/store.dart';
import '../gate/compatibility.dart';
import '../gate/core.dart';
import '../gate/gate.dart';
import '../gate/host.dart';
import '../gate/real_core.dart';
import '../host/ambient.dart';
import '../host/back.dart';
import '../host/overlay.dart';
import '../image/memory.dart';
import '../layout/plan.dart';
import '../safety/clock.dart';
import '../safety/files.dart';
import '../safety/guard.dart';
import '../safety/log.dart';
import '../safety/reasons.dart';
import '../story/host.dart';
import '../trust/keys.dart';
import '../view/meter.dart';
import '../view/painters.dart';
import 'extensions.dart';
import 'opener.dart';
import 'pipeline.dart';

/// A message that is on the screen, for whoever takes a picture of it: the layer that holds the message alone,
/// whether it has arrived, whether it is whole in its space, and what is drawn.
class ShownHandle {
  const ShownHandle(this.boundary, this.settled, this.fits, this.items);

  final GlobalKey boundary;
  final bool Function() settled;
  final bool Function() fits;
  final List<Prepared> Function() items;
}

/// A place on screen, as the runtime sees it.
abstract class PlaceHandle {
  String get placeKey;

  /// Ask again what to show (the manifest changed, an image arrived, a pause began or ended).
  void refresh();
}

/// The add-on's one instance: the gate, the stores, the places and the pop-up host, and the slots the rest of
/// the add-on plugs into.
///
/// Starting it ([attach]) costs a callback registration and one question to the Clikgate SDK, nothing else: no
/// file, no isolate, no network call. Everything heavier is made the first time the activation gate opens.
class MessagesRuntime implements GateListener {
  MessagesRuntime({CoreAccess? core, HostPlatform? host, MsgFiles? files, MessageTransport Function()? transport})
      : core = core ?? const RealCore(),
        host = host ?? const ChannelHost(),
        files = files ?? DiskFiles(),
        _transport = transport ?? IoTransport.new;

  /// The instance the public API and the widgets use. Replaced in tests.
  static MessagesRuntime instance = MessagesRuntime();

  /// Called once, the first time the gate opens (never at startup): the rest of the add-on plugs itself into
  /// the slots below here.
  static void Function(MessagesRuntime runtime)? install;

  final CoreAccess core;
  final HostPlatform host;
  final MsgFiles files;
  final MessageTransport Function() _transport;

  late final ActivationGate gate =
      ActivationGate(core: core, host: host, files: files, hasKeys: () => signingKeys.isNotEmpty)
        ..addListener(this)
        ..onSdkTooOld = _tellSdkTooOld
        ..inFront = (() => ambient.inFront)
        ..ask = _published;
  late final MessagePipeline pipeline = MessagePipeline(this);
  late final OverlayHost overlay = OverlayHost(this);

  /// The story player (made the first time it is asked for).
  late final StoryHost stories = StoryHost(this);
  late final Opener opener = Opener(host);
  final Ambient ambient = Ambient();
  final FrameworkMeter meter = FrameworkMeter();
  final BlockPainters painters = BlockPainters();

  /// The organisation's public keys the app was given (`cgpk_…`), as text. Empty: the add-on stays off.
  List<String> signingKeys = const [];

  // Made when the gate opens
  MessageTransport? transport;
  MessageHttp? http;

  /// What the calls of this launch did (the hourly caps, the last success), whichever way they went.
  final CallLog calls = CallLog();
  AssetStore? store;
  AssetGate? assets;
  ImageMemory? memory;

  // The slots the rest of the add-on fills in
  MessageSource? source;
  ActionPerformer? actions;
  DisplayListener? display;

  /// Draws what a story shows over its parts; without one a story has no header and no controls of its own.
  StoryChrome? storyChrome;

  /// 0: light or dark as the phone is set. 1: always light. 2: always dark.
  int appearance = 0;

  /// Follows the app's navigator (given to it as an observer): a pop-up asks the page on top to pass Back on.
  final RouteWatch routes = RouteWatch();

  /// The add-on's own few words, for screen readers and the question it asks before a phone is paired. English until they are replaced.
  final Map<String, String> words = {
    'close': 'Close',
    'message': 'Message',
    'carousel': 'Carousel',
    'slide_of': 'Slide {n} of {m}',
    'time_left': '{d} days, {h} hours, {m} minutes and {s} seconds left',
    'pair_title': 'Pair this phone to preview drafts?',
    'pair_text': '{app} will show drafts of in-app messages on this phone when its team sends them here from '
        'Clikgate. Nothing else changes. Pair only if you asked for this.',
    'pair_yes': 'Pair',
    'pair_no': 'Not now',
    'preview_place': 'This message appears on {screen} ({place})',
    'preview_place_only': 'This message appears in {place}',
    'preview_show': 'Show it here',
    'story': 'Story',
    'story_new': 'Story: {label}, not seen',
    'story_seen': 'Story: {label}, seen',
    'next_part': 'Next',
    'previous_part': 'Back',
  };

  /// Told each time the app comes to the front (true) or leaves it (false), and once when the add-on starts
  /// in an app that is in front; also while the add-on sleeps.
  void Function(bool front)? frontChanged;

  /// Asked at a tap: false when the message may no longer be on the screen (its time has ended). Its action is
  /// then not carried out, and [ended] is told so the message goes.
  bool Function(MessageRef ref)? live;
  void Function()? ended;

  /// The showings whose tap is being carried out: a second tap waits its turn and does nothing.
  final Set<int> _acting = {};

  /// What is on the screen now, by showing; and the showings and slides already counted as a view.
  final Map<int, ShownHandle> showings = {};
  final Set<String> counted = {};

  final List<PlaceHandle> places = [];

  /// The messages the last manifest from the network no longer lists (withdrawn): one of them on show in a place
  /// fades out, where one whose time ended simply goes.
  Set<String> withdrawn = const {};
  bool _attached = false;
  bool _installed = false;
  bool _dropStore = false;
  int _showIds = 0;
  final Map<String, (int, int)> _held = {};

  /// The one counter of showings: places and pop-ups both number theirs from it, so two showings never share a
  /// number. What was counted for showings that are gone is forgotten here, so a long session keeps nothing of
  /// them.
  int nextShowId() {
    if (counted.length > 200) {
      counted.removeWhere((key) {
        final id = int.parse(key.substring(0, key.indexOf('/')));
        return !showings.containsKey(id) && !_held.values.any((held) => held.$1 == id);
      });
    }
    return ++_showIds;
  }

  /// `ClikgateMessages.configure`: the keys, and the first look at the switches. [later] also looks again two
  /// and ten seconds on (the Clikgate SDK's configuration may just have arrived).
  void attach(List<String> keys, {bool later = true}) {
    signingKeys = [
      for (final key in keys)
        if (key.trim().isNotEmpty) key.trim(),
    ];
    if (!_attached) {
      _attached = true;
      MsgLog.out = host.log;
      Safety.onTripped = gate.tripped;
      // Nothing is being drawn once the app has left the front: no crash note stays for a launch that the
      // system ends later for its own reasons
      ambient.onAway = () {
        gate.sentinel?.disarmAll();
        _front(false);
      };
      ambient.start(() {
        gate.evaluate();
        assets?.retry();
        invalidate();
        _front(true);
      });
      if (later) {
        Guard.later(gate.evaluate, const Duration(seconds: 2));
        Guard.later(gate.evaluate, const Duration(seconds: 10));
      }
      if (ambient.inFront) _front(true);
    }
    gate.evaluate();
  }

  void _front(bool front) {
    final listener = frontChanged;
    if (listener != null) Guard.call(GuardSite.lifecycle, null, () => listener(front));
  }

  /// One call that is made whether the add-on is awake or asleep (pairing a phone before anything is published,
  /// telling Clikgate that a phone was unpaired): over the way that is open when there is one, else over one of
  /// its own that is closed after it. The Clikgate SDK's own gates hold as for every call: opted out, without
  /// consent or with a refused key, nothing is sent. Null when no call was made or it didn't finish.
  Future<HttpAnswer?> once(String method, String path, {List<int>? body, int maxBytes = 4096}) async {
    final open = http;
    if (open != null) return open.call(method, path, body: body, maxBytes: maxBytes);
    final wire = _transport();
    try {
      return await MessageHttp(core, wire, log: calls).call(method, path, body: body, maxBytes: maxBytes);
    } finally {
      if (wire is IoTransport) wire.close();
    }
  }

  /// Tells the display listener, inside the guard: an error in the listener is counted and goes no further,
  /// and nothing that follows the call is skipped for it.
  void tell(void Function(DisplayListener listener) call) {
    final listener = display;
    if (listener != null) Guard.call(GuardSite.callback, null, () => call(listener));
  }

  /// Makes every place ask again what it shows.
  void invalidate() {
    for (final place in List.of(places)) {
      place.refresh();
    }
  }

  /// Where a message is about to be drawn, as [context] says: the phone's pixel density, text size and light
  /// or dark, for a message that gets [width].
  Surroundings around(BuildContext context, double width) {
    // Only what a drawing depends on: whoever asks is told when one of these changes, and not for every other
    // change of the screen (the keyboard coming up)
    final dark = appearance == 0
        ? MediaQuery.maybePlatformBrightnessOf(context) == Brightness.dark
        : appearance == 2;
    final scaler = MediaQuery.maybeTextScalerOf(context);
    return Surroundings(
        width, MediaQuery.maybeDevicePixelRatioOf(context) ?? 1, scaler == null ? 1 : scaler.scale(100) / 100, dark);
  }

  /// A showing kept for a place that is about to come back (its screen is rebuilt, its list row scrolled away
  /// and back): the place with the same key and the same messages takes it up again within five seconds, so
  /// the person's one look at a banner is one view.
  void keepShowing(String placeKey, String messages, int showId) {
    _held['$placeKey\n$messages'] = (showId, MsgClock.micros() + 5 * 1000 * 1000);
  }

  int? takeShowing(String placeKey, String messages) {
    final held = _held.remove('$placeKey\n$messages');
    _held.removeWhere((_, value) => value.$2 < MsgClock.micros());
    return held != null && held.$2 >= MsgClock.micros() ? held.$1 : null;
  }

  /// A tap on a button or a tappable block ([blockId]) or on the whole frame of a message that is up. Carries
  /// out the checked action through the performer; [close] is called when the message should close afterwards.
  /// [partId] names the part of a story the tap was on. True when the action was handed to the performer.
  bool act(Prepared prepared, int frameIndex, String? blockId, int showId, void Function() close, {String? partId}) {
    final session = prepared.session;
    final performer = actions;
    if (!session.alive || performer == null || frameIndex >= prepared.frames.length) return false;
    final frame = prepared.frames[frameIndex];
    // Only a box that kept its tap when the frame was laid out takes one
    // (In whichever state of its optional block the message is)
    bool kept(PreparedFrame one) => one.plan.hitAreas.any((area) => area.id == blockId);
    final action = blockId == null ? frame.tap : (kept(frame) || prepared.states.any(kept) ? frame.actions[blockId] : null);
    if (action == null) return false;
    // A message whose time has ended does nothing more: it goes
    final alive = live;
    if (alive != null && !Guard.run(GuardSite.callback, null, false, () => alive(session.ref))) {
      final gone = ended;
      if (gone != null) Guard.call(GuardSite.callback, null, gone);
      return false;
    }
    // One tap at a time for each showing: a second one while the first is being carried out does nothing
    if (!_acting.add(showId)) return false;
    final release = Guard.later(() => _acting.remove(showId), const Duration(seconds: 3));
    void done() {
      release.cancel();
      _acting.remove(showId);
    }

    PlacedBlock? block;
    for (final placed in frame.plan.blocks) {
      if (placed.block.id == blockId) block = placed;
    }
    final source = ActionSource(session.ref, showId, frame.plan, block, partId);
    return Guard.call(GuardSite.action, session, () {
      tell((listener) => listener.onTapped(action, source));
      // What a tap sets off is the app's own code: an error in it is reported and never takes the message down
      runZonedGuarded(() async {
        final closes = await performer.perform(action, prepared.request.values, source);
        done();
        if (closes && session.alive) close();
      }, (error, _) {
        done();
        MsgLog.failure(GuardSite.action.name, SkipReason.actionFailed.code, error);
        Safety.note(session.ref, SkipReason.actionFailed);
      });
    });
  }

  @override
  void onActive(ActiveMode mode) {
    final wire = transport = _transport();
    final made = http = MessageHttp(core, wire, allowed: () => gate.isActive, log: calls);
    final kept = store = AssetStore(files, AssetStore.folderIn(mode.facts.cache), host.freeBytes);
    if (_dropStore) {
      _dropStore = false;
      kept.clear();
    }
    assets = AssetGate(kept, made.asset, host.network, mayDownload: () => gate.mayShow)..onStored = invalidate;
    memory = ImageMemory(lowMemory: mode.facts.lowMemory);
    if (!_installed) {
      _installed = true;
      Guard.call(GuardSite.callback, null, () => install?.call(this));
    }
    invalidate();
  }

  @override
  void onDormant(OffReason reason) {
    assets?.stop();
    final wire = transport;
    if (wire is IoTransport) wire.close();
    transport = null;
    http = null;
    assets = null;
    invalidate();
  }

  @override
  void onModeChanged() => _dropStore = true;

  @override
  void onPaused(bool paused) {
    if (!paused) assets?.retry();
    invalidate();
  }

  /// True when one of the app's keys can sign for [mode] (`live` or `test`): without one nothing could ever show,
  /// and no call is made.
  bool keysFit(String mode) => signingKeys.any((key) => SigningKeys.parse(key)?.fits(mode) ?? false);

  /// Asked by the gate while it sleeps, once a launch: Clikgate's version answer says whether the organisation
  /// has messages (`active`). It counts toward the version check's hourly cap.
  Future<bool> _published(String mode) async {
    if (!keysFit(mode)) return false;
    final answer = await once('GET', '${MessageHttp.prefix}version');
    try {
      return answer?.status == 200 && (jsonDecode(utf8.decode(answer!.body)) as Map<Object?, Object?>)['active'] == true;
    } catch (_) {
      return false;
    }
  }

  /// The add-on didn't start because the Clikgate SDK in the app is older than it needs. Clikgate is told once
  /// (the add-on's version, the SDK's, and the oldest SDK the add-on works with), so "Check my setup" can say
  /// what to update. Nothing else is sent, and nothing else of the add-on runs.
  void _tellSdkTooOld(String sdkVersion) {
    final body = jsonEncode({
      'engage_version': Compatibility.engage,
      'clikgate_sdk_version': sdkVersion,
      'requires_clikgate_sdk': Compatibility.sdkMin,
    });
    Guard.async(GuardSite.background, null, () => once('POST', '${MessageHttp.prefix}report', body: utf8.encode(body)));
  }
}
