// Reaches the parts of the asset and image layers that need no Flutter (the transport, the store, the gate, the
// reading of an image's head, the memory accounting), for tool/dart_size.sh. The HTTP path's own class and the
// decoder are not here: one needs the Clikgate SDK, the other the engine's decoder.
//   dart tool/size/assets_probe.dart <a file> [an address]
import 'dart:io';
import 'dart:typed_data';

import 'package:clikgate_engage/src/assets/gate.dart';
import 'package:clikgate_engage/src/assets/store.dart';
import 'package:clikgate_engage/src/assets/transport.dart';
import 'package:clikgate_engage/src/image/memory.dart';
import 'package:clikgate_engage/src/image/sniff.dart';
import 'package:clikgate_engage/src/safety/files.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/trust/bytes.dart';
import 'package:clikgate_engage/src/trust/hash.dart';

Future<void> main(List<String> args) async {
  final bytes = File(args[0]).readAsBytesSync();
  final sha = Bytes.hex(Sha256.of(bytes));
  final folder = Directory.systemTemp.createTempSync('clikgate_engage_probe');
  final store = AssetStore(DiskFiles(), AssetStore.folderIn(folder.path), () async => args.length * 100000000);
  final transport = IoTransport();
  final gate = AssetGate(
    store,
    (sha256, maxBytes) async => args.length > 1
        ? (await transport.send('GET', Uri.parse(args[1]), {'Accept': sha256}, null, maxBytes))?.body
        : bytes,
    () async => args.length,
    mayDownload: () => args.isNotEmpty,
  );
  gate.onStored = () => stdout.writeln('stored');
  final assets = <String, Object?>{
    'ias_a': {
      'variants': {
        '${args.length}x': {'sha256': sha, 'bytes': bytes.length, 'width': bytes.length, 'height': args.length},
      },
    },
  };
  final need = AssetNeed.from(assets, 'ias_a', args.length.toDouble(), lowMemory: args.length > 2);
  if (need != null) {
    await gate.sync([
      AssetsOf([need], liveNow: args.length == 1, startsAtMs: bytes.length, ref: MessageRef('iam_$sha', args.length)),
    ]);
    await gate.settled;
    gate.retry();
    gate.again(sha);
    stdout.writeln('${await gate.ready([need])} ${gate.downloading(sha)} ${need.size.width}');
    try {
      stdout.writeln((await store.load(need.sha256, need.bytes)).length);
    } on Refused catch (e) {
      stdout.writeln(e.reason.code);
    }
    gate.stop();
  }
  stdout.writeln('${await store.usedBytes()} ${await store.put(sha, bytes.length, Uint8List.fromList(bytes))}');
  await store.sweep();
  await store.clear();
  try {
    final head = ImageHead.read(bytes);
    stdout.writeln('${head.kind} ${head.width} ${head.height}');
  } on Refused catch (e) {
    stdout.writeln(e.reason.code);
  }
  final memory = ImageMemory(lowMemory: args.length > 2);
  if (memory.put(sha, bytes, bytes.length, () => stdout.writeln('dropped')) && memory.fits(bytes.length)) {
    stdout.writeln(
        '${memory.acquire(sha) != null} ${memory.used} ${memory.count} ${memory.tight} ${memory.messageLimit}');
    memory.release(sha);
    memory.pressure();
  }
  transport.close();
  folder.deleteSync(recursive: true);
}
