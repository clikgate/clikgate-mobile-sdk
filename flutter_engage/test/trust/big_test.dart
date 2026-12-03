import 'dart:typed_data';

import 'package:clikgate_engage/src/trust/big.dart';
import 'package:clikgate_engage/src/trust/bytes.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

/// Arithmetic modulo the four numbers the two signature checks use, against answers made with another
/// implementation of whole numbers.
const Map<String, Map<String, String>> _cases = {
  '7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffed': {
    'a': '3d4ecb4846fc8893d73c43fad1272a253bb427c1a1da059d2ad1245c92010b38',
    'b': '7d576dcf2fbf496887011b4ee8a8fc75885d6f33e40c2fc4e158fb57a6e04b64',
    'e': '57f078cdf758bfe8522cbe7b80de6b34f189aa6f9dfb65dce7bb3348a6d7967b',
    'sum': '3aa6391776bbd1fc5e3d5f49b9d0269ac41196f585e635620c2a1fb438e156af',
    'difference': '3ff75d79173d3f2b503b28abe87e2dafb356b88dbdcdd5d849782904eb20bfc1',
    'product': '3a40a6688f732717fc0ac54034de21877719b02318a78351ab6939758e34d3ee',
    'power': '361062def705b2b3709d4409a3d5f921391ae64dea91818b0b6f83f9eec0f883',
    'wide':
        '0e574c27dd546c921e04932b3ee0e132ae6d1fc1c3c75de08e3c52ed51c83cc9ed90653147cdad4fd8b9fb81d0b384fe6d17a135ad5ea460bc60f7badc1e980d',
    'reduced': '0e85b31c2255cb004d67d3ed2614f284514a57f8bcf693b5d95546f4ffd79e55',
  },
  '1000000000000000000000000000000014def9dea2f79cd65812631a5cf5d3ed': {
    'a': '021e8a41e58b98e9fd921afe369ef033fec612f348d11107e33d4470fae2bfdd',
    'b': '0baaa063086d17e3e11267021c2e85feaffa2c632f78be64639847cb64eae892',
    'e': '0206beb61fb41a07da20bde68f455969aed4d9ecbf539e01a09de6dbdf6ce675',
    'sum': '0dc92aa4edf8b0cddea4820052cd7632aec03f567849cf6c46d58c3c5fcda86f',
    'difference': '0673e9dedd1e81061c7fb3fc1a706a3563aae06ebc4fef79d7b75fbff2edab38',
    'product': '06d97e55a54c2c26873db6f08e643068a8f8a9b6fbf1bc8cf0e3668454771c34',
    'power': '07aaaa19627a9d99f4c3a07376945af0be3ae1bdf102930f372ad2f2e16e0b8f',
    'wide':
        '6377e8c9a75ac65cad41e3dc315ddb1cddf8f81033f0e92c592189b24680e53568f524d90ebeaedf00c727ef51099ab4cee39a6a1ea1902917e03afc26218ffd',
    'reduced': '09d4e580312877b607925d7cd93a88e4f210029cb01dccf316502c1af6e48963',
  },
  'ffffffff00000001000000000000000000000000ffffffffffffffffffffffff': {
    'a': 'c9005322744b553489fcd1b696f1f4ae5ba9e5bfca2a011b793600a699004c4a',
    'b': '6111376f613890c87b2e0769027b723e11fa60547c717bfe4ed984c1dc66d1ab',
    'e': '03cbb2903e690163df6b19c5aae8d0b51c69f5785c8e1390c7cf3dc0c204612e',
    'sum': '2a118a92d583e5fc052ad91f996d66ec6da44613469b7d19c80f856875671df6',
    'difference': '67ef1bb31312c46c0ececa4d9476827049af856b4db8851d2a5c7be4bc997a9f',
    'product': 'aaf04528086997dfa3c0483d9eaa57433ba944bde92b9a888fbc43389c9abb48',
    'power': 'bc3b99688c7b5ba32fef7a3251d2157a680ee2650c3b2fe9aaacf1deaeb04731',
    'wide':
        '9cbd3facbab7bffc7eb45d39e8ebe14929c837ecdcfd8c88b3bce236d7fe3224e38f00e1df64b44250b98a3db9185714718f9969a27b61b08ad0051aefda585d',
    'reduced': '235eef173bffbc6e59893fe1b2562556ed33d504d317c9425c7535ae2f75364e',
  },
  'ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551': {
    'a': '481f0833bac0ef69ee24f5bd9a0b75d7e2b4c809166436a5b0da67290893bc27',
    'b': '78f7733042b5c7bd680907f181c72c87f262890d6c0c47c8479c3a5d7672c9ba',
    'e': 'c250b20a05419d0763482f047b5e2fd2c1ef006cf63567669f45adc8e061c5a0',
    'sum': 'c1167b63fd76b727562dfdaf1bd2a25fd517511682707e6df876a1867f0685e1',
    'difference': 'cf279502780b27ad861bedcc1844494fad3939a9516f8d625cf7f78e8e8417be',
    'product': '1a2e0beaca9b4996a4d6ae14bf1f0e39aebedf7bb68a7523672df2f463cfe067',
    'power': 'd4743c59cc08a955bd52671540de2a58c36eaed21ff79e3f10203662bb334ed1',
    'wide':
        '92db8fb202d25eeec5a3d2dbae0ad02fed289cee1083bb4a124dfa069be486bbf339b6a632f5a77030485254dcb8bf6932d957251e0e975492af8dbe1403ffa9',
    'reduced': '0bfe86ddbed2f215a989133adfe362e5ed06338dcdc937c27982559a58521d72',
  },
};

String _plain(Mod mod, Uint32List x) => Bytes.hex(bytesOf(mod.leave(x)));

void main() {
  test('numbers go to limbs and back, either byte order', () {
    final bytes = unhex('0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20');
    expect(bytesOf(limbsOf(bytes)), bytes);
    expect(bytesOf(limbsOf(bytes, little: true), little: true), bytes);
    expect(bytesOf(limbsOf(bytes, little: true)), Uint8List.fromList(bytes.reversed.toList()));
    expect(bytesOf(limbsOfHex('ff')), unhex('00' * 31 + 'ff'));
    expect(zeroLimbs(limbsOf(Uint8List(32))), isTrue);
    expect(compareLimbs(limbsOfHex('0100'), limbsOfHex('ff')), greaterThan(0));
    expect(compareLimbs(limbsOfHex('ff'), limbsOfHex('ff')), 0);
    final all = limbsOf(unhex('ff' * 32));
    for (var i = 0; i < 256; i++) {
      expect(bitOf(all, i), 1);
    }
    expect(bitOf(all, 256), 0);
    expect(bitOf(limbsOfHex('8000000000000000'), 63), 1);
    expect(bitOf(limbsOfHex('8000000000000000'), 62), 0);
  });

  _cases.forEach((modulus, values) {
    test('adding, subtracting, multiplying, powers and reducing modulo ${modulus.substring(0, 12)}…', () {
      final mod = Mod(modulus);
      final a = mod.enter(limbsOfHex(values['a']!));
      final b = mod.enter(limbsOfHex(values['b']!));
      expect(_plain(mod, a), values['a']);
      expect(_plain(mod, mod.one), '${'00' * 31}01');
      expect(_plain(mod, mod.add(a, b)), values['sum']);
      expect(_plain(mod, mod.sub(a, b)), values['difference']);
      expect(_plain(mod, mod.sub(b, a)), isNot(values['difference']));
      expect(_plain(mod, mod.add(mod.sub(b, a), mod.sub(a, b))), '00' * 32);
      expect(_plain(mod, mod.mul(a, b)), values['product']);
      expect(_plain(mod, mod.mul(b, a)), values['product']);
      expect(_plain(mod, mod.pow(a, limbsOfHex(values['e']!))), values['power']);
      expect(_plain(mod, mod.mul(a, mod.one)), values['a']);
      // 64 bytes, least significant first
      final wide = Uint8List.fromList(unhex(values['wide']!).reversed.toList());
      expect(Bytes.hex(bytesOf(mod.reduce(wide))), values['reduced']);
      // A number that isn't reduced yet is reduced on the way in
      final above = Uint32List.fromList(mod.m);
      shiftLimbs(above, limbsOfHex('05'), 1);
      expect(_plain(mod, mod.enter(above)), '${'00' * 31}05');
      // The largest and the smallest
      final most = Uint32List.fromList(mod.m);
      shiftLimbs(most, limbsOfHex('01'), -1);
      final top = mod.enter(most);
      expect(_plain(mod, mod.mul(top, top)), '${'00' * 31}01', reason: '(m - 1) squared is 1');
      expect(_plain(mod, mod.add(top, mod.one)), '00' * 32);
      expect(zeroLimbs(mod.mul(top, Uint32List(limbCount))), isTrue);
    });
  });
}
