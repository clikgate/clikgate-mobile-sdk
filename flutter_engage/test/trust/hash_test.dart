import 'dart:typed_data';

import 'package:clikgate_engage/src/trust/bytes.dart';
import 'package:clikgate_engage/src/trust/hash.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Uint8List _data(int n) => Uint8List.fromList(List<int>.generate(n, (i) => (i * 7 + 3) & 0xff));

// Made with another implementation of the two hashes, for lengths on every side of a block's edges
const Map<int, String> _sha256 = {
  0: 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
  1: '084fed08b978af4d7d196a7446a86b58009e636b611db16211b65a9aadff29c5',
  3: '6ab0dba1f4f1dfbb37b4f9eeb092c09fca4900ad32bdcd147d8dde35d6c87c35',
  55: 'e7313d333c272e639f790978283f9eb392e843d0f29b7016828bb1daa4aac70b',
  56: '4324d65f3c103567f5589c710bc08f8523f929a9272e3af36fc968e52abc6c27',
  57: '35df609437dcfea3279283ab79fd554e2bf78f8f7ae2de532d8ee300b09e8f73',
  63: '81c80242132f230c3bd41b3e63bbcff16107339549214a99614ff26664625055',
  64: '39e3d7b6b5d075d37d053ad89b24b41bef4f3c29760c84447cab3f3be1882241',
  65: 'aacca6ff74fdbb296d165a45cecfa04e5127bc008770fbbdd48006f2d2fae95e',
  111: '67d9492e628fd376e0b2efec8ca2b99b123e202cf620deb270728df979b2f73e',
  112: '96b928cff8528dbb99602c709a65b846cb6467acb8b722f0d758e4dc27bfc508',
  113: 'cded73eed7df41eecd1ead825a38ca8763a9e910d5181c8ad8f201cc8ff2cbe4',
  119: '9ce7368e4daf32341631b492e80359dc9f594b48453cd0dd5bf0b19279cc177e',
  120: '7836b787757e95e58b3ca5aec90b1b004e8deba1e50e9675af9cabf1a13a04b5',
  127: 'a8d23e75d936f303d248888d9b165ee543f4cbafcad3c9dd2a79bd84faa11d07',
  128: 'd2742f1f4ac6bb7ca2b239ee18402ba8b3f9f8e652d2a72973c2b9ba11c08cf6',
  129: '307f8fc2c1622b92762e818d39a185d4d667ad49a4b07ceae1f4afa008a93ec4',
  200: '2c7e18c942ef065b526a2d4e5546283749cd3ddfb51d8fc71f42717363685f46',
  1000: '1e9bc38cbf860b9ec31918b065f9b52476c549a782e0e7990bed8ce3868d2371',
};

const Map<int, String> _sha512 = {
  0: 'cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e',
  1: 'e45bf5817ddf94aa2f7a407071f0eedc6beb98f768b4cd33d1176d44d1563a45a5d7212290eb7670c6786b13591aedac86478993895e8b24e612014abaa6ba04',
  3: '8853167ab14c043919981a6409307ef68b5b726f4b80dcab259daa24b7cabcb8b4bbfd3e2e36ed98465059661f672e6529cdcc673e7eabfa78dd3186745b112a',
  55: '14fd424b1fcadee624da946ab03f7e1def7c0d6e00f689594319881a26ff30b875ba4c622ac13100c8cc784c9c2eb23159aecbb4a02e3999062f551193e2b256',
  56: '480fa85be41ef55a41208ca28ffc8743c91cf7d24758defe6f95bfb16de614fc86b701034896b047dd571de4318853d80e0809df162f1752cb26da6ddb94a0dd',
  57: '0582c85feba6881e7c3c371a82a645547a1a9bdb3fd0709d6a42e271697333b23d1692ff0076071fef520f46d04ca74c2b088b58a60ade3ba0c18380d230789c',
  63: 'ecd42a703a4e93e163d60d55e3785b1a763838b0351bc2e6f7c94b4bfb24f9aa15da5d744ebcebe11f0fc4315d45ba3a047b6e60e07448357f2795bf34b73502',
  64: '8f3cc30b3fb5bf963688a46488249248ac2c67f0f85a145233c6c1e3c16dcd1df634c07d1d31da02576f65b9cf64e1c3fdb318b689b8a14e2e9552bcf30fb133',
  65: '22050d1b2c5bd016c4b04c3e84f513ffbbbc057f83dc9ab196fee6684e5ee19d98b84c6538b3c5e1fc67dbc484e9d0a198254e41d0fa0cf5106991e106632419',
  111: '68cffa6d0d76f309c9ce0d35280939f8e25990c43b7b086ccdf709be35b07d4ddba599541ff2b1c19d34ea49aeafb9659adb7ac3c0b078bb30a22d57fc6687ef',
  112: 'd0865c524d1dddf7c23b799c413f5adcd7caefd3f66a9b49750ec81066012c25a8bcf94ddea6dc525691673097ca40e0101e897fc97218cfdb0704084e2bef4b',
  113: '606314353bd419f9f7720e8297f2af8a9ed5f0bb0bed29b716bf18e34577623ae7effa46f496bd4282134e7e895284a4760a910d2ad8ec11e9dd75863058cd9c',
  119: '236bdd7f38a611b5014b239245c381ae5d20a96f1e5b3178227c00056b7fa8c44ef54880085d82b7e20cd65f2bfda1326696c3f94a6a5bad0cb5ce289aa46167',
  120: '4bd16fefaa35cc2df9fbb8ff379ec04a4070ffd5d4992574af239fa175534df87cbedceeb96be08e15090a78b83a328a2900c5411683ab47bab914591048548f',
  127: 'e0b6a20f1c0c88970a9340152cd5a1c1ecf3d3b8de55102741879438079473540133b812706e5dbec322c8c9523b6fc8c6d16ee626e87ad5fe3d2916afedc369',
  128: '99b16f17aa0b969a5b8f08f367719d516e330ccd2660b6f0688ec031dbc783de50a1cd185a2568dba75070a2403d17d4741d163578515dfd2ff756ddfe4d47b1',
  129: 'a1556e29185778aa5991e34b8884c840d589f0fbb4b8ed590e51e9ac4eb03a008125000db2671f8fe7f485b59a77b518670078ecb41a54b4cd02a7f1d2ca4c6d',
  200: 'cca3c0276046ef9f2897bdfc3ec330f77f4959914b1462bd581b232ddb3e9aa98acf5f5a2b21c7f49d2e43721daa61a2b5cee6af6052dfeb766e66ddb0d1719c',
  1000: '00e36fccf193e59697a92b5ab24666ce6326d7fa16bf10832d0991ddc591112e9dfa6a636950ed9c4d67344a760654c2ff7785e1d60094d651038735b5dccabd',
};

void main() {
  test('SHA-256: the published known answers', () {
    expect(Bytes.hex(Sha256.of(utf8Bytes('abc'))), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    expect(
      Bytes.hex(Sha256.of(utf8Bytes('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'))),
      '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
    );
    final million = Sha256();
    final chunk = Uint8List(1000)..fillRange(0, 1000, 0x61);
    for (var i = 0; i < 1000; i++) {
      million.add(chunk);
    }
    expect(Bytes.hex(million.close()), 'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0');
  });

  test('SHA-256: every length around a block edge, all at once and in pieces of every size', () {
    _sha256.forEach((length, expected) {
      final data = _data(length);
      expect(Bytes.hex(Sha256.of(data)), expected, reason: '$length bytes');
      for (final piece in [1, 7, 63, 64, 65]) {
        final hash = Sha256();
        for (var at = 0; at < length; at += piece) {
          hash.add(Uint8List.sublistView(data, at, at + piece > length ? length : at + piece));
        }
        expect(Bytes.hex(hash.close()), expected, reason: '$length bytes in pieces of $piece');
      }
    });
  });

  test('SHA-512: the published known answers and every length around a block edge', () {
    expect(
      Bytes.hex(sha512(utf8Bytes('abc'))),
      'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f',
    );
    expect(
      Bytes.hex(sha512(utf8Bytes(
          'abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu'))),
      '8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909',
    );
    _sha512.forEach((length, expected) {
      expect(Bytes.hex(sha512(_data(length))), expected, reason: '$length bytes');
    });
  });

  test('base32 has one spelling: lowercase, no padding, no spare bits', () {
    for (var n = 0; n < 40; n++) {
      final data = _data(n);
      final text = Bytes.base32(data);
      expect(RegExp(r'^[a-z2-7]*$').hasMatch(text), isTrue);
      expect(Bytes.fromBase32(text), data);
    }
    // RFC 4648's own examples, in lowercase and without the padding
    expect(Bytes.base32(utf8Bytes('foobar')), 'mzxw6ytboi');
    expect(Bytes.base32(utf8Bytes('fooba')), 'mzxw6ytb');
    expect(Bytes.fromBase32('mzxw6ytb'), utf8Bytes('fooba'));
    expect(Bytes.fromBase32('MZXW6YTB'), isNull, reason: 'capital letters');
    expect(Bytes.fromBase32('mzxw6yt='), isNull, reason: 'padding');
    expect(Bytes.fromBase32('mzxw6yt1'), isNull, reason: 'a character outside the alphabet');
    expect(Bytes.fromBase32('mzx'), isNull, reason: 'a length no encoder writes');
    expect(Bytes.fromBase32('mzxw6'), isNotNull);
    expect(Bytes.fromBase32('my'), utf8Bytes('f'));
    expect(Bytes.fromBase32('mz'), isNull, reason: 'spare bits set');
  });

  test('a signature is 86 characters of base64url with its spare bits zero', () {
    final bytes = _data(64);
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
    final text = StringBuffer();
    for (var i = 0; i < 63; i += 3) {
      final n = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
      text
        ..write(alphabet[(n >> 18) & 63])
        ..write(alphabet[(n >> 12) & 63])
        ..write(alphabet[(n >> 6) & 63])
        ..write(alphabet[n & 63]);
    }
    text
      ..write(alphabet[bytes[63] >> 2])
      ..write(alphabet[(bytes[63] & 3) << 4]);
    final good = text.toString();
    expect(good.length, 86);
    expect(Bytes.signature(good), bytes);
    expect(Bytes.signature('$good=='), isNull, reason: 'padding');
    expect(Bytes.signature(good.substring(0, 85)), isNull, reason: 'cut short');
    expect(Bytes.signature(good.replaceRange(85, 86, 'B')), isNull, reason: 'spare bits set');
    expect(Bytes.signature(good.replaceRange(3, 4, '+')), isNull, reason: 'plain base64');
    expect(Bytes.signature(good.replaceRange(3, 4, '/')), isNull, reason: 'plain base64');
    expect(Bytes.signature(''), isNull);
  });
}
