import 'dart:convert';

import 'package:clikgate_engage/src/trust/bytes.dart';
import 'package:clikgate_engage/src/trust/hash.dart';
import 'package:clikgate_engage/src/trust/keys.dart';
import 'package:flutter_test/flutter_test.dart';

import 'signer.dart';
import 'support.dart';

/// What the reference calls verifying a document: the signature names this very key, is written the one way a
/// signature is written, and holds for the purpose.
bool verifies(TrustedKey key, String purpose, String document, Object? signature) {
  if (signature is! Map<String, Object?> || signature['kid'] != key.keyId) return false;
  final sig = signature['sig'];
  final raw = sig is String ? Bytes.signature(sig) : null;
  if (raw == null) return false;
  final digest = Bytes.hex(Sha256.of(utf8.encode(document)));
  return key.verify(SigningKeys.signingInput(purpose, key.keyId, digest), raw);
}

void main() {
  final keys = vectors('keys');
  final signatures = vectors('signatures');

  test('keys.json: every public key reads, with its role, its bytes and its key ID', () {
    final list = listOf(keys['keys']);
    expect(list.length, greaterThanOrEqualTo(9));
    for (final entry in list) {
      final text = entry['public'] as String;
      expect(SigningKeys.problem(text), isNull, reason: entry['name'] as String);
      final key = SigningKeys.parse(text)!;
      expect(key.role.name, entry['role']);
      expect(key.algorithm, entry['algorithm'] == 'ed25519' ? SigningKeys.ed25519 : SigningKeys.p256);
      expect(Bytes.hex(key.bytes), entry['public_hex']);
      expect(key.keyId, entry['key_id']);
      expect(SigningKeys.keyId(key.algorithm, key.bytes), entry['key_id']);
      // The test signer makes the same key from the same seed, and writes the same text
      final made = TestKey.vector(entry['name'] as String);
      expect(made.text(), text);
      expect(made.keyId, entry['key_id']);
    }
  });

  test('keys.json: a secret key is refused before anything of it is read', () {
    for (final entry in listOf(keys['keys'])) {
      final secret = (entry['secret_parts'] as List<Object?>).join();
      expect(RegExp(keys['secret_scanning_pattern'] as String).hasMatch(secret), isTrue);
      expect(SigningKeys.problem(secret), 'public_key_expected');
      expect(SigningKeys.parse(secret), isNull);
      expect(SigningKeys.read([secret]), isEmpty);
    }
    // And every text the vectors say isn't a good secret key isn't a public key either
    final list = listOf(keys['invalid_secret']);
    expect(list.length, greaterThanOrEqualTo(16));
    for (final entry in list) {
      final text = (entry['text_parts'] as List<Object?>).join();
      final problem = SigningKeys.problem(text);
      if (entry['error'] == 'secret_key_expected') {
        // The one text in that list that is a public key
        expect(problem, isNull, reason: entry['name'] as String);
        continue;
      }
      expect(problem, anyOf('public_key_expected', 'not_a_key'), reason: entry['name'] as String);
      expect(problem == 'not_a_key', entry['error'] == 'not_a_key', reason: entry['name'] as String);
    }
  });

  test('keys.json: every text that is not a public key is refused with its own code', () {
    final list = listOf(keys['invalid_public']);
    expect(list.length, greaterThanOrEqualTo(8));
    for (final entry in list) {
      final text = (entry['text_parts'] as List<Object?>).join();
      expect(SigningKeys.problem(text), entry['error'], reason: entry['name'] as String);
      expect(SigningKeys.parse(text), isNull);
    }
  });

  test('at setup: at most eight keys, each key ID once as it was given first, white space cut off, codes for the rest', () {
    final list = listOf(keys['keys']);
    final texts = [for (final entry in list) entry['public'] as String];
    final refused = <String>[];
    final read = SigningKeys.read(
      ['  ${texts[0]}\n', texts[0], 7, null, 'cgpk_live_', texts[1], 'x', ...texts.sublist(2)],
      refused: refused.add,
    );
    expect(read.length, SigningKeys.maxKeys);
    expect([for (final key in read) key.keyId], [for (final entry in list.take(8)) entry['key_id']]);
    expect(refused, ['not_a_key', 'not_a_key', 'not_a_key', 'not_a_key']);
    // The same key under another role is the key it was given as first
    final live = TestKey.vector('ed25519 live key 1');
    final twice = SigningKeys.read([live.text(KeyRole.test), live.text()]);
    expect(twice.length, 1);
    expect(twice.single.role, KeyRole.test);
    expect(twice.single.fits('test'), isTrue);
    expect(twice.single.fits('live'), isFalse);
    // Live and backup keys sign for live apps, test keys for test apps
    for (final key in read) {
      expect(key.fits('live'), key.role != KeyRole.test);
      expect(key.fits('test'), key.role == KeyRole.test);
    }
  });

  test('signatures.json: the signing input is the header, the purpose, the key ID and the digest, each on a line', () {
    final list = listOf(signatures['signing_inputs']);
    expect(list.length, greaterThanOrEqualTo(5));
    for (final entry in list) {
      final digest = Bytes.hex(Sha256.of(utf8.encode(entry['document'] as String)));
      expect(digest, entry['document_sha256']);
      final input = SigningKeys.signingInput(entry['purpose'] as String, entry['key_id'] as String, digest);
      expect(utf8.decode(input), entry['signing_input']);
    }
  });

  test('signatures.json: every signature made with a vector key is accepted, and the test signer makes the same ones', () {
    final list = listOf(signatures['signed']);
    expect(list.length, greaterThanOrEqualTo(18));
    for (final entry in list) {
      final made = TestKey.vector(entry['key'] as String);
      final key = SigningKeys.parse(made.text())!;
      final document = entry['document'] as String;
      final purpose = entry['purpose'] as String;
      expect(verifies(key, purpose, document, entry['signature']), isTrue, reason: '${entry['key']} $purpose');
      final again = made.sign(document, purpose: purpose);
      if (entry['deterministic'] == true) expect(again, entry['signature']);
      expect(verifies(key, purpose, document, again), isTrue);
      // For another purpose the same signature is nothing
      expect(verifies(key, purpose == 'approval' ? 'revocation' : 'approval', document, entry['signature']), isFalse);
    }
  });

  test('signatures.json: every verify case', () {
    final list = listOf(signatures['verify']);
    expect(list.length, greaterThanOrEqualTo(15));
    for (final entry in list) {
      final key = SigningKeys.parse(entry['public_key'] as String)!;
      expect(
        verifies(key, entry['purpose'] as String, entry['document'] as String, entry['signature']),
        entry['valid'],
        reason: entry['name'] as String,
      );
    }
  });

  test('the checks hold against a signer that shares no code with them, for both kinds of key', () {
    for (var round = 0; round < 12; round++) {
      final seed = Sha256.of(utf8.encode('clikgate engage tests: key $round'));
      for (final made in [TestKey.ed25519(KeyRole.live, seed), TestKey.p256(KeyRole.live, seed)]) {
        final key = SigningKeys.parse(made.text())!;
        expect(key.keyId, made.keyId);
        final document = '{"n":$round}';
        final signature = made.sign(document);
        expect(verifies(key, 'inapp-message', document, signature), isTrue);
        expect(verifies(key, 'inapp-message', '{"n":${round + 1}}', signature), isFalse);
        expect(verifies(key, 'revocation', document, signature), isFalse);
        // Another key of the same kind, named by this signature's key ID
        final other = made.algorithm == SigningKeys.ed25519
            ? TestKey.ed25519(KeyRole.live, Sha256.of(seed))
            : TestKey.p256(KeyRole.live, Sha256.of(seed));
        expect(verifies(key, 'inapp-message', document, other.sign(document, kid: made.keyId)), isFalse);
      }
    }
  });
}
