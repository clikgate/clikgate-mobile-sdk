// The app with the add-on: main_base.dart plus the add-on's whole public API.
import 'package:clikgate_flutter/clikgate_flutter.dart';
import 'package:clikgate_rich_push/clikgate_rich_push.dart';
import 'package:flutter/material.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Clikgate.configure(sdkKey: const String.fromEnvironment('SDK_KEY'));
  Clikgate.onDeepLink.listen((link) => debugPrint(link.path));
  // The add-on's whole public API, as an app uses it
  await ClikgateRichPush.onAction((action) => debugPrint(action.target));
  await ClikgateRichPush.install(signingKeys: const [String.fromEnvironment('KEY')]);
  Clikgate.onDeepLink.listen((link) async => debugPrint('${await ClikgateRichPush.handleMessage({'path': link.path})}'));
  runApp(const BaseApp());
}

class BaseApp extends StatelessWidget {
  const BaseApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('Home')),
        body: ListView(
          children: [
            const Text('Welcome'),
            Image.network('https://example.com/a.png', width: 40, height: 40),
            ElevatedButton(onPressed: () => Clikgate.goal('opened'), child: const Text('Go')),
            TextButton(
              onPressed: () => showDialog<void>(context: context, builder: (_) => const AlertDialog(title: Text('Hello'))),
              child: const Text('Ask'),
            ),
          ],
        ),
      ),
    );
  }
}
