import '../safety/reasons.dart';
import 'addresses.dart';
import 'placeholders.dart';
import 'value_tables.g.dart';

/// What a checked action does.
enum ActionKind {
  /// A page of the app, handed to the app's own path handler as a path. The message wrote that path, or wrote
  /// an app link in its web form (`https://host/page`), which is opened as the page its path names.
  appPath,

  /// A link on a scheme this app itself registered, opened inside this app and nowhere else.
  appLink,

  /// An `https` web page.
  web,

  /// Another in-app message.
  message,

  /// The referral share sheet.
  referralInvite,

  /// An action the app registered.
  custom,
  close,
}

/// What this app and this organisation allow a button to open. Nothing in it can widen what a signed message
/// says: it only says which of the message's own addresses this app can take. No list of hosts decides where a
/// deep link may lead: the organisation's signer decided that, and the page is opened by its path.
class ActionPolicy {
  const ActionPolicy({
    this.appSchemes = const [],
    this.webDomains,
    this.customKeys = const [],
    this.messageIds,
    this.links,
    this.canInvite = true,
  });

  /// The link schemes this app itself registered, lowercase, as the phone knows them from the app's own bundle.
  /// A link on any other scheme is another app's, and is never opened.
  final List<Object?> appSchemes;

  /// When set (`allowed_web_domains`), web buttons may only open these domains and their subdomains.
  final List<Object?>? webDomains;

  /// The custom action keys the app registered.
  final List<Object?> customKeys;

  /// The messages in the manifest, for buttons that show another message. Null: not looked at.
  final List<Object?>? messageIds;

  /// The message's own `links`, signed with it: where each Clikgate link a button opens leads. A link is opened
  /// from here and from nowhere else.
  final Map<Object?, Object?>? links;

  /// The app can open the referral share sheet (it gave the add-on the way to). False: a referral invite
  /// button can't be carried out in this app yet, like a custom action it hasn't registered.
  final bool canInvite;
}

/// A button's action after the safety check, and the only form an action is ever carried out in: it can only be
/// made by [SafeAction.vet], so nothing that skipped the check can be performed.
///
/// Allowed: a page in the app (a path, an app link in its web form, or a link on the app's own scheme), a
/// Clikgate link (as its app page or its https address, both signed with the message), an `https` web page,
/// another message, the referral share sheet, an action the app registered, and close. Never opened:
/// `javascript:`, `data:`, `file:`, `intent:`, `http:` and every other scheme, other apps' schemes, raw IP
/// addresses in any spelling, single-word hosts, addresses with a user name or a port, and anything that isn't
/// exactly one of the allowed forms. Nobody is ever asked where an address leads.
class SafeAction {
  SafeAction._(this.kind, this.target, {this.data = const {}, this.inApp = false, this.fallback, this.linkId});

  final ActionKind kind;

  /// What a tap opens, placeholders not filled in yet: the path of a page of the app, a link on the app's own
  /// scheme or a web address. Else the message ID, the custom key, or the referral programme when one is named.
  final String? target;

  /// What the app is handed with it, placeholders not filled in yet: a Clikgate link's data, a custom action's
  /// values. Numbers and true or false are written as text.
  final Map<String, String> data;

  /// A web page opens in the in-app browser (else the phone's browser).
  final bool inApp;

  /// What to open when this app version doesn't know the page [target] names.
  final SafeAction? fallback;

  /// The Clikgate link this action came from, for the tap's report.
  final String? linkId;

  static const Map<String, List<String>> _fields = {
    'deep_link': ['type', 'path', 'fallback'],
    'clikgate_link': ['type', 'link_id'],
    'web': ['type', 'url', 'open_in', 'add_utm'],
    'message': ['type', 'message_id'],
    'referral_invite': ['type', 'program_id'],
    'custom': ['type', 'key', 'values'],
    'close': ['type'],
  };
  static final RegExp _key = RegExp(r'^[a-z][a-z0-9_]{0,59}$');
  static final RegExp _dataName = RegExp(r'^[A-Za-z0-9._~-]{1,100}$');
  static final RegExp _id = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  /// A percent-escape that stands for a control character, as a value is written into an address.
  static final RegExp _control = RegExp('%(?:[01][0-9A-F]|7F)');

  static Never _refuse([SkipReason reason = SkipReason.actionUnsafe]) => throw Refused(reason);

  /// Checks one action of a layout. Returns its safe form, or throws [Refused] with `action_unsafe` (nothing it
  /// names may be opened, or it isn't written as an action is), `unknown_action` or `unknown_field` (a type, or
  /// a field of it, that this package doesn't know) or `action_unavailable` (this app can't open it: a custom
  /// action it didn't register, a link that wasn't signed with the message, a message that isn't in the
  /// manifest). A message with a refused action isn't shown at all.
  ///
  /// A deep link names a page of the app, and the phone opens that page by itself. An address that opens nothing
  /// (it doesn't read, or it is on a scheme that isn't this app's) leaves the fallback the message signed with
  /// it: the action is then that fallback. With nothing left to open, the action is refused.
  ///
  /// No person's values are known yet when a manifest is read: each placeholder stands in for itself here, and
  /// [resolved] fills the values in.
  static SafeAction vet(Object? action, ActionPolicy policy) {
    if (action is! Map<Object?, Object?>) _refuse();
    final type = action['type'];
    final fields = _fields[type];
    // A kind of action this package doesn't know (a newer layout) isn't unsafe: it is unknown
    if (fields == null) _refuse(type is String ? SkipReason.unknownAction : SkipReason.actionUnsafe);
    if (!action.keys.every(fields.contains)) _refuse(SkipReason.unknownField);
    var kind = ActionKind.close;
    String? target;
    var data = const <String, String>{};
    switch (type) {
      case 'deep_link':
        final other = action['fallback'];
        SafeAction? fallback;
        if (other != null) {
          // One path or one web address. Like the button's own, one that opens nothing is as good as none
          if (other is! Map<Object?, Object?> || other.length != 1) _refuse();
          if (other.containsKey('url')) {
            fallback = _web(other['url'], true, policy, null, true);
          } else if (other.containsKey('path')) {
            fallback = _page(other['path'], policy, null);
          } else {
            _refuse();
          }
        }
        // A button with nothing to open is no button
        return _page(action['path'], policy, fallback) ?? fallback ?? _refuse();
      case 'clikgate_link':
        final id = _named(action['link_id']);
        final link = policy.links?[id];
        if (link is! Map<Object?, Object?>) _refuse(SkipReason.actionUnavailable);
        // The organisation's own link: its web address isn't limited to the allowed web domains
        final url = link['web_url'];
        final page = url == null ? null : _web(url, true, policy, id, false) ?? _refuse();
        final deep = link['deep_link'];
        if (deep == null) return page ?? _refuse(SkipReason.actionUnavailable);
        if (deep is! Map<Object?, Object?>) _refuse();
        // What a link opens in the app is a path of the app, never another link, and what the link hands the app
        // besides it counts as that path's parameters
        final path = deep['path'];
        if (path is! String || !Placeholders.known(path)) _refuse();
        final read = Address.appPath(path);
        if (read == null) _refuse();
        final more = deep['data'];
        return SafeAction._(
          ActionKind.appPath,
          path,
          data: more == null ? const {} : _values(more, _dataName, read.names.toList()),
          fallback: page,
          linkId: id,
        );
      case 'web':
        final openIn = action.containsKey('open_in') ? action['open_in'] : 'in_app';
        if ((openIn != 'in_app' && openIn != 'browser') || (action.containsKey('add_utm') && action['add_utm'] is! bool)) _refuse();
        // The address is opened as it was signed: nothing is added to it on the phone
        return _web(action['url'], openIn == 'in_app', policy, null, true) ?? _refuse();
      case 'message':
        kind = ActionKind.message;
        target = _named(action['message_id']);
        if (policy.messageIds?.contains(target) == false) _refuse(SkipReason.actionUnavailable);
      case 'referral_invite':
        kind = ActionKind.referralInvite;
        final program = action['program_id'];
        if (program != null) target = _named(program);
        if (!policy.canInvite) _refuse(SkipReason.actionUnavailable);
      case 'custom':
        kind = ActionKind.custom;
        final key = action['key'];
        if (key is! String || !_key.hasMatch(key)) _refuse();
        data = _values(action['values'] ?? const <Object?, Object?>{}, _key, null);
        if (!policy.customKeys.contains(key)) _refuse(SkipReason.actionUnavailable);
        target = key;
    }
    return SafeAction._(kind, target, data: data);
  }

  /// The ID of a link, a message or a referral programme.
  static String _named(Object? value) {
    if (value is! String || !_id.hasMatch(value)) _refuse();
    return value;
  }

  /// What an action hands the app besides its address: names that match [names], each with a text of at most
  /// 500 characters and only the five placeholders, a number, true or false. With [taken] (the parameters of a
  /// Clikgate link's own path), a name may also have nothing (it is then left out), and none may be one of them:
  /// what a link hands the app besides its path counts as that path's parameters.
  static Map<String, String> _values(Object? values, RegExp names, List<String>? taken) {
    if (values is! Map<Object?, Object?>) _refuse();
    final out = <String, String>{};
    values.forEach((name, value) {
      if (name is! String || !names.hasMatch(name) || taken?.contains(name) == true) _refuse();
      if (value is String ? value.runes.length > 500 || !Placeholders.known(value) : value is! num && value is! bool) {
        if (value != null || taken == null) _refuse();
      } else {
        out[name] = '$value';
      }
    });
    return out;
  }

  /// True when [host] is one of [domains], or under one of them.
  static bool _under(String host, List<Object?> domains) => domains.any((d) => d is String && (host == d || host.endsWith('.$d')));

  /// What a tap opens for the `path` of a deep link, with [fallback] behind it; null when it opens nothing:
  /// - an app path, handed to the app's own path handler as it is written;
  /// - an app link in its web form, opened as the page its path and parameters name. No list of hosts is looked
  ///   at, nothing is asked of the host, no link is resolved and no browser is opened;
  /// - a link on a scheme this app itself registered, which is never one of the schemes no app owns.
  static SafeAction? _page(Object? value, ActionPolicy policy, SafeAction? fallback) {
    if (value is! String || !Placeholders.known(value)) return null;
    var kind = ActionKind.appPath;
    String? target = value;
    if (value.startsWith('https://')) {
      target = Address.page(value);
    } else if (!value.startsWith('/')) {
      kind = ActionKind.appLink;
      final scheme = Address.appLink(value)?.scheme;
      if (scheme == null || unsafeSchemes.contains(' $scheme ') || !policy.appSchemes.contains(scheme)) target = null;
    } else if (Address.appPath(value) == null) {
      target = null;
    }
    return target == null ? null : SafeAction._(kind, target, fallback: fallback);
  }

  /// A web page: an `https` address on a real domain name and, where the organisation set allowed web domains
  /// and the page is [limited] to them, on one of those. Null when it may not be opened.
  static SafeAction? _web(Object? value, bool inApp, ActionPolicy policy, String? linkId, bool limited) {
    final address = value is String && Placeholders.known(value) ? Address.web(value) : null;
    final domains = limited ? policy.webDomains : null;
    if (address == null || (domains != null && !_under(address.host, domains))) return null;
    return SafeAction._(ActionKind.web, value as String, inApp: inApp, linkId: linkId);
  }

  static String _fill(String template, Map<String, String> values, bool encoded) => template.replaceAllMapped(
        Placeholders.curly,
        (match) {
          final value = values[match[1]] ?? '';
          return encoded ? Placeholders.encode(value) : value;
        },
      );

  /// [target] with the placeholders filled in from [values], each value percent-encoded as one component. The
  /// address was read as it was signed, and a value written this way can't add a path, a parameter, a fragment
  /// or a host: what is opened is still the address that was signed. Null only when a value holds a control
  /// character, which no address carries. [values] hold what passed [Placeholders.accept], and what the phone
  /// made itself. For an action that opens no address, [target] as it is.
  String? resolved(Map<String, String> values) {
    final template = target;
    if (template == null || kind.index > ActionKind.web.index) return template;
    final filled = _fill(template, values, true);
    return _control.hasMatch(filled) ? null : filled;
  }

  /// [data] with the placeholders in its texts filled in from [values], as text: a value with no words leaves
  /// nothing.
  Map<String, String> filled(Map<String, String> values) =>
      {for (final entry in data.entries) entry.key: _fill(entry.value, values, false)};
}

/// The paths an app registered, as patterns, matched as the server matches them: a path's segments equal a
/// pattern's, where `:name` and `{name}` stand for any one segment and a last `*` for the rest (none included).
/// What follows a `?` counts in neither.
abstract final class AppPaths {
  static List<String> _segments(String path) {
    final end = path.indexOf('?');
    return (end < 0 ? path : path.substring(0, end)).replaceAll(_edges, '').split('/');
  }

  static final RegExp _edges = RegExp(r'^/+|/+$');

  /// True when [path] is a page one of [patterns] names.
  static bool known(String path, Iterable<Object?> patterns) {
    final parts = _segments(path);
    for (final pattern in patterns) {
      if (pattern is! String) continue;
      final wanted = _segments(pattern);
      final n = wanted.length;
      // A last `*` stands for whatever follows what is written before it
      var same = wanted.last == '*' && parts.length >= n - 1;
      for (var i = 0; same && i < n - 1; i++) {
        same = wanted[i] == parts[i];
      }
      if (same) return true;
      same = parts.length == n;
      for (var i = 0; same && i < n; i++) {
        final w = wanted[i];
        same = w == parts[i] || w.startsWith(':') || (w.startsWith('{') && w.endsWith('}'));
      }
      if (same) return true;
    }
    return false;
  }
}
