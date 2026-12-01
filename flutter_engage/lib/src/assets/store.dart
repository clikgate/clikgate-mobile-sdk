import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../safety/clock.dart';
import '../safety/files.dart';
import '../safety/reasons.dart';
import '../safety/work.dart';
import '../trust/bytes.dart';
import '../trust/hash.dart';

/// What became of a downloaded image handed to the store.
enum Ingest {
  stored,

  /// What arrived isn't the image: empty, another length than the message says, or another checksum.
  corrupt,

  /// Larger than a message image may be. It is never stored.
  tooBig,

  /// The images of messages that are live now fill the store.
  noRoom,

  /// The phone is short of space: nothing new is written.
  lowStorage,

  /// It couldn't be checked or written this time.
  failed,
}

/// The SHA-256 of [bytes] in lowercase hexadecimal. Runs in the background isolate.
String _checksum(Uint8List bytes) => Bytes.hex(Sha256.of(bytes));

/// One thing at a time: what is asked of it runs in the order it was asked, never two things through each
/// other. Something asked for while nothing else is going on starts at once.
class Turns {
  /// How many things are running or waiting their turn, and the last of them.
  int _waiting = 0;
  Future<void>? _last;

  Future<T> take<T>(Future<T> Function() task) {
    final done = Completer<T>();
    Future<void> run() => task().then(done.complete, onError: done.completeError).whenComplete(() => _waiting--);
    final before = _last;
    _last = _waiting++ == 0 || before == null ? run() : before.then((_) => run());
    return done.future;
  }
}

/// The image files of in-app messages on the phone's disk: one folder in the app's own cache, one file per
/// image, named by the image's SHA-256. The same image used by several messages, slides or versions is one
/// file, downloaded once, and still there after the app is closed, the phone restarts or the app is updated.
///
/// A file counts only when it is whole and its content matches its name: it is checked before it is written
/// and once per launch before it is used (the checksum is worked out in the background isolate, never on the
/// screen's). A file that fails is deleted, so it is fetched fresh.
///
/// At most [capBytes] are kept. When room is needed, files no message uses go first, then the least recently
/// used of the others, but never a file a message that is live now needs. Nothing is written while the phone
/// has less than [lowStorageBytes] free.
///
/// The folder is the truth: what is in it is read once per launch, and only this class changes it afterwards.
/// One small file beside the images remembers when each was last used.
class AssetStore {
  /// [freeBytes] says how much space the phone has left. [checksum] is for tests only: by default a file's
  /// SHA-256 is worked out in the background isolate.
  AssetStore(this._files, this.folder, this._freeBytes, {Future<String> Function(Uint8List bytes)? checksum})
      : _checksumOf = checksum ?? _inBackground;

  final MsgFiles _files;

  /// Where the images are: see [folderIn].
  final String folder;
  final Future<int> Function() _freeBytes;
  final Future<String> Function(Uint8List bytes) _checksumOf;

  static Future<String> _inBackground(Uint8List bytes) => Work.run(_checksum, bytes);

  static const int capBytes = 10 * 1024 * 1024;
  static const int lowStorageBytes = 50 * 1024 * 1024;

  /// No stored image may be larger than this (the dashboard compresses every image to 300 KB or less).
  static const int maxFileBytes = 512 * 1024;
  static const int _touchEveryMs = 60 * 60 * 1000;
  static const String _index = 'index.json';
  static final RegExp _sha = RegExp(r'^[0-9a-f]{64}$');
  static final Uint8List _nothing = Uint8List(0);

  /// The store's folder inside the app's cache folder [cache].
  static String folderIn(String cache) => '$cache/clikgate_messages/assets';

  /// True for a SHA-256 in lowercase hexadecimal: the only thing that is ever a file name here.
  static bool isSha(Object? name) => name is String && _sha.hasMatch(name);

  /// Checksum to the file's size; null until the folder was read.
  Map<String, int>? _sizes;

  /// Checksum to when the file was last used, in milliseconds since 1970.
  final Map<String, int> _used = {};

  /// The files whose content was checked against their name in this launch.
  final Set<String> _verified = {};

  /// Other files found in the folder: what an interrupted write left behind.
  List<String> _strays = const [];
  Set<String> _live = const {};
  Set<String>? _wanted;
  bool _dirty = false;
  SkipReason _why = SkipReason.assetMissing;
  final Turns _turns = Turns();

  /// Told when a stored file turned out not to match its name and was deleted, so it can be fetched again.
  void Function(String sha256)? onCorrupt;

  Future<Map<String, int>> _open() async {
    final known = _sizes;
    if (known != null) return known;
    final sizes = <String, int>{};
    final strays = <String>[];
    (await _files.list(folder)).forEach((name, size) {
      if (isSha(name)) {
        sizes[name] = size;
      } else if (name != _index) {
        strays.add(name);
      }
    });
    try {
      final saved = jsonDecode(await _files.readText('$folder/$_index', 1 << 18) ?? '{}') as Map<String, Object?>;
      for (final name in sizes.keys) {
        final at = saved[name];
        if (at is int) _used[name] = at;
      }
    } catch (_) {
      // A damaged list of last uses is an empty one: every file then counts as used longest ago
      _used.clear();
    }
    _strays = strays;
    return _sizes = sizes;
  }

  /// The files messages that are live now need (never removed to make room), and those any live or coming
  /// message needs (everything else goes at the next [sweep]).
  void setInUse(Iterable<String> liveNow, Iterable<String> liveOrComing) {
    _live = liveNow.where(isSha).toSet();
    _wanted = liveOrComing.where(isSha).toSet()..addAll(_live);
  }

  /// True when the image is stored whole, its content matches [sha256] and it has the length the message gives
  /// ([bytes]; 0 when it gives none). The first call per launch reads the file to check it; a file whose
  /// content isn't its name is deleted.
  Future<bool> ready(String sha256, int bytes) => _turns.take(() async {
        final found = await _take(sha256, bytes, false) != null;
        await _save();
        return found;
      });

  /// The stored, checked bytes of the image, for decoding. Throws [Refused] with `asset_missing` when it isn't
  /// stored and with `asset_corrupt` when what is stored isn't the image (it is deleted).
  Future<Uint8List> load(String sha256, int bytes) => _turns.take(() async {
        final data = await _take(sha256, bytes, true);
        await _save();
        if (data == null) throw Refused(_why);
        return data;
      });

  /// The file's bytes when it is stored whole and matches its name (nothing is read when it was checked before
  /// and [read] is false); null otherwise, with [_why] saying why.
  Future<Uint8List?> _take(String sha256, int bytes, bool read) async {
    Faults.at(GuardSite.asset);
    _why = SkipReason.assetMissing;
    if (!isSha(sha256)) return null;
    final sizes = await _open();
    final size = sizes[sha256];
    if (size == null) return null;
    if (size <= 0 || size > maxFileBytes) return _spoiled(sha256);
    // A file that is the image its name says, but not of the length this message gives, is not this message's
    // image. It stays: its name is its content, and another message may give its length rightly
    final fits = bytes <= 0 || size == bytes;
    final checked = _verified.contains(sha256);
    if (checked && !(read && fits)) {
      if (!fits) return null;
      _touch(sha256);
      return _nothing;
    }
    final data = await _files.read('$folder/$sha256', maxFileBytes);
    if (data == null) {
      // Gone: the system emptied the cache while the app ran
      _forget(sha256);
      return null;
    }
    if (data.length != size) return _spoiled(sha256);
    if (!checked) {
      final String actual;
      try {
        actual = await _checksumOf(data);
      } catch (_) {
        // A check that didn't finish isn't proof of damage: only a wrong checksum deletes the file
        return null;
      }
      if (actual != sha256) return _spoiled(sha256);
      _verified.add(sha256);
    }
    if (!fits) return null;
    _touch(sha256);
    return data;
  }

  Future<Uint8List?> _spoiled(String sha256) async {
    await _discard(sha256);
    _why = SkipReason.assetCorrupt;
    onCorrupt?.call(sha256);
    return null;
  }

  /// Stores a downloaded image: only a whole file with the right length and checksum takes its place in the
  /// store, and only when there is room for it.
  Future<Ingest> put(String sha256, int bytes, Uint8List body) => _turns.take(() async {
        Faults.at(GuardSite.asset);
        if (!isSha(sha256) || bytes > maxFileBytes || body.length > maxFileBytes) return Ingest.tooBig;
        if (body.isEmpty || (bytes > 0 && body.length != bytes)) return Ingest.corrupt;
        if (await lowStorage()) return Ingest.lowStorage;
        final String actual;
        try {
          actual = await _checksumOf(body);
        } catch (_) {
          return Ingest.failed;
        }
        if (actual != sha256) return Ingest.corrupt;
        final sizes = await _open();
        if (!await _makeRoom(body.length, sha256)) return Ingest.noRoom;
        if (!await _files.write('$folder/$sha256', body)) return Ingest.failed;
        sizes[sha256] = body.length;
        _verified.add(sha256);
        _used[sha256] = MsgClock.wallMs();
        _dirty = true;
        await _save();
        return Ingest.stored;
      });

  /// True when the phone's free space is below [lowStorageBytes], or can't be told: new downloads wait.
  Future<bool> lowStorage() async {
    try {
      return await _freeBytes() < lowStorageBytes;
    } catch (_) {
      return true;
    }
  }

  /// Housekeeping, each time the manifest's messages change: what an interrupted write left behind goes; files
  /// no live or coming message uses any more go at once; and the store is brought back under [capBytes].
  /// Does nothing to the images before [setInUse] has said which are in use.
  Future<void> sweep() => _turns.take(() async {
        final sizes = await _open();
        for (final name in _strays) {
          await _files.remove('$folder/$name');
        }
        _strays = const [];
        final wanted = _wanted;
        if (wanted == null) return;
        for (final name in sizes.keys.toList()) {
          if ((sizes[name] ?? 0) > maxFileBytes || !wanted.contains(name)) await _discard(name);
        }
        await _makeRoom(0, null);
        await _save();
      });

  /// Frees room for [incoming] more bytes (not counting the file [except]). False when that would need a file
  /// a live message uses.
  Future<bool> _makeRoom(int incoming, String? except) async {
    final sizes = await _open();
    var used = incoming - (sizes[except] ?? 0);
    for (final size in sizes.values) {
      used += size;
    }
    final wanted = _wanted ?? const <String>{};
    while (used > capBytes) {
      // The next to go: a file nothing uses before one of a message that hasn't started yet; within each, the
      // one used longest ago. Never the file of a live message
      String? pick;
      var first = 0;
      for (final name in sizes.keys) {
        if (name == except || _live.contains(name)) continue;
        final turn = (wanted.contains(name) ? 1 << 52 : 0) + (_used[name] ?? 0);
        if (pick == null || turn < first) {
          pick = name;
          first = turn;
        }
      }
      if (pick == null) return false;
      used -= sizes[pick] ?? 0;
      await _discard(pick);
    }
    return true;
  }

  /// The bytes the store holds now.
  Future<int> usedBytes() => _turns.take(() async {
        var used = 0;
        for (final size in (await _open()).values) {
          used += size;
        }
        return used;
      });

  /// Deletes everything (the developer's "Clear cache", and a change of mode or key).
  Future<void> clear() => _turns.take(() async {
        await _files.removeAll(folder);
        _sizes = {};
        _strays = const [];
        _used.clear();
        _verified.clear();
        _dirty = false;
      });

  Future<void> _discard(String sha256) async {
    _forget(sha256);
    await _files.remove('$folder/$sha256');
  }

  void _forget(String sha256) {
    _sizes?.remove(sha256);
    _verified.remove(sha256);
    if (_used.remove(sha256) != null) _dirty = true;
  }

  /// Remembers the use, at most once an hour per file.
  void _touch(String sha256) {
    final now = MsgClock.wallMs();
    final last = _used[sha256];
    if (last != null && now >= last && now - last < _touchEveryMs) return;
    _used[sha256] = now;
    _dirty = true;
  }

  Future<void> _save() async {
    if (!_dirty) return;
    _dirty = false;
    await _files.writeText('$folder/$_index', jsonEncode(_used));
  }
}
