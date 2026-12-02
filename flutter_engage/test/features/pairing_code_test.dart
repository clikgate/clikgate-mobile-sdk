import 'package:clikgate_engage/src/features/pairing.dart';
import 'package:flutter_test/flutter_test.dart';

/// What `ClikgateMessages.pair` takes as a pairing code: the code as the dashboard shows it, and the texts a
/// scanned QR code may hold. The text is only read: nothing is opened or looked up.
void main() {
  test('the bare code, in any case, comes out in capitals', () {
    expect(Pairing.codeFrom('K7P2QX'), 'K7P2QX');
    expect(Pairing.codeFrom(' k7p2qx \n'), 'K7P2QX');
    expect(Pairing.codeFrom('ABCDEF123456'), 'ABCDEF123456');
  });

  test('the code after "clikgate-pair:"', () {
    expect(Pairing.codeFrom('clikgate-pair:K7P2QX'), 'K7P2QX');
    expect(Pairing.codeFrom('CLIKGATE-PAIR:k7p2qx'), 'K7P2QX');
  });

  test('the last part of the dashboard\'s pairing link, which is what its QR code holds', () {
    expect(Pairing.codeFrom('https://go.payease.app/_pair/K7P2QX'), 'K7P2QX');
    expect(Pairing.codeFrom('https://ciz.to/_pair/k7p2qx/'), 'K7P2QX');
    expect(Pairing.codeFrom('https://go.payease.app/_pair/K7P2QX?utm_source=qr'), 'K7P2QX');
    expect(Pairing.codeFrom('  https://go.payease.app/_pair/K7P2QX  '), 'K7P2QX');
  });

  test('anything else is no code', () {
    for (final text in <String?>[
      null,
      '',
      'K7P2Q', // five
      'ABCDEF1234567', // thirteen
      'K7P2-QX',
      'K7P2 QX',
      'K7P2QÉ',
      'clikgate-pair:',
      'clikgate-pair:K7P2QX extra',
      // Not the pairing link's form
      'http://go.payease.app/_pair/K7P2QX',
      'https://go.payease.app/pair/K7P2QX',
      'https://go.payease.app/x/_pair/K7P2QX',
      'https://go.payease.app/_pair/K7P2QX/more',
      'https://go.payease.app/_pair/',
      'https://user@go.payease.app/_pair/K7P2QX',
      'https://go.payease.app:8443/_pair/K7P2QX',
      'https:///_pair/K7P2QX',
      'myapp://_pair/K7P2QX',
      'javascript:alert(1)//_pair/K7P2QX',
      // Longer than any text a code can be in
      'https://go.payease.app/_pair/K7P2QX?${'a' * 3000}',
    ]) {
      expect(Pairing.codeFrom(text), isNull, reason: '$text');
    }
  });

  test('the phone\'s model keeps only what the dashboard may show', () {
    expect(Pairing.modelOf('Pixel 8 Pro'), 'Pixel 8 Pro');
    expect(Pairing.modelOf('SM-A515F/DS (EU)'), 'SM-A515F/DS (EU)');
    expect(Pairing.modelOf('Téléphone\n<b>'), 'T l phone b');
    expect(Pairing.modelOf('   '), isNull);
    expect(Pairing.modelOf(null), isNull);
    expect(Pairing.modelOf('x' * 200), hasLength(Pairing.maxModel));
  });

  test('only the reserved forms are a pairing link and a pairing click', () {
    expect(Pairing.isPairingLink('lnk_PAIR0123456789ABCDEFGHJKMN'), isTrue);
    expect(Pairing.isPairingClick('clk_00000000000123456789ABCDEF'), isTrue);
    for (final id in [
      'lnk_01JE0000000000000000000ABC',
      'lnk_PAIR0123456789ABCDEFGHJKM', // one short
      'lnk_PAIR0123456789ABCDEFGHJKMNP', // one long
      'lnk_PAIR0123456789ABCDEFGHIKMN', // an I, which no ID holds
      'lnk_pair0123456789ABCDEFGHJKMN',
      ' lnk_PAIR0123456789ABCDEFGHJKMN',
    ]) {
      expect(Pairing.isPairingLink(id), isFalse, reason: id);
    }
    for (final id in [
      'clk_01JE0000000000000000000ABC',
      'clk_0000000000012345678ABCDEF', // one short
      'clk_00000000000123456789ABCDEL', // an L
      'clk_00000000010123456789ABCDEF',
    ]) {
      expect(Pairing.isPairingClick(id), isFalse, reason: id);
    }
  });
}
