import 'dart:async';
import 'dart:typed_data';

import '../image/sniff.dart';
import '../layout/plan.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/log.dart';
import '../safety/reasons.dart';
import 'store.dart';

/// One image a message needs: the file for this phone's screen, by checksum.
class AssetNeed {
  const AssetNeed(this.assetId, this.sha256, this.bytes, this.pixelWidth, this.pixelHeight);

  final String assetId;
  final String sha256;

  /// The file's length.
  final int bytes;

  /// The file's picture in pixels.
  final int pixelWidth;
  final int pixelHeight;

  /// True when the file is larger than a message image may be (its bytes, a side or its pixels in all). Such a
  /// file is never downloaded; its message isn't shown, and says why (`image_too_large`).
  bool get tooLarge => bytes > AssetStore.maxFileBytes || ImageHead.tooLarge(pixelWidth, pixelHeight);

  /// The picture's size, for the layout (an image without a shape of its own in the layout takes the file's).
  ImageSize get size => ImageSize(pixelWidth, pixelHeight);

  /// Which of `1x`, `2x`, `3x` to try first, second and third, for a screen that wants the first.
  static const List<List<int>> _order = [
    [1, 2, 3],
    [2, 3, 1],
    [3, 2, 1],
  ];

  /// The file this phone downloads for the image [assetId] of a message's signed `assets`: the smallest of
  /// `1x`, `2x`, `3x` that is at least the screen's density [devicePixelRatio] (a phone with little memory never
  /// starts at `3x`), the nearest when that one is missing. A file that is [tooLarge] is passed over for the
  /// next one, and returned only when every one is. Null when the image has no usable file at all.
  static AssetNeed? from(Object? assets, String assetId, double devicePixelRatio, {bool lowMemory = false}) {
    final entry = assets is Map<Object?, Object?> ? assets[assetId] : null;
    final variants = entry is Map<Object?, Object?> ? entry['variants'] : null;
    if (variants is! Map<Object?, Object?>) return null;
    final want = devicePixelRatio <= 1.25 ? 0 : (devicePixelRatio <= 2.25 || lowMemory ? 1 : 2);
    AssetNeed? over;
    for (final density in _order[want]) {
      final variant = variants['${density}x'];
      if (variant is! Map<Object?, Object?>) continue;
      final sha = variant['sha256'];
      final bytes = variant['bytes'];
      final width = variant['width'];
      final height = variant['height'];
      if (sha is! String || !AssetStore.isSha(sha) || bytes is! int || width is! int || height is! int) continue;
      if (bytes <= 0 || width <= 0 || height <= 0) continue;
      final need = AssetNeed(assetId, sha, bytes, width, height);
      if (!need.tooLarge) return need;
      over ??= need;
    }
    return over;
  }
}

/// The images one message needs, and when the message runs.
class AssetsOf {
  const AssetsOf(this.needs, {required this.liveNow, this.startsAtMs = 0, this.ref});

  final List<AssetNeed> needs;

  /// The message is live now (its images may never be removed to make room).
  final bool liveNow;

  /// When a message that isn't live yet starts, in milliseconds since 1970; 0 when live.
  final int startsAtMs;

  /// The message, so that an image that can never be stored is reported for it.
  final MessageRef? ref;
}

class _Want {
  _Want(this.need, this.firstSeen);

  final AssetNeed need;

  /// When the gate first heard of it (the clock that only moves forward): the wait for Wi-Fi counts from here.
  final int firstSeen;
  bool liveNow = false;
  int startsAtMs = 0;
  List<MessageRef> refs = [];
  int attempts = 0;
  int nextTryAt = 0;
  bool gaveUp = false;
}

/// The asset gate: a message is eligible only when its layout and **every** image it needs are stored on the
/// phone and checked against their checksums ([ready]). Nothing is ever shown half-loaded or with a blank
/// image, and no network call happens when a message is shown: [ready] only looks at the store.
///
/// When the manifest's messages change ([sync]) the missing images are downloaded in the background, one at a
/// time:
/// - images of messages that are live now first, small ones before large ones;
/// - on mobile data, an image above [wifiPreferredBytes] waits [wifiWaitMicros] for Wi-Fi, then downloads
///   anyway;
/// - images of messages that start later download on Wi-Fi only, until a day before the start;
/// - nothing downloads while the phone is short of space, while there is no network, or while the add-on may
///   not download (the organisation paused its messages, the add-on is asleep);
/// - a failed download is tried again later ([retryMinutes]), never in a tight loop.
class AssetGate {
  /// [fetch] downloads one image by its checksum (the HTTP path's `asset`); [network] says what the phone is
  /// on (0 nothing, 1 mobile data, 2 Wi-Fi); [mayDownload] false means nothing may be downloaded now.
  AssetGate(this.store, this._fetch, this._network, {bool Function()? mayDownload}) : _mayDownload = mayDownload {
    store.onCorrupt = _corrupt;
  }

  final AssetStore store;
  final Future<Uint8List?> Function(String sha256, int maxBytes) _fetch;
  final Future<int> Function() _network;
  final bool Function()? _mayDownload;

  static const int wifiPreferredBytes = 100 * 1024;
  static const int wifiWaitMicros = 2 * 60 * 1000 * 1000;

  /// A message that starts within this time gets its images on any network.
  static const int soonMs = 24 * 60 * 60 * 1000;
  static const List<int> retryMinutes = [1, 5, 30, 60];
  static const int _minute = 60 * 1000 * 1000;

  /// In a release build the lines for the debug log aren't even put together.
  static const bool _release = bool.fromEnvironment('dart.vm.product');

  /// Every image of the last [sync], and the ones among them that aren't on the phone yet.
  Map<String, _Want> _known = {};
  final Map<String, _Want> _wants = {};
  bool _busy = false;
  Timer? _timer;
  int _timerAt = 0;
  final Turns _turns = Turns();
  Future<void>? _running;

  /// Told each time an image has been stored: a waiting message may have become eligible.
  void Function()? onStored;

  /// The manifest's messages changed. Tells the store what is in use, lets it clear out what isn't, and starts
  /// downloading what is missing (it doesn't wait for the downloads: see [settled]). One manifest at a time, in
  /// the order they came. It never fails: when something goes wrong on the way, what was stored stays as it was
  /// and the failure is counted like any other.
  Future<void> sync(List<AssetsOf> messages) =>
      _turns.take(() => Guard.async<void>(GuardSite.asset, null, () => _sync(messages)));

  Future<void> _sync(List<AssetsOf> messages) async {
    final now = MsgClock.micros();
    final live = <String>{};
    final next = <String, _Want>{};
    for (final message in messages) {
      final ref = message.ref;
      for (final need in message.needs) {
        if (need.tooLarge) {
          // Never downloaded: the message that needs it waits for ever, and says why
          if (ref != null) Safety.note(ref, SkipReason.imageTooLarge);
          continue;
        }
        final sha = need.sha256;
        var want = next[sha];
        if (want == null) {
          want = next[sha] = _known[sha] ?? _Want(need, now);
          want.refs = [];
          want.liveNow = false;
          want.startsAtMs = 0;
        }
        if (ref != null) want.refs.add(ref);
        if (message.liveNow) {
          live.add(sha);
          want.liveNow = true;
        } else if (want.startsAtMs == 0 || message.startsAtMs < want.startsAtMs) {
          want.startsAtMs = message.startsAtMs;
        }
      }
    }
    _known = next;
    _wants.clear();
    store.setInUse(live, next.keys);
    await store.sweep();
    // What is already on the phone (another message's image, an earlier launch) needs no download
    for (final want in next.values) {
      if (!await store.ready(want.need.sha256, want.need.bytes)) _wants[want.need.sha256] = want;
    }
    _go();
  }

  /// Completes when the downloads that can be made now have been made (or have failed): nothing is in flight.
  Future<void> get settled => (_busy ? _running : null) ?? Future<void>.value();

  /// The network came back, the app came to the front, or a pause ended: downloads that failed may be tried
  /// again now.
  void retry() {
    for (final want in _wants.values) {
      if (!want.gaveUp) want.nextTryAt = 0;
    }
    _go();
  }

  /// An image of the last [sync] turned out not to be on the phone any more (the system emptied the cache): it
  /// is fetched again. Whoever finds a stored image missing when a message is about to show calls this.
  void again(String sha256) {
    final want = _known[sha256];
    if (want == null || _wants.containsKey(sha256)) return;
    want.gaveUp = false;
    want.nextTryAt = 0;
    _wants[sha256] = want;
    _go();
  }

  /// The store found that a stored file isn't the image and deleted it: the messages that need it say why they
  /// wait, and it is fetched again.
  void _corrupt(String sha256) {
    final want = _known[sha256];
    if (want != null) _tell(want, SkipReason.assetCorrupt);
    again(sha256);
  }

  /// The gate itself: true only when every image in [needs] is stored whole and matches its checksum. It never
  /// downloads anything, and it never fails: an image that couldn't be looked at is an image that isn't there.
  Future<bool> ready(List<AssetNeed> needs) async =>
      await Guard.async<bool>(GuardSite.asset, null, () async {
        for (final need in needs) {
          if (need.tooLarge || !await store.ready(need.sha256, need.bytes)) return false;
        }
        return true;
      }) ??
      false;

  /// True while an image this gate wants is still to come (for the developer's "image still downloading" line).
  bool downloading(String sha256) => _wants[sha256]?.gaveUp == false;

  /// Stops waiting for anything (the add-on went to sleep). A later [sync] or [retry] starts again.
  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  void _go() {
    if (!_busy) _running = Guard.async(GuardSite.asset, null, _pump);
  }

  Future<void> _pump() async {
    if (_busy) return;
    _busy = true;
    try {
      while (await _next()) {}
    } finally {
      _busy = false;
    }
  }

  /// Downloads the image whose turn it is. False when there is nothing to download right now.
  Future<bool> _next() async {
    Faults.at(GuardSite.asset);
    if (_wants.isEmpty || _mayDownload?.call() == false || await store.lowStorage()) return false;
    final network = await _network();
    final now = MsgClock.micros();
    if (network <= 0) {
      // No network: look again in a minute (a call to retry() comes sooner when the app hears of one)
      _wake(now + _minute);
      return false;
    }
    final wall = MsgClock.wallMs();
    _Want? best;
    var soonest = 0;
    for (final want in _wants.values) {
      if (want.gaveUp) continue;
      var at = want.nextTryAt;
      if (network == 1) {
        // On mobile data: a message that starts later waits for Wi-Fi; a large image of a live one waits a while
        if (!want.liveNow && want.startsAtMs - wall > soonMs) continue;
        final waited = want.firstSeen + wifiWaitMicros;
        if (want.need.bytes > wifiPreferredBytes && waited > at) at = waited;
      }
      if (now < at) {
        if (soonest == 0 || at < soonest) soonest = at;
      } else if (best == null || _rank(want) < _rank(best)) {
        best = want;
      }
    }
    if (best == null) {
      if (soonest != 0) _wake(soonest);
      return false;
    }
    final need = best.need;
    Ingest? result;
    // Read up to the largest a message image may be, not just the length the message gives: an answer of
    // another length is then seen for what it is (not the image), and said so
    final body = await _fetch(need.sha256, AssetStore.maxFileBytes);
    if (body != null) result = await store.put(need.sha256, need.bytes, body);
    _finished(best, result);
    return true;
  }

  /// Lower is sooner: live before coming, small before large.
  static int _rank(_Want want) => (want.liveNow ? 0 : 1 << 40) + want.need.bytes;

  void _finished(_Want want, Ingest? result) {
    final sha = want.need.sha256;
    if (result == Ingest.stored) {
      if (identical(_wants[sha], want)) _wants.remove(sha);
      if (!_release) MsgLog.d('image stored (${sha.substring(0, 8)})');
      final told = onStored;
      if (told != null) Guard.call(GuardSite.callback, null, told);
      return;
    }
    if (result == Ingest.tooBig) {
      want.gaveUp = true;
      _tell(want, SkipReason.imageTooLarge);
      return;
    }
    // Live messages fill the store, or what arrived isn't the image: the message waits, and says why
    if (result == Ingest.noRoom) _tell(want, SkipReason.assetStoreFull);
    if (result == Ingest.corrupt) _tell(want, SkipReason.assetCorrupt);
    final tries = want.attempts++;
    want.nextTryAt = MsgClock.micros() + retryMinutes[tries < 3 ? tries : 3] * _minute;
    if (!_release) MsgLog.d('image not stored (${sha.substring(0, 8)}): ${result?.name ?? 'no_answer'}');
  }

  void _tell(_Want want, SkipReason reason) {
    for (final ref in want.refs) {
      Safety.note(ref, reason);
    }
  }

  /// Looks again at [at] (the clock that only moves forward), unless an earlier look is already set.
  void _wake(int at) {
    final now = MsgClock.micros();
    if (_timer != null && _timerAt <= at && _timerAt > now) return;
    _timer?.cancel();
    _timerAt = at;
    _timer = Guard.later(() {
      _timer = null;
      _go();
    }, Duration(microseconds: at > now ? at - now + 1000 : 1000));
  }
}
