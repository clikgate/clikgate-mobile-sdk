import 'dart:typed_data';

import 'bytes.dart';
import 'curves.dart';
import 'hash.dart';

/// What one of the organisation's signing keys is for.
enum KeyRole {
  /// The main key: signs Live messages. A backup key can revoke it.
  live,

  /// Signs Live messages too, and the notices that revoke a main key. It can't be revoked itself.
  backup,

  /// Signs Test messages and previews in test builds. Never accepted by an app with a live SDK key.
  test,
}

/// One of the organisation's own public keys, built into the app at setup (`cgpk_live_…`, `cgpk_backup_…`,
/// `cgpk_test_…`). These are the only keys a message is ever checked against: there is no key of Clikgate's, and
/// nothing the network sends can add one.
class TrustedKey {
  TrustedKey._(this.role, this.algorithm, this.bytes, this.keyId);

  final KeyRole role;

  /// [SigningKeys.ed25519] or [SigningKeys.p256]. The algorithm comes from the key, never from a message.
  final int algorithm;

  /// Ed25519: the 32-byte key. P-256: X then Y, 32 bytes each.
  final Uint8List bytes;

  /// What a signature names its key by: the same for this key whatever its role.
  final String keyId;

  /// True when this key signs for an app in [mode] (`live` or `test`). Live and Test never cross.
  bool fits(String mode) => (role == KeyRole.test) == (mode == 'test');

  /// True only when [signature] (64 bytes) is this key's signature of [input]: Ed25519 over the input, or ECDSA
  /// P-256 over its SHA-256 as R then S (either form of S). Slow enough to be kept off the screen's isolate. Never
  /// throws.
  bool verify(Uint8List input, Uint8List signature) {
    try {
      return algorithm == SigningKeys.ed25519
          ? ed25519Verify(bytes, input, signature)
          : p256Verify(bytes, input, signature);
    } catch (_) {
      return false;
    }
  }
}

/// The organisation's public keys as text, and the pieces a signature check needs.
///
/// `cgpk_<role>_<body>`, where the body is the lowercase base32 (no padding) of: one algorithm byte, the key, and
/// the first 4 bytes of SHA-256 over the prefix, the algorithm byte and the key. The checksum covers the prefix,
/// so a key can't be relabelled from test to live by hand.
abstract final class SigningKeys {
  static const int ed25519 = 1;
  static const int p256 = 2;

  /// An app trusts at most this many keys.
  static const int maxKeys = 8;

  static final RegExp _text = RegExp(r'^cg(sk|pk)_(live|backup|test)_([a-z2-7]+)$');

  /// The keys in [texts] that are public keys in the right form, at most [maxKeys], each once (the same key given
  /// twice, also under two roles, is trusted once, as it was given first). White space around a key is cut off.
  /// One that isn't a key is left out; [refused] hears why: a code, never the key itself.
  static List<TrustedKey> read(Iterable<Object?> texts, {void Function(String problem)? refused}) {
    final out = <TrustedKey>[];
    for (final text in texts) {
      final key = text is String ? _parse(text.trim()) : 'not_a_key';
      if (key is! TrustedKey) {
        refused?.call(key as String);
      } else if (out.length < maxKeys && !out.any((other) => other.keyId == key.keyId)) {
        out.add(key);
      }
    }
    return out;
  }

  /// The public key [text] holds, or null.
  static TrustedKey? parse(String text) {
    final key = _parse(text);
    return key is TrustedKey ? key : null;
  }

  /// Why [text] isn't a public key (the shared error codes), or null when it is one.
  static String? problem(String text) {
    final key = _parse(text);
    return key is String ? key : null;
  }

  /// The key, or the code of what is wrong with the text.
  static Object _parse(String text) {
    final match = _text.firstMatch(text);
    if (match == null) return 'not_a_key';
    // A secret key has no place in an app: it is refused before anything of it is read
    if (match[1] == 'sk') return 'public_key_expected';
    final body = Bytes.fromBase32(match[3]!);
    if (body == null || body.length < 5) return 'invalid_encoding';
    final key = Uint8List.sublistView(body, 1, body.length - 4);
    final sum = (Sha256()
          ..add('cgpk_${match[2]}_'.codeUnits)
          ..add([body[0]])
          ..add(key))
        .close();
    for (var i = 0; i < 4; i++) {
      if (sum[i] != body[body.length - 4 + i]) return 'invalid_checksum';
    }
    final algorithm = body[0];
    if (algorithm != ed25519 && algorithm != p256) return 'unknown_algorithm';
    if (key.length != algorithm * 32) return 'invalid_length';
    if (algorithm == p256 && !p256OnCurve(key)) return 'invalid_key';
    return TrustedKey._(KeyRole.values.byName(match[2]!), algorithm, Uint8List.fromList(key), keyId(algorithm, key));
  }

  /// The key ID: the first 10 bytes of SHA-256 over the algorithm byte and the public key, in base32.
  static String keyId(int algorithm, List<int> publicBytes) {
    final digest = (Sha256()
          ..add([algorithm])
          ..add(publicBytes))
        .close();
    return Bytes.base32(Uint8List.sublistView(digest, 0, 10));
  }

  /// What a key signs for a document: `clikgate-signature-v1`, the [purpose], the key ID and the SHA-256 of the
  /// document ([digestHex], 64 lowercase hexadecimal characters), each followed by a line feed. A signature made
  /// for one purpose never verifies for another, and the key ID is inside what is signed.
  static Uint8List signingInput(String purpose, String keyId, String digestHex) =>
      Uint8List.fromList('clikgate-signature-v1\n$purpose\n$keyId\n$digestHex\n'.codeUnits);
}
