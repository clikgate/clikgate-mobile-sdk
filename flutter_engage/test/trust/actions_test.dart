import 'dart:math';

import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/trust/placeholders.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const String linkId = 'lnk_01JE0000000000000000000001';
const String messageId = 'iam_01JE0000000000000000000002';

/// What a message's own `links` hold for [linkId].
Map<Object?, Object?> links(Object? deep, Object? web) => {
      linkId: {'deep_link': deep, 'web_url': web},
    };

ActionPolicy policy({
  List<Object?> appSchemes = const ['payease'],
  List<Object?>? webDomains,
  List<Object?> customKeys = const ['open_kyc'],
  List<Object?>? messageIds,
  Map<Object?, Object?>? links,
}) =>
    ActionPolicy(
      appSchemes: appSchemes,
      webDomains: webDomains,
      customKeys: customKeys,
      messageIds: messageIds,
      links: links,
    );

/// The reason [action] is refused for.
SkipReason? refusal(Object? action, [ActionPolicy? with_]) {
  try {
    SafeAction.vet(action, with_ ?? policy());
    return null;
  } on Refused catch (refused) {
    return refused.reason;
  }
}

SafeAction vet(Object? action, [ActionPolicy? with_]) => SafeAction.vet(action, with_ ?? policy());

void main() {
  group('each kind of action, checked', () {
    test('a page in the app: a path, an app link in its web form, a link on the app\'s own scheme', () {
      final path = vet({'type': 'deep_link', 'path': '/wallet/fund?amount=5000'});
      expect([path.kind, path.target, path.data, path.inApp, path.fallback, path.linkId], [ActionKind.appPath, '/wallet/fund?amount=5000', isEmpty, false, null, null]);
      // An app link in its web form is the page its path names: the app is handed the path, like any other
      final named = vet({'type': 'deep_link', 'path': 'https://app.payease.com/wallet/fund?amount=5000'});
      expect([named.kind, named.target, named.data, named.inApp, named.fallback, named.linkId], [ActionKind.appPath, '/wallet/fund?amount=5000', isEmpty, false, null, null]);
      final own = vet({'type': 'deep_link', 'path': 'payease://wallet/fund?amount=5000', 'fallback': null});
      expect([own.kind, own.target, own.fallback], [ActionKind.appLink, 'payease://wallet/fund?amount=5000', null]);
    });

    test('a web page, in the in-app browser unless the message says the browser', () {
      const url = 'https://www.payease.com/help?utm_source=clikgate';
      final page = vet({'type': 'web', 'url': url});
      expect([page.kind, page.target, page.inApp, page.fallback, page.linkId], [ActionKind.web, url, true, null, null]);
      expect(vet({'type': 'web', 'url': url, 'open_in': 'in_app'}).inApp, isTrue);
      expect(vet({'type': 'web', 'url': url, 'open_in': 'browser'}).inApp, isFalse);
      // The address is opened exactly as it was signed, whatever add_utm says
      for (final utm in [true, false]) {
        expect(vet({'type': 'web', 'url': url, 'add_utm': utm}).target, url);
        expect(vet({'type': 'web', 'url': url, 'add_utm': utm}).resolved(const {}), url);
      }
    });

    test('a Clikgate link opens what the message itself says it opens', () {
      final both = vet(
        {'type': 'clikgate_link', 'link_id': linkId},
        policy(links: links({'path': '/offers/black-friday', 'data': {'offer': 'bf', 'rank': 2, 'vip': true, 'none': null, 'half': 0.5}}, 'https://www.payease.com/offers')),
      );
      expect([both.kind, both.target, both.linkId], [ActionKind.appPath, '/offers/black-friday', linkId]);
      // Numbers and true or false as text; a name with nothing is left out
      expect(both.data, {'offer': 'bf', 'rank': '2', 'vip': 'true', 'half': '0.5'});
      final page = both.fallback!;
      expect([page.kind, page.target, page.inApp, page.linkId, page.fallback], [ActionKind.web, 'https://www.payease.com/offers', true, linkId, null]);
      final onlyWeb = vet({'type': 'clikgate_link', 'link_id': linkId}, policy(links: links(null, 'https://www.payease.com/offers')));
      expect([onlyWeb.kind, onlyWeb.target, onlyWeb.linkId], [ActionKind.web, 'https://www.payease.com/offers', linkId]);
      final onlyApp = vet({'type': 'clikgate_link', 'link_id': linkId}, policy(links: links({'path': '/offers', 'data': <String, Object?>{}}, null)));
      expect([onlyApp.kind, onlyApp.target, onlyApp.fallback, onlyApp.data, onlyApp.linkId], [ActionKind.appPath, '/offers', null, isEmpty, linkId]);
    });

    test('another message, the referral share sheet, an action the app registered, close', () {
      final message = vet({'type': 'message', 'message_id': messageId});
      expect([message.kind, message.target, message.resolved(const {})], [ActionKind.message, messageId, messageId]);
      final invite = vet({'type': 'referral_invite'});
      expect([invite.kind, invite.target], [ActionKind.referralInvite, null]);
      expect(vet({'type': 'referral_invite', 'program_id': null}).target, isNull);
      expect(vet({'type': 'referral_invite', 'program_id': 'rfp_01JE0000000000000000000003'}).target, 'rfp_01JE0000000000000000000003');
      final custom = vet({
        'type': 'custom',
        'key': 'open_kyc',
        'values': {'step': 2, 'again': false, 'name': 'Hi {first_name_of_referrer}', 'ratio': 1.5},
      });
      expect([custom.kind, custom.target], [ActionKind.custom, 'open_kyc']);
      expect(custom.data, {'step': '2', 'again': 'false', 'name': 'Hi {first_name_of_referrer}', 'ratio': '1.5'});
      expect(vet({'type': 'custom', 'key': 'open_kyc'}).data, isEmpty);
      expect(vet({'type': 'custom', 'key': 'open_kyc', 'values': null}).data, isEmpty);
      final close = vet({'type': 'close'});
      expect([close.kind, close.target, close.resolved(const {}), close.data, close.fallback], [ActionKind.close, null, null, isEmpty, null]);
    });
  });

  group('what is not an action', () {
    test('is refused: unknown when its type or a field is one this package does not know, unsafe otherwise', () {
      for (final action in <Object?>[null, 'close', 5, true, ['close'], <String, Object?>{}, {'type': null}, {'type': 5}, {'type': ['close']}, {'path': '/a'}]) {
        expect(refusal(action), SkipReason.actionUnsafe, reason: '$action');
      }
      for (final type in ['open_app', 'Close', 'deep-link', 'toString', 'constructor', '']) {
        expect(refusal({'type': type}), SkipReason.unknownAction, reason: type);
      }
      for (final action in [
        {'type': 'close', 'path': '/a'},
        {'type': 'deep_link', 'path': '/a', 'url': 'https://www.payease.com'},
        {'type': 'deep_link', 'path': '/a', 'type path': 1},
        {'type': 'web', 'url': 'https://www.payease.com', 'fallback': null},
        {'type': 'clikgate_link', 'link_id': linkId, 'path': '/a'},
        {'type': 'message', 'message_id': messageId, 'values': null},
        {'type': 'referral_invite', 'programme': 'x'},
        {'type': 'custom', 'key': 'open_kyc', 'value': 1},
      ]) {
        expect(refusal(action, policy(links: links(null, 'https://www.payease.com'))), SkipReason.unknownField, reason: '$action');
      }
    });

    test('is refused as unsafe when a field is not of its kind', () {
      for (final action in [
        {'type': 'deep_link'},
        {'type': 'deep_link', 'path': null},
        {'type': 'deep_link', 'path': 5},
        {'type': 'deep_link', 'path': ['/a']},
        {'type': 'deep_link', 'path': ''},
        {'type': 'web'},
        {'type': 'web', 'url': null},
        {'type': 'web', 'url': 5},
        {'type': 'web', 'url': 'https://www.payease.com', 'open_in': 'app'},
        {'type': 'web', 'url': 'https://www.payease.com', 'open_in': null},
        {'type': 'web', 'url': 'https://www.payease.com', 'open_in': true},
        {'type': 'web', 'url': 'https://www.payease.com', 'add_utm': 'true'},
        {'type': 'web', 'url': 'https://www.payease.com', 'add_utm': null},
        {'type': 'web', 'url': 'https://www.payease.com', 'add_utm': 1},
        {'type': 'clikgate_link'},
        {'type': 'clikgate_link', 'link_id': 5},
        {'type': 'clikgate_link', 'link_id': 'lnk 1'},
        {'type': 'clikgate_link', 'link_id': ''},
        {'type': 'clikgate_link', 'link_id': 'l' * 65},
        {'type': 'message'},
        {'type': 'message', 'message_id': null},
        {'type': 'message', 'message_id': 'iam/1'},
        {'type': 'referral_invite', 'program_id': 5},
        {'type': 'referral_invite', 'program_id': 'a b'},
        {'type': 'custom'},
        {'type': 'custom', 'key': 'Open'},
        {'type': 'custom', 'key': '1open'},
        {'type': 'custom', 'key': 'open-kyc'},
        {'type': 'custom', 'key': 'o' * 61},
        {'type': 'custom', 'key': 5},
        {'type': 'custom', 'key': 'open_kyc', 'values': 'x'},
        {'type': 'custom', 'key': 'open_kyc', 'values': ['x']},
      ]) {
        expect(refusal(action), SkipReason.actionUnsafe, reason: '$action');
      }
    });
  });

  test('verification.json: every deep link opens the page or the link the vectors say, or nothing', () {
    final cases = listOf(vectors('verification')['deep_links']);
    expect(cases.length, greaterThanOrEqualTo(43));
    for (final c in cases) {
      final path = c['path'];
      final own = ActionPolicy(appSchemes: c['app_schemes'] as List<Object?>);
      final open = c['open'] as Map<String, Object?>?;
      final action = {'type': 'deep_link', 'path': path};
      if (open == null) {
        // Nothing opens. With no fallback there is no button; with one, the fallback is next
        expect(refusal(action, own), SkipReason.actionUnsafe, reason: '$path');
        final next = SafeAction.vet({...action, 'fallback': {'path': '/home'}}, own);
        expect([next.kind, next.target, next.fallback], [ActionKind.appPath, '/home', null], reason: '$path');
        // As a fallback it is as good as none
        expect(SafeAction.vet({'type': 'deep_link', 'path': '/home', 'fallback': {'path': path}}, own).fallback, isNull, reason: '$path');
        continue;
      }
      // A page of the app, handed to the app's own path handler as that path; or a link on the app's own scheme
      expect(open['kind'], anyOf('page', 'app_link'), reason: '$path');
      final kind = open['kind'] == 'page' ? ActionKind.appPath : ActionKind.appLink;
      final target = open[open['kind'] == 'page' ? 'path' : 'address'];
      final safe = SafeAction.vet(action, own);
      expect([safe.kind, safe.target, safe.fallback, safe.data, safe.inApp, safe.linkId], [kind, target, null, isEmpty, false, null], reason: '$path');
      // The same when it is the fallback, and with a fallback of its own behind it
      final behind = SafeAction.vet({'type': 'deep_link', 'path': '/home', 'fallback': {'path': path}}, own).fallback!;
      expect([behind.kind, behind.target, behind.fallback], [kind, target, null], reason: '$path');
      final first = SafeAction.vet({...action, 'fallback': {'url': 'https://www.payease.com'}}, own);
      expect([first.kind, first.target, first.fallback!.kind, first.fallback!.target], [kind, target, ActionKind.web, 'https://www.payease.com'], reason: '$path');
    }
  });

  group('a page in the app', () {
    test('written as an app link in its web form is the page its path names, whoever serves the host', () {
      for (final host in ['app.payease.com', 'go.payease.com', 'payease.ciz.to', 'evil.example', 'go.payease.com.evil.example', 'a.b']) {
        final safe = vet({'type': 'deep_link', 'path': 'https://$host/wallet/fund?amount=5000&source={campaign_name}'}, const ActionPolicy());
        // What the app is handed never names the host: nothing is asked of it, and no browser is opened
        expect([safe.kind, safe.target], [ActionKind.appPath, '/wallet/fund?amount=5000&source={campaign_name}'], reason: host);
        expect(safe.resolved({'campaign_name': 'Black Friday'}), '/wallet/fund?amount=5000&source=Black%20Friday', reason: host);
      }
      expect(vet({'type': 'deep_link', 'path': 'https://app.payease.com'}).target, '/');
      expect(vet({'type': 'deep_link', 'path': 'https://app.payease.com?ref=bf'}).target, '/?ref=bf');
    });

    test('opens nothing when its address is not a path, an app link in its web form or a link on the app\'s own scheme', () {
      for (final path in [
        'wallet', 'wallet/fund', '//evil.example/x', '/a b', '/a/../b', '/a#top', '/a?x=1&x=2', r'/\evil.example', '/a?next=https://evil.example',
        'javascript:alert(1)', 'javascript://x', 'data:text/html,x', 'file:///x', 'intent://x#Intent;end', 'http://go.payease.com/x',
        'https://1.2.3.4/x', 'https://2130706433/x', 'https://0x7f.1/x', 'https://[::1]/x', 'https://localhost/x', 'https://go.payease.com:8443/x',
        'https://user@go.payease.com/x', 'https://go.payease.com@evil.example/x', 'https://go.payease.com/x#top', 'https://GO.payease.com/x',
        'https://go.payease.com/x?a=b/c', 'https://go.payease.com/x/', 'https://go.payease.com/a%20b', 'https://go.payease.com//evil.example',
        'HTTPS://go.payease.com/x', 'Payease://x', 'payease:x', 'payease:/x', 'payease://', 'payease:///x', 'payease://x#top', 'other://x',
        'tel:+2348031234567', 'mailto:a@b.co', 'market://details?id=x', 'sms:1?body=x', '',
      ]) {
        // No button without something to open
        expect(refusal({'type': 'deep_link', 'path': path}), SkipReason.actionUnsafe, reason: path);
        // The fallback the message signed is next
        final next = vet({'type': 'deep_link', 'path': path, 'fallback': {'url': 'https://www.payease.com/help'}});
        expect([next.kind, next.target, next.fallback], [ActionKind.web, 'https://www.payease.com/help', null], reason: path);
        // And nothing at all when that opens nothing either
        expect(refusal({'type': 'deep_link', 'path': path, 'fallback': {'path': 'other://x'}}), SkipReason.actionUnsafe, reason: path);
      }
    });

    test('is never on a scheme that no app owns, even when the app is said to own it', () {
      final schemes = (vectors('data')['unsafe_schemes'] as List<Object?>).cast<String>();
      expect(schemes.length, greaterThanOrEqualTo(45));
      for (final scheme in schemes) {
        final owning = policy(appSchemes: [scheme, 'payease']);
        expect(refusal({'type': 'deep_link', 'path': '$scheme://x'}, owning), SkipReason.actionUnsafe, reason: scheme);
        // Such a link opens nothing: a signed fallback is what the button opens, and as a fallback it is none
        final next = vet({'type': 'deep_link', 'path': '$scheme://x', 'fallback': {'path': '/home'}}, owning);
        expect([next.kind, next.target, next.fallback], [ActionKind.appPath, '/home', null], reason: scheme);
        final first = vet({'type': 'deep_link', 'path': '/home', 'fallback': {'path': '$scheme://x'}}, owning);
        expect([first.kind, first.target, first.fallback], [ActionKind.appPath, '/home', null], reason: scheme);
      }
      // An https address is never read as a link on a scheme called https: it is a page of the app, or nothing
      final https = policy(appSchemes: ['https']);
      final page = vet({'type': 'deep_link', 'path': 'https://go.payease.com/x'}, https);
      expect([page.kind, page.target], [ActionKind.appPath, '/x']);
      expect(refusal({'type': 'deep_link', 'path': 'https://1.2.3.4/x'}, https), SkipReason.actionUnsafe);
    });

    test('on a scheme that is another app\'s opens the signed fallback instead, and nothing without one', () {
      expect(refusal({'type': 'deep_link', 'path': 'payease-business://x'}), SkipReason.actionUnsafe);
      final toPath = vet({'type': 'deep_link', 'path': 'payease-business://x', 'fallback': {'path': '/home'}});
      expect([toPath.kind, toPath.target, toPath.fallback], [ActionKind.appPath, '/home', null]);
      final toWeb = vet({'type': 'deep_link', 'path': 'payease-business://x', 'fallback': {'url': 'https://www.payease.com'}});
      expect([toWeb.kind, toWeb.target, toWeb.inApp], [ActionKind.web, 'https://www.payease.com', true]);
      // With no scheme of its own, an app takes no link on a scheme; a page needs none
      expect(refusal({'type': 'deep_link', 'path': 'payease://x'}, policy(appSchemes: const [])), SkipReason.actionUnsafe);
      expect(refusal({'type': 'deep_link', 'path': 'payease://x'}, const ActionPolicy()), SkipReason.actionUnsafe);
      expect(vet({'type': 'deep_link', 'path': '/home'}, const ActionPolicy()).kind, ActionKind.appPath);
      expect(vet({'type': 'deep_link', 'path': 'https://go.payease.com/x'}, const ActionPolicy()).target, '/x');
      // What the app registered is compared to the letter
      expect(refusal({'type': 'deep_link', 'path': 'payease://x'}, policy(appSchemes: ['Payease', 'payeas', 'payease2', 5, null])), SkipReason.actionUnsafe);
      expect(vet({'type': 'deep_link', 'path': 'payease-dev://x'}, policy(appSchemes: ['payease', 'payease-dev'])).kind, ActionKind.appLink);
    });

    test('carries a fallback that is one path or one web address, opened by the same rules', () {
      final withPath = vet({'type': 'deep_link', 'path': '/new/page', 'fallback': {'path': '/home'}});
      expect([withPath.kind, withPath.target], [ActionKind.appPath, '/new/page']);
      expect([withPath.fallback!.kind, withPath.fallback!.target, withPath.fallback!.fallback], [ActionKind.appPath, '/home', null]);
      final withWeb = vet({'type': 'deep_link', 'path': 'payease://new', 'fallback': {'url': 'https://www.payease.com/new'}});
      expect([withWeb.fallback!.kind, withWeb.fallback!.target, withWeb.fallback!.inApp], [ActionKind.web, 'https://www.payease.com/new', true]);
      final withPage = vet({'type': 'deep_link', 'path': '/new/page', 'fallback': {'path': 'https://app.payease.com/home?from=new'}});
      expect([withPage.fallback!.kind, withPage.fallback!.target], [ActionKind.appPath, '/home?from=new']);
      final withLink = vet({'type': 'deep_link', 'path': '/new/page', 'fallback': {'path': 'payease://home'}});
      expect([withLink.fallback!.kind, withLink.fallback!.target], [ActionKind.appLink, 'payease://home']);
      // What isn't written as a fallback is: the action is refused
      for (final fallback in <Object?>[
        '/home',
        5,
        true,
        ['/home'],
        <String, Object?>{},
        {'path': '/home', 'url': 'https://www.payease.com'},
        {'link': '/home'},
        {'fallback': {'path': '/home'}},
      ]) {
        expect(refusal({'type': 'deep_link', 'path': '/new/page', 'fallback': fallback}), SkipReason.actionUnsafe, reason: '$fallback');
      }
      // A fallback that opens nothing is as good as none: the button still opens its own page
      for (final fallback in <Object?>[
        {'path': null},
        {'url': null},
        {'path': 5},
        {'url': ['https://www.payease.com']},
        {'path': 'javascript:alert(1)'},
        {'path': 'other://x'},
        {'path': '/a b'},
        {'path': 'https://1.2.3.4/x'},
        {'path': '/home?who={customer_name}'},
        {'url': 'http://www.payease.com'},
        {'url': 'https://1.2.3.4'},
        {'url': '/home'},
        {'url': 'payease://home'},
      ]) {
        final safe = vet({'type': 'deep_link', 'path': '/new/page', 'fallback': fallback});
        expect([safe.kind, safe.target, safe.fallback], [ActionKind.appPath, '/new/page', null], reason: '$fallback');
        // With nothing of its own to open either, the action is refused
        expect(refusal({'type': 'deep_link', 'path': 'other://x', 'fallback': fallback}), SkipReason.actionUnsafe, reason: '$fallback');
      }
      // A web fallback follows the allowed web domains
      final limited = policy(webDomains: ['payease.com']);
      expect(vet({'type': 'deep_link', 'path': '/a', 'fallback': {'url': 'https://www.payease.com'}}, limited).fallback!.kind, ActionKind.web);
      expect(vet({'type': 'deep_link', 'path': '/a', 'fallback': {'url': 'https://www.other.example'}}, limited).fallback, isNull);
      expect(refusal({'type': 'deep_link', 'path': 'other://x', 'fallback': {'url': 'https://www.other.example'}}, limited), SkipReason.actionUnsafe);
      // A page of the app is no web page: the allowed web domains say nothing about it
      expect(vet({'type': 'deep_link', 'path': 'https://www.other.example/a'}, limited).target, '/a');
    });

    test('names only the five placeholders, and only as the values of its parameters', () {
      expect(vet({'type': 'deep_link', 'path': '/promo?source={campaign_name}&who={first_name_of_referrer}'}).kind, ActionKind.appPath);
      expect(vet({'type': 'deep_link', 'path': 'payease://promo?amount={reward_amount}'}).kind, ActionKind.appLink);
      expect(vet({'type': 'deep_link', 'path': 'https://app.payease.com/promo?left={goal_progress}'}).target, '/promo?left={goal_progress}');
      for (final path in [
        '/promo?source={customer_name}', '/promo?source={}', '/{campaign_name}', '/promo?{campaign_name}=1', 'payease://{campaign_name}',
        '/promo?source={campaign_name', 'https://app.payease.com/{campaign_name}', 'https://{campaign_name}.payease.com/promo',
        'https://app.payease.com/promo?source={customer_name}', '{campaign_name}://promo',
      ]) {
        expect(refusal({'type': 'deep_link', 'path': path}), SkipReason.actionUnsafe, reason: path);
      }
      expect(refusal({'type': 'web', 'url': 'https://www.payease.com/{campaign_name}'}), SkipReason.actionUnsafe);
      expect(refusal({'type': 'web', 'url': 'https://{campaign_name}.payease.com'}), SkipReason.actionUnsafe);
      expect(refusal({'type': 'web', 'url': 'https://www.payease.com/p?c={customer_name}'}), SkipReason.actionUnsafe);
    });
  });

  group('a web page', () {
    test('is https on a real domain name: no other scheme, IP address, single word, port or user name', () {
      for (final url in [
        'http://www.payease.com', 'HTTPS://www.payease.com', '//www.payease.com', 'www.payease.com', '/help', 'payease://help',
        'javascript:alert(1)', 'data:text/html,x', 'file:///etc/passwd', 'intent://www.payease.com#Intent;scheme=https;end', 'about:blank',
        'https://127.0.0.1', 'https://2130706433', 'https://0x7f000001', 'https://0x7f.0.0.1', 'https://017700000001', 'https://127.1',
        'https://[::1]', 'https://[::ffff:127.0.0.1]', 'https://localhost', 'https://intranet', 'https://www.payease.com:443',
        'https://www.payease.com:8443/x', 'https://user@www.payease.com', 'https://user:pw@www.payease.com', 'https://www.payease.com@evil.example',
        'https://WWW.payease.com', 'https://www.payease.com.', 'https://www.payease.com/a b', r'https://www.payease.com\@evil.example',
        'https://www.payease.com/../x', 'https://www.payease.com//evil.example', 'https://www.payease.com/x?a=1&a=2', ' https://www.payease.com',
      ]) {
        expect(refusal({'type': 'web', 'url': url}), SkipReason.actionUnsafe, reason: url);
      }
      expect(refusal({'type': 'web', 'url': 'https://www.payease.com/${'a' * 2000}'}), SkipReason.actionUnsafe);
    });

    test('is on one of the allowed web domains or under one, when the organisation limits them', () {
      final limited = policy(webDomains: ['payease.com', 'help.example']);
      for (final url in ['https://payease.com', 'https://www.payease.com/x', 'https://a.b.payease.com', 'https://help.example/faq']) {
        expect(vet({'type': 'web', 'url': url}, limited).target, url);
      }
      for (final url in ['https://payease.com.evil.example', 'https://evilpayease.com', 'https://payease.co', 'https://example/x', 'https://www.other.example']) {
        expect(refusal({'type': 'web', 'url': url}, limited), SkipReason.actionUnsafe, reason: url);
      }
      // An empty list allows no web page at all; no list allows every real domain
      expect(refusal({'type': 'web', 'url': 'https://www.payease.com'}, policy(webDomains: const [])), SkipReason.actionUnsafe);
      expect(vet({'type': 'web', 'url': 'https://www.other.example'}).kind, ActionKind.web);
      // What isn't a text in the list allows nothing
      expect(refusal({'type': 'web', 'url': 'https://www.payease.com'}, policy(webDomains: [5, null, ['payease.com']])), SkipReason.actionUnsafe);
    });
  });

  group('a Clikgate link', () {
    Map<String, Object?> action([String id = linkId]) => {'type': 'clikgate_link', 'link_id': id};

    test('that the message did not sign a destination for is not available', () {
      expect(refusal(action()), SkipReason.actionUnavailable);
      expect(refusal(action(), policy(links: const {})), SkipReason.actionUnavailable);
      expect(refusal(action('lnk_01JE0000000000000000000009'), policy(links: links(null, 'https://www.payease.com'))), SkipReason.actionUnavailable);
      expect(refusal(action(), policy(links: {linkId: 'https://www.payease.com'})), SkipReason.actionUnavailable);
      expect(refusal(action(), policy(links: links(null, null))), SkipReason.actionUnavailable);
    });

    test('is refused when a destination it lists may not be opened', () {
      for (final web in <Object?>['http://www.payease.com', 'https://1.2.3.4/x', 'javascript:alert(1)', '/offers', 5, <String, Object?>{}]) {
        expect(refusal(action(), policy(links: links(null, web))), SkipReason.actionUnsafe, reason: '$web');
        expect(refusal(action(), policy(links: links({'path': '/offers', 'data': <String, Object?>{}}, web))), SkipReason.actionUnsafe, reason: '$web');
      }
      for (final deep in <Object?>[
        '/offers',
        5,
        ['/offers'],
        <String, Object?>{},
        {'path': 5, 'data': <String, Object?>{}},
        {'path': 'javascript:alert(1)', 'data': <String, Object?>{}},
        {'path': 'offers', 'data': <String, Object?>{}},
        {'path': '/offers/', 'data': <String, Object?>{}},
        {'path': '/offers#top', 'data': <String, Object?>{}},
        {'path': '/offers?who={customer_name}', 'data': <String, Object?>{}},
        // What a link opens in the app is a path of the app: never another link, however it is written
        {'path': 'https://evil.example/x', 'data': <String, Object?>{}},
        {'path': 'https://app.payease.com/offers', 'data': <String, Object?>{}},
        {'path': 'payease://offers', 'data': <String, Object?>{}},
        {'path': '/offers', 'data': 'x'},
        {'path': '/offers', 'data': ['x']},
        {'path': '/offers', 'data': {'bad name': 1}},
        {'path': '/offers', 'data': {'': 1}},
        {'path': '/offers', 'data': {'n' * 101: 1}},
        {'path': '/offers', 'data': {'list': [1]}},
        {'path': '/offers', 'data': {'map': <String, Object?>{}}},
        {'path': '/offers', 'data': {'text': 'a' * 501}},
        {'path': '/offers', 'data': {'text': '{customer_name}'}},
        // What a link hands the app besides its path counts as that path's parameters: no name twice
        {'path': '/offers?ref=1', 'data': {'ref': 2}},
        {'path': '/offers?ref=1', 'data': {'ref': null}},
        {'path': '/offers?a=1&ref', 'data': {'ref': 'x'}},
      ]) {
        expect(refusal(action(), policy(links: links(deep, 'https://www.payease.com/offers'))), SkipReason.actionUnsafe, reason: '$deep');
      }
    });

    test('hands the app its data: names of letters, digits and . _ ~ -, texts of at most 500 characters', () {
      final data = {'A.b_c~d-1': 'x', 'n' * 100: 1, 'text': '\u{1e922}' * 500, 'who': '{first_name_of_referrer}'};
      final safe = vet(action(), policy(links: links({'path': '/offers?ref=1', 'data': data}, null)));
      expect(safe.data, {'A.b_c~d-1': 'x', 'n' * 100: '1', 'text': '\u{1e922}' * 500, 'who': '{first_name_of_referrer}'});
      // A link with no data at all hands the app nothing
      expect(vet(action(), policy(links: links({'path': '/offers'}, null))).data, isEmpty);
    });

    test('opens its web address whatever the allowed web domains are: it is the organisation\'s own link', () {
      final limited = policy(webDomains: ['help.example'], links: links(null, 'https://www.payease.com/offers'));
      expect(vet(action(), limited).target, 'https://www.payease.com/offers');
      expect(refusal({'type': 'web', 'url': 'https://www.payease.com/offers'}, limited), SkipReason.actionUnsafe);
    });

    test('opens a path of the app in the app, with its web address behind it', () {
      final safe = vet(action(), policy(links: links({'path': '/offers/black-friday?ref=bf', 'data': {'offer': 'bf'}}, 'https://www.payease.com/offers')));
      expect([safe.kind, safe.target, safe.linkId, safe.data], [ActionKind.appPath, '/offers/black-friday?ref=bf', linkId, {'offer': 'bf'}]);
      expect([safe.fallback!.kind, safe.fallback!.target, safe.fallback!.linkId, safe.fallback!.fallback], [ActionKind.web, 'https://www.payease.com/offers', linkId, null]);
      // Never another link in its place, the app's own or anybody's, with a web address behind it or without
      for (final path in ['payease://offers', 'payease-business://offers', 'https://app.payease.com/offers', 'https://payease.ciz.to/abc']) {
        final other = {'path': path, 'data': {'offer': 'bf'}};
        expect(refusal(action(), policy(links: links(other, 'https://www.payease.com/offers'))), SkipReason.actionUnsafe, reason: path);
        expect(refusal(action(), policy(links: links(other, null))), SkipReason.actionUnsafe, reason: path);
      }
    });
  });

  test('another message is shown only when the manifest holds it, where the manifest is looked at', () {
    final action = {'type': 'message', 'message_id': messageId};
    expect(vet(action, policy(messageIds: [messageId, 'iam_01JE0000000000000000000005'])).target, messageId);
    expect(refusal(action, policy(messageIds: ['iam_01JE0000000000000000000005'])), SkipReason.actionUnavailable);
    expect(refusal(action, policy(messageIds: const [])), SkipReason.actionUnavailable);
    expect(vet(action).target, messageId);
  });

  group('an action the app registered', () {
    test('is not available until the app registers its key', () {
      expect(refusal({'type': 'custom', 'key': 'open_offer'}), SkipReason.actionUnavailable);
      expect(refusal({'type': 'custom', 'key': 'open_kyc'}, policy(customKeys: const [])), SkipReason.actionUnavailable);
      expect(vet({'type': 'custom', 'key': 'open_offer'}, policy(customKeys: ['open_kyc', 'open_offer'])).target, 'open_offer');
      // What is wrong with it is said first: registering a key never makes an unsafe action safe
      expect(refusal({'type': 'custom', 'key': 'open_offer', 'values': {'Bad': 1}}), SkipReason.actionUnsafe);
    });

    test('carries names like its key, with texts of at most 500 characters, numbers, true or false', () {
      Map<String, Object?> custom(Map<String, Object?> values) => {'type': 'custom', 'key': 'open_kyc', 'values': values};
      expect(vet(custom({'a': 'x' * 500, 'b_2': '\u{1e922}' * 500, 'c' * 60: -1})).data.length, 3);
      for (final values in <Map<String, Object?>>[
        {'Bad': 1},
        {'1a': 1},
        {'a-b': 1},
        {'a.b': 1},
        {'': 1},
        {'c' * 61: 1},
        {'a': null},
        {'a': [1]},
        {'a': <String, Object?>{}},
        {'a': 'x' * 501},
        {'a': '{customer_name}'},
        {'a': 'Hi {}'},
      ]) {
        expect(refusal(custom(values)), SkipReason.actionUnsafe, reason: '$values');
      }
    });
  });

  group('filling the values in', () {
    const values = {'campaign_name': 'Black Friday', 'first_name_of_referrer': 'Zoë', 'reward_amount': '₦5,000'};

    test('writes each value into the address as one component', () {
      expect(vet({'type': 'deep_link', 'path': '/promo?source={campaign_name}&who={first_name_of_referrer}'}).resolved(values), '/promo?source=Black%20Friday&who=Zo%C3%AB');
      expect(vet({'type': 'deep_link', 'path': 'payease://promo?amount={reward_amount}'}).resolved(values), 'payease://promo?amount=%E2%82%A65%2C000');
      // An app link in its web form is filled as the page it names
      expect(vet({'type': 'deep_link', 'path': 'https://go.payease.com/promo?source={campaign_name}'}).resolved(values), '/promo?source=Black%20Friday');
      expect(vet({'type': 'web', 'url': 'https://www.payease.com/p?c={campaign_name}&a={reward_amount}#top'}).resolved(values), 'https://www.payease.com/p?c=Black%20Friday&a=%E2%82%A65%2C000#top');
      // A value that isn't there leaves nothing
      expect(vet({'type': 'deep_link', 'path': '/promo?source={campaign_name}&p={goal_progress}'}).resolved(const {}), '/promo?source=&p=');
      // An address with no placeholder is the address
      expect(vet({'type': 'deep_link', 'path': '/promo?source=app'}).resolved(values), '/promo?source=app');
      // The address was read as it was signed. A value goes in whole, whatever it holds: as one component it
      // can't change what the address is
      const sale = {'campaign_name': 'Buy 1 & get 1 (50% off)'};
      expect(vet({'type': 'deep_link', 'path': '/promo?source={campaign_name}&keep=1'}).resolved(sale), '/promo?source=Buy%201%20%26%20get%201%20%2850%25%20off%29&keep=1');
      expect(vet({'type': 'deep_link', 'path': 'payease://promo?source={campaign_name}'}).resolved(sale), 'payease://promo?source=Buy%201%20%26%20get%201%20%2850%25%20off%29');
      expect(vet({'type': 'web', 'url': 'https://www.payease.com/p?c={campaign_name}'}).resolved(sale), 'https://www.payease.com/p?c=Buy%201%20%26%20get%201%20%2850%25%20off%29');
    });

    test('never lets a value add a path, a parameter, a fragment or a host', () {
      const hostile = [
        'x&admin=1', 'x=1&y=2', 'x#top', 'x?y=1', '../../admin', '/etc/passwd', 'https://evil.example', '//evil.example', '@evil.example',
        'x%26admin%3D1', '%2F..%2F', '%00', 'x\ny', 'x y', '{campaign_name}', '{reward_amount}', r'\\evil.example', 'x;y', "x'y", 'x"y', '<script>',
        'x\ty', '\u{7f}', 'a+b', 'a%2Bb', '+', '%', '&', '=', '#', '?', '/', ':', '@', '',
      ];
      final actions = [
        vet({'type': 'web', 'url': 'https://www.payease.com/p?source={campaign_name}&keep=1#top'}),
        vet({'type': 'deep_link', 'path': '/promo?source={campaign_name}&keep=1'}),
        vet({'type': 'deep_link', 'path': 'payease://promo?source={campaign_name}&keep=1'}),
        vet({'type': 'deep_link', 'path': 'https://go.payease.com/promo?source={campaign_name}&keep=1'}),
      ];
      expect(actions.map((a) => a.kind), [ActionKind.web, ActionKind.appPath, ActionKind.appLink, ActionKind.appPath]);
      final random = Random(20261201);
      const pieces = ['a', 'Z', '0', ' ', '&', '=', '#', '?', '/', '%', '.', ':', '@', '+', '{', '}', r'\', "'", '"', '\n', 'é', '₦', '%26', '%2F', '%25', '..', '😀'];
      final made = [for (var i = 0; i < 4000; i++) [for (var n = random.nextInt(8); n > 0; n--) pieces[random.nextInt(pieces.length)]].join()];
      final component = RegExp(r'^(?:[A-Za-z0-9._~-]|%[0-9A-F]{2})*$');
      var opened = 0;
      for (final value in [...hostile, ...made]) {
        // No address ever holds a control character, however it is written
        final control = RegExp(r'[\x00-\x1f\x7f]').hasMatch(value);
        for (final action in actions) {
          final template = action.target!;
          final filled = action.resolved({'campaign_name': value});
          expect(filled == null, control, reason: '"$value" in $template');
          if (filled == null) continue;
          opened++;
          // What was written in place of the placeholder is one component: letters, digits, - . _ ~ and escapes
          final at = template.indexOf('{campaign_name}');
          final after = template.substring(at + '{campaign_name}'.length);
          expect(filled.startsWith(template.substring(0, at)) && filled.endsWith(after), isTrue, reason: value);
          final written = filled.substring(at, filled.length - after.length);
          expect(component.hasMatch(written), isTrue, reason: value);
          expect(Uri.decodeComponent(written), value);
          // So any reader of addresses finds the address that was signed: the same page, the same parameters,
          // and the value whole in its own
          final read = Uri.parse(filled);
          final signed = Uri.parse(template.replaceFirst('{campaign_name}', 'x'));
          expect([read.scheme, read.host, read.path, read.fragment], [signed.scheme, signed.host, signed.path, signed.fragment], reason: value);
          expect(read.query.split('&').map((pair) => pair.split('=').first).toList(), ['source', 'keep'], reason: value);
          expect(read.queryParameters, {'source': value, 'keep': '1'}, reason: value);
        }
      }
      expect(opened, greaterThan(12000));
    });

    test('fills what the app is handed as text, not as an address', () {
      final custom = vet({
        'type': 'custom',
        'key': 'open_kyc',
        'values': {'title': '{campaign_name} for {first_name_of_referrer}', 'amount': '{reward_amount}', 'step': 2, 'left': '{goal_progress}'},
      });
      expect(custom.filled(values), {'title': 'Black Friday for Zoë', 'amount': '₦5,000', 'step': '2', 'left': ''});
      expect(custom.resolved(values), 'open_kyc');
      final link = vet(
        {'type': 'clikgate_link', 'link_id': linkId},
        policy(links: links({'path': '/offers?c={campaign_name}', 'data': {'who': '{first_name_of_referrer}', 'n': 1}}, null)),
      );
      expect(link.filled(values), {'who': 'Zoë', 'n': '1'});
      expect(link.resolved(values), '/offers?c=Black%20Friday');
      expect(vet({'type': 'close'}).filled(values), isEmpty);
    });

    test('takes only what the placeholder check let through', () {
      final accepted = Placeholders.accepted({'campaign_name': 'Your PIN', 'first_name_of_referrer': 'Zoë', 'goal_progress': '9 of 9'});
      expect(vet({'type': 'web', 'url': 'https://www.payease.com/p?c={campaign_name}&f={first_name_of_referrer}&g={goal_progress}'}).resolved(accepted), 'https://www.payease.com/p?c=&f=Zo%C3%AB&g=');
    });
  });
}
