/// One strict reader for the addresses a button may open, the same one the organisation's signing service reads
/// them with, so the app and the signer agree on what the host, the path and the parameters of an address are.
/// An address that doesn't read is refused, never repaired.
class Address {
  Address._(this.scheme, this.host, this.path, this.query, this.fragment);

  /// `https` for a web address, the scheme of an app link, empty for an app path.
  final String scheme;

  /// A web address's host; empty otherwise.
  final String host;

  /// With its leading `/`, or empty when a web address has none.
  final String path;

  /// What follows the `?`, or null.
  final String? query;

  /// What follows the `#` of a web address, or null.
  final String? fragment;

  /// The names of its parameters, in the order they are written.
  Iterable<String> get names => query == null ? const [] : query!.split('&').map((pair) => pair.split('=').first);

  static const String _label = '[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?';
  static const String _name = '[A-Za-z0-9._~-]{1,100}';

  /// A percent-escape that doesn't stand for a control character, nor for one of the characters given.
  static String _escape(String not) => '%(?![01]|7[fF]$not)[0-9A-Fa-f]{2}';

  /// `name=value&name=value`: a value holds [plain] characters, escapes and `{placeholders}`.
  static String _query(String plain, String not) {
    final pair = '$_name(?:=(?:[$plain]|${_escape(not)}|\\{[a-z_]{1,40}\\})*)?';
    return '(?:\\?($pair(?:&$pair)*))?';
  }

  // Lowercase labels joined by dots, at least two, the last one starting with a letter: no IP address in any
  // spelling, no single-word host, no user name, no port. No segment `.` or `..`, none empty but a last one, and
  // no escape that stands for `/`, `\` or `.`.
  static final RegExp _web = RegExp(
    '^https://((?:$_label\\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?)'
    "((?:/(?!\\.{1,2}(?:[/?#]|\$))(?:[A-Za-z0-9._~!\$&'()*+,;=:@-]|${_escape('|2[eEfF]|5[cC]')})+)*/?)"
    "${_query("A-Za-z0-9._~!\$'()*+,;:@/?-", '')}(?:#([A-Za-z0-9._~-]*))?\$",
  );

  // An escape in a value may not stand for & = # ? / or %: an app that decodes a value before it splits the
  // parameters must not find a second parameter in it
  static final RegExp _appPath = RegExp(
    '^(/|(?:/(?!\\.{1,2}(?:[/?]|\$))[A-Za-z0-9._~-]+)+)${_query('A-Za-z0-9._~+-', '|2[356fF]|3[dDfF]')}\$',
  );

  static final RegExp _appLink = RegExp(r'^([a-z][a-z0-9+.-]{0,31})://([^/?].*)$');

  /// Null unless every parameter is named once and every escape is part of well-formed text.
  static Address? _sound(String text, Address read) {
    final names = <String>{};
    for (final name in read.names) {
      if (!names.add(name)) return null;
    }
    try {
      Uri.decodeComponent(text);
      return read;
    } on Object {
      return null;
    }
  }

  /// A web address: `https://`, a host name, then optionally a path, parameters and a fragment; at most 2,000
  /// characters, all printable ASCII. Null for anything else.
  static Address? web(String text) {
    final match = text.length > 2000 ? null : _web.firstMatch(text);
    if (match == null || match[1]!.length > 253) return null;
    return _sound(text, Address._('https', match[1]!, match[2]!, match[3], match[4]));
  }

  /// An app path: `/segment/segment?name=value&…`, segments and names of letters, digits, `.`, `_`, `~` and `-`;
  /// no empty segment, no `.` or `..`, no fragment. Null for anything else.
  static Address? appPath(String text, [String scheme = '']) {
    final match = text.length > 2000 ? null : _appPath.firstMatch(text);
    return match == null ? null : _sound(text, Address._(scheme, '', match[1]!, match[2], null));
  }

  /// An app link `scheme://a/b?x=1`, read as the app path `/a/b?x=1`. The caller checks the scheme. Null for
  /// anything else.
  static Address? appLink(String text) {
    final match = text.length > 2000 ? null : _appLink.firstMatch(text);
    return match == null ? null : appPath('/${match[2]}', match[1]!);
  }

  /// The page of the app that an app link in its web form names (`https://host/a/b?x=1` is the page `/a/b?x=1`):
  /// what follows the host, `/` when nothing does, and `/` before parameters that stand alone. The address is a
  /// web address without a fragment, and the page must read as an app path. The host plays no part in what is
  /// opened: it is compared with nothing and asked nothing. Null for anything else.
  static String? page(String text) {
    final address = web(text);
    if (address == null || address.fragment != null) return null;
    final query = address.query;
    final path = '${address.path.isEmpty ? '/' : address.path}${query == null ? '' : '?$query'}';
    return appPath(path) == null ? null : path;
  }
}
