import 'dart:convert';
import 'dart:math';

import '../safety/clock.dart';
import '../safety/files.dart';
import '../safety/guard.dart';
import '../safety/log.dart';
import '../safety/reasons.dart';
import '../safety/state.dart';
import '../trust/bytes.dart';
import '../trust/hash.dart';
import 'compatibility.dart';
import 'core.dart';
import 'host.dart';

/// Why the add-on is doing nothing.
enum OffReason {
  /// Not looked at yet.
  unknown,

  /// Nothing published in this mode yet, or messages aren't available to the organisation.
  notPublished,

  /// `ClikgateMessages.setEnabled(false)`.
  disabledInCode,

  /// The Clikgate SDK makes no calls (not set up, opted out, consent, SDK key refused).
  coreSaysNo,

  /// Switched off on this phone for a day after the app closed twice while a message was drawn.
  safeMode,

  /// Repeated errors in this launch.
  breaker,

  /// The app was given none of its organisation's signing keys: no message could ever be checked.
  noSigningKeys,

  /// The Clikgate SDK in the app is not a version this add-on works with.
  sdkVersion,

  /// The add-on's native side can't be reached, so the app's own name and folders aren't known.
  noHost,
}

/// The add-on is on: which mode it works in and what it works with. Holds no SDK key.
class ActiveMode {
  const ActiveMode(this.mode, this.keyFingerprint, this.pairedOnly, this.facts);

  /// `live` or `test`: the mode of the app's SDK key. Live and Test never mix.
  final String mode;

  /// Tells one SDK key from another without keeping the key.
  final String keyFingerprint;

  /// True when only a pairing as a preview phone woke the add-on (nothing is published yet).
  final bool pairedOnly;
  final HostFacts facts;

  /// The folder for what is kept for good, and the one for this key and mode (manifest, limits, events waiting).
  String get folder => '${facts.durable}/${ActivationGate.folderName}';
  String get modeFolder => '$folder/$mode-$keyFingerprint';

  /// The signing state of this mode: revoked keys and the newest versions seen. Outside [modeFolder], so a
  /// change of SDK key, "Clear cache" and the off switch all leave it alone.
  String get signingFile => '$folder/signing-$mode.json';
}

abstract class GateListener {
  /// The add-on may now read its files, ask for the manifest, download and draw.
  void onActive(ActiveMode mode);

  /// Stop everything; messages on screen are already coming down.
  void onDormant(OffReason reason);

  /// Before [onActive]: the SDK key's mode or the key itself changed, so stored message state (manifest, limits,
  /// events waiting) belongs to another one and must be dropped.
  void onModeChanged() {}

  /// The organisation paused all messages, or Clikgate stopped them ([paused] true), or that ended. While paused
  /// nothing is shown or downloaded, but the manifest is still asked for at its usual pace.
  void onPaused(bool paused) {}
}

/// The activation gate and the off switches.
///
/// Until the organisation publishes its first message in the mode of the app's SDK key, the add-on is dormant:
/// it makes no network call, starts no isolate, downloads nothing and draws nothing. It learns that a message
/// exists from the Clikgate SDK's own configuration (the `inapp_messages` feature switch, true for the key's
/// mode once a message was ever published in it), which the SDK fetches anyway, so waking needs no call of its
/// own.
///
/// Off switches, any of which takes messages on screen down at once:
/// - the organisation's "Pause all" and Clikgate's stop: the manifest says so ([manifestSays]). The add-on then
///   shows and downloads nothing but keeps asking for the manifest, so the end of the pause reaches the phone
///   within one check;
/// - the plan or the rollout switch: the feature switch goes off, and a manifest that says so puts the add-on to
///   sleep at once ([serverSaysOff]);
/// - `ClikgateMessages.setEnabled(false)` in the app's code (remembered across launches);
/// - the Clikgate SDK's own gates (opt-out, consent, a refused key): the add-on never calls when the SDK wouldn't;
/// - safe mode after suspected crashes and the circuit breaker.
///
/// A phone paired with the dashboard as a preview phone also wakes, in a test build and in the store app alike,
/// so drafts can be previewed before anything is published.
class ActivationGate {
  ActivationGate({required this.core, required this.host, required this.files, required this.hasKeys});

  final CoreAccess core;
  final HostPlatform host;
  final MsgFiles files;

  /// True when the app was given signing keys. A message is shown only when one of them signed it, so without
  /// any the add-on stays dormant.
  final bool Function() hasKeys;

  final List<GateListener> _listeners = [];

  /// The in-code switch. Null: the app didn't call `setEnabled` in this launch (the remembered value applies).
  bool? _codeSwitch;
  bool _remembered = true;
  ActiveMode? _active;
  bool _looking = false;
  bool _again = false;
  bool _waking = false;
  bool _probed = false;
  bool _asked = false;

  /// Clikgate said in this launch that the organisation has messages ([ask]), before the SDK's cached
  /// configuration does: awake as if it did, until a manifest says otherwise.
  bool _heard = false;

  /// Whether the app is in front.
  bool Function() inFront = () => true;

  /// Asleep, once a launch (in front, with a key that fits [mode]): does Clikgate say the organisation has
  /// messages? One small call (`GET /v1/sdk/inapp/version`, `active`); a failure is a no. Null: never asked.
  Future<bool> Function(String mode)? ask;
  bool _refused = false;
  bool _paused = false;

  /// After the server said "off": no new attempt before this time, whatever the configuration says.
  int _serverOffUntil = 0;

  /// After a wake that the SDK refused: no new attempt before this time.
  int _retryAt = 0;
  int _pairedUntil = 0;
  HostFacts? _facts;

  OffReason offReason = OffReason.unknown;

  /// The add-on's saved state and the crash notes; both null until the add-on first looked at its folder.
  StateStore? state;
  CrashSentinel? sentinel;

  /// Told once when the add-on didn't start because the Clikgate SDK is too old for it, with that SDK's version.
  /// Whoever listens tells Clikgate, so "Check my setup" can say what to update.
  void Function(String sdkVersion)? onSdkTooOld;

  static const String folderName = 'clikgate_messages';

  /// A pairing lasts this long after it was last used.
  static const int pairingMs = 90 * 24 * 60 * 60 * 1000;

  /// After the manifest said "off": the earliest next manifest call.
  static const int serverOffMs = 60 * 60 * 1000;

  /// After the SDK refused a call (opted out, consent): the earliest next attempt to wake.
  static const int retryMs = 30 * 1000;
  static const String reasonPaused = 'paused';
  static const String reasonStopped = 'stopped';
  static const String _enabled = 'enabled';
  static const String _mode = 'mode';
  static const String _key = 'key';
  static const String _paired = 'paired_until';
  static const String _preview = 'preview_id';
  static const String _pairClick = 'pair_click';

  /// The person paired this phone with "Pair and show my values".
  static const String _showValues = 'show_values';

  /// A pairing that is in use is renewed at most this often.
  static const int renewMs = 24 * 60 * 60 * 1000;

  /// The folder name (`live-<fingerprint>`) of the SDK key and mode the add-on ran with before the one it runs
  /// with now, when they changed in this launch: what is kept there is of no use any more.
  String? dropped;

  ActiveMode? get current => _active;
  bool get isActive => _active != null;

  /// True while messages may be shown and their images downloaded: the gate is open and nothing paused them.
  bool get mayShow => _active != null && !_paused;
  bool get isPaused => _paused;

  /// True on a phone paired with the dashboard as a preview phone: only there are previews of drafts shown and
  /// pictures of them taken.
  bool get isPaired => _pairedUntil > MsgClock.wallMs();

  /// When the pairing runs out, in milliseconds since 1970; 0 on a phone that isn't paired.
  int get pairedUntil => _pairedUntil;
  bool get enabledInCode => _codeSwitch ?? _remembered;

  /// This phone's own preview ID, once it was paired; null when it never was. A preview is signed for one phone
  /// by this ID. It is made on the phone ([pairing]) and nothing from outside can set or change it.
  String? get previewId {
    final id = state?[_preview];
    return isPaired && id is String ? id : null;
  }

  /// True on a preview phone the person paired with "Pair and show my values": pictures it takes for the
  /// dashboard show the app's own values, which are covered otherwise.
  bool get showsValues => isPaired && state?[_showValues] == true;

  void addListener(GateListener listener) => _listeners.add(listener);

  /// `ClikgateMessages.setEnabled`. Off takes messages down at once.
  void setEnabled(bool enabled) {
    _codeSwitch = enabled;
    state?.put(_enabled, enabled);
    if (enabled) {
      evaluate();
    } else {
      _sleep(OffReason.disabledInCode);
    }
  }

  /// Looks at the switches and wakes or sleeps the add-on. While it is dormant this costs one question to the
  /// Clikgate SDK (answered from what it already holds) and, once a launch, a look for a pairing. Called when
  /// the app touches the add-on, when the app comes to the front, and a few seconds after (the SDK's
  /// configuration may just have arrived). Never throws.
  Future<void> evaluate() async {
    if (_looking) {
      _again = true;
      return;
    }
    _looking = true;
    try {
      await _look();
    } catch (error) {
      MsgLog.failure('gate', SkipReason.internalError.code, error);
    } finally {
      _looking = false;
      if (_again) {
        _again = false;
        Guard.later(evaluate);
      }
    }
  }

  Future<void> _look() async {
    if (_refused) return _sleep(OffReason.sdkVersion);
    final reason = !enabledInCode
        ? OffReason.disabledInCode
        : Safety.tripped
            ? OffReason.breaker
            : sentinel?.safeMode ?? false
                ? OffReason.safeMode
                : !hasKeys()
                    ? OffReason.noSigningKeys
                    : null;
    if (reason != null) return _sleep(reason);
    final mode = _active;
    if (_heard || await core.featureOn()) {
      if (mode == null && MsgClock.wallMs() < _serverOffUntil) return;
      return _wake(false);
    }
    if (mode != null && mode.pairedOnly && isPaired) return;
    if (mode != null) return _sleep(OffReason.notPublished);
    offReason = OffReason.notPublished;
    // This phone may have been paired as a preview phone in an earlier launch: look once
    if (!_probed) {
      _probed = true;
      if (await _open() && isPaired) return _wake(true);
    }
    // The SDK's configuration may be up to an hour old: once a launch, in front, Clikgate is asked itself
    final question = ask;
    if (_asked || question == null || !inFront()) return;
    _asked = true;
    // Never past a switch: the one remembered from an earlier launch, or safe mode after crashes
    if (!await _open() || !enabledInCode || (sentinel ??= _recover(state!)).safeMode) return;
    final ctx = await core.context();
    if (ctx == null || !await question(ctx.mode) || !enabledInCode) return;
    _heard = true;
    await _wake(false);
  }

  /// Learns the app's own name and folders and reads the saved state, once. False when the native side can't be
  /// reached.
  Future<bool> _open() async {
    if (state != null) return true;
    final facts = _facts ??= await host.facts();
    if (facts == null) return false;
    final store = StateStore(files, '${facts.durable}/$folderName/${StateStore.fileName}');
    await store.load();
    // Another call got here first while this one waited
    if (state != null) return true;
    state = store;
    final switched = _codeSwitch;
    if (switched != null) {
      await store.put(_enabled, switched);
    } else {
      _remembered = store[_enabled] != false;
    }
    final until = store.number(_paired);
    final now = MsgClock.wallMs();
    // A date far ahead is a phone whose date was set back, not a pairing
    _pairedUntil = until > now && until - now <= pairingMs ? until : 0;
    _forgetRunOut();
    return true;
  }

  /// A pairing that has run out (or a date that can't be one) is no pairing: the preview ID goes with it, and
  /// a new pairing makes a new one. A phone waiting for its first confirmation keeps its ID.
  void _forgetRunOut() {
    final store = state;
    if (store == null || store[_paired] == null || isPaired) return;
    _pairedUntil = 0;
    store.put(_paired, null);
    store.put(_preview, null);
    store.put(_showValues, null);
  }

  Future<void> _wake(bool pairedOnly) async {
    final current = _active;
    if (current != null) {
      // Published while only the pairing kept it awake: the same mode, now fully on
      if (current.pairedOnly && !pairedOnly) {
        _active = ActiveMode(current.mode, current.keyFingerprint, false, current.facts);
      }
      return;
    }
    if (_waking || MsgClock.wallMs() < _retryAt) return;
    _waking = true;
    try {
      if (!await _open()) {
        offReason = OffReason.noHost;
        return;
      }
      final store = state!;
      final guard = sentinel ??= _recover(store);
      if (!enabledInCode) {
        offReason = OffReason.disabledInCode;
        return;
      }
      if (guard.safeMode) {
        offReason = OffReason.safeMode;
        return;
      }
      // Asked when the add-on is about to wake, not before: one that has nothing to do yet does nothing at all
      final version = core.sdkVersion;
      final problem = Compatibility.problem(version);
      if (problem != null) {
        _refused = true;
        MsgLog.w(problem);
        offReason = OffReason.sdkVersion;
        if (Compatibility.tooOld(version)) onSdkTooOld?.call(version);
        return;
      }
      final ctx = await core.context();
      if (ctx == null) {
        _retryAt = MsgClock.wallMs() + retryMs;
        offReason = OffReason.coreSaysNo;
        return;
      }
      _activate(store, guard, ctx, pairedOnly);
    } finally {
      _waking = false;
    }
  }

  CrashSentinel _recover(StateStore store) {
    final guard = CrashSentinel(store);
    // The launch before ran in the mode that was stored then
    if (store[_mode] == 'test') guard.blockForMs = CrashSentinel.testBlockMs;
    for (final suspect in guard.recover()) {
      Safety.refuse(suspect, SkipReason.previousCrash);
    }
    return guard;
  }

  void _activate(StateStore store, CrashSentinel guard, CoreContext ctx, bool pairedOnly) {
    final mode = ctx.mode;
    final fingerprint = fingerprintOf(ctx.sdkKey);
    if (store[_mode] != mode || store[_key] != fingerprint) {
      // Live and Test never mix, and neither do two apps' keys: what was stored under another key or mode
      // (message state, a pairing) starts again. The first time there is nothing to drop.
      final changed = store[_mode] != null;
      if (changed) {
        final before = store[_key];
        if (before is String && RegExp(r'^[0-9a-f]{16}$').hasMatch(before)) dropped = '${store[_mode]}-$before';
        store.keepOnly(const [_enabled, CrashSentinel.safeUntilKey, 'last_strike']);
        _pairedUntil = 0;
      }
      store.put(_mode, mode);
      store.put(_key, fingerprint);
      if (changed) {
        for (final listener in List.of(_listeners)) {
          listener.onModeChanged();
        }
      }
    }
    guard.blockForMs = mode == 'test' ? CrashSentinel.testBlockMs : CrashSentinel.liveBlockMs;
    // A switch thrown while waking wins; a pairing never wakes another key
    if (!enabledInCode || Safety.tripped) return;
    if (pairedOnly && !isPaired) return;
    final now = _active = ActiveMode(mode, fingerprint, pairedOnly, _facts!);
    if (MsgLog.on) MsgLog.d('in-app messages on ($mode)');
    // Whoever starts listening while it is told (the parts built on the core, the first time the add-on wakes)
    // takes this waking from what the gate holds
    for (final listener in List.of(_listeners)) {
      listener.onActive(now);
    }
  }

  void _sleep(OffReason reason) {
    offReason = reason;
    if (_active == null) return;
    _active = null;
    _paused = false;
    Safety.hideAll();
    for (final listener in List.of(_listeners)) {
      listener.onDormant(reason);
    }
    if (MsgLog.on) MsgLog.d('in-app messages off (${reason.name})');
  }

  /// The circuit breaker opened: nothing more in this launch.
  void tripped() => _sleep(OffReason.breaker);

  /// What a manifest said about the organisation's messages.
  /// - `active: true`: messages may show (a pause has ended).
  /// - `active: false` because of `paused` or `stopped`: everything on screen comes down at once and nothing is
  ///   shown or downloaded, but the add-on stays awake and keeps asking for the manifest.
  /// - `active: false` for any other reason (also one this package doesn't know): [serverSaysOff].
  void manifestSays(bool activeNow, String? reason) {
    if (_active == null) return;
    if (!activeNow && reason != reasonPaused && reason != reasonStopped) return serverSaysOff();
    final pause = !activeNow;
    if (_paused == pause) return;
    _paused = pause;
    if (pause) Safety.hideAll();
    for (final listener in List.of(_listeners)) {
      listener.onPaused(pause);
    }
    if (MsgLog.on) MsgLog.d(pause ? 'in-app messages paused' : 'in-app messages no longer paused');
  }

  /// The manifest answered that messages aren't available to this organisation (its plan, the rollout switch,
  /// nothing published), or a call was refused for that reason. The add-on sleeps and tells the Clikgate SDK,
  /// which treats the switch as off until its next configuration; and whatever that says, the add-on makes no
  /// further manifest call for [serverOffMs]. A paired preview phone keeps checking.
  void serverSaysOff() {
    final now = _active;
    if (now == null) return;
    _heard = false;
    _serverOffUntil = MsgClock.wallMs() + serverOffMs;
    core.reportOff();
    if (isPaired) {
      _active = ActiveMode(now.mode, now.keyFingerprint, true, now.facts);
      return;
    }
    _sleep(OffReason.notPublished);
  }

  /// This phone's preview ID for a pairing request, made here the first time: 128 bits from the system's secure
  /// random source, written as 32 hexadecimal characters, kept with the add-on's state. Null when the add-on's
  /// folder can't be reached. Nothing outside the phone ever supplies it.
  Future<String?> pairing() async {
    if (!await _open()) return null;
    final store = state!;
    _forgetRunOut();
    final kept = store[_preview];
    if (kept is String && _previewForm.hasMatch(kept)) return kept;
    final random = Random.secure();
    final id = Bytes.hex([for (var i = 0; i < 16; i++) random.nextInt(256)]);
    return await store.put(_preview, id) ? id : null;
  }

  /// The dashboard confirmed this phone as a preview phone (or a preview was just shown on it): it stays awake
  /// for previews, in a test build and in the store app alike, for [pairingMs] from now.
  ///
  /// [showValues]: the person chose "Pair and show my values"; kept with the pairing, and forgotten with it.
  Future<void> paired({bool showValues = false}) async {
    if (!await _open() || state![_preview] is! String) return;
    _pairedUntil = MsgClock.wallMs() + pairingMs;
    await state!.put(_showValues, showValues ? true : null);
    await state!.put(_paired, _pairedUntil);
    if (enabledInCode && _active == null) await _wake(true);
  }

  /// The pairing was removed in the dashboard, or ran out: this phone shows no previews any more, and its
  /// preview ID is forgotten (a new pairing makes a new one).
  void unpaired() {
    _pairedUntil = 0;
    state?.put(_paired, null);
    state?.put(_preview, null);
    state?.put(_showValues, null);
    final now = _active;
    if (now != null && now.pairedOnly) _sleep(OffReason.notPublished);
  }

  /// The person unpairs this phone: its pairing and its preview ID are forgotten, in memory and in what the
  /// phone keeps. Completes with the preview ID it had (so Clikgate can be told), or null on a phone that had
  /// none.
  Future<String?> unpair() async {
    if (!await _open()) return null;
    final had = state![_preview];
    unpaired();
    return had is String && _previewForm.hasMatch(had) ? had : null;
  }

  /// A preview signed for this phone has just passed its check: the phone is in use as a preview phone, so its
  /// pairing lasts [pairingMs] from now (written at most once a day).
  void previewTaken() {
    final now = MsgClock.wallMs();
    if (!isPaired || _pairedUntil - now > pairingMs - renewMs) return;
    _pairedUntil = now + pairingMs;
    state?.put(_paired, _pairedUntil);
  }

  /// True when this phone could become a preview phone: the app was given signing keys, didn't switch messages
  /// off in its code, runs with a Clikgate SDK the add-on works with, the breaker hasn't stopped the add-on for
  /// this launch, and the add-on's own folder can be reached. Reads the add-on's saved state when there is one,
  /// and makes none.
  ///
  /// With the breaker open the add-on can't wake again in this launch ([_activate]), so a pairing could show no
  /// preview and wait for none: the code (which works once) isn't spent, and no call is made.
  Future<bool> canPair() async {
    if (_refused || Safety.tripped || !hasKeys() || !await _open()) return false;
    return enabledInCode && !Safety.tripped && Compatibility.problem(core.sdkVersion) == null;
  }

  /// True when the person was already asked about the click [clickId] of a pairing link, in this launch or an
  /// earlier one.
  Future<bool> pairClickKnown(String clickId) async => await _open() && state![_pairClick] == clickId;

  /// The click [clickId] of a pairing link has had its answer: it isn't asked about again.
  Future<void> pairClickAnswered(String clickId) async {
    if (await _open()) await state!.put(_pairClick, clickId);
  }

  static final RegExp _previewForm = RegExp(r'^[0-9a-f]{32}$');

  /// The first 16 hexadecimal characters of the key's SHA-256: enough to tell keys apart, useless to recover one.
  static String fingerprintOf(String sdkKey) => Bytes.hex(Sha256.of(utf8.encode(sdkKey))).substring(0, 16);
}
