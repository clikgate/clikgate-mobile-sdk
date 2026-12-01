import 'package:clikgate_engage/src/runtime/opener.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support.dart';

void main() {
  late FakeHost host;
  late Opener opener;
  late List<String> paths;

  setUp(() {
    freshStart();
    host = FakeHost();
    opener = Opener(host);
    paths = [];
    opener.onPath = (path, data) {
      paths.add(data.isEmpty ? path : '$path $data');
      return true;
    };
  });

  SafeAction vet(Map<String, Object?> action, {ActionPolicy policy = const ActionPolicy(appSchemes: ['example'])}) =>
      SafeAction.vet(action, policy);

  Map<String, Object?> page(String path, {Map<String, Object?>? fallback}) =>
      {'type': 'deep_link', 'path': path, if (fallback != null) 'fallback': fallback};

  group('a page of the app, by its path', () {
    test('with no paths registered, every path goes to the app\'s handler', () async {
      expect(await opener.open(vet(page('/offers/summer')), const {}), isTrue);
      expect(await opener.open(vet(page('/anything/at/all?x=1')), const {}), isTrue);
      expect(paths, ['/offers/summer', '/anything/at/all?x=1']);
      expect(host.opened, isEmpty);
    });

    test('with paths registered, a path that matches one goes to the handler', () async {
      opener.paths = ['/offers/:id', '/home', '/shop/*', '/items/{id}/reviews'];
      for (final path in ['/offers/summer', '/home', '/shop', '/shop/a/b/c', '/items/42/reviews', '/offers/7?ref=msg']) {
        expect(await opener.open(vet(page(path)), const {}), isTrue, reason: path);
      }
      expect(paths, hasLength(6));
    });

    test('with paths registered, a path that matches none uses the fallback', () async {
      opener.paths = ['/offers/:id', '/home'];
      final action = vet(page('/checkout/new', fallback: {'url': 'https://shop.example.com/checkout'}));
      expect(await opener.open(action, const {}), isTrue);
      expect(paths, isEmpty, reason: 'this app version does not know the page: its handler is not asked');
      expect(host.opened, ['inApp https://shop.example.com/checkout']);
    });

    test('a fallback that is a path is held to the same rule', () async {
      opener.paths = ['/home'];
      expect(await opener.open(vet(page('/checkout/new', fallback: {'path': '/home'})), const {}), isTrue);
      expect(paths, ['/home']);
      // Neither is known: nothing opens
      paths.clear();
      expect(await opener.open(vet(page('/checkout/new', fallback: {'path': '/basket'})), const {}), isFalse);
      expect(paths, isEmpty);
      expect(host.opened, isEmpty);
    });

    test('a path that matches none and has no fallback opens nothing', () async {
      opener.paths = ['/home'];
      expect(await opener.open(vet(page('/checkout/new')), const {}), isFalse);
      expect(paths, isEmpty);
      expect(host.opened, isEmpty);
    });

    test('without a handler the fallback opens, and without one nothing does', () async {
      opener.onPath = null;
      expect(await opener.open(vet(page('/home', fallback: {'url': 'https://shop.example.com/'})), const {}), isTrue);
      expect(host.opened, ['inApp https://shop.example.com/']);
      expect(await opener.open(vet(page('/home')), const {}), isFalse);
    });

    test('a handler that says it didn\'t take the path leaves it to the fallback', () async {
      opener.onPath = (_, __) => false;
      expect(await opener.open(vet(page('/home', fallback: {'url': 'https://shop.example.com/'})), const {}), isTrue);
      expect(host.opened, ['inApp https://shop.example.com/']);
    });

    test('a handler may take its time', () async {
      opener.onPath = (path, _) async {
        await Future<void>.delayed(Duration.zero);
        paths.add(path);
        return true;
      };
      expect(await opener.open(vet(page('/home')), const {}), isTrue);
      expect(paths, ['/home']);
    });

    test('a page named by an https address opens as the page of its path, and is held to the same rule', () async {
      final action = vet(page('https://links.example.com/offers/summer?c=1', fallback: {'url': 'https://shop.example.com/'}));
      expect(action.kind, ActionKind.appPath);
      expect(await opener.open(action, const {}), isTrue);
      expect(paths, ['/offers/summer?c=1']);
      expect(host.opened, isEmpty, reason: 'the address itself is never opened');
      opener.paths = ['/home'];
      paths.clear();
      expect(await opener.open(action, const {}), isTrue);
      expect(paths, isEmpty);
      expect(host.opened, ['inApp https://shop.example.com/']);
    });

    test('a placeholder\'s value is filled in as one value of the page, which is matched without it', () async {
      opener.paths = ['/hello'];
      final action = vet(page('/hello?from={campaign_name}'));
      expect(await opener.open(action, const {'campaign_name': 'Spring Sale'}), isTrue);
      expect(paths, ['/hello?from=Spring%20Sale']);
      // A value can't become a second value, or more path
      paths.clear();
      expect(await opener.open(action, const {'campaign_name': 'a/b&c=d'}), isTrue);
      expect(paths, ['/hello?from=a%2Fb%26c%3Dd']);
    });

    test('a Clikgate link opens its app page with what the link hands the app, else its web page', () async {
      const policy = ActionPolicy(links: {
        'lnk_1': {
          'web_url': 'https://go.example.com/abc',
          'deep_link': {
            'path': '/offers/summer',
            'data': {'campaign': 'spring', 'who': '{first_name_of_referrer}'},
          },
        },
      });
      final action = vet({'type': 'clikgate_link', 'link_id': 'lnk_1'}, policy: policy);
      expect(await opener.open(action, const {'first_name_of_referrer': 'Ada'}), isTrue);
      expect(paths, ['/offers/summer {campaign: spring, who: Ada}']);
      opener.paths = ['/home'];
      expect(await opener.open(action, const {'first_name_of_referrer': 'Ada'}), isTrue);
      expect(host.opened, ['inApp https://go.example.com/abc']);
    });
  });

  group('the other addresses', () {
    test('a link on the app\'s own scheme is opened inside the app, as the page it names, and never through the system',
        () async {
      expect(await opener.open(vet(page('example://offers/summer?c=1')), const {}), isTrue);
      expect(paths, ['/offers/summer?c=1']);
      expect(host.opened, isEmpty, reason: 'another app that claims the scheme could take what the system is handed');
      // It is a page like any other: with paths registered, one the app doesn't know opens the fallback
      opener.paths = ['/home'];
      paths.clear();
      expect(await opener.open(vet(page('example://offers/summer', fallback: {'url': 'https://shop.example.com/'})), const {}),
          isTrue);
      expect(paths, isEmpty);
      expect(host.opened, ['inApp https://shop.example.com/']);
      // And without a handler nothing of it ever leaves the app
      opener.onPath = null;
      host.opened.clear();
      expect(await opener.open(vet(page('example://offers/summer')), const {}), isFalse);
      expect(host.opened, isEmpty);
    });

    test('when the app\'s own handler throws, the fallback opens and the error goes on to whoever asked', () async {
      opener.onPath = (_, __) => throw StateError('the app\'s own');
      final action = vet(page('/home', fallback: {'url': 'https://shop.example.com/'}));
      await expectLater(opener.open(action, const {}), throwsStateError);
      expect(host.opened, ['inApp https://shop.example.com/']);
      // Without a fallback the error goes on just the same
      host.opened.clear();
      await expectLater(opener.open(vet(page('/home')), const {}), throwsStateError);
      expect(host.opened, isEmpty);
    });

    test('a web page opens in the in-app browser or the phone\'s browser, as its button says', () async {
      expect(await opener.open(vet({'type': 'web', 'url': 'https://shop.example.com/a'}), const {}), isTrue);
      expect(await opener.open(vet({'type': 'web', 'url': 'https://shop.example.com/b', 'open_in': 'browser'}), const {}), isTrue);
      expect(host.opened, ['inApp https://shop.example.com/a', 'browser https://shop.example.com/b']);
    });

    test('when the phone opens nothing, the fallback is tried, and then nothing is', () async {
      host.opens = false;
      expect(
          await opener.open(
              vet({'type': 'web', 'url': 'https://shop.example.com/a'}), const {}),
          isFalse);
      opener.onPath = (_, __) => false;
      expect(await opener.open(vet(page('example://offers', fallback: {'url': 'https://shop.example.com/'})), const {}), isFalse);
      expect(host.opened, ['inApp https://shop.example.com/a', 'inApp https://shop.example.com/']);
    });

    test('a value with a control character opens nothing, and the fallback takes its place', () async {
      final action = vet(page('/hello?from={campaign_name}', fallback: {'url': 'https://shop.example.com/'}));
      expect(await opener.open(action, const {'campaign_name': 'a\nb'}), isTrue);
      expect(paths, isEmpty);
      expect(host.opened, ['inApp https://shop.example.com/']);
    });

    test('an action that opens no address is not the opener\'s', () async {
      expect(await opener.open(vet({'type': 'close'}), const {}), isFalse);
      expect(await opener.open(vet({'type': 'message', 'message_id': 'iam_2'}), const {}), isFalse);
      expect(await opener.open(vet({'type': 'referral_invite'}), const {}), isFalse);
      expect(await opener.open(vet({'type': 'custom', 'key': 'open_cart'}, policy: const ActionPolicy(customKeys: ['open_cart'])), const {}), isFalse);
      expect(host.opened, isEmpty);
      expect(paths, isEmpty);
    });
  });

  group('registered paths are matched as the server matches them', () {
    const patterns = ['/home', '/offers/:id', '/items/{id}/reviews', '/shop/*', '/docs/:section/*', '/q?x=1'];
    final cases = <String, bool>{
      '/home': true,
      'home': true,
      '/home/': true,
      '/home?tab=2': true,
      '/Home': false,
      '/home/extra': false,
      '/offers/42': true,
      '/offers': false,
      '/offers/42/more': false,
      '/items/9/reviews': true,
      '/items/9/review': false,
      '/shop': true,
      '/shop/a': true,
      '/shop/a/b/c': true,
      '/shopping': false,
      '/docs/intro': false,
      '/docs/intro/more': false,
      '/docs/intro/*': true,
      '/q': true,
      '/': false,
      '': false,
    };
    cases.forEach((path, known) {
      test('"$path" is ${known ? 'known' : 'not known'}', () => expect(AppPaths.known(path, patterns), known));
    });

    test('a pattern that is only a star takes every path, and no pattern takes none', () {
      expect(AppPaths.known('/a/b', const ['*']), isTrue);
      expect(AppPaths.known('/', const ['/*']), isTrue);
      expect(AppPaths.known('/a', const []), isFalse);
      expect(AppPaths.known('/a', const [null, 7]), isFalse);
    });
  });
}
