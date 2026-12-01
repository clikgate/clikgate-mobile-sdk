import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// The package's own files, and the only code that touches the disk. Everything is asked for and answered off
/// the screen's isolate (the system's file calls run on their own threads), nothing here throws, and a file
/// that can't be read is simply not there.
abstract class MsgFiles {
  /// The bytes of the file at [path], or null when it isn't there, can't be read or is larger than [max].
  Future<Uint8List?> read(String path, int max);

  /// Writes [bytes] whole: to a file beside [path], forced to the disk, then put in its place, so a power cut
  /// leaves the old file or the new one, never half of either. False when it couldn't be written.
  Future<bool> write(String path, List<int> bytes);

  Future<void> remove(String path);

  /// The files directly inside [folder], each with its size in bytes. Empty when there is no such folder.
  Future<Map<String, int>> list(String folder);

  /// Removes [folder] and everything in it.
  Future<void> removeAll(String folder);

  /// A small text file, or null (see [read]).
  Future<String?> readText(String path, [int max = 1 << 20]) async {
    final bytes = await read(path, max);
    if (bytes == null) return null;
    try {
      return utf8.decode(bytes);
    } catch (_) {
      return null;
    }
  }

  Future<bool> writeText(String path, String text) => write(path, utf8.encode(text));
}

/// [MsgFiles] on the phone's own file system.
class DiskFiles extends MsgFiles {
  @override
  Future<Uint8List?> read(String path, int max) async {
    try {
      final file = File(path);
      final length = await file.length();
      if (length > max) return null;
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> write(String path, List<int> bytes) async {
    final part = File('$path.part');
    try {
      await part.parent.create(recursive: true);
      final open = await part.open(mode: FileMode.write);
      try {
        await open.writeFrom(bytes);
        await open.flush();
      } finally {
        await open.close();
      }
      await part.rename(path);
      return true;
    } catch (_) {
      await remove(part.path);
      return false;
    }
  }

  @override
  Future<void> remove(String path) async {
    try {
      await File(path).delete();
    } catch (_) {
      // Already gone
    }
  }

  @override
  Future<Map<String, int>> list(String folder) async {
    final out = <String, int>{};
    try {
      await for (final entry in Directory(folder).list(followLinks: false)) {
        if (entry is File) out[entry.uri.pathSegments.last] = await entry.length();
      }
    } catch (_) {
      // No such folder, or it went while it was read: what was seen so far is what there is
    }
    return out;
  }

  @override
  Future<void> removeAll(String folder) async {
    try {
      await Directory(folder).delete(recursive: true);
    } catch (_) {
      // Already gone
    }
  }
}
