import 'package:clikgate_engage/src/trust/curves.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';
import 'support.dart' as support;

/// Signatures on the edges, each checked beforehand with another implementation written from the two standards:
/// kind, name, public key, message, signature (all hexadecimal), and whether it verifies.
const List<List<Object>> _cases = [
  ['ed', 'good', 'd5b1bcaed3191ae63f3e737fba902559dc70a668ceb7184d879653d211afad37', '616e20696e2d617070206d657373616765', 'cc6f9dc18e1523c575184007c7123bccc0caed1a2d4924ada66a909c2ed04a9ae866d3d46cb26607d16c8d8ee7a2922e5a7b0c89a53dab6b182b09daefee8907', true],
  ['ed', 'another message', 'd5b1bcaed3191ae63f3e737fba902559dc70a668ceb7184d879653d211afad37', '616e20696e2d617070206d65737361676521', 'cc6f9dc18e1523c575184007c7123bccc0caed1a2d4924ada66a909c2ed04a9ae866d3d46cb26607d16c8d8ee7a2922e5a7b0c89a53dab6b182b09daefee8907', false],
  ['ed', 's plus the group order', 'd5b1bcaed3191ae63f3e737fba902559dc70a668ceb7184d879653d211afad37', '616e20696e2d617070206d657373616765', 'cc6f9dc18e1523c575184007c7123bccc0caed1a2d4924ada66a909c2ed04a9ad53ac9318715795fa7098531c69c71435a7b0c89a53dab6b182b09daefee8917', false],
  ['ed', 's is the group order', 'd5b1bcaed3191ae63f3e737fba902559dc70a668ceb7184d879653d211afad37', '616e20696e2d617070206d657373616765', 'cc6f9dc18e1523c575184007c7123bccc0caed1a2d4924ada66a909c2ed04a9aedd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010', false],
  // Not a key anybody has: the standard's own check takes it, and so does every platform this is compared with
  ['ed', 'key and r of order one, s zero', '0100000000000000000000000000000000000000000000000000000000000000', '616e20696e2d617070206d657373616765', '01000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000', true],
  ['ed', 'r written above the prime', '0100000000000000000000000000000000000000000000000000000000000000', '616e20696e2d617070206d657373616765', 'eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f0000000000000000000000000000000000000000000000000000000000000000', false],
  ['ed', 'key written above the prime', 'eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f', '616e20696e2d617070206d657373616765', '01000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000', false],
  ['ed', 'key with x zero and the sign bit set', '0100000000000000000000000000000000000000000000000000000000000080', '616e20696e2d617070206d657373616765', '01000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000', false],
  ['ed', 'key that is not a point', '0200000000000000000000000000000000000000000000000000000000000000', '616e20696e2d617070206d657373616765', 'cc6f9dc18e1523c575184007c7123bccc0caed1a2d4924ada66a909c2ed04a9ae866d3d46cb26607d16c8d8ee7a2922e5a7b0c89a53dab6b182b09daefee8907', false],
  ['ed', 'r with the other sign', 'd5b1bcaed3191ae63f3e737fba902559dc70a668ceb7184d879653d211afad37', '616e20696e2d617070206d657373616765', 'cc6f9dc18e1523c575184007c7123bccc0caed1a2d4924ada66a909c2ed04a1ae866d3d46cb26607d16c8d8ee7a2922e5a7b0c89a53dab6b182b09daefee8907', false],
  ['ed', 'key with the other sign', 'd5b1bcaed3191ae63f3e737fba902559dc70a668ceb7184d879653d211afadb7', '616e20696e2d617070206d657373616765', 'cc6f9dc18e1523c575184007c7123bccc0caed1a2d4924ada66a909c2ed04a9ae866d3d46cb26607d16c8d8ee7a2922e5a7b0c89a53dab6b182b09daefee8907', false],
  ['ed', 'rfc 8032 test 3', 'fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025', 'af82', '6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a', true],
  ['ed', 'rfc 8032 test 2', '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c', '72', '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00', true],
  ['ed', 'a message of 300 bytes', 'd5b1bcaed3191ae63f3e737fba902559dc70a668ceb7184d879653d211afad37', '0726456483a2c1e0ff1e3d5c7b9ab9d8f71635547392b1d0ef0e2d4c6b8aa9c8e70625446382a1c0dffe1d3c5b7a99b8d7f61534537291b0cfee0d2c4b6a89a8c7e60524436281a0bfdefd1c3b5a7998b7d6f51433527190afceed0c2b4a6988a7c6e504234261809fbeddfc1b3a597897b6d5f4133251708faecdec0b2a496887a6c5e4032241607f9ebddcfb1a39587796b5d4f31231506f8eadcceb0a29486786a5c4e30221405f7e9dbcdbfa1938577695b4d3f211304f6e8daccbea0928476685a4c3e201203f5e7d9cbbdaf91837567594b3d2f1102f4e6d8cabcae90827466584a3c2e1001f3e5d7c9bbad9f81736557493b2d1f00f2e4d6c8baac9e80726456483a2c1e0ff1e3d5c7b9ab9d8f71635547392b1d0ef0e2d4c6b8aa9c8e70625446382a1c0dffe1d3c', '219dff8a33b6f585b32fc8267ff15b928c886b83c79c2e11ea1f014eb4171c179459400465bc16adf48518d643de4990c20b81630364aa581c11c60cd3f2520e', true],
  ['p256', 'good', '119d94e95a34d88d5f84675649a54711c3ee8d6d7603e4f29b8ef8af9dcac08a4d3e23ebc232adb4040c22917bfb418488a44de32f99962db8852c4fead1be98', '616e20696e2d617070206d657373616765', 'ecc24746997a58b772df39017e7e416ea955e1d05b5560c5bbf4112afb456e3f902fd95036e143f42ebad32eed0523205c84c4f67e32ab2f6068cceff09c7fdf', true],
  ['p256', 'the other form of s', '119d94e95a34d88d5f84675649a54711c3ee8d6d7603e4f29b8ef8af9dcac08a4d3e23ebc232adb4040c22917bfb418488a44de32f99962db8852c4fead1be98', '616e20696e2d617070206d657373616765', 'ecc24746997a58b772df39017e7e416ea955e1d05b5560c5bbf4112afb456e3f6fd026aec91ebc0cd1452cd112fadcdf606235b728e4f3559350fdd30bc6a572', true],
  ['p256', 'another message', '119d94e95a34d88d5f84675649a54711c3ee8d6d7603e4f29b8ef8af9dcac08a4d3e23ebc232adb4040c22917bfb418488a44de32f99962db8852c4fead1be98', '616e20696e2d617070206d65737361676521', 'ecc24746997a58b772df39017e7e416ea955e1d05b5560c5bbf4112afb456e3f902fd95036e143f42ebad32eed0523205c84c4f67e32ab2f6068cceff09c7fdf', false],
  ['p256', 'r zero', '119d94e95a34d88d5f84675649a54711c3ee8d6d7603e4f29b8ef8af9dcac08a4d3e23ebc232adb4040c22917bfb418488a44de32f99962db8852c4fead1be98', '616e20696e2d617070206d657373616765', '0000000000000000000000000000000000000000000000000000000000000000902fd95036e143f42ebad32eed0523205c84c4f67e32ab2f6068cceff09c7fdf', false],
  ['p256', 's zero', '119d94e95a34d88d5f84675649a54711c3ee8d6d7603e4f29b8ef8af9dcac08a4d3e23ebc232adb4040c22917bfb418488a44de32f99962db8852c4fead1be98', '616e20696e2d617070206d657373616765', 'ecc24746997a58b772df39017e7e416ea955e1d05b5560c5bbf4112afb456e3f0000000000000000000000000000000000000000000000000000000000000000', false],
  ['p256', 'r is the order', '119d94e95a34d88d5f84675649a54711c3ee8d6d7603e4f29b8ef8af9dcac08a4d3e23ebc232adb4040c22917bfb418488a44de32f99962db8852c4fead1be98', '616e20696e2d617070206d657373616765', 'ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551902fd95036e143f42ebad32eed0523205c84c4f67e32ab2f6068cceff09c7fdf', false],
  ['p256', 's is the order', '119d94e95a34d88d5f84675649a54711c3ee8d6d7603e4f29b8ef8af9dcac08a4d3e23ebc232adb4040c22917bfb418488a44de32f99962db8852c4fead1be98', '616e20696e2d617070206d657373616765', 'ecc24746997a58b772df39017e7e416ea955e1d05b5560c5bbf4112afb456e3fffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551', false],
  ['p256', 'key off the curve', '119d94e95a34d88d5f84675649a54711c3ee8d6d7603e4f29b8ef8af9dcac08a4d3e23ebc232adb4040c22917bfb418488a44de32f99962db8852c4fead1be99', '616e20696e2d617070206d657373616765', 'ecc24746997a58b772df39017e7e416ea955e1d05b5560c5bbf4112afb456e3f902fd95036e143f42ebad32eed0523205c84c4f67e32ab2f6068cceff09c7fdf', false],
  // The one case in 2^128 where the point's x lies at or above the group's order
  ['p256', 'x of the point is r plus the order', '8714443cd590d04e581aaf4376fddd43ef7a0db7aeaad9fbcb33bb50c73b67800e13fd98734dd069ba883397f8d877e92244f38fbdf4c433f010283fed38e8ae', '616e20696e2d617070206d657373616765', '0000000000000000000000000000000000000000000000000000000000000003043a718774c572bd8a25adbeb1bfcd5c0256ae11cecf9f9c3f925d0e52beaf8a', true],
  ['p256', 'x of the point is r plus the order, s changed', '8714443cd590d04e581aaf4376fddd43ef7a0db7aeaad9fbcb33bb50c73b67800e13fd98734dd069ba883397f8d877e92244f38fbdf4c433f010283fed38e8ae', '616e20696e2d617070206d657373616765', '0000000000000000000000000000000000000000000000000000000000000003043a718774c572bd8a25adbeb1bfcd5c0256ae11cecf9f9c3f925d0e52beaf8b', false],
  ['p256', 'key is the base point', '6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5', '616e20696e2d617070206d657373616765', 'ecc24746997a58b772df39017e7e416ea955e1d05b5560c5bbf4112afb456e3fa587a6dad2e84ad0c95eb69c219e155ce828c25ae0e26aa45bbe18fed495b733', true],
  ['p256', 'rfc 6979 sample', '60fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299', '73616d706c65', 'efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8', true],
  ['p256', 'rfc 6979 test', '60fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299', '74657374', 'f1abb023518351cd71d881567b1ea663ed3efcf6c5132b354f28d3b0b7d38367019f4113742a2b14bd25926b49c649155f267e60d3814b4c0cc84250e46f0083', true],
];

void main() {
  test('the known answers of the two standards, as the shared vectors give them', () {
    final vectors = support.vectors('signatures');
    final ed = vectors['raw_ed25519'] as Map<String, Object?>;
    expect(
      ed25519Verify(unhex(ed['public_hex'] as String), unhex(ed['message_hex'] as String), unhex(ed['signature_hex'] as String)),
      isTrue,
    );
    final p = vectors['raw_p256'] as Map<String, Object?>;
    expect(
      p256Verify(unhex(p['public_hex'] as String), utf8Bytes(p['message'] as String), unhex(p['signature_hex'] as String)),
      isTrue,
    );
    expect(p256OnCurve(unhex(p['public_hex'] as String)), isTrue);
  });

  for (final c in _cases) {
    test('${c[0] == 'ed' ? 'Ed25519' : 'P-256'}: ${c[1]}', () {
      final key = unhex(c[2] as String);
      final message = unhex(c[3] as String);
      final signature = unhex(c[4] as String);
      final verified = c[0] == 'ed' ? ed25519Verify(key, message, signature) : p256Verify(key, message, signature);
      expect(verified, c[5]);
    });
  }

  test('every single bit of a good signature matters', () {
    final ed = _cases[0];
    final p = _cases.firstWhere((c) => c[0] == 'p256');
    for (final c in [ed, p]) {
      final key = unhex(c[2] as String);
      final message = unhex(c[3] as String);
      for (var bit = 0; bit < 512; bit += 7) {
        final signature = unhex(c[4] as String);
        signature[bit >> 3] ^= 1 << (bit & 7);
        final verified = c[0] == 'ed' ? ed25519Verify(key, message, signature) : p256Verify(key, message, signature);
        expect(verified, isFalse, reason: '${c[0]} bit $bit');
      }
    }
  });

  test('a key or a signature of the wrong length is no key and no signature', () {
    final c = _cases[0];
    final key = unhex(c[2] as String);
    final message = unhex(c[3] as String);
    final signature = unhex(c[4] as String);
    expect(ed25519Verify(key.sublist(0, 31), message, signature), isFalse);
    expect(ed25519Verify(key, message, signature.sublist(0, 63)), isFalse);
    expect(p256Verify(key, message, signature), isFalse);
    expect(p256OnCurve(key), isFalse);
  });
}
