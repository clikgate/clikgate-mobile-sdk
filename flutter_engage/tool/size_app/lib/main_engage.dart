// The same app with the add-on, used the way an app uses it: set up with its keys, theme and languages, a host
// around the app, a place in a screen (where stories' circles show too), its screens named, an action and its
// paths registered, a handler for pages, its own variables and their values, and the tools a developer's debug
// screen calls. Everything the add-on does follows from these calls,
// so nothing the finished add-on needs is left out of the measure. It is compiled, never run.
import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_flutter/clikgate_flutter.dart';
import 'package:flutter/material.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Clikgate.configure(sdkKey: const String.fromEnvironment('SDK_KEY'));
  Clikgate.onDeepLink.listen((link) => debugPrint(link.path));
  ClikgateMessages.configure(
    signingKeys: const ['cgpk_live_example', 'cgpk_backup_example'],
    theme: const ClikgateMessageTheme(
      light: ClikgateMessageColors(primary: Color(0xFF0F766E), surface: Color(0xFFFFFFFF)),
      dark: ClikgateMessageColors(primary: Color(0xFF5EEAD4), surface: Color(0xFF111827)),
      cornerRadius: 12,
      appearance: ClikgateAppearance.system,
      fontFamily: 'Inter',
    ),
    languages: const [Locale('en'), Locale('yo')],
    language: const Locale('en'),
  );
  ClikgateMessages.setEnabled(ClikgateMessages.isEnabled);
  ClikgateMessages.registerAction('open_kyc', (values) => debugPrint('${values.length}'));
  ClikgateMessages.registerPaths(const ['/wallet/fund', '/product/:id', '/help/*']);
  ClikgateMessages.onOpenPath((path, data) async {
    await Clikgate.goal(path);
    return data.isEmpty;
  });
  ClikgateMessages.setTranslations((key) => key.isEmpty ? null : key);
  ClikgateMessages.setLocalVariables(const [
    ClikgateLocalVariable('first_name', description: 'Customer first name'),
    ClikgateLocalVariable('balance', description: 'Wallet balance, like ₦12,400'),
  ]);
  ClikgateMessages.onMessageValues((needed) async => {'first_name': needed.isEmpty ? null : 'Ada', 'balance': '₦12,400'});
  ClikgateMessages.isDebugLogEnabled = ClikgateMessages.isDebugLogEnabled;
  runApp(const EngageApp());
}

class EngageApp extends StatelessWidget {
  const EngageApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorObservers: [ClikgateMessages.observer],
      builder: (context, child) => ClikgateMessagesHost(child: child!),
      home: Scaffold(
        appBar: AppBar(title: const Text('Home')),
        body: ListView(
          children: [
            const ClikgatePlace('home_top'),
            const Text('Welcome'),
            Image.network('https://example.com/a.png', width: 40, height: 40),
            ElevatedButton(onPressed: () => Clikgate.goal('opened'), child: const Text('Go')),
            TextButton(
              onPressed: () => showDialog<void>(context: context, builder: (_) => const AlertDialog(title: Text('Hello'))),
              child: const Text('Ask'),
            ),
            TextButton(
              onPressed: () async {
                ClikgateMessages.setScreen('wallet');
                ClikgateMessages.setLanguage(const Locale('yo'));
                ClikgateMessages.setTheme(null);
                final steps = await ClikgateMessages.checkSetup();
                final paired = await ClikgateMessages.pair('${steps.length}');
                if (!paired) await ClikgateMessages.unpair();
                ClikgateMessages.clearCache();
              },
              child: const Text('Tools'),
            ),
          ],
        ),
      ),
    );
  }
}
