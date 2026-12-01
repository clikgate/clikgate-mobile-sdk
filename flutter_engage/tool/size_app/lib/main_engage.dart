// The same app with the add-on: used the way an app uses it, with a stand-in for the parts of the add-on that are
// built on its core (reading manifests, picking what each place shows, carrying out taps, reporting). The
// stand-in calls everything the core offers those parts, on what a server sent at run time, so nothing the
// finished add-on needs is left out of the measure and nothing is folded away at compile time. It is compiled,
// never run.
// The stand-in is written against the core itself, as the add-on's own parts are.
// ignore_for_file: implementation_imports
import 'dart:async';
import 'dart:convert';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/assets/gate.dart';
import 'package:clikgate_engage/src/assets/http.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/layout/model.dart' show BlockKind;
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/layout/styles.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/runtime/picture.dart';
import 'package:clikgate_engage/src/runtime/runtime.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/safety/work.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/trust/placeholders.dart';
import 'package:clikgate_engage/src/trust/seal.dart';
import 'package:clikgate_engage/src/view/painters.dart';
import 'package:clikgate_flutter/clikgate_flutter.dart';
import 'package:flutter/material.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Clikgate.configure(sdkKey: const String.fromEnvironment('SDK_KEY'));
  Clikgate.onDeepLink.listen((link) => debugPrint(link.path));
  MessagesRuntime.install = (runtime) => Features(runtime).start();
  ClikgateMessages.configure(signingKeys: const ['cgpk_live_example', 'cgpk_backup_example']);
  ClikgateMessages.setEnabled(ClikgateMessages.isEnabled);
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
          ],
        ),
      ),
    );
  }
}

/// Stands in for the add-on's own parts on top of the core.
class Features extends DisplayListener implements MessageSource, ActionPerformer, BlockPainter {
  Features(this.runtime);

  final MessagesRuntime runtime;
  final Map<String, PlaceContent> places = {};
  final MessageTheme theme = MessageTheme();

  void start() {
    runtime
      ..source = this
      ..actions = this
      ..display = this
      ..appearance = runtime.signingKeys.length
      ..words['close'] = '${runtime.signingKeys.length}'
      ..meter.family = runtime.core.sdkVersion
      ..meter.weights = [400, 700];
    runtime.painters.register(BlockKind.button, this);
    runtime.routes.onTop = (route) => debugPrint(route?.settings.name);
    runtime.opener
      ..paths = runtime.signingKeys
      ..onPath = (path, data) => Clikgate.goal(path).then((result) => data.isEmpty);
    Safety.setReporter((ref, reason, detail) => unawaited(report('${ref.key} ${reason.code} $detail')));
    unawaited(manifest());
  }

  Future<void> report(String body) async {
    await runtime.http?.call('POST', '${MessageHttp.prefix}events', body: utf8.encode(body));
  }

  /// Reads a manifest, checks every message in the background, stores what was signed and gets its images.
  Future<void> manifest() async {
    final http = runtime.http;
    final mode = runtime.gate.current;
    final assets = runtime.assets;
    if (http == null || mode == null || assets == null) return;
    final id = await runtime.gate.pairing();
    final answer = await http.call('GET', '${MessageHttp.prefix}manifest', query: {'preview_id': id ?? ''});
    if (answer == null) return;
    if (answer.status != 200) return runtime.gate.serverSaysOff();
    final body = jsonDecode(utf8.decode(answer.body)) as Map<String, Object?>;
    runtime.gate.manifestSays(body['active'] == true, body['reason'] as String?);
    if (body['paired'] == true) {
      await runtime.gate.paired();
    } else {
      runtime.gate.unpaired();
    }
    final checked = await Work.run(
        checkManifest,
        SealRequest(
          keys: runtime.signingKeys,
          mode: mode.mode,
          platform: mode.facts.platform,
          identifier: mode.facts.identifier,
          nowSeconds: MsgClock.wallMs() ~/ 1000,
          state: await runtime.files.readText(mode.signingFile),
          revocations: body['revocations'],
          messages: body['messages'],
          previewId: runtime.gate.previewId,
          paired: runtime.gate.isPaired,
          asked: body['show_now'] as List<Object?>? ?? const [],
          known: body['known'] as Map<Object?, Object?>?,
        ));
    final state = checked.state;
    if (state != null && !await runtime.files.writeText(mode.signingFile, state)) return;
    for (final refusal in checked.refused) {
      Safety.note(MessageRef('${refusal.id}', 0), SkipReason.signatureInvalid, refusal.detail);
    }
    final values = Placeholders.accepted(body['values']);
    final needs = <AssetsOf>[];
    places.clear();
    for (final sealed in checked.accepted) {
      if (!sealed.mayShow(MsgClock.wallMs() ~/ 1000)) continue;
      final message = sealed.message;
      final ref = MessageRef(sealed.id, sealed.version, variant: sealed.variant, preview: sealed.preview);
      final request = Guard.run<RenderRequest?>(GuardSite.parse, null, null, () {
        final parsed = LayoutParser.parse(message['format'] as String, message['content']);
        return RenderRequest(
          ref: ref,
          message: parsed,
          texts: (message['texts'] as Map<Object?, Object?>).cast<String, String>(),
          policy: ActionPolicy(
            appSchemes: body['schemes'] as List<Object?>? ?? const [],
            webDomains: body['domains'] as List<Object?>?,
            customKeys: body['actions'] as List<Object?>? ?? const [],
            messageIds: [for (final other in checked.accepted) other.id],
            links: message['links'] as Map<Object?, Object?>?,
          ),
          assets: message['assets'],
          values: values,
          theme: theme..setColor('accent', sealed.version),
          rtl: body['rtl'] == true,
          goalsDone: {sealed.keyId},
          look: sealed.digest,
        );
      });
      if (request == null) continue;
      final images = <AssetNeed>[];
      for (final frame in request.message.frames) {
        for (final block in frame.blocks) {
          final image = block.assetId ?? block.style.backgroundImage;
          final need = image == null ? null : AssetNeed.from(request.assets, image, 3);
          if (need != null) images.add(need);
        }
      }
      needs.add(AssetsOf(images, liveNow: sealed.showNow, startsAtMs: (sealed.notBefore ?? 0) * 1000, ref: ref));
      if (request.message.format.overlay) {
        if (runtime.overlay.canShow()) {
          runtime.overlay.show(OverlayRequest(request, allowed: () => values.isNotEmpty, onClosed: debugPrint));
        } else {
          runtime.overlay.redraw(request);
          runtime.overlay.cancelPending();
        }
      } else {
        places['${message['place']}'] = PlaceContent([request]);
        runtime.overlay.showNote(PreviewNote('${message['place']}', 'Show', () => runtime.overlay.show(OverlayRequest(request))));
      }
    }
    await assets.sync(needs);
    await assets.settled;
    runtime.invalidate();
  }

  @override
  FutureOr<PlaceContent?> forPlace(String placeKey) => places[placeKey];

  @override
  FutureOr<bool> perform(SafeAction action, Map<String, String> values, ActionSource source) async {
    if (await runtime.opener.open(action, values)) return true;
    if (action.kind == ActionKind.message) unawaited(manifest());
    debugPrint('${action.filled(values)} ${source.block?.block.id}');
    return action.kind == ActionKind.close;
  }

  @override
  BlockDrawing? prepare(PlacedBlock placed, DrawContext ctx) => const PlainPainter().prepare(placed, ctx);

  @override
  void onShown(MessageRef ref, int showId) {
    unawaited(MessagePictures.take(runtime, showId).then((picture) async {
      if (picture == null) return;
      await runtime.http?.call('POST', '${MessageHttp.prefix}preview',
          body: picture.png, contentType: 'image/png', headers: {'X-Fits': '${picture.fits} ${picture.textNotCutOff}'});
    }));
  }

  @override
  void onViewed(MessageRef ref, int showId, String? slideId, int visibleMs, int visiblePercent) =>
      unawaited(report('${ref.key} $showId $slideId $visibleMs $visiblePercent'));

  @override
  void onHidden(MessageRef ref, int showId, String reason) => unawaited(report('${ref.key} $showId $reason'));

  @override
  void onTapped(SafeAction action, ActionSource source) => unawaited(report('${source.ref.key} ${action.kind.name}'));
}
