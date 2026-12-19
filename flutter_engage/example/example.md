# Example

The smallest app with in-app messages: the Clikgate SDK, the add-on with its keys, theme and languages, the host
widget and the navigator observer, a place, a page handler, a custom action, and "Check my setup" in a debug
build.

```yaml
dependencies:
  flutter:
    sdk: flutter
  clikgate_flutter: ^2.2.0
  clikgate_engage: ^3.0.1
```

```dart
import 'dart:developer' as developer;

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_flutter/clikgate_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

const languages = [Locale('en', 'NG'), Locale('en', 'GB')];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Clikgate.configure(sdkKey: 'cg_sdk_test_...', linkDomains: ['go.example.com']);

  ClikgateMessages.configure(
    // Your organisation's public signing keys. They are not secret.
    signingKeys: const ['cgpk_live_...', 'cgpk_backup_...', 'cgpk_test_...'],
    theme: const ClikgateMessageTheme(
      light: ClikgateMessageColors(primary: Color(0xFF0A7D4F), surface: Color(0xFFFFFFFF), text: Color(0xFF1B1B1F)),
      dark: ClikgateMessageColors(surface: Color(0xFF1C1C1E), text: Color(0xFFF2F2F2)),
      cornerRadius: 12,
    ),
    languages: languages,
    language: languages.first,
  );
  ClikgateMessages.registerAction('open_help', (values) => navigator.currentState?.pushNamed('/help'));
  ClikgateMessages.onOpenPath((path, data) async {
    final page = Uri.parse(path).path;
    if (page != '/' && page != '/help') return false; // the button's fallback opens instead
    await navigator.currentState?.pushNamed(page);
    return true;
  });
  ClikgateMessages.registerPaths(['/', '/help']);

  runApp(const ExampleApp());

  if (kDebugMode) {
    // Once the app is on screen: the host widget and the observer are in it
    await WidgetsBinding.instance.endOfFrame;
    for (final step in await ClikgateMessages.checkSetup()) {
      developer.log('$step', name: 'Check my setup');
    }
  }
}

final navigator = GlobalKey<NavigatorState>();

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        navigatorKey: navigator,
        supportedLocales: languages,
        // Required: Back closes a pop-up message, and screens are named from these routes
        navigatorObservers: [ClikgateMessages.observer],
        // Bottom sheets, dialogs and full-screen messages are drawn here
        builder: (context, child) => ClikgateMessagesHost(child: child!),
        routes: {
          '/': (_) => const HomePage(),
          '/help': (_) => const Scaffold(body: Center(child: Text('Help'))),
        },
      );
}

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        body: ListView(children: const [
          // A banner, a card or a carousel made for this place appears here; empty, it takes no space
          ClikgatePlace('home_top'),
          ListTile(title: Text('Your screen')),
        ]),
      );
}
```
