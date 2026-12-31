// The app without the add-on: an ordinary Material app that uses the Clikgate SDK the way apps do. What the
// add-on adds is measured against this, so framework code an app of this kind already has isn't counted as the
// add-on's, and framework code only the add-on brings in is.
import 'package:clikgate_flutter/clikgate_flutter.dart';
import 'package:flutter/material.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Clikgate.configure(sdkKey: const String.fromEnvironment('SDK_KEY'));
  Clikgate.onDeepLink.listen((link) => debugPrint(link.path));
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
