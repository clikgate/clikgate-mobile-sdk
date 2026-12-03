// Reaches every entry point of the trust layer, for tool/dart_size.sh. Its input is read at run time, so the
// compiler can't fold anything away.
import 'dart:convert';
import 'dart:io';

import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/trust/placeholders.dart';
import 'package:clikgate_engage/src/trust/seal.dart';

void main(List<String> args) {
  final input = jsonDecode(File(args[0]).readAsStringSync()) as Map<String, Object?>;
  final now = input['now'] as int;
  final answer = checkManifest(SealRequest(
    keys: input['keys'] as List<Object?>,
    mode: input['mode'] as String,
    platform: input['platform'] as String,
    identifier: input['identifier'] as String,
    nowSeconds: now,
    state: input['state'] as String?,
    revocations: input['revocations'],
    messages: input['messages'],
    previewId: input['preview_id'] as String?,
    paired: input['paired'] == true,
    asked: input['asked'] as List<Object?>,
    known: input['known'] as Map<Object?, Object?>?,
  ));
  // The values a message's placeholders are filled with: only what has the shape its placeholder allows
  final values = Placeholders.accepted(input['placeholder_values']);
  stdout.writeln('${Placeholders.known(input['text'] as String)} ${Placeholders.accept(input['name'] as String, input['value'])} $values');
  for (final message in answer.accepted) {
    stdout.writeln('${message.index} ${message.id} ${message.version} ${message.variant} ${message.preview} ${message.showNow} '
        '${message.mayShow(now)} ${message.notBefore} ${message.notAfter} ${message.keyId} ${message.digest}');
    // Every action of the message is checked before the message is used, and again when it is tapped
    final policy = ActionPolicy(
      appSchemes: input['app_schemes'] as List<Object?>,
      webDomains: input['web_domains'] as List<Object?>?,
      customKeys: input['custom_keys'] as List<Object?>,
      messageIds: [for (final other in answer.accepted) other.id],
      links: message.message['links'] as Map<Object?, Object?>?,
    );
    for (final action in message.message['actions'] as List<Object?>) {
      try {
        final safe = SafeAction.vet(action, policy);
        stdout.writeln('${safe.kind} ${safe.target} ${safe.inApp} ${safe.linkId} ${safe.resolved(values)} ${safe.filled(values)} '
            '${safe.fallback?.resolved(values)}');
      } on Refused catch (refused) {
        stdout.writeln('${refused.reason.code} ${refused.detail}');
      }
    }
  }
  for (final refusal in answer.refused) {
    stdout.writeln('${refusal.index} ${refusal.id} ${refusal.version} ${refusal.detail}');
  }
  stdout.writeln('${answer.state} ${answer.keyProblems} ${answer.keyIds} ${answer.usable}');
}
