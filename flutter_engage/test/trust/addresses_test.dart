import 'dart:convert';
import 'dart:math';

import 'package:clikgate_engage/src/trust/addresses.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

/// The parameters and the segments of an address, as the vectors write them.
List<Map<String, String>> parametersOf(Address address) => [
      if (address.query != null)
        for (final pair in address.query!.split('&'))
          {'name': pair.split('=').first, 'value': pair.contains('=') ? pair.substring(pair.indexOf('=') + 1) : ''},
    ];

List<String> segmentsOf(Address address) => address.path == '/' ? [] : address.path.substring(1).split('/');

Map<String, Object?>? webOf(Address? address) => address == null
    ? null
    : {'host': address.host, 'path': address.path, 'parameters': parametersOf(address), 'fragment': address.fragment};

Map<String, Object?>? pathOf(Address? address) =>
    address == null ? null : {'segments': segmentsOf(address), 'parameters': parametersOf(address)};

/// The three readers step by step, as the published format words them. The package says the same rules as
/// patterns; this is a second way of writing them, to hold the first against.
abstract final class Steps {
  static final RegExp _printable = RegExp(r'^[\x21-\x7e]*$');
  static final RegExp _unreserved = RegExp(r'^[A-Za-z0-9._~-]+$');
  static final RegExp _label = RegExp(r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$');
  static final RegExp _lastLabel = RegExp(r'^[a-z]([a-z0-9-]{0,61}[a-z0-9])?$');
  static final RegExp _name = RegExp(r'^[A-Za-z0-9._~-]{1,100}$');
  static final RegExp _placeholder = RegExp(r'^\{[a-z_]{1,40}\}');
  static final RegExp _hex = RegExp(r'^[0-9A-Fa-f]{2}$');
  static const String _alphanumeric = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  static const String _webPath = "$_alphanumeric._~!\$&'()*+,;=:@/-";
  static const String _webValue = "$_alphanumeric._~!\$'()*+,;:@/?-";
  static const String _appValue = '$_alphanumeric._~+-';

  static bool isHost(String host) {
    if (host.isEmpty || host.length > 253) return false;
    final labels = host.split('.');
    if (labels.length < 2) return false;
    for (var i = 0; i < labels.length; i++) {
      if (!(i == labels.length - 1 ? _lastLabel : _label).hasMatch(labels[i])) return false;
    }
    return true;
  }

  /// One piece of an address, a character at a time: the characters of [plain], percent-escapes that stand for
  /// well-formed text without control characters or a character of [notEscaped], and placeholders where allowed.
  static bool component(String text, String plain, bool placeholders, String notEscaped) {
    final bytes = <int>[];
    for (var i = 0; i < text.length;) {
      final char = text[i];
      if (char == '%') {
        final hex = i + 3 <= text.length ? text.substring(i + 1, i + 3) : '';
        if (!_hex.hasMatch(hex)) return false;
        final byte = int.parse(hex, radix: 16);
        if (byte < 0x20 || byte == 0x7f || (byte < 0x80 && notEscaped.contains(String.fromCharCode(byte)))) return false;
        bytes.add(byte);
        i += 3;
      } else if (char == '{' && placeholders) {
        final match = _placeholder.firstMatch(text.substring(i));
        if (match == null) return false;
        bytes.add(0x78);
        i += match[0]!.length;
      } else if (plain.contains(char)) {
        bytes.add(char.codeUnitAt(0));
        i += 1;
      } else {
        return false;
      }
    }
    try {
      utf8.decode(bytes);
      return true;
    } on FormatException {
      return false;
    }
  }

  static List<Map<String, String>>? parameters(String query, String plain, String notEscaped) {
    if (query.isEmpty) return null;
    final out = <Map<String, String>>[];
    for (final pair in query.split('&')) {
      final equals = pair.indexOf('=');
      final name = equals < 0 ? pair : pair.substring(0, equals);
      final value = equals < 0 ? '' : pair.substring(equals + 1);
      if (!_name.hasMatch(name) || out.any((item) => item['name'] == name)) return null;
      if (!component(value, plain, true, notEscaped)) return null;
      out.add({'name': name, 'value': value});
    }
    return out;
  }

  static Map<String, Object?>? web(String text) {
    if (!_printable.hasMatch(text) || text.contains(r'\')) return null;
    if (text.length > 2000 || !text.startsWith('https://')) return null;
    final rest = text.substring(8);
    final hostEnd = rest.indexOf(RegExp('[/?#]'));
    final authority = hostEnd < 0 ? rest : rest.substring(0, hostEnd);
    if (authority.contains('@') || authority.contains(':') || !isHost(authority)) return null;
    var tail = hostEnd < 0 ? '' : rest.substring(hostEnd);
    String? fragment;
    final hash = tail.indexOf('#');
    if (hash >= 0) {
      fragment = tail.substring(hash + 1);
      tail = tail.substring(0, hash);
      if (fragment.isNotEmpty && !_unreserved.hasMatch(fragment)) return null;
    }
    var list = <Map<String, String>>[];
    final question = tail.indexOf('?');
    if (question >= 0) {
      final parsed = parameters(tail.substring(question + 1), _webValue, '');
      if (parsed == null) return null;
      list = parsed;
      tail = tail.substring(0, question);
    }
    if (tail.isNotEmpty) {
      if (!component(tail, _webPath, false, r'/\.')) return null;
      final segments = tail.split('/');
      for (var i = 0; i < segments.length; i++) {
        final empty = segments[i].isEmpty && i != 0 && i != segments.length - 1;
        if (segments[i] == '.' || segments[i] == '..' || empty) return null;
      }
    }
    return {'host': authority, 'path': tail, 'parameters': list, 'fragment': fragment};
  }

  static Map<String, Object?>? _pathAndQuery(String text) {
    final question = text.indexOf('?');
    final path = question < 0 ? text : text.substring(0, question);
    var list = <Map<String, String>>[];
    if (question >= 0) {
      final parsed = parameters(text.substring(question + 1), _appValue, '&=#?/%');
      if (parsed == null) return null;
      list = parsed;
    }
    if (!path.startsWith('/')) return null;
    final segments = path == '/' ? <String>[] : path.substring(1).split('/');
    if (segments.any((segment) => !_unreserved.hasMatch(segment) || segment == '.' || segment == '..')) return null;
    return {'segments': segments, 'parameters': list};
  }

  static bool _plain(String text) => _printable.hasMatch(text) && !text.contains(r'\') && !text.contains('#') && text.length <= 2000;

  static Map<String, Object?>? appPath(String text) => _plain(text) ? _pathAndQuery(text) : null;

  static String? schemeOf(String text) => RegExp(r'^([a-z][a-z0-9+.-]{0,31})://').firstMatch(text)?[1];

  static Map<String, Object?>? appLink(String text) {
    final scheme = schemeOf(text);
    if (!_plain(text) || scheme == null) return null;
    final rest = text.substring(scheme.length + 3);
    if (rest.isEmpty || rest.startsWith('/') || rest.startsWith('?')) return null;
    return _pathAndQuery('/$rest');
  }

  /// The page of the app an app link in its web form names: what follows the host, `/` when nothing does, and
  /// `/` before parameters that stand alone. A web address without a fragment whose page reads as an app path.
  static String? page(String text) {
    final read = web(text);
    if (read == null || read['fragment'] != null) return null;
    final rest = text.substring('https://'.length + (read['host'] as String).length);
    final path = rest.isEmpty ? '/' : (rest.startsWith('?') ? '/$rest' : rest);
    return appPath(path) == null ? null : path;
  }
}

void main() {
  final addresses = vectors('addresses');

  test('addresses.json: every web address reads as the vectors say, or not at all', () {
    final cases = listOf(addresses['web']);
    expect(cases.length, greaterThanOrEqualTo(53));
    for (final c in cases) {
      final text = c['address'] as String;
      // A case says what the address reads as, or why it doesn't
      expect(c.containsKey('read'), !c.containsKey('problem'), reason: text);
      expect(webOf(Address.web(text)), c['read'], reason: text);
    }
  });

  test('addresses.json: every app path reads as the vectors say, or not at all', () {
    final cases = listOf(addresses['app_paths']);
    expect(cases.length, greaterThanOrEqualTo(21));
    for (final c in cases) {
      final text = c['path'] as String;
      expect(c.containsKey('read'), !c.containsKey('problem'), reason: text);
      expect(pathOf(Address.appPath(text)), c['read'], reason: text);
      expect(Address.appPath(text)?.scheme ?? '', '');
    }
  });

  test('addresses.json: every app link reads as the path after its scheme, or not at all', () {
    final cases = listOf(addresses['app_links']);
    expect(cases.length, greaterThanOrEqualTo(7));
    for (final c in cases) {
      final text = c['link'] as String;
      expect(c.containsKey('read'), !c.containsKey('problem'), reason: text);
      final link = Address.appLink(text);
      expect(pathOf(link), c['read'], reason: text);
      if (link != null) expect(link.scheme, c['scheme'], reason: text);
      // A text that doesn't start with a scheme is never a link
      if (c['scheme'] == null) expect(link, isNull, reason: text);
    }
  });

  group('a web address', () {
    test('is https, a host name, then optionally a path, parameters and a fragment', () {
      for (final text in [
        'https://payease.com', 'https://payease.com/', 'https://payease.com?x=1', 'https://payease.com#top', 'https://payease.com/#',
        'https://payease.c0m', 'https://a.b.c.payease.com/x', 'https://payease.com/x?a=%C3%A9', 'https://payease.com/x?a=%26%3D%25',
        'https://payease.com/x?a={campaign_name}&b={x_y}', 'https://payease.com/x/?a', 'https://payease.com/a.b/c..d/...',
        'https://payease.com/x?a=%EF%BB%BF', "https://payease.com/a!\$&'()*+,;=:@b", "https://payease.com/x?a=!\$'()*+,;:@/?b",
        'https://payease.com/x?a=%2F%2e%5C', 'https://xn--bcher-kva.example/x', 'https://payease.com/%41', 'https://payease.com/x?a=1&b',
      ]) {
        expect(Address.web(text), isNotNull, reason: text);
        expect(webOf(Address.web(text)), Steps.web(text), reason: text);
      }
      final read = Address.web('https://www.payease.com/help/a?x=1&y={campaign_name}&z#top')!;
      expect([read.scheme, read.host, read.path, read.query, read.fragment], ['https', 'www.payease.com', '/help/a', 'x=1&y={campaign_name}&z', 'top']);
      expect(read.names, ['x', 'y', 'z']);
      expect(Address.web('https://payease.com')!.names, isEmpty);
    });

    test('never has another scheme, a user name, a port, an IP address in any spelling or a single-word host', () {
      for (final text in [
        'http://payease.com', 'HTTPS://payease.com', 'https://PayEase.com', 'https://payease', 'https://localhost', 'https://127.0.0.1',
        'https://2130706433', 'https://0x7f.0.0.1', 'https://0x7f.1', 'https://[::1]', 'https://payease.com:443', 'https://user@payease.com',
        'https://user:pw@payease.com', 'https://payease.com.', 'https://payease..com', 'https://-payease.com', 'https://payease-.com',
        'https://payease.123', 'https://payease.1a', 'https://pay_ease.com', 'https://', 'https:///x', 'https://?x=1', '', 'payease.com',
        '//payease.com', ' https://payease.com', 'https://payease.com\n', 'javascript:alert(1)', 'data:text/html,x', 'file:///etc/passwd',
        'intent://payease.com#Intent;scheme=https;end', 'https://payease.com@evil.example/x', 'https://evil.example\\@payease.com',
      ]) {
        expect(Address.web(text), isNull, reason: text);
      }
    });

    test('has no empty, . or .. part in its path, no escape for / . or \\, and each parameter once', () {
      for (final text in [
        'https://payease.com//x', 'https://payease.com/./x', 'https://payease.com/../x', 'https://payease.com/x/..', 'https://payease.com/x/.',
        'https://payease.com/x//', 'https://payease.com/a%2Fb', 'https://payease.com/a%2eb', 'https://payease.com/a%5Cb', 'https://payease.com/a b',
        'https://payease.com/a\\b', 'https://payease.com/é', 'https://payease.com/x?', 'https://payease.com/x?a=1&a=2', 'https://payease.com/x?=1',
        'https://payease.com/x?a=1&', 'https://payease.com/x?a=b=c', 'https://payease.com/x?a b=1', 'https://payease.com/x?a={Campaign}',
        'https://payease.com/x?a={', 'https://payease.com/x?a=}', 'https://payease.com/{campaign_name}', 'https://payease.com/x#a/b',
        'https://payease.com/x#a#b', 'https://payease.com/x?a=1#f?g',
      ]) {
        expect(Address.web(text), isNull, reason: text);
      }
    });

    test('has only escapes that stand for well-formed text without control characters', () {
      for (final escape in ['%00', '%1F', '%7F', '%7f', '%C3', '%ED%A0%80', '%C0%AF', '%F4%90%80%80', '%FF', '%4', '%zz', '%', '%E2%82']) {
        expect(Address.web('https://payease.com/x?a=$escape'), isNull, reason: escape);
        expect(Address.web('https://payease.com/x$escape'), isNull, reason: escape);
        expect(Address.appPath('/x?a=$escape'), isNull, reason: escape);
      }
      for (final escape in ['%20', '%C3%A9', '%c3%a9', '%E2%82%AC', '%F0%9F%98%80', '%7E']) {
        expect(Address.web('https://payease.com/x?a=$escape'), isNotNull, reason: escape);
        expect(Address.web('https://payease.com/x$escape'), isNotNull, reason: escape);
        expect(Address.appPath('/x?a=$escape'), isNotNull, reason: escape);
      }
    });

    test('is at most 2,000 characters, its host at most 253 and a part of the host at most 63', () {
      String ofLength(int length) => 'https://payease.com/${'a' * (length - 20)}';
      expect(ofLength(2000).length, 2000);
      expect(Address.web(ofLength(2000)), isNotNull);
      expect(Address.web(ofLength(2001)), isNull);
      String host(List<int> labels) => labels.map((n) => 'a' * n).join('.');
      expect(host([63, 63, 63, 61]).length, 253);
      expect(Address.web('https://${host([63, 63, 63, 61])}/x'), isNotNull);
      expect(Address.web('https://${host([63, 63, 63, 62])}/x'), isNull);
      expect(Address.web('https://${host([63, 3])}'), isNotNull);
      expect(Address.web('https://${host([64, 3])}'), isNull);
      expect(Address.appPath('/${'a' * 1999}'), isNotNull);
      expect(Address.appPath('/${'a' * 2000}'), isNull);
      expect(Address.appLink('app://${'a' * 1994}'), isNotNull);
      expect(Address.appLink('app://${'a' * 1995}'), isNull);
      expect(Address.web('https://payease.com/x?${'n' * 100}=1'), isNotNull);
      expect(Address.web('https://payease.com/x?${'n' * 101}=1'), isNull);
    });
  });

  group('an app path', () {
    test('is /segment/segment?name=value, with nothing an app could read two ways', () {
      for (final text in ['/', '/a', '/a/b?x=1&y', '/a?x={campaign_name}', '/a?x=a+b', '/a?x=%20', '/a.b/c~d/-_', '/a?x=', '/a?x=%C3%A9', '/...', '/a?x.y=1']) {
        expect(Address.appPath(text), isNotNull, reason: text);
        expect(pathOf(Address.appPath(text)), Steps.appPath(text), reason: text);
      }
      for (final text in [
        '', 'a', '//', '/a/', '/a//b', '/./a', '/a/..', '/a?', '/a#f', '/a?x=1#f', '/a?x=%26', '/a?x=%3d', '/a?x=%23', '/a?x=%3F', '/a?x=%2f',
        '/a?x=%25', '/a?x=a/b', '/a?x=a:b', '/a b', '/a?x=1&x=2', '/{campaign_name}', '/a%20b', '/a?x=é', '/a?x=%C3', '/a?x=1&', '/a?&x=1',
        '/a?x=a?b', '/a\\b', '/a?x=%0a', '/a?x={Campaign}', '/a!b', '//evil.example/x', '/\\evil.example',
      ]) {
        expect(Address.appPath(text), isNull, reason: text);
      }
    });
  });

  group('an app link', () {
    test('is a lowercase scheme, ://, and what reads as an app path after it', () {
      for (final text in ['payease://a', 'payease://a/b?x=1', 'com.payease.app://x', 'a://b', 'pay+ease-1.x://a?x={campaign_name}', 'a${'b' * 31}://x']) {
        expect(Address.appLink(text), isNotNull, reason: text);
        expect(Address.appLink(text)!.scheme, Steps.schemeOf(text), reason: text);
      }
      for (final text in [
        'payease://', 'payease:///a', 'payease://?x=1', 'Payease://a', 'payease:a', 'payease:/a', '1app://a', 'payease://a#f', 'payease://a/',
        'a${'b' * 32}://x', '://a', 'payease://a b', 'payease://a//b', 'payease://../a', '/a', '',
      ]) {
        expect(Address.appLink(text), isNull, reason: text);
      }
      final read = Address.appLink('payease://wallet/fund?amount=5000')!;
      expect([read.scheme, read.host, read.path, read.query, read.fragment], ['payease', '', '/wallet/fund', 'amount=5000', null]);
    });
  });

  group('an app link in its web form', () {
    test('names a page of the app: what follows its host, read as an app path', () {
      expect(Address.page('https://go.payease.com/wallet/fund?amount=5000'), '/wallet/fund?amount=5000');
      expect(Address.page('https://app.payease.com/offers/black-friday'), '/offers/black-friday');
      // Nothing after the host is the first page, and parameters that stand alone are that page's
      expect(Address.page('https://app.payease.com'), '/');
      expect(Address.page('https://app.payease.com/'), '/');
      expect(Address.page('https://app.payease.com?ref=bf'), '/?ref=bf');
      expect(Address.page('https://app.payease.com/?ref=bf'), '/?ref=bf');
      expect(Address.page('https://app.payease.com/offers?flag&source={campaign_name}'), '/offers?flag&source={campaign_name}');
      // The host is compared with nothing: whoever serves it, the page is the same
      for (final host in ['evil.example', 'payease.ciz.to', 'a.b', 'xn--bcher-kva.example']) {
        expect(Address.page('https://$host/wallet/fund'), '/wallet/fund', reason: host);
      }
    });

    test('is none when its address is not a web address, or its page not an app path', () {
      for (final text in [
        // What a web address may hold and an app path may not
        'https://go.payease.com/x#top', 'https://go.payease.com/x#', 'https://go.payease.com/x/', 'https://go.payease.com/a!b',
        'https://go.payease.com/x?a=b/c', 'https://go.payease.com/x?a=%26', 'https://go.payease.com/x%20y', 'https://go.payease.com/x?a=b:c',
        // Not a web address at all
        'https://1.2.3.4/x', 'https://localhost/x', 'https://go.payease.com:8443/x', 'https://user@go.payease.com/x', 'https://GO.payease.com/x',
        'https://go.payease.com//x', 'https://go.payease.com/a/../b', r'https://go.payease.com\x', 'https://go.payease.com/x?a=1&a=2',
        // Another form of address
        'HTTPS://go.payease.com/x', 'http://go.payease.com/x', '//go.payease.com/x', 'payease://wallet', '/wallet', 'wallet', 'https://', '',
      ]) {
        expect(Address.page(text), isNull, reason: text);
        expect(Steps.page(text), isNull, reason: text);
      }
    });
  });

  test('the patterns say what the published steps say, for many made-up addresses', () {
    final random = Random(20261201);
    final seeds = [
      for (final c in listOf(addresses['web'])) c['address'] as String,
      for (final c in listOf(addresses['app_paths'])) c['path'] as String,
      for (final c in listOf(addresses['app_links'])) c['link'] as String,
      'https://a.b', 'https://payease.com/a/b/c?x=1&y=2#top', '/a/b?x={campaign_name}&y=%20', 'payease://a/b?x=1',
      'https://xn--bcher-kva.example/p?q=%C3%A9', '/a?x=%E2%82%AC', 'https://a.co/%41%2D?x=%7E',
    ];
    const alphabet = [
      'a', 'b', 'c', 'x', 'y', 'z', 'A', 'B', 'Z', '0', '1', '9', '/', '/', '?', '?', '#', '&', '&', '=', '=', '%', '.', '.', ':', '@', '{', '}',
      '+', '-', '_', '~', '!', r'$', "'", '(', ')', '*', ',', ';', r'\', ' ', 'é', '"', '<', '|', '^', '`', '[', ']', '%2F', '%2f', '%2e', '%2E',
      '%5c', '%5C', '%00', '%1f', '%7f', '%7F', '%20', '%26', '%3D', '%3d', '%23', '%3F', '%25', '%C3%A9', '%c3%a9', '%C3', '%ED%A0%80',
      '%F0%9F%98%80', '%C0%AF', '%FF', '%zz', '%4', '{campaign_name}', '{x}', '{}', '{A}', '{a_b}', '..', '//', '/.', '/..', '/./', 'www.',
      '.com', '-.', '.-', 'https://', 'http://', '://', '?a=1', '&a=1', '#f',
    ];
    var web = 0;
    var paths = 0;
    var links = 0;
    var pages = 0;
    for (var i = 0; i < 60000; i++) {
      final units = seeds[random.nextInt(seeds.length)].split('');
      for (var changes = random.nextInt(4); changes > 0; changes--) {
        final at = random.nextInt(units.length + 1);
        final piece = alphabet[random.nextInt(alphabet.length)];
        switch (random.nextInt(3)) {
          case 0:
            units.insert(at, piece);
          case 1:
            if (units.isNotEmpty) units.removeAt(at < units.length ? at : units.length - 1);
          default:
            if (units.isNotEmpty) units[at < units.length ? at : units.length - 1] = piece;
        }
      }
      final text = units.join();
      final page = Address.web(text);
      final path = Address.appPath(text);
      final link = Address.appLink(text);
      final named = Address.page(text);
      if (jsonEncode(webOf(page)) != jsonEncode(Steps.web(text))) fail('as a web address: $text');
      if (jsonEncode(pathOf(path)) != jsonEncode(Steps.appPath(text))) fail('as an app path: $text');
      if (jsonEncode(pathOf(link)) != jsonEncode(Steps.appLink(text))) fail('as an app link: $text');
      if (link != null && link.scheme != Steps.schemeOf(text)) fail('the scheme of: $text');
      if (named != Steps.page(text)) fail('as an app link in its web form: $text');
      if (page != null) web++;
      if (path != null) paths++;
      if (link != null) links++;
      if (named != null) pages++;
    }
    // Each reader said yes and no often enough to mean something
    expect(web, inInclusiveRange(2000, 30000));
    expect(paths, inInclusiveRange(1000, 30000));
    expect(links, inInclusiveRange(1000, 30000));
    expect(pages, inInclusiveRange(500, 30000));
  });
}
